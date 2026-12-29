module Events
  class PublishChallengeSchedule
    def self.call(challenge_id)
      return unless challenge_id.positive? && FeatureFlag.enabled?(:challenge_schedule_cdp_push)
      return unless Trackable::Registry.active_names.include?(:customerio_cdp)

      schedule = Event.published.challenge.where(id: challenge_id).pick(:start_time, :end_time, :updated_at)
      return unless schedule

      start_time, end_time, updated_at = schedule
      version = updated_at.utc.iso8601(6)
      properties = {
        "challenge_id" => challenge_id,
        "start_time" => start_time.utc.iso8601(6),
        "end_time" => end_time.utc.iso8601(6),
        "schedule_version" => version
      }
      Trackable::DispatchWorker.perform_async(
        "customerio_cdp", Trackers::CustomerioCdp::CHALLENGE_SCHEDULE_EVENT, [], properties, version
      )
    rescue StandardError => e
      Rails.error.report(
        e,
        context: { challenge_id: challenge_id, event: Trackers::CustomerioCdp::CHALLENGE_SCHEDULE_EVENT },
      )
    end
  end
end
