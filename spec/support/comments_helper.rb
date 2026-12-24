module CommentsHelpers
  FLAGGED_CATEGORIES = %w[thumbsdown vomit].freeze

  def create_comment_time_ago(user_id, time_ago, flagged_by: nil, commentable: nil)
    target = commentable || create(:article)
    comment_id = Comment.insert!(
      {
        user_id: user_id,
        commentable_id: target.id,
        commentable_type: target.class.name,
        body_markdown: "Comment #{SecureRandom.hex(8)}",
        processed_html: "<p>Comment</p>",
        created_at: time_ago,
        updated_at: time_ago
      },
      returning: %i[id],
    ).rows.first.first

    now = Time.current
    reactions = [
      {
        user_id: user_id,
        reactable_id: comment_id,
        reactable_type: "Comment",
        category: "like",
        created_at: now,
        updated_at: now
      },
    ]
    if flagged_by
      reactions << {
        user_id: flagged_by.id,
        reactable_id: comment_id,
        reactable_type: "Comment",
        category: FLAGGED_CATEGORIES.sample,
        created_at: now,
        updated_at: now
      }
    end
    Reaction.insert_all!(reactions)
  end
end
