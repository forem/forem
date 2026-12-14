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

      appeal = FlagAppeal.find(@id)
      outcome = appeal.with_lock { apply_locked_resolution(appeal) }
      outcome[:resolver]&.enqueue_follow_up_jobs
      outcome[:result]
    end

    private

    def apply_locked_resolution(appeal)
      lock_user_ids = [@actor.id, appeal.user_id].compact.uniq.sort
      User.where(id: lock_user_ids).order(:id).lock.load if lock_user_ids.any?
      @actor.reload
      appeal.user.reload
      policy = FlagAppealPolicy.new(@actor, appeal)
      raise Pundit::NotAuthorizedError unless policy.public_send(:"#{@resolution}?")

      restricted = !policy.unrestricted?
      existing_outcome = existing_state_outcome(appeal, restricted)
      return existing_outcome if existing_outcome

      if restricted && @resolution == "approve" && !restricted_auto_approvable?(appeal)
        return { result: restricted_failure(:not_auto_approvable) }
      end

      execute_resolution(appeal, restricted)
    end

    def restricted_auto_approvable?(appeal)
      lock_vomit_reactions(appeal)
      return false unless Appeals::Resolver.auto_approvable?(appeal)

      !Reaction.exists?(
        reactable_type: "Article",
        reactable_id: appeal.user.articles.select(:id),
        category: "vomit",
        status: "confirmed",
      )
    end

    def lock_vomit_reactions(appeal)
      ids = vomit_reaction_ids_for(appeal)
      Reaction.where(id: ids).order(:id).lock.load if ids.any?
    end

    def vomit_reaction_ids_for(appeal)
      user = appeal.user
      ids = Reaction.where(reactable: user, category: "vomit").ids
      if appeal.appealable && appeal.appealable != user
        ids.concat(Reaction.where(reactable: appeal.appealable, category: "vomit").ids)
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
