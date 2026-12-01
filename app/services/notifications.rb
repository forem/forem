module Notifications
  ANCESTOR_COLUMNS = %i[id user_id ancestry processed_html deleted hidden_by_commentable_user].freeze
  ANCESTOR_USER_COLUMNS = %i[id username name].freeze
  private_constant :ANCESTOR_COLUMNS, :ANCESTOR_USER_COLUMNS

  def self.user_data(user)
    {
      id: user.id,
      class: { name: "User" },
      name: user.name,
      username: user.username,
      path: user.path,
      profile_image_90: user.profile_image_90,
      comments_count: user.comments_count,
      created_at: user.created_at
    }
  end

  def self.comment_data(comment)
    {
      id: comment.id,
      class: { name: "Comment" },
      path: comment.path,
      processed_html: comment.processed_html,
      created_at: comment.created_at,
      updated_at: comment.updated_at,
      ancestry: comment.ancestry,
      depth: comment.depth,
      ancestors: ancestor_data(comment),
      commentable: {
        id: comment.commentable.id,
        title: comment.commentable.title,
        path: comment.commentable.path,
        class: {
          name: comment.commentable.class.name
        }
      }
    }
  end

  def self.article_data(article)
    {
      id: article.id,
      cached_tag_list_array: article.decorate.cached_tag_list_array,
      class: { name: "Article" },
      title: article.title,
      path: article.path,
      updated_at: article.updated_at,
      published_at: article.published_at,
      readable_publish_date: article.readable_publish_date,
      reading_time: article.reading_time
    }
  end

  def self.organization_data(organization)
    {
      id: organization.id,
      class: { name: "Organization" },
      name: organization.name,
      slug: organization.slug,
      path: organization.path,
      profile_image_90: organization.profile_image_90
    }
  end

  def self.native_article_payload(article)
    user = article.user
    return unless user

    user_created_sec, user_created_ms = utc_sec_millis(user.created_at)
    return if user_created_sec == :defer

    article_updated_sec, article_updated_ms = utc_sec_millis(article.updated_at)
    return if article_updated_sec == :defer

    article_published_sec, article_published_ms = utc_sec_millis(article.published_at)
    return if article_published_sec == :defer

    user_fields = [
      user.id,
      user.name,
      user.username,
      user.path,
      user.profile_image_90,
      user.comments_count,
      user_created_sec,
      user_created_ms,
    ]

    article_fields = [
      article.id,
      article.cached_tag_list,
      article.title,
      article.path,
      article_updated_sec,
      article_updated_ms,
      article_published_sec,
      article_published_ms,
      article.readable_publish_date,
      article.reading_time,
    ]

    org_fields = if article.organization_id
                   org = article.organization
                   return unless org

                   [org.id, org.name, org.slug, org.path, org.profile_image_90]
                 end

    [user_fields, article_fields, org_fields]
  end

  def self.article_bulk_upsert_sql(user_ids:, article:, action:, now:, returning_id: false)
    return if user_ids.empty? || !native_bulk_upsert_supported?(now)

    payload = native_article_payload(article)
    return unless payload

    user_fields, article_fields, org_fields = payload
    ForemNative.build_article_notification_bulk_upsert_sql(
      user_ids,
      article.class.name,
      article.subforem_id,
      action,
      user_fields,
      article_fields,
      org_fields,
      now.tv_sec,
      now.usec,
      returning_id: returning_id,
    )
  end

  def self.reaction_upsert_sql(receiver:, subforem_id:, reactable:, reactable_type:, sibling_rows:, users_by_id:, now:)
    return if sibling_rows.empty? || !native_bulk_upsert_supported?(now)

    receiver_type = case receiver
                    when User then "User"
                    when Organization then "Organization"
                    end
    return unless receiver_type

    payload = native_reaction_payload(
      reactable: reactable,
      reactable_type: reactable_type,
      sibling_rows: sibling_rows,
      users_by_id: users_by_id,
    )
    return unless payload

    users_flat, siblings_flat, recent_updated_sec, recent_updated_ms, reactable_fields = payload
    ForemNative.build_reaction_notification_upsert_sql(
      receiver_type,
      receiver.id,
      subforem_id,
      users_flat,
      siblings_flat,
      recent_updated_sec,
      recent_updated_ms,
      reactable_fields,
      now.tv_sec,
      now.usec,
    )
  end

  def self.native_reaction_payload(reactable:, reactable_type:, sibling_rows:, users_by_id:)
    return if sibling_rows.empty?

    recent_updated_sec, recent_updated_ms = utc_sec_millis(sibling_rows.first[2])
    return if recent_updated_sec == :defer

    users_flat = []
    user_idx_by_id = {}
    siblings_flat = []

    sibling_rows.each do |category, created_at, _updated_at, user_id|
      idx = user_idx_by_id[user_id]
      if idx.nil?
        user = users_by_id[user_id]
        return nil unless user

        user_created_sec, user_created_ms = utc_sec_millis(user.created_at)
        return nil if user_created_sec == :defer

        idx = user_idx_by_id.size
        user_idx_by_id[user_id] = idx
        users_flat.push(
          user.id,
          user.name,
          user.username,
          user.profile_image_90,
          user.comments_count,
          user_created_sec,
          user_created_ms,
        )
      end

      sibling_created_sec, sibling_created_ms = utc_sec_millis(created_at)
      return nil if sibling_created_sec == :defer

      siblings_flat.push(category, sibling_created_sec, sibling_created_ms, idx)
    end

    reactable_fields = [
      reactable.id,
      reactable_type,
      reactable.path,
      reactable.title,
      reactable.class.name,
    ]

    [users_flat, siblings_flat, recent_updated_sec, recent_updated_ms, reactable_fields]
  end

  def self.native_comment_payload(comment)
    user = comment.user
    commentable = comment.commentable
    return unless user && commentable

    user_created_sec, user_created_ms = utc_sec_millis(user.created_at)
    return if user_created_sec == :defer

    comment_created_sec, comment_created_ms = utc_sec_millis(comment.created_at)
    return if comment_created_sec == :defer

    comment_updated_sec, comment_updated_ms = utc_sec_millis(comment.updated_at)
    return if comment_updated_sec == :defer

    user_fields = [
      user.id,
      user.name,
      user.username,
      user.path,
      user.profile_image_90,
      user.comments_count,
      user_created_sec,
      user_created_ms,
    ]

    comment_fields = [
      comment.id,
      comment.path,
      comment.processed_html,
      comment_created_sec,
      comment_created_ms,
      comment_updated_sec,
      comment_updated_ms,
      comment.ancestry,
      comment.depth,
      commentable.id,
      commentable.title,
      commentable.path,
      commentable.class.name,
    ]

    ancestors_flat = []
    load_comment_ancestors(comment).each do |ancestor|
      anc_user = ancestor.user
      return nil unless anc_user

      ancestors_flat.push(
        ancestor.id,
        ancestor.title,
        ancestor.path,
        ancestor.ancestry,
        ancestor.depth,
        anc_user.username,
        anc_user.name,
      )
    end

    [user_fields, comment_fields, ancestors_flat]
  end

  def self.comment_bulk_upsert_sql(user_ids:, comment:, now:, returning_id: false)
    return if user_ids.empty? || !native_bulk_upsert_supported?(now)

    payload = native_comment_payload(comment)
    return unless payload

    user_fields, comment_fields, ancestors_flat = payload
    ForemNative.build_comment_notification_bulk_upsert_sql(
      user_ids,
      comment.class.name,
      comment.commentable.subforem_id,
      user_fields,
      comment_fields,
      ancestors_flat,
      now.tv_sec,
      now.usec,
      returning_id: returning_id,
    )
  end

  def self.native_bulk_upsert_supported?(now)
    ForemNative.available? &&
      ActiveRecord.default_timezone == :utc &&
      ActiveSupport::JSON::Encoding.use_standard_json_time_format &&
      ActiveSupport::JSON::Encoding.time_precision == 3 &&
      ActiveSupport::JSON::Encoding.escape_html_entities_in_json &&
      now.respond_to?(:tv_sec) && now.respond_to?(:usec)
  end
  private_class_method :native_bulk_upsert_supported?

  def self.utc_sec_millis(time)
    return [nil, nil] if time.nil?
    return [:defer, nil] unless time.respond_to?(:utc?) && time.utc? &&
      time.respond_to?(:tv_sec) && time.respond_to?(:nsec)

    [time.tv_sec, time.nsec / 1_000_000]
  end
  private_class_method :utc_sec_millis

  def self.load_comment_ancestors(comment)
    return [] if comment.ancestry.blank?

    ancestors = comment.ancestors.select(*ANCESTOR_COLUMNS).to_a
    return [] if ancestors.empty?

    user_ids = ancestors.filter_map(&:user_id).uniq
    users_by_id = User.select(*ANCESTOR_USER_COLUMNS).where(id: user_ids).index_by(&:id)
    ancestors.each do |ancestor|
      user = users_by_id[ancestor.user_id]
      ancestor.association(:user).target = user if user
    end
    ancestors
  end
  private_class_method :load_comment_ancestors

  def self.ancestor_data(comment)
    load_comment_ancestors(comment).map do |ancestor|
      {
        id: ancestor.id,
        title: ancestor.title,
        path: ancestor.path,
        ancestry: ancestor.ancestry,
        depth: ancestor.depth,
        user: {
          username: ancestor.user.username,
          name: ancestor.user.name
        }
      }
    end
  end
  private_class_method :ancestor_data
end
