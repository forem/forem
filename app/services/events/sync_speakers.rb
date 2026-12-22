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

      previous_user_ids = @event.event_speakers.reorder(nil).where.not(user_id: nil).distinct.pluck(:user_id)
      current_user_ids = entries.filter_map { |attrs| attrs[:user_id] }.uniq

      ActiveRecord::Base.transaction(requires_new: true) do
        @event.event_speakers.destroy_all
        entries.each do |attrs|
          speaker = @event.event_speakers.build(attrs)
          next if speaker.save

          speaker.errors.full_messages.each { |msg| @event.errors.add(:base, msg) }
          raise ActiveRecord::Rollback
        end
      end

      was_published = @event.saved_change_to_published? ? @event.published_before_last_save : @event.published?
      if @event.errors.empty? && (@event.published? || was_published) &&
          previous_user_ids.sort != current_user_ids.sort
        bust_ids = []
        bust_ids |= previous_user_ids if was_published
        bust_ids |= current_user_ids if @event.published?
        ActiveRecord.after_all_transactions_commit do
          bust_ids.each { |uid| Users::BustCacheWorker.perform_async(uid) }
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
      display_name = parse_display_name(hash)
      user_id = parse_optional_int(hash[:user_id], "user_id")
      raw_position = hash[:position]
      position = blank_scalar?(raw_position) ? index : parse_optional_int(raw_position, "position")

      {
        display_name: display_name,
        user_id: user_id,
        role: parse_optional_string(hash[:role], "role"),
        position: position,
        status: normalize_status(hash[:status], user_id),
        match_confidence: parse_optional_decimal(hash[:match_confidence], "match_confidence"),
        source_speaker_key: parse_optional_string(hash[:source_speaker_key], "source_speaker_key")
      }
    end

    def blank_scalar?(value)
      value.nil? || (value.is_a?(String) && value.strip.empty?)
    end

    def parse_display_name(hash)
      raw = hash.key?(:display_name) && !blank_scalar?(hash[:display_name]) ? hash[:display_name] : hash[:name]
      return if blank_scalar?(raw)
      return raw if raw.is_a?(String)

      @event.errors.add(:base, "Invalid speaker display_name: must be a string")
      nil
    end

    def parse_optional_string(value, field)
      return if blank_scalar?(value)
      return value if value.is_a?(String)

      @event.errors.add(:base, "Invalid speaker #{field}: must be a string")
      nil
    end

    def normalize_status(raw_status, user_id)
      return user_id.present? ? "suggested" : "unclaimed" if blank_scalar?(raw_status)

      unless raw_status.is_a?(String) && EventSpeaker.statuses.key?(raw_status)
        @event.errors.add(:base, "Invalid speaker status: #{raw_status}")
        return
      end

      raw_status
    end

    def parse_optional_int(value, field)
      return if blank_scalar?(value)

      unless value.is_a?(Integer) || value.is_a?(String)
        @event.errors.add(:base, "Invalid speaker #{field}: #{value}")
        return
      end

      Integer(value.to_s.strip, 10)
    rescue ArgumentError
      @event.errors.add(:base, "Invalid speaker #{field}: #{value}")
      nil
    end

    def parse_optional_decimal(value, field)
      return if blank_scalar?(value)

      unless value.is_a?(Numeric) || value.is_a?(String)
        @event.errors.add(:base, "Invalid speaker #{field}: #{value}")
        return
      end

      decimal = BigDecimal(value.to_s.strip)
      return decimal if decimal.finite?

      @event.errors.add(:base, "Invalid speaker #{field}: #{value}")
      nil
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
