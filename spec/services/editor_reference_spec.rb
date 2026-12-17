require "rails_helper"

RSpec.describe EditorReference do
  it "matches every external provider against the actual URL registry without fetching remote content" do
    registered = UnifiedEmbed::Registry.current.instance_variable_get(:@registry).pluck(:klass).uniq
    # Forem and event routes use local data, covered separately by the community entries.
    handlers = described_class::EXAMPLES.fetch(:providers).values.map do |example|
      UnifiedEmbed::Registry.find_liquid_tag_for(link: example.fetch(:url))
    end

    expect(handlers).to match_array(registered - [ForemTag, EventTag])
  end

  it "provides translated guidance for the same literal syntax in each locale", :aggregate_failures do
    I18n.available_locales.each do |locale|
      groups = described_class.for_locale(locale).fetch(:groups)
      entries = groups.flat_map { |group| group.fetch(:entries) }
      expect(entries.pluck(:title)).to all(be_present)
      expect(groups.reject { |group| group[:intro] }.flat_map { |group| group[:entries].pluck(:description) })
        .to all(be_present)
      expect(entries.pluck(:code)).to include("{% event /events/conference/day-one %}", "{% user username %}",
                                              "{% embed /p/demo height=480 frameless %}")
      expect(entries.pluck(:code)).to all(be_present)
    end
  end

  it "renders the documented Markdown extensions in article mode", :aggregate_failures do
    examples = described_class::EXAMPLES
    {
      examples[:structure][:tables] => "table th",
      examples[:structure][:footnotes] => "sup a",
      examples[:structure][:alerts] => "blockquote[data-alert=tip]",
      examples[:code][:mermaid] => "pre[data-lang=mermaid]",
      examples[:code][:literal] => "code",
      examples[:media][:images] => "figure figcaption"
    }.each do |code, selector|
      html = MarkdownProcessor::Parser.new(code).finalize(raise_liquid_errors: true)
      expect(Nokogiri::HTML.fragment(html).at_css(selector)).to be_present
    end
  end
end
