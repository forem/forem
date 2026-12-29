require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Comments::Tree do
  # Group setup runs before the per-example subforem reset. Re-fetch the rows
  # so scores, loaded associations and the negative-comment flag stay local.
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: user, commentable: article, score: 1) }
  let_it_be(:other_comment, refind: true) do
    create(:comment, commentable: article, user: user, created_at: comment.created_at + 1.hour)
  end
  let_it_be(:child_comment, refind: true) { create(:comment, commentable: article, parent: comment, user: user) }

  describe "#for_commentable" do
    it "returns the full or limited tree and preloads user associations on returned comments", :aggregate_failures do
      comments = described_class.for_commentable(article)
      expect(comments).to eq(comment => { child_comment => {} }, other_comment => {})

      root_comment = comments.keys.first
      expect(root_comment.user.association(:roles)).not_to be_loaded
      expect(root_comment.user.association(:profile)).to be_loaded
      expect(root_comment.user.association(:setting)).to be_loaded
      expect(root_comment.user.association(:organization_memberships)).not_to be_loaded

      expect(described_class.for_commentable(article, limit: 1)).to eq(comment => { child_comment => {} })
    end

    it "skips organization_memberships preload unless the article belongs to an organization", :aggregate_failures do
      org_queries = []
      callback = lambda do |*, payload|
        org_queries << payload[:sql] if payload[:sql].include?('FROM "organization_memberships"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_commentable(article)
      end
      expect(org_queries).to be_empty

      organization = create(:organization)
      article.update_column(:organization_id, organization.id)
      org_tree = described_class.for_commentable(article.reload)
      expect(org_tree.keys.first.user.association(:organization_memberships)).to be_loaded
    end

    it "does not hydrate body_markdown or semantic_embedding and projects has_youtube_markdown", :aggregate_failures do
      youtube_comment = create(
        :comment,
        commentable: article,
        parent: comment,
        user: user,
        body_markdown: "Watch https://www.youtube.com/watch?v=example123",
      )
      sql = []
      callback = ->(*, payload) { sql << payload[:sql] if payload[:sql].include?('FROM "comments"') }
      comments = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_commentable(article, preload: false)
      end

      expect(sql).to all(
        exclude('"comments".*').and(exclude("semantic_embedding")).and(exclude('"comments"."body_markdown"')),
      )
      nodes = Comment.flatten_arranged_nodes(comments)
      expect(nodes).to contain_exactly(comment, child_comment, other_comment, youtube_comment)
      expect(nodes).to all(
        satisfy { |node| !node.has_attribute?(:semantic_embedding) && !node.has_attribute?(:body_markdown) },
      )
      expect(nodes.map(&:processed_html)).to all(be_present)

      by_id = nodes.index_by(&:id)
      expect(by_id[youtube_comment.id][:has_youtube_markdown]).to be(true)
      expect(by_id[comment.id][:has_youtube_markdown]).to be(false)

      helper = Class.new { include ArticlesHelper }.new
      expect(helper.__send__(:comment_tree_includes_youtube?, comments)).to be(true)
      expect(helper.__send__(:comment_tree_includes_youtube?, { by_id[other_comment.id] => {} })).to be(false)
    end

    it "reuses the passed article and its loaded user instead of re-fetching them" do
      article.update_column(:user_id, user.id)
      loaded_article = Article.find(article.id)
      loaded_article.user

      queries = []
      callback = lambda do |*, payload|
        queries << payload[:sql] if payload[:sql].include?('FROM "articles"') || payload[:sql].include?('FROM "users"')
      end
      tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_commentable(loaded_article)
      end

      expect(queries).to be_empty
      nodes = Comment.flatten_arranged_nodes(tree)
      expect(nodes.map(&:commentable)).to all(be(loaded_article))
      expect(nodes.map(&:user)).to all(be(loaded_article.user))
      expect(loaded_article.association(:organization)).to be_loaded
      expect(loaded_article.user.association(:profile)).to be_loaded
      expect(loaded_article.user.association(:setting)).to be_loaded
    end

    it "skips association preloads when all root comments are filtered out" do
      comment.update_column(:score, -5)
      other_comment.update_column(:score, -10)

      user_queries = []
      callback = lambda do |*, payload|
        user_queries << payload[:sql] if payload[:sql].include?('FROM "users"')
      end
      tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_commentable(article, include_negative: false)
      end

      expect(tree).to be_empty
      expect(user_queries).to be_empty
    end

    it "supports deferring association preloads via preload: false and preload_for_tree", :aggregate_failures do
      create(:comment, commentable: article, parent: other_comment, user: user)

      user_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        user_queries << sql if sql.include?('FROM "users"') || sql.include?('FROM "profiles"')
      end

      full_tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_commentable(article, preload: false)
      end

      included_root, excluded_root = full_tree.keys
      retained_child = full_tree[included_root].keys.first
      excluded_child = full_tree[excluded_root].keys.first

      expect(user_queries).to be_empty
      expect(included_root.association(:user)).not_to be_loaded

      trimmed_tree = { included_root => { retained_child => {} } }
      described_class.preload_for_tree(trimmed_tree, commentable: article)

      expect(included_root.association(:user)).to be_loaded
      expect(included_root.user.association(:profile)).to be_loaded
      expect(included_root.user.association(:setting)).to be_loaded
      expect(included_root.user.association(:roles)).not_to be_loaded
      expect(included_root.user.association(:organization_memberships)).not_to be_loaded
      expect(retained_child.association(:user)).to be_loaded
      expect(retained_child.user.association(:profile)).to be_loaded
      expect(retained_child.user.association(:setting)).to be_loaded
      expect(retained_child.user.association(:roles)).not_to be_loaded
      expect(retained_child.user.association(:organization_memberships)).not_to be_loaded
      expect(excluded_root.association(:user)).not_to be_loaded
      expect(excluded_child.association(:user)).not_to be_loaded
    end

    context "with include_negative" do
      before do
        other_comment.update_column(:score, -10)
      end

      it "returns comments with low score if include_negative is passed" do
        comments = described_class.for_commentable(article, include_negative: true)
        expect(comments).to eq({ comment => { child_comment => {} }, other_comment => {} })
      end

      it "doesn't return comments with low score if include_negative is false" do
        comments = described_class.for_commentable(article)
        expect(comments).to eq(comment => { child_comment => {} })
      end
    end

    context "with sort order" do
      let!(:new_comment) { create(:comment, commentable: article, user: user, created_at: comment.created_at + 1.day) }
      let!(:old_comment) { create(:comment, commentable: article, user: user, created_at: comment.created_at - 1.day) }

      it "orders comments by oldest, latest, and top score", :aggregate_failures do
        oldest_ids = described_class.for_commentable(article, limit: 0, order: "oldest").map { |key, _| key.id }
        expect(oldest_ids).to eq([old_comment.id, comment.id, other_comment.id, new_comment.id])

        latest_ids = described_class.for_commentable(article, limit: 0, order: "latest").map { |key, _| key.id }
        expect(latest_ids).to eq([new_comment.id, other_comment.id, comment.id, old_comment.id])

        comment.update_column(:score, 5)
        new_comment.update_column(:score, 1)
        old_comment.update_column(:score, 3)
        other_comment.update_column(:score, 2)
        top_ids = described_class.for_commentable(article, limit: 0).map { |key, _| key.id }
        expect(top_ids).to eq([comment.id, old_comment.id, other_comment.id, new_comment.id])
      end
    end

    context "with paginated two-phase retrieval" do
      it "fetches full columns only for selected subtrees and preserves negative comment detection beyond limit",
         :aggregate_failures do
        off_page_negative_root = create(:comment, commentable: article, user: user, score: -5)
        off_page_reply = create(:comment, commentable: article, parent: off_page_negative_root, user: user, score: 10)
        article.reload

        comment_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"
          next unless payload[:sql].include?('FROM "comments"')

          id_binds = payload[:binds].filter_map { |bind| bind.value if bind.name == "id" }
          comment_queries << { sql: payload[:sql], id_binds: id_binds }
        end

        tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.for_commentable(article, limit: 1, include_negative: false, preload: false)
        end

        expect(tree).to eq(comment => { child_comment => {} })
        expect(article.instance_variable_get(:@any_negative_comments)).to be(true)

        expect(comment_queries.size).to eq(2)
        skeleton_query, hydration_query = comment_queries
        expect(skeleton_query[:sql]).not_to include("processed_html")
        expect(skeleton_query[:sql]).not_to include("has_youtube_markdown")
        expect(hydration_query[:sql]).to include('"comments"."id" IN')
        expect(hydration_query[:id_binds]).to contain_exactly(comment.id, child_comment.id)
        expect(hydration_query[:id_binds]).not_to include(
          other_comment.id, off_page_negative_root.id, off_page_reply.id
        )
      end

      it "preserves orphan rootification and inconsistent ancestry parity with full arrange", :aggregate_failures do
        orphan = create(:comment, commentable: article, user: user, score: 5)
        orphan.update_column(:ancestry, "999999999")
        orphan_reply = create(:comment, commentable: article, user: user, score: 2)
        orphan_reply.update_column(:ancestry, "999999999/#{orphan.id}")

        inconsistent_reply = create(:comment, commentable: article, user: user, score: 3)
        inconsistent_reply.update_column(:ancestry, "#{other_comment.id}/#{comment.id}")
        article.reload

        expected_full = described_class.for_commentable(article, limit: 0, include_negative: true, preload: false)
        paginated = described_class.for_commentable(article, limit: 2, include_negative: true, preload: false)

        expect(paginated).to eq(expected_full.to_a.first(2).to_h)
        expect(paginated.keys).to eq([orphan, comment])
        expect(paginated[orphan]).to eq(orphan_reply => {})
        expect(paginated[comment].keys).to contain_exactly(child_comment, inconsistent_reply)
      end

      it "skips hydrating comments when all top-limit roots are filtered out as negative", :aggregate_failures do
        comment.update_column(:score, -2)
        other_comment.update_column(:score, -5)
        article.reload

        comment_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"

          comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
        end

        tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.for_commentable(article, limit: 1, include_negative: false)
        end

        expect(tree).to eq({})
        expect(article.instance_variable_get(:@any_negative_comments)).to be(true)
        expect(comment_queries.size).to eq(1)
        expect(comment_queries.first).not_to include("processed_html")
      end

      it "uses a single query when comments_count does not exceed limit", :aggregate_failures do
        article.reload

        comment_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"

          comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
        end

        tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.for_commentable(article, limit: 10, preload: false)
        end

        expect(tree).to eq(comment => { child_comment => {} }, other_comment => {})
        expect(comment_queries.size).to eq(1)
      end
    end
  end

  describe "#for_root_comment" do
    let_it_be(:low_comment, refind: true) do
      create(:comment, commentable: article, parent: comment, user: user, score: -100)
    end

    let(:loaded_root) do
      comment.user
      comment.commentable
      comment
    end

    it "returns tree for a particular comment" do
      comments = described_class.for_root_comment(loaded_root)
      expect(comments).to eq(comment => { child_comment => {} })
    end

    it "returns tree with negative comments" do
      comments = described_class.for_root_comment(loaded_root, include_negative: true)
      expect(comments).to eq(comment => { child_comment => {}, low_comment => {} })
    end

    it "reuses the root comment's loaded article instead of re-fetching it" do
      root = comment
      root.commentable

      article_queries = []
      callback = lambda do |*, payload|
        article_queries << payload[:sql] if payload[:sql].include?('FROM "articles"')
      end
      tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_root_comment(root)
      end

      expect(article_queries).to be_empty
      nodes = [tree.keys.first, *tree.values.first.keys]
      expect(nodes.map(&:commentable)).to all(be(root.commentable))
      expect(root.commentable.association(:organization)).to be_loaded
    end

    it "preloads user associations onto the returned root comment", :aggregate_failures do
      expect(comment.association(:user)).not_to be_loaded
      tree = described_class.for_root_comment(comment)
      root_comment = tree.keys.first

      expect(root_comment.association(:user)).to be_loaded
      expect(root_comment.user.association(:roles)).not_to be_loaded
      expect(root_comment.user.association(:profile)).to be_loaded
      expect(root_comment.user.association(:setting)).to be_loaded
      expect(root_comment.user.association(:organization_memberships)).not_to be_loaded
    end

    it "preloads cached_role_names from cache without querying roles and batches cache misses", :aggregate_failures do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)
      subscriber = create(:user, profile_image: nil)
      subscriber.add_role(:base_subscriber)
      sub_comment = create(:comment, commentable: article, parent: comment, user: subscriber)

      role_queries = []
      callback = lambda do |*, payload|
        role_queries << payload[:sql] if payload[:sql].include?('"users_roles"') || payload[:sql].include?('"roles"')
      end

      # Cold cache: 1 batched join query for all missing commenters, warming cache
      tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_root_comment(Comment.find(comment.id))
      end
      expect(role_queries.size).to eq(1)
      loaded_sub = tree.values.first.keys.detect { |node| node.id == sub_comment.id }
      expect(loaded_sub.user.cached_base_subscriber?).to be(true)
      expect(tree.keys.first.user.cached_base_subscriber?).to be(false)

      # Warm cache: 0 role SQL queries across both for_root_comment and for_commentable
      role_queries.clear
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        warm_tree = described_class.for_commentable(article)
        warm_sub = Comment.flatten_arranged_nodes(warm_tree).detect { |node| node.id == sub_comment.id }
        expect(warm_sub.user.cached_base_subscriber?).to be(true)
      end
      expect(role_queries).to be_empty
    end

    it "skips organization_memberships preload unless the root article has an organization", :aggregate_failures do
      org_queries = []
      callback = lambda do |*, payload|
        org_queries << payload[:sql] if payload[:sql].include?('FROM "organization_memberships"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_root_comment(Comment.find(comment.id))
      end
      expect(org_queries).to be_empty

      organization = create(:organization)
      article.update_column(:organization_id, organization.id)
      org_tree = described_class.for_root_comment(Comment.find(comment.id))
      expect(org_tree.keys.first.user.association(:organization_memberships)).to be_loaded
    end

    it "reuses the root comment's loaded user instead of re-fetching it" do
      root = comment
      root.user

      user_queries = []
      callback = lambda do |*, payload|
        user_queries << payload[:sql] if payload[:sql].include?('FROM "users"')
      end
      tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_root_comment(root)
      end

      expect(user_queries).to be_empty
      nodes = [tree.keys.first, *tree.values.first.keys]
      expect(nodes.map(&:user)).to all(be(root.user))
      expect(root.user.association(:profile)).to be_loaded
      expect(root.user.association(:setting)).to be_loaded
    end

    it "scopes descendant lookup by commentable and avoids re-fetching root_comment by id", :aggregate_failures do
      root = comment

      comment_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
      end
      tree = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.for_root_comment(root)
      end

      expect(tree).to eq(comment => { child_comment => {} })
      expect(comment_queries.size).to eq(1)
      expect(comment_queries.first).to include('"comments"."commentable_id"')
      expect(comment_queries.first).to include('"comments"."commentable_type"')
      expect(comment_queries.first).not_to include('"comments"."id" =')
    end
  end
end
