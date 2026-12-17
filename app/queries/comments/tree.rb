module Comments
  module Tree
    module_function

    # The tree loads every comment on the commentable, so skip the full Markdown
    # source and ~3KB TOASTed vector that rendering never reads.
    UNRENDERED_COLUMNS = %w[body_markdown semantic_embedding].freeze
    # ArticlesHelper#comment_tree_includes_youtube? only checks whether any comment's
    # body_markdown contains "youtube"; project that boolean in SQL instead.
    YOUTUBE_MARKDOWN_PROJECTION = Arel.sql(
      "COALESCE(STRPOS(comments.body_markdown, 'youtube'), 0) > 0",
      retryable: true,
    ).as("has_youtube_markdown")

    def for_commentable(commentable, limit: 0, order: nil, include_negative: false, preload: true)
      sort_query = build_sort_query(order)
      if use_paginated_two_phase?(commentable, limit)
        collection = paginated_tree_for_commentable(
          commentable,
          limit: limit,
          sort_query: sort_query,
          include_negative: include_negative,
        )
        unless collection.nil?
          preload_for_tree(collection, commentable: commentable) if preload
          return collection
        end
      end

      arranged = commentable.comments
        .select(*(Comment.column_names - UNRENDERED_COLUMNS), YOUTUBE_MARKDOWN_PROJECTION)
        .arrange(order: sort_query)
      record_any_negative_comments(commentable, tree_has_negative_comment?(arranged))
      collection = arranged
        .to_a[0..limit - 1]
        .to_h
      collection.reject! { |comment| comment.score.negative? } unless include_negative
      preload_for_tree(collection, commentable: commentable) if preload

      collection
    end

    USER_PRELOAD_ASSOCIATIONS = %i[setting profile].freeze
    ORG_USER_PRELOAD_ASSOCIATIONS = %i[setting profile organization_memberships].freeze

    def preload_for_tree(collection, commentable:)
      records = Comment.flatten_arranged_nodes(collection)
      return collection if records.empty?

      includes = [{ user: user_preload_associations(commentable) }]
      commentable_user = commentable.user if commentable.respond_to?(:user) && commentable.association(:user).loaded?
      records.each do |node|
        node.association(:commentable).target = commentable
        node.association(:user).target = commentable_user if commentable_user && node.user_id == commentable.user_id
      end

      # Only include organization for Article commentables
      if commentable.is_a?(Article)
        includes << { commentable: :organization }
      end

      ActiveRecord::Associations::Preloader.new(records: records, associations: includes).call
      User.preload_cached_role_names(records.filter_map(&:user))

      collection
    end

    def for_root_comment(root_comment, include_negative: false)
      nodes = [root_comment, *root_comment.descendants.select(Comment.column_names - UNRENDERED_COLUMNS).to_a]
      sub_comments = Comment.arrange_nodes(nodes)[root_comment]
      sub_comments.reject! { |comment| comment.score.negative? } unless include_negative
      tree = { root_comment => sub_comments }
      records = Comment.flatten_arranged_nodes(tree)

      # Only include organization for Article commentables. The root comment's
      # commentable is already loaded, so hand it to every node that shares it;
      # the preloader then reuses it instead of re-fetching the full row.
      commentable = root_comment.commentable
      includes = [{ user: user_preload_associations(commentable) }]
      if commentable.is_a?(Article)
        records.each do |node|
          next unless node.commentable_type == root_comment.commentable_type &&
            node.commentable_id == root_comment.commentable_id

          node.association(:commentable).target = commentable
        end
        includes << { commentable: :organization }
      end

      # Preload onto the arranged tree nodes (which starts with root_comment) so
      # root_comment receives the preloaded user associations and, if its user is
      # already loaded, shares that user with nodes without re-querying.
      ActiveRecord::Associations::Preloader.new(records: records, associations: includes).call
      User.preload_cached_role_names(records.filter_map(&:user))

      tree
    end

    def build_sort_query(order)
      case order
      when "latest"
        "created_at DESC"
      when "oldest"
        "created_at ASC"
      else
        "score DESC"
      end
    end

    def use_paginated_two_phase?(commentable, limit)
      return false unless limit.positive?
      return false if commentable.respond_to?(:comments_count) &&
        commentable.comments_count.to_i.positive? &&
        commentable.comments_count.to_i <= limit

      true
    end

    def paginated_tree_for_commentable(commentable, limit:, sort_query:, include_negative:)
      skeleton_rows = commentable.comments.order(sort_query).pluck(:id, :ancestry, :score)
      if skeleton_rows.empty?
        record_any_negative_comments(commentable, false)
        return {}
      end

      has_negative = skeleton_rows.any? { |_id, _ancestry, score| score.to_i.negative? }
      top_level_roots, children_by_parent, ancestry_by_id = index_skeleton_rows(skeleton_rows)
      selected_roots = top_level_roots.first(limit)
      selected_roots.reject! { |_id, score| score.to_i.negative? } unless include_negative

      if selected_roots.empty?
        record_any_negative_comments(commentable, has_negative)
        return {}
      end

      ordered_ids = select_subtree_ids_in_order(skeleton_rows, selected_roots, children_by_parent)
      nodes_by_id = commentable.comments
        .where(id: ordered_ids)
        .select(*(Comment.column_names - UNRENDERED_COLUMNS), YOUTUBE_MARKDOWN_PROJECTION)
        .index_by(&:id)

      return unless nodes_consistent_with_skeleton?(nodes_by_id, ordered_ids, ancestry_by_id)

      collection = Comment.arrange_nodes(ordered_ids.map { |id| nodes_by_id[id] })
      collection.reject! { |comment| comment.score.negative? } unless include_negative
      record_any_negative_comments(commentable, has_negative)
      collection
    end

    def index_skeleton_rows(skeleton_rows)
      node_ids = {}
      skeleton_rows.each { |id, _ancestry, _score| node_ids[id] = true }

      top_level_roots = []
      children_by_parent = Hash.new { |h, k| h[k] = [] }
      ancestry_by_id = {}

      skeleton_rows.each do |id, ancestry, score|
        ancestry_by_id[id] = ancestry
        parent_id = parent_id_from_ancestry(ancestry)
        if parent_id.nil? || !node_ids.key?(parent_id)
          top_level_roots << [id, score]
        else
          children_by_parent[parent_id] << id
        end
      end

      [top_level_roots, children_by_parent, ancestry_by_id]
    end

    def select_subtree_ids_in_order(skeleton_rows, selected_roots, children_by_parent)
      selected_set = {}
      stack = selected_roots.map(&:first)
      stack.each { |id| selected_set[id] = true }

      until stack.empty?
        children = children_by_parent[stack.pop]
        next if children.empty?

        children.each do |child_id|
          next if selected_set.key?(child_id)

          selected_set[child_id] = true
          stack << child_id
        end
      end

      skeleton_rows.filter_map { |id, _ancestry, _score| id if selected_set.key?(id) }
    end

    def nodes_consistent_with_skeleton?(nodes_by_id, ordered_ids, ancestry_by_id)
      nodes_by_id.size == ordered_ids.size &&
        ordered_ids.all? { |id| nodes_by_id[id].ancestry == ancestry_by_id[id] }
    end

    def parent_id_from_ancestry(ancestry)
      return if ancestry.blank?

      slash_idx = ancestry.rindex("/")
      if slash_idx
        last_segment = ancestry.byteslice((slash_idx + 1)..)
        return last_segment.to_i if last_segment.match?(/\A\d+\z/)

        ancestry.split("/").compact_blank.last&.to_i
      elsif ancestry.match?(/\A\d+\z/)
        ancestry.to_i
      else
        ancestry.split("/").compact_blank.last&.to_i
      end
    end

    def record_any_negative_comments(commentable, has_negative)
      target = commentable.respond_to?(:object) ? commentable.object : commentable
      target.instance_variable_set(:@any_negative_comments, has_negative) unless target.frozen?
      return if commentable.equal?(target) || commentable.frozen?

      commentable.instance_variable_set(:@any_negative_comments, has_negative)
    end

    def tree_has_negative_comment?(tree)
      tree.any? do |comment, children|
        comment.score.to_i.negative? || (children.present? && tree_has_negative_comment?(children))
      end
    end

    def user_preload_associations(commentable)
      # Only commenter_organization_membership reads organization_memberships, and it
      # returns early whenever the commentable has no organization (~97% of articles).
      if commentable.is_a?(Article) && commentable.organization_id.present?
        ORG_USER_PRELOAD_ASSOCIATIONS
      else
        USER_PRELOAD_ASSOCIATIONS
      end
    end

    private_class_method :build_sort_query, :use_paginated_two_phase?, :paginated_tree_for_commentable,
                         :index_skeleton_rows, :select_subtree_ids_in_order, :nodes_consistent_with_skeleton?,
                         :parent_id_from_ancestry, :record_any_negative_comments, :tree_has_negative_comment?,
                         :user_preload_associations
  end
end
