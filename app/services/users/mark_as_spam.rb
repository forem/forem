module Users
  class MarkAsSpam
    RESTRICTED_ERROR = "User cannot be marked as spam".freeze
    DELEGATED_NOTE_REASON = "delegated_spam".freeze

    Result = Struct.new(:user, :status, :error, :changed?, :restricted?, :elevated?, :reason, keyword_init: true)

    def self.call(...)
      new(...).call
    end

    def initialize(actor:, target_user:, note: nil, audit_channel: :admin_api, audit_payload: nil,
                   enforce_rate_limit: false)
      @actor = actor
      @target_user = target_user
      @note = note.is_a?(String) ? note.presence : nil
      @audit_channel = audit_channel
      @audit_payload = audit_payload
      @enforce_rate_limit = enforce_rate_limit
    end

    def call
      result = ActiveRecord::Base.transaction { mark_within_transaction }
      enqueue_follow_up_jobs!(remove_privileges: result.elevated?) if result.changed?
      result
    end

    private

    def mark_within_transaction
      lock_users_in_order!
      @actor.roles.reload
      @target_user.roles.reload

      policy = UserModerationPolicy.new(@actor, :user_moderation)
      raise Pundit::NotAuthorizedError unless policy.mark_spam?

      restricted = !policy.unrestricted?
      elevated = policy.elevated?
      return protected_target_result if !elevated && protected_target?(@target_user)
      return idempotent_result(restricted, elevated) if @target_user.spam?

      @actor.rate_limiter.consume!(:api_user_spam_marking) if rate_limit_required?(restricted, elevated)

      apply_spam_standing!(elevated: elevated)
      Result.new(user: @target_user, status: :ok, changed?: true, restricted?: restricted, elevated?: elevated)
    end

    def rate_limit_required?(restricted, elevated)
      return true if @enforce_rate_limit == true
      return !elevated if @enforce_rate_limit == :delegated
      return restricted if @enforce_rate_limit == :restricted

      false
    end

    def protected_target_result
      Result.new(
        user: @target_user,
        status: :unprocessable_entity,
        error: RESTRICTED_ERROR,
        changed?: false,
        restricted?: true,
        elevated?: false,
        reason: :protected_target,
      )
    end

    def idempotent_result(restricted, elevated)
      Result.new(user: @target_user, status: :ok, changed?: false, restricted?: restricted, elevated?: elevated)
    end

    def lock_users_in_order!
      ids = [@actor.id, @target_user.id].uniq.sort
      User.where(id: ids).order(:id).lock.load
    end

    def protected_target?(target)
      return true if target.id == @actor.id
      return true if configured_mascot_user_ids.include?(target.id)
      return true if target.any_admin? || target.super_moderator? || target.tech_admin? || target.creator?
      return true if target.support_admin? || target.has_trusted_role? || target.tag_moderator?
      return true if target.community_leader? || target.subforem_moderator?
      return true if target.single_resource_admin_for?(:any)

      false
    end

    def configured_mascot_user_ids
      ids = Settings::General.where(var: "mascot_user_id").filter_map do |setting|
        setting.value.to_i if setting.value.present?
      end
      current_mascot = Settings::General.mascot_user_id
      ids << current_mascot.to_i if current_mascot.present?
      ids.uniq
    end

    def apply_spam_standing!(elevated:)
      @target_user.skip_domain_detector_on_spam_role = !elevated
      @target_user.add_role(:spam)
      @target_user.profile&.touch
      manager.create_note(elevated ? "Spam" : DELEGATED_NOTE_REASON, @note)
      log_audit(elevated: elevated)
    ensure
      @target_user.skip_domain_detector_on_spam_role = false
    end

    def enqueue_follow_up_jobs!(remove_privileges:)
      manager.remove_privileges if remove_privileges
      Notifications::RemoveBySpammerWorker.perform_async(@target_user.id)
      Users::ResolveSpamReportsWorker.perform_async(@target_user.id)
      Users::ConfirmFlagReactionsWorker.perform_async(@target_user.id)
      @target_user.comments.find_each(&:calculate_score)
    end

    def manager
      @manager ||= Moderator::ManageActivityAndRoles.new(admin: @actor, user: @target_user, user_params: {})
    end

    def log_audit(elevated:)
      return unless @audit_channel

      base_payload = @audit_payload || { "action" => "api_user_spam", "target_user_id" => @target_user.id }
      payload = elevated ? base_payload : base_payload.merge("delegated" => true)
      Audit::Logger.log(@audit_channel, @actor, payload)
    end
  end
end
