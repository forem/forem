module Events
  class MembershipParams
    UNSPECIFIED = Object.new.freeze
    MAX_EVENT_ID = 9_223_372_036_854_775_807

    attr_reader :parent_ids, :child_entries, :errors

    def initialize(parent_ids: UNSPECIFIED, child_entries: UNSPECIFIED, child_ids: UNSPECIFIED, strict_json: false)
      @errors = []
      @strict_json = strict_json
      @parent_ids = normalize_ids(parent_ids) if supplied?(parent_ids)
      @child_entries = normalize_child_entries(child_entries) if supplied?(child_entries)
      return unless supplied?(child_ids)

      normalized_child_ids = normalize_child_entries(child_ids, ids_only: true)
      @child_entries ||= normalized_child_ids
    end

    def valid?
      errors.empty?
    end

    def add_errors_to(event)
      errors.each { |message| event.errors.add(:base, message) }
    end

    private

    def supplied?(value)
      !value.equal?(UNSPECIFIED) && (@strict_json || !value.nil?)
    end

    def normalize_list(raw)
      if @strict_json && !raw.is_a?(Array)
        errors << I18n.t("models.event_membership.invalid_list")
        return []
      end

      Array.wrap(raw)
    end

    def normalize_ids(raw_ids)
      normalize_list(raw_ids).filter_map { |id| parse_id(id) unless blank_list_entry?(id) }.uniq
    end

    def normalize_child_entries(raw_entries, ids_only: false)
      seen = Set.new
      entries = normalize_list(raw_entries).each_with_index.filter_map do |item, index|
        entry = if !ids_only && item.is_a?(Hash)
                  normalize_hash_entry(item.with_indifferent_access)
                elsif !blank_list_entry?(item)
                  child_id = parse_id(item)
                  { child_event_id: child_id, position: index } if child_id
                end
        next unless entry && seen.add?(entry[:child_event_id])

        entry
      end

      entries.each_with_index { |entry, index| entry[:position] = index unless entry.key?(:position) }
      entries
    end

    def normalize_hash_entry(hash)
      raw_id = hash.values_at(:child_event_id, :event_id, :id).detect { |id| !id.nil? }
      if blank_scalar?(raw_id)
        errors << I18n.t("models.event_membership.child_id_required")
        return
      end

      child_id = parse_id(raw_id)
      return unless child_id

      attrs = { child_event_id: child_id }
      attrs[:position] = parse_position(hash[:position]) unless blank_scalar?(hash[:position])
      if hash.key?(:role) && valid_optional_scalar?(hash[:role], :role)
        attrs[:role] = hash[:role]
      end
      if hash.key?(:featured) && valid_optional_scalar?(hash[:featured], :featured)
        attrs[:featured] = ActiveModel::Type::Boolean.new.cast(hash[:featured])
      end
      attrs
    end

    def blank_scalar?(value)
      value.nil? || (value.is_a?(String) && value.strip.empty?)
    end

    def blank_list_entry?(value)
      !@strict_json && blank_scalar?(value)
    end

    def parse_id(value)
      id = parse_integer(value)
      raise ArgumentError unless id.between?(1, MAX_EVENT_ID)

      id
    rescue ArgumentError
      errors << I18n.t("models.event_membership.invalid_event_id", value: value.to_s.strip)
      nil
    end

    def parse_position(value)
      position = parse_integer(value)
      raise ArgumentError unless position.between?(0, EventMembership::MAX_POSITION)

      position
    rescue ArgumentError
      errors << I18n.t("models.event_membership.invalid_position", value: value.to_s.strip)
      nil
    end

    def parse_integer(value)
      raise ArgumentError unless value.is_a?(Integer) || value.is_a?(String)

      Integer(value.to_s.strip, 10)
    end

    def valid_optional_scalar?(value, field)
      return true if value.nil? || value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false

      errors << I18n.t("models.event_membership.invalid_field", field: field)
      false
    end
  end
end
