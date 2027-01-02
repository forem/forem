module Articles
  class Creator
    include Articles::DeadlockRetry

    def self.call(...)
      new(...).call
    end

    # @param user [User]
    # @param article_params [Hash]
    # @option article_params [NilClass, String] :title
    # @option article_params [NilClass, String] :body_markdown
    # @option article_params [NilClass, String] :main_image
    # @option article_params [Boolean] :published
    # @option article_params [NilClass, String] :description
    # @option article_params [NilClass, String] :video_thumbnail_url
    # @option article_params [NilClass, String] :canonical_url
    # @option article_params [NilClass, String] :series series slug
    # @option article_params [Integer, NilClass] :collection_id
    # @option article_params [Boolean] :archived
    # @option article_params [String<Array>] :tags
    # @option article_params [NilClass, String, ActiveSupport::TimeWithZone] :published_at
    # @param co_author_invitee_ids [Array<Integer>, nil] users to invite as co-authors; nil leaves
    #   invitations out of it entirely (see CoAuthorInvitations::Sync)
    def initialize(user, article_params, co_author_invitee_ids: nil)
      @user = user
      @article_params = normalize_params(article_params)
      @co_author_invitee_ids = co_author_invitee_ids
    end

    def call
      rate_limit!

      create_article.tap do
        subscribe_author if article.persisted?
        refresh_auto_audience_segments if article.published?
        complete_onboarding_first_post if article.published?
      end
    end

    private

    attr_reader :article, :user, :article_params, :co_author_invitee_ids

    def normalize_params(original_params)
      excluded = [:tags]
      excluded.push(:ai_disclosure_level, "ai_disclosure_level") unless Settings::General.enable_ai_disclosure
      original_params.except(*excluded).tap do |params|
        # convert tags from array to a string
        if (tags = original_params[:tags]).present?
          params[:tag_list] = tags.join(", ")
        end
      end
    end

    def rate_limit!
      rate_limit_to_use = if user.decorate.considered_new?
                            :published_article_antispam_creation
                          else
                            :published_article_creation
                          end

      user.rate_limiter.check_limit!(rate_limit_to_use)
    end

    def refresh_auto_audience_segments
      user.refresh_auto_audience_segments
    end

    def complete_onboarding_first_post
      return if user.registered_at&.before?(28.days.ago)

      user.onboarding_checklist&.complete_item!("made_first_post")
    end

    def create_article
      if invalid_ai_disclosure_level?
        @article = Article.new(user_id: user.id)
        @article.errors.add(:ai_disclosure_level, :invalid)
        return @article
      end

      begin
        @article = Article.new(article_params) do |article|
          article.user_id = user.id
          article.show_comments = true
        end
      rescue ArgumentError => e
        raise e unless e.message.include?("is not a valid type_of")

        @article = Article.new(article_params.except(:type_of)) do |article|
          article.user_id = user.id
        end
        @article.errors.add(:type_of, :invalid)
        return @article
      end

      # Set collection after creation to avoid it being cleared by evaluate_front_matter
      # which clears collection_id when title is present in frontmatter
      if save_article
        found_series = series
        if found_series.present?
          @article.update_column(:collection_id, found_series.id)
          @article.association(:collection).reset
        end
        co_author_invitations&.apply
      end
      @article
    end

    def invalid_ai_disclosure_level?
      key = article_params.key?(:ai_disclosure_level) ? :ai_disclosure_level : "ai_disclosure_level"
      return false unless article_params.key?(key)

      value = article_params[key]
      return false if value.nil? || (value.is_a?(String) && value.strip.empty?)

      Article.normalize_ai_disclosure_level(value).nil?
    end

    # Persists @article after validating any pending co-author invitations,
    # retrying transient PostgreSQL deadlocks via Articles::DeadlockRetry.
    def save_article
      if co_author_invitations.nil? || co_author_invitations.prepare
        return with_deadlock_retry { @article.save }
      end

      co_author_invitations.errors.each { |message| @article.errors.add(:base, message) }
      false
    end

    def co_author_invitations
      return if co_author_invitee_ids.nil?

      @co_author_invitations ||= CoAuthorInvitations::Sync.new(@article, co_author_invitee_ids)
    end

    def series
      @series ||= if article_params[:series].blank?
                    nil
                  else
                    org_id = article_params[:organization_id]
                    organization = org_id.present? ? Organization.find_by(id: org_id) : nil
                    Collection.find_series(article_params[:series], user, organization: organization)
                  end
    end

    # Subscribe author to notifications for all comments on their article.
    def subscribe_author
      NotificationSubscription.create(user: user,
                                      notifiable: article,
                                      config: "all_comments")
    end
  end
end
