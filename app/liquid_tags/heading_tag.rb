require "shellwords"

class HeadingTag < LiquidTagBase
  VALID_OPTIONS = {
    "level" => %w[1 2 3].freeze,
    "border" => %w[default none].freeze,
    "spacing" => %w[default compact tight].freeze,
    "align" => %w[left center].freeze,
  }.freeze
  OPTION_REGEXP = /\A(\w+)=(.+)\z/

  def initialize(_tag_name, input, _parse_context)
    super
    @options = { "level" => "2", "border" => "default", "spacing" => "default", "align" => "left" }
    @eyebrow = nil
    @text = nil
    parse_input(input.to_s.strip)
  end

  def render(_context)
    classes = [
      "ltag-heading",
      "ltag-heading--spacing-#{@options['spacing']}",
      "ltag-heading--border-#{@options['border']}",
      "ltag-heading--align-#{@options['align']}",
    ].join(" ")

    tag = "h#{@options['level']}"
    eyebrow_html = @eyebrow ? %(<p class="ltag-heading__eyebrow">#{ERB::Util.html_escape(@eyebrow)}</p>) : ""
    title_html = %(<#{tag} class="ltag-heading__title">#{ERB::Util.html_escape(@text)}</#{tag}>)
    %(<div class="#{classes}">#{eyebrow_html}#{title_html}</div>)
  end

  private

  def parse_input(raw)
    tokens = Shellwords.split(raw)
    raise StandardError, "Heading text is required" if tokens.empty?

    text_parts = []
    tokens.each do |token|
      if (match = OPTION_REGEXP.match(token))
        key = match[1].downcase
        value = match[2]
        if key == "eyebrow"
          @eyebrow = value.strip.presence
        elsif (allowed = VALID_OPTIONS[key])
          normalized = value.downcase
          raise StandardError, "Invalid value '#{value}' for heading #{key} (allowed: #{allowed.join(', ')})" unless allowed.include?(normalized)

          @options[key] = normalized
        else
          raise StandardError, "Unknown heading option '#{key}'"
        end
      else
        text_parts << token
      end
    end

    @text = text_parts.join(" ").strip
    raise StandardError, "Heading text is required" if @text.empty?
  end
end

Liquid::Template.register_tag("heading", HeadingTag)
