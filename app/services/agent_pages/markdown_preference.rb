module AgentPages
  class MarkdownPreference
    def self.preferred?(accept, existing: "text/html")
      return false unless accept.to_s.match?(%r{text/markdown}i)

      qualities = accept.downcase.split(",").to_h do |range|
        type = Rack::MediaType.type(range.strip).to_s.strip
        quality = Float(Rack::MediaType.params(range).fetch("q", "1"), exception: false)
        [type, quality&.between?(0, 1) ? quality : 0]
      end
      markdown = qualities.fetch("text/markdown", 0)
      html = qualities["text/html"] || qualities["text/*"] || qualities["*/*"] || 0
      markdown.positive? && markdown >= html && markdown >= qualities.fetch(existing, 0)
    end
  end
end
