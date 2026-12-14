module FeedbackMessages
  class Resolve
    RESTRICTED_ALLOWED_STATUSES = %w[Resolved Invalid].freeze
    RESTRICTED_ERROR = "Feedback message cannot be resolved".freeze

    Result = Struct.new(:feedback_message, :status, :error, :changed?, :restricted?, keyword_init: true)

    def self.call(actor:, id:, status:, audit_channel: :admin_api, enforce_rate_limit: true)
      new(
        actor: actor,
        id: id,
        status: status,
        audit_channel: audit_channel,
        enforce_rate_limit: enforce_rate_limit,
      ).call
    end

    def initialize(actor:, id:, status:, audit_channel:, enforce_rate_limit:)
      @actor = actor
      @id = id
      @new_status = status
      @audit_channel = audit_channel
      @enforce_rate_limit = enforce_rate_limit
    end

    def call
      feedback_message = find_feedback_message
      feedback_message.with_lock { apply_locked_resolution(feedback_message) }
    end

    private

    def find_feedback_message
      raise ActiveRecord::RecordNotFound unless scalar_positive_id?(@id)

      FeedbackMessage.find(@id)
    rescue ActiveModel::RangeError
      raise ActiveRecord::RecordNotFound
    end

    def scalar_positive_id?(value)
      return value.positive? if value.is_a?(Integer)

      value.is_a?(String) && value.match?(/\A\d+\z/) && value.to_i.positive?
    end

    def apply_locked_resolution(feedback_message)
      User.where(id: @actor.id).lock.load
      @actor.reload
      policy = FeedbackMessagePolicy.new(@actor, feedback_message)
      raise Pundit::NotAuthorizedError unless policy.resolve?

      restricted = !policy.unrestricted?
      return restricted_failure if restricted && !restricted_allowed?(feedback_message)

      if feedback_message.status == @new_status
        return ok_result(feedback_message, changed: false, restricted: restricted)
      end

      @actor.rate_limiter.consume!(:api_feedback_message_resolution) if enforce_rate_limit?(restricted)

      previous_status = feedback_message.status
      unless feedback_message.update(status: @new_status)
        return Result.new(
          feedback_message: feedback_message,
          status: :unprocessable_entity,
          error: feedback_message.errors.full_messages.to_sentence,
          changed?: false,
          restricted?: restricted,
        )
      end

      log_audit(feedback_message, previous_status)
      ok_result(feedback_message, changed: true, restricted: restricted)
    end

    def enforce_rate_limit?(restricted)
      @enforce_rate_limit == true || (@enforce_rate_limit == :restricted && restricted)
    end

    def restricted_allowed?(feedback_message)
      @new_status.is_a?(String) &&
        RESTRICTED_ALLOWED_STATUSES.include?(@new_status) &&
        feedback_message.abuse_report? &&
        !self_targeted_report?(feedback_message)
    end

    def self_targeted_report?(feedback_message)
      return true if feedback_message.offender_id == @actor.id
      return false if feedback_message.reported_id.blank?

      case feedback_message.reported_type
      when "User"
        feedback_message.reported_id == @actor.id
      when "Article"
        Article.exists?(id: feedback_message.reported_id, user_id: @actor.id)
      when "Comment"
        Comment.exists?(id: feedback_message.reported_id, user_id: @actor.id)
      else
        false
      end
    end

    def ok_result(feedback_message, changed:, restricted:)
      Result.new(
        feedback_message: feedback_message,
        status: :ok,
        changed?: changed,
        restricted?: restricted,
      )
    end

    def restricted_failure
      Result.new(status: :unprocessable_entity, error: RESTRICTED_ERROR, changed?: false, restricted?: true)
    end

    def log_audit(feedback_message, previous_status)
      return unless @audit_channel

      action_name = @audit_channel == :admin_api ? "api_feedback_message_resolve" : "admin_feedback_message_resolve"
      Audit::Logger.log(
        @audit_channel,
        @actor,
        {
          "action" => action_name,
          "feedback_message_id" => feedback_message.id,
          "from_status" => previous_status,
          "to_status" => feedback_message.status
        },
      )
    end
  end
end
