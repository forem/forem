require "base64"

module Events
  class CalendarFile
    def initialize(event, url:)
      @event = event
      @url = url.delete("\r\n")
    end

    def data_uri
      calendar = lines.map { |line| fold(line) }.join("\r\n") << "\r\n"
      "data:text/calendar;charset=utf-8;base64,#{Base64.strict_encode64(calendar)}"
    end

    private

    attr_reader :event, :url

    def lines
      location = event.data&.dig("location")
      [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Forem//Events//EN",
        "BEGIN:VEVENT",
        "UID:event-#{event.id}@#{URL.domain}",
        "DTSTAMP:#{timestamp(event.updated_at)}",
        "DTSTART:#{timestamp(event.start_time)}",
        ("DTEND:#{timestamp(event.end_time)}" if event.end_time.to_i > event.start_time.to_i),
        "SUMMARY:#{escape_text(event.title)}",
        ("LOCATION:#{escape_text(location)}" if location.present?),
        # Keep the session link visible in clients that only show the description.
        "DESCRIPTION:#{escape_text(url)}",
        "URL:#{url}",
        "END:VEVENT",
        "END:VCALENDAR",
      ].compact
    end

    def timestamp(time)
      time.utc.strftime("%Y%m%dT%H%M%SZ")
    end

    def escape_text(value)
      value.to_s.gsub(/[\\,;]/) { |char| "\\#{char}" }.gsub(/\r\n?|\n/, "\\n")
    end

    # RFC 5545 counts bytes, including the continuation space. Keep UTF-8 characters intact.
    def fold(line)
      return line if line.bytesize <= 75

      parts = [+""]
      line.each_char do |char|
        parts << +" " if parts.last.bytesize + char.bytesize > 75
        parts.last << char
      end
      parts.join("\r\n")
    end
  end
end
