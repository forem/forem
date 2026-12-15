module Users
  class MarkAsSpam
    RESTRICTED_ERROR = "User cannot be marked as spam".freeze
    CLEANUP_ERROR = "Spam role applied, but follow-up cleanup failed; retry to finish cleanup".freeze
    POST_COMMIT_STEPS = %w[
      remove_privileges
      remove_notifications
      resolve_spam_reports
      confirm_flag_reactions
      recalculate_article_scores
      recalculate_comment_scores
    ].freeze
    PENDING_CLEANUP_TTL = 1.day

    Result = Struct.new(:user, :status, :error, :changed?, :restricted?, :reason, keyword_init: true)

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
      return result unless result.status == :ok

      steps = steps_to_run(result)
      return result if steps.empty?

      finalize_post_commit_cleanup(result, steps)
    end

    private

    def mark_within_transaction
      lock_users_in_order!
      @actor.roles.reload
      @target_user.roles.reload

      policy = UserModerationPolicy.new(@actor, :user_moderation)
      raise Pundit::NotAuthorizedError unless policy.mark_spam?

      restricted = !policy.unrestricted?
      return protected_target_result if !policy.elevated? && protected_target?(@target_user)
      return idempotent_result(restricted) if @target_user.spam?

      @actor.rate_limiter.consume!(:api_user_spam_marking) if rate_limit_required?(restricted)

      apply_spam_standing!
      Result.new(user: @target_user, status: :ok, changed?: true, restricted?: restricted)
    end

    def rate_limit_required?(restricted)
      return true if @enforce_rate_limit == true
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
        reason: :protected_target,
      )
    end

    def idempotent_result(restricted)
      Result.new(user: @target_user, status: :ok, changed?: false, restricted?: restricted)
    end

    def lock_users_in_order!
      ids = [@actor.id, @target_user.id].uniq.sort
      User.where(id: ids).order(:id).lock.load
    end

    def protected_target?(target)
      return true if target.id == @actor.id
      return true if target.id == Settings::General.mascot_user_id
      return true if target.any_admin? || target.super_moderator? || target.tech_admin? || target.creator?
      return true if target.support_admin? || target.has_trusted_role? || target.tag_moderator?
      return true if target.community_leader? || target.subforem_moderator?
      return true if target.single_resource_admin_for?(:any)

      false
    end

    def apply_spam_standing!
      @target_user.add_role(:spam)
      @target_user.profile&.touch
      manager.create_note("Spam", @note)
      log_audit
    end

    def steps_to_run(result)
      if result.changed?
        result.restricted? ? POST_COMMIT_STEPS - ["remove_privileges"] : POST_COMMIT_STEPS
      else
        read_pending_cleanup_steps
      end
    end

    def finalize_post_commit_cleanup(result, steps)
      failed_steps = run_post_commit_steps(steps)
      if failed_steps.empty?
        clear_pending_cleanup_steps
        return result
      end

      write_pending_cleanup_steps(failed_steps)
      Result.new(
        user: @target_user,
        status: :service_unavailable,
        error: CLEANUP_ERROR,
        changed?: result.changed?,
        restricted?: result.restricted?,
        reason: :post_commit_cleanup_failed,
      )
    end

    def run_post_commit_steps(steps)
      steps.each_with_object([]) do |step, failed|
        execute_post_commit_step(step)
      rescue StandardError => e
        Rails.logger.error("Users::MarkAsSpam post-commit #{step} failed for user #{@target_user.id}: #{e.message}")
        failed << step
      end
    end

    def execute_post_commit_step(step)
      case step
      when "remove_privileges"
        manager.remove_privileges
      when "remove_notifications"
        Notifications::RemoveBySpammerWorker.perform_async(@target_user.id)
      when "resolve_spam_reports"
        Users::ResolveSpamReportsWorker.perform_async(@target_user.id)
      when "confirm_flag_reactions"
        Users::ConfirmFlagReactionsWorker.perform_async(@target_user.id)
      when "recalculate_article_scores"
        @target_user.articles.published.find_each(&:async_score_calc)
      when "recalculate_comment_scores"
        @target_user.comments.find_each(&:calculate_score)
      end
    end

    def pending_cleanup_cache_key
      "users/mark_as_spam/pending_cleanup/#{@target_user.id}"
    end

    def read_pending_cleanup_steps
      stored = Rails.cache.read(pending_cleanup_cache_key, local_cache: false)
      return [] unless stored.is_a?(Array)

      stored & POST_COMMIT_STEPS
    rescue StandardError
      []
    end

    def write_pending_cleanup_steps(steps)
      Rails.cache.write(pending_cleanup_cache_key, steps, expires_in: PENDING_CLEANUP_TTL, local_cache: false)
    rescue StandardError => e
      Rails.logger.error(
        "Users::MarkAsSpam failed to record pending cleanup for user #{@target_user.id}: #{e.message}",
      )
    end

    def clear_pending_cleanup_steps
      Rails.cache.delete(pending_cleanup_cache_key, local_cache: false)
    rescue StandardError
      nil
    end

    def manager
      @manager ||= Moderator::ManageActivityAndRoles.new(admin: @actor, user: @target_user, user_params: {})
    end

    def log_audit
      return unless @audit_channel

      payload = @audit_payload || { "action" => "api_user_spam", "target_user_id" => @target_user.id }
      Audit::Logger.log(@audit_channel, @actor, payload)
    end
  end
end
