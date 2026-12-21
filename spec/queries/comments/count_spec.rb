require "rails_helper"

RSpec.describe Comments::Count do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

  def insert_comment(commentable: article, parent: nil, ancestry: nil, score: 0, deleted: false,
                     processed_html: "<p>Comment</p>")
    now = Time.current
    computed_ancestry = if !ancestry.nil?
                          ancestry
                        elsif parent
                          [parent.ancestry, parent.id].compact.join("/")
                        end
    result = Comment.insert!(
      {
        user_id: user.id,
        commentable_id: commentable.id,
        commentable_type: commentable.class.name,
        body_markdown: "Comment body #{SecureRandom.hex(8)}",
        processed_html: processed_html,
        ancestry: computed_ancestry,
        score: score,
        deleted: deleted,
        created_at: now,
        updated_at: now
      },
      returning: %i[id],
    )
    Comment.find(result.rows.first.first)
  end

  it "counts regular comments, children, and excludes childless low-score children", :aggregate_failures do
    comment = insert_comment
    comment2 = insert_comment

    expect(described_class.new(article).call).to eq(2)

    insert_comment(parent: comment, score: -450)
    expect(described_class.call(article, recalculate: true)).to eq(2)

    insert_comment(parent: comment2, score: 20)
    expect(described_class.call(article, recalculate: true)).to eq(3)
  end

  it "includes visible descendants of low-score comments while excluding childless low-score siblings",
     :aggregate_failures do
    comment = insert_comment(score: -500)
    comment2 = insert_comment
    insert_comment(parent: comment, score: 10)
    insert_comment(parent: comment, score: -490)
    insert_comment(parent: comment2, score: 0)

    expect(described_class.new(article).call).to eq(4)

    article2 = create(:article, user: user, with_tags: false, with_main_image: false)
    root = insert_comment(commentable: article2)
    insert_comment(commentable: article2)
    low_child = insert_comment(commentable: article2, parent: root, score: -401)
    insert_comment(commentable: article2, parent: low_child, score: 10)

    expect(described_class.new(article2).call).to eq(4)

    root.update_column(:score, -500)
    expect(described_class.call(article2, recalculate: true)).to eq(4)
  end

  it "handles low-quality comments with and without links and replies", :aggregate_failures do
    insert_comment
    insert_comment

    spammy = create(:comment, user: user, commentable: article, body_markdown: "Spam [link](https://example.com)")
    spammy.update_column(:score, -197)
    expect(described_class.call(article, recalculate: true)).to eq(2)

    insert_comment(score: -197, processed_html: "<p>Low quality but no link</p>")
    expect(described_class.call(article, recalculate: true)).to eq(3)

    insert_comment(parent: spammy, score: 10)
    expect(described_class.call(article, recalculate: true)).to eq(5)
  end

  it "excludes childless soft-deleted comments and includes soft-deleted parents with active replies",
     :aggregate_failures do
    comment = insert_comment(deleted: true)
    insert_comment

    expect(described_class.new(article).call).to eq(1)

    insert_comment(parent: comment, score: 10)
    expect(described_class.call(article, recalculate: true)).to eq(3)
  end

  it "only treats an exact last ancestry segment as a reply to a hidden comment" do
    comment = insert_comment(score: -500)
    insert_comment
    other_parent = insert_comment
    # Ancestries whose last segment merely contains the hidden comment's id are not its replies
    insert_comment(ancestry: "#{comment.id}/#{other_parent.id}#{comment.id}")

    expect(described_class.new(article).call).to eq(3)
  end

  it "matches the correlated LIKE count across a randomized comment tree" do
    comment = insert_comment(score: -500)
    comment2 = insert_comment
    comments = [comment, comment2]
    deleted_choices = [true, false, false]
    25.times do
      parent = [nil, *comments].sample
      comments << insert_comment(
        parent: parent,
        score: [-500, -401, 0, 10].sample,
        deleted: deleted_choices.sample,
      )
    end
    other_article = create(:article, user: user, with_tags: false, with_main_image: false)
    insert_comment(commentable: other_article, ancestry: comment.id.to_s)

    legacy_hidden = Comment.count_by_sql(Comment.sanitize_sql([<<~SQL.squish, Comment::HIDE_THRESHOLD, article.id]))
      SELECT COUNT(id) FROM comments c1 WHERE (score < ? OR deleted = TRUE) AND commentable_id = ?
      AND commentable_type = 'Article' AND NOT EXISTS (SELECT 1 FROM comments c2
      WHERE c2.commentable_id = c1.commentable_id AND c2.commentable_type = c1.commentable_type
      AND (c2.ancestry LIKE CONCAT('%/', c1.id::varchar(255)) OR c2.ancestry = c1.id::varchar(255)))
    SQL
    expect(described_class.call(article, recalculate: true)).to eq(article.comments.count - legacy_hidden)
  end

  context "with recalculate option" do
    it "returns cached displayed_comments_count without recalculating or writing when recalculate is false",
       :aggregate_failures do
      insert_comment
      allow(Comment).to receive(:count_by_sql).and_call_original

      article.update_column(:displayed_comments_count, 3)
      expect(described_class.call(article, recalculate: false)).to eq(3)

      article.update_column(:displayed_comments_count, 0)
      allow(article).to receive(:update_column).and_call_original
      expect(described_class.call(article, recalculate: false)).to eq(0)
      expect(Comment).not_to have_received(:count_by_sql)
      expect(article).not_to have_received(:update_column)
    end

    it "recalculates when nil or forced, uses one comments SELECT, and skips update_column when unchanged",
       :aggregate_failures do
      # displayed comments count = 4, total comments = 5
      comment = insert_comment(score: -500)
      comment2 = insert_comment
      insert_comment(parent: comment, score: 10)
      insert_comment(parent: comment, score: -490)
      insert_comment(parent: comment2, score: 0)

      expect(described_class.call(article, recalculate: false)).to eq(4)
      expect(article.reload.displayed_comments_count).to eq(4)

      article.update_column(:displayed_comments_count, 3)
      expect(described_class.call(article, recalculate: true)).to eq(4)
      expect(article.reload.displayed_comments_count).to eq(4)

      allow(article).to receive(:update_column).and_call_original
      comment_selects = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        comment_selects << sql if !payload[:cached] && sql.match?(/\ASELECT .* FROM "?comments"?/i)
      end

      cnt = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.call(article, recalculate: true)
      end

      expect(cnt).to eq(4)
      expect(comment_selects.size).to eq(1)
      expect(article).not_to have_received(:update_column)
    end

    it "does not overwrite a newer cached count when a concurrent recount commits before refill",
       :aggregate_failures do
      stale_reader_article = Article.find(article.id)
      allow(Comment).to receive(:count_by_sql).and_wrap_original do |original, *args|
        count = original.call(*args)
        # Simulate a concurrent comment create + worker recount committing before the reader writes back.
        Article.where(id: article.id).update_all(
          displayed_comments_count: 1,
          last_comment_at: 1.second.from_now,
        )
        count
      end

      expect(described_class.call(stale_reader_article, recalculate: false)).to eq(0)
      expect(stale_reader_article.displayed_comments_count).to eq(0)
      expect(stale_reader_article).not_to be_changed
      expect(article.reload.displayed_comments_count).to eq(1)
    end

    it "does not persist a stale refill when last_comment_at advances concurrently",
       :aggregate_failures do
      decorated_article = Article.find(article.id).decorate
      allow(Comment).to receive(:count_by_sql).and_wrap_original do |original, *args|
        count = original.call(*args)
        # Simulate a concurrent comment mutation invalidating the count and advancing last_comment_at.
        Article.where(id: article.id).update_all(
          displayed_comments_count: nil,
          last_comment_at: 1.second.from_now,
        )
        count
      end

      expect(described_class.call(decorated_article, recalculate: false)).to eq(0)
      expect(decorated_article.displayed_comments_count).to eq(0)
      expect(decorated_article.object).not_to be_changed
      expect(article.reload.displayed_comments_count).to be_nil
    end
  end
end
