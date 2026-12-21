module AgentPages
  class MarkdownPreference
    def self.preferred?(accept, existing: Mime[:html])
      return false unless accept.to_s.match?(%r{text/markdown}i)

      qualities = qualities(accept)
      markdown = qualities.fetch("text/markdown", 0)
      html = qualities["text/html"] || qualities["text/*"] || qualities["*/*"] || 0
      existing_quality = qualities.filter_map { |type, q| q if existing == type }.max || 0
      markdown.positive? && markdown >= html && markdown >= existing_quality
    end

    # Highest quality per media type. Parsed by hand because this also runs in Rack::Attack on
    # every request, where a malformed header (`text/markdown;;q=1`) must not raise.
    def self.qualities(accept)
      accept.to_s.downcase.split(",").each_with_object({}) do |range, qualities|
        type, *params = range.split(";").map(&:strip).compact_blank
        next if type.blank?

        q = params.filter_map { |param| param.delete_prefix("q=").strip if param.start_with?("q=") }.first
        quality = q ? Float(q, exception: false) : 1.0
        quality = 0 unless quality&.between?(0, 1)
        qualities[type] = [qualities[type] || 0, quality].max
      end
    end
    private_class_method :qualities
  end
end
