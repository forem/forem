module Users
  class ResolveSpamReports
    BATCH_SIZE = 500

    def self.call(...)
      new(...).call
    end

    def initialize(user)
      @user = user
    end

    def call
      relation = FeedbackMessage.open_abuse_reports.where(category: "spam")
      unlinked_relation = relation.where(offender_id: nil, reported_type: nil, reported_id: nil)

      # Reports already linked to this offender (skip ambiguous #comment- anchor links on non-Comment targets)
      relation.where(offender_id: user.id)
        .where("reported_type = 'Comment' OR reported_url IS NULL OR reported_url NOT LIKE ?", "%#comment-%")
        .update_all(status: "Resolved")

      # Profile reports by polymorphic target or legacy unlinked exact URL/path
      relation.where(reported_type: "User", reported_id: user.id).update_all(status: "Resolved")
      if user.path.present?
        unlinked_relation.where(reported_url: [URL.url(user.path), user.path]).update_all(status: "Resolved")
      end

      # Article reports by polymorphic target or legacy unlinked exact URL/path (batched for prolific users)
      user.articles.select(:id, :path).find_in_batches(batch_size: BATCH_SIZE) do |batch|
        relation.where(reported_type: "Article", reported_id: batch.map(&:id))
          .where("reported_url IS NULL OR reported_url NOT LIKE ?", "%#comment-%")
          .update_all(status: "Resolved")
        article_paths = batch.map(&:path).compact_blank.flat_map { |path| [path, URL.url(path)] }
        unlinked_relation.where(reported_url: article_paths).update_all(status: "Resolved") if article_paths.any?
      end

      # Comment reports by polymorphic target or legacy unlinked exact URL/path (batched for prolific users)
      user.comments.select(:id).find_in_batches(batch_size: BATCH_SIZE) do |batch|
        relation.where(reported_type: "Comment", reported_id: batch.map(&:id)).update_all(status: "Resolved")
        next if user.username.blank?

        comment_paths = batch.flat_map do |comment|
          path = "/#{user.username}/comment/#{comment.id_code_generated}"
          [path, URL.url(path)]
        end
        unlinked_relation.where(reported_url: comment_paths).update_all(status: "Resolved")
      end
    end

    private

    attr_reader :user
  end
end
