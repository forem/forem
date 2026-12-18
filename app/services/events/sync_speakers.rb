module Events
  class SyncSpeakers
    UNSPECIFIED = Object.new.freeze

    def self.call(event, raw_entries = UNSPECIFIED)
      new(event).call(raw_entries)
    end

    def initialize(event)
      @event = event
    end

    def call(raw_entries = UNSPECIFIED)
      return true if raw_entries.equal?(UNSPECIFIED)

      entries = normalize_entries(raw_entries)
      return false if @event.errors.any?
      return false unless validate_referenced_users_exist(entries)

      ActiveRecord::Base.transaction(requires_new: true) do
        @event.event_speakers.destroy_all
        entries.each do |attrs|
          speaker = @event.event_speakers.build(attrs)
          next if speaker.save

          speaker.errors.full_messages.each { |msg| @event.errors.add(:base, msg) }
          raise ActiveRecord::Rollback
        end
      end

      @event.errors.empty?
    end

    private

    def normalize_entries(raw_entries)
      unless raw_entries.is_a?(Array)
        @event.errors.add(:base, "Speakers must be an array")
        return []
      end
      if raw_entries.size > EventSpeaker::MAX_PER_EVENT
        @event.errors.add(:base, "Events can have at most #{EventSpeaker::MAX_PER_EVENT} speakers")
        return []
      end

      raw_entries.each_with_index.filter_map { |item, idx| normalize_entry(item, idx) }
    end

    def normalize_entry(item, index)
      unless item.is_a?(Hash)
        @event.errors.add(:base, "Speaker entry at index #{index} must be an object")
        return
      end

      hash = item.with_indifferent_access
      user_id = parse_optional_int(hash[:user_id], "user_id")
      raw_position = hash[:position]
      position = if raw_position.nil? || (raw_position.is_a?(String) && raw_position.strip.empty?)
                   index
                 else
                   parse_optional_int(raw_position, "position")
                 end
      status = normalize_status(hash[:status], user_id)

      {
        display_name: hash[:display_name].presence || hash[:name],
        user_id: user_id,
        role: hash[:role],
        position: position,
        status: status,
        match_confidence: hash[:match_confidence].presence,
        source_speaker_key: hash[:source_speaker_key]
      }
    end

    def normalize_status(raw_status, user_id)
      return user_id.present? ? "suggested" : "unclaimed" if raw_status.blank?

      value = raw_status.to_s
      return value if EventSpeaker.statuses.key?(value)

      @event.errors.add(:base, "Invalid speaker status: #{value}")
      nil
    end

    def parse_optional_int(value, field)
      return if value.nil? || (value.is_a?(String) && value.strip.empty?)

      if value.is_a?(TrueClass) || value.is_a?(FalseClass)
        @event.errors.add(:base, "Invalid speaker #{field}: #{value}")
        return
      end

      Integer(value.to_s.strip, 10)
    rescue ArgumentError
      @event.errors.add(:base, "Invalid speaker #{field}: #{value}")
      nil
    end

    def validate_referenced_users_exist(entries)
      user_ids = entries.filter_map { |e| e[:user_id] }
      if user_ids.size != user_ids.uniq.size
        @event.errors.add(:base, "Duplicate user_id in event speakers")
        return false
      end
      return true if user_ids.empty?

      missing = user_ids - User.where(id: user_ids).ids
      if missing.any?
        @event.errors.add(:base, "Speaker user(s) not found: #{missing.join(', ')}")
        return false
      end

      true
    end
  end
end
