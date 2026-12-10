module Settings
  # This service ensures that settings upserts to the database happen in a
  # standardized way. Instead of subclassing this service I recommend wrapping
  # it, see e.g. Settings::General::Upsert.
  class Upsert
    attr_reader :errors, :settings_class

    def self.call(settings, settings_class)
      new(settings, settings_class).call
    end

    def initialize(settings, settings_class)
      @settings = settings
      @settings_class = settings_class
      @errors = []
      @subforem_id = RequestStore.store[:subforem_id]
    end

    def call
      upsert_settings
      self
    end

    def success?
      @errors.none?
    end

    def upsert_settings
      @settings.each do |key, value|
        settings_class.public_send(:"set_#{key}", normalized_value(key, value), subforem_id: @subforem_id)
      rescue ActiveRecord::RecordInvalid => e
        @errors << e.message
        next
      end
    end

    private

    def normalized_value(key, value)
      if value.is_a?(Array)
        value.compact_blank
      elsif value.respond_to?(:to_h) && value.present?
        value.to_h
      elsif value.present?
        value.strip
      elsif settings_class.get_setting(key)[:type] == :array
        []
      end
    end
  end
end
