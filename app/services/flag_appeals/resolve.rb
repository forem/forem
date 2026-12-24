module FlagAppeals
  class Resolve
    VALID_RESOLUTIONS = %w[approve reject].freeze
    RESTRICTED_ERROR = "Flag appeal cannot be resolved".freeze
    ALREADY_RESOLVED_ERROR = "Flag appeal has already been resolved".freeze

    Result = Struct.new(:appeal, :status, :error, :changed?, :restricted?, :reason, keyword_init: true)

    def self.call(actor:, id:, resolution:, audit_channel: :admin_api, enforce_rate_limit: true)
      new(
        actor: actor,
        id: id,
        resolution: resolution,
        audit_channel: audit_channel,
        enforce_rate_limit: enforce_rate_limit,
      ).call
    end

    def initialize(actor:, id:, resolution:, audit_channel:, enforce_rate_limit:)
      @actor = actor
      @id = id
      @resolution = resolution.to_s
      @audit_channel = audit_channel
      @enforce_rate_limit = enforce_rate_limit
    end

    def call
      unless VALID_RESOLUTIONS.include?(@resolution)
        return Result.new(status: :unprocessable_entity, error: "Invalid resolution", changed?: false)
      end

      appeal = find_flag_appeal
      outcome = appeal.with_lock { apply_locked_resolution(appeal) }
      outcome[:resolver]&.enqueue_follow_up_jobs
      outcome[:result]
    end

    private

    def find_flag_appeal
      raise ActiveRecord::RecordNotFound unless scalar_positive_id?(@id)

      FlagAppeal.find(@id)
    rescue ActiveModel::RangeError
      raise ActiveRecord::RecordNotFound
    end

    def scalar_positive_id?(value)
      return value.positive? if value.is_a?(Integer)

      value.is_a?(String) && value.match?(/\A\d+\z/) && value.to_i.positive?
    end

    def apply_locked_resolution(appeal)
      lock_user_ids = [@actor.id, appeal.user_id].compact.uniq.sort
      User.where(id: lock_user_ids).order(:id).lock.load if lock_user_ids.any?
      @actor.reload
      appeal.user.reload
      policy = FlagAppealPolicy.new(@actor, appeal)
      raise Pundit::NotAuthorizedError unless policy.public_send(:"#{@resolution}?")

      restricted = !policy.unrestricted?
      return { result: restricted_failure(:self_appeal) } if restricted && appeal.user_id == @actor.id

      existing_outcome = existing_state_outcome(appeal, restricted)
      return existing_outcome if existing_outcome

      if restricted && @resolution == "approve" && !restricted_auto_approvable?(appeal)
        return { result: restricted_failure(:not_auto_approvable) }
      end

      execute_resolution(appeal, restricted)
    end

    def restricted_auto_approvable?(appeal)
      lock_vomit_reactions(appeal)
      lock_appealed_article(appeal)
      return false unless Appeals::Resolver.auto_approvable?(appeal, check_repeat_cap: false)
      return false if moderator_flagged_articles?(appeal.user)
      return false if moderator_spam_marked_articles?(appeal)

      true
    end

    def lock_appealed_article(appeal)
      return unless appeal.appealable_type == "Article" && appeal.appealable_id.present?

      Article.where(id: appeal.appealable_id).lock.ids
      appeal.association(:appealable).reset
    end

    def moderator_flagged_articles?(user)
      vomits = Reaction.where(
        reactable_type: "Article",
        reactable_id: user.articles.select(:id),
        category: "vomit",
      )
      mascot_id = Settings::General.mascot_user_id
      vomits = vomits.where("user_id != ? OR status = 'confirmed'", mascot_id) if mascot_id
      vomits.exists?
    end

    def moderator_spam_marked_articles?(appeal)
      return false unless appeal.user.spam_or_suspended? || appeal.appealable_type == "User"

      since = Appeals::Resolver.restriction_started_after(appeal)
      articles = appeal.user.articles.where.not(marked_as_spam_at: nil)
      articles = articles.where("articles.marked_as_spam_at > ?", since) if since
      articles.exists?
    end

    def lock_vomit_reactions(appeal)
      ids = vomit_reaction_ids_for(appeal)
      Reaction.where(id: ids).order(:id).lock.load if ids.any?
    end

    def vomit_reaction_ids_for(appeal)
      user = appeal.user
      ids = Reaction.where(reactable_type: "User", reactable_id: user.id, category: "vomit").ids
      if appeal.appealable_type.present? && appeal.appealable_id.present? &&
          !(appeal.appealable_type == "User" && appeal.appealable_id == user.id)
        ids.concat(
          Reaction.where(
            reactable_type: appeal.appealable_type,
            reactable_id: appeal.appealable_id,
            category: "vomit",
          ).ids,
        )
      end
      ids.concat(
        Reaction.where(reactable_type: "Article", reactable_id: user.articles.select(:id), category: "vomit").ids,
      )
      ids.uniq.sort
    end

    def existing_state_outcome(appeal, restricted)
      target_status = @resolution == "approve" ? "approved" : "rejected"
      if appeal.status == target_status
        return {
          result: Result.new(appeal: appeal, status: :ok, changed?: false, restricted?: restricted)
        }
      end

      return unless appeal.approved? || appeal.rejected?

      { result: conflict_result(appeal, restricted) }
    end

    def execute_resolution(appeal, restricted)
      @actor.rate_limiter.consume!(:api_flag_appeal_resolution) if @enforce_rate_limit

      resolver = Appeals::Resolver.new(appeal: appeal, admin: @actor)
      resolved = @resolution == "approve" ? resolver.approve(enqueue_jobs: false) : resolver.reject
      return { result: conflict_result(appeal, restricted) } unless resolved

      log_audit(appeal)
      {
        result: Result.new(appeal: appeal, status: :ok, changed?: true, restricted?: restricted),
        resolver: (@resolution == "approve" ? resolver : nil)
      }
    end

    def conflict_result(appeal, restricted)
      Result.new(
        appeal: appeal,
        status: :conflict,
        error: ALREADY_RESOLVED_ERROR,
        changed?: false,
        restricted?: restricted,
        reason: :already_resolved,
      )
    end

    def restricted_failure(reason)
      Result.new(
        status: :unprocessable_entity,
        error: RESTRICTED_ERROR,
        changed?: false,
        restricted?: true,
        reason: reason,
      )
    end

    def log_audit(appeal)
      return unless @audit_channel

      action_prefix = @audit_channel == :admin_api ? "api_flag_appeal" : "admin_flag_appeal"
      Audit::Logger.log(
        @audit_channel,
        @actor,
        {
          "action" => "#{action_prefix}_#{@resolution}",
          "flag_appeal_id" => appeal.id,
          "resolution" => @resolution,
          "appealable_type" => appeal.appealable_type,
          "appealable_id" => appeal.appealable_id,
          "user_id" => appeal.user_id
        },
      )
    end
  end
end
