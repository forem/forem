class AuditLog
  class UnpublishAllsQuery
    Result = Struct.new(:exists?, :audit_log, :target_articles, :target_comments, keyword_init: true)
    SLUGS = %w[api_user_unpublish unpublish_all_articles].freeze

    def self.call(...)
      new(...).call
    end

    def initialize(user_id)
      @user_id = user_id
      @target_articles = []
      @target_comments = []
    end

    def exists?
      Result.new(exists?: scope.exists?)
    end

    def call
      audit_log = scope
        .includes(:user)
        .order("created_at DESC")
        .first
      if audit_log
        target_articles = Article.where(id: audit_log.data["target_article_ids"], user_id: user_id)
        target_comments = Comment.where(id: audit_log.data["target_comment_ids"], user_id: user_id)
      end
      Result.new(
        exists?: audit_log.present?,
        audit_log: audit_log,
        target_articles: target_articles,
        target_comments: target_comments,
      )
    end

    attr_reader :user_id
    attr_accessor :target_comments, :target_articles

    private

    # `->>` returns text for both integer and string JSON values, so a single equality
    # matches logs written with either `target_user_id` type, and it is served by the
    # partial `index_audit_logs_on_unpublish_all_target_user_id` expression index
    # instead of a broad GIN `data @> ... OR data @> ...` lookup over all audit logs.
    def scope
      AuditLog.where(slug: SLUGS).where("(data ->> 'target_user_id') = ?", user_id.to_s)
    end
  end
end
