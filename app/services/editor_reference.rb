# Only documentation lives here. Examples are literal text, never evaluated as Liquid.
class EditorReference
  EXAMPLES = YAML.safe_load_file(Rails.root.join("config/editor_reference.yml"), symbolize_names: true).freeze
  MARKDOWN = %i[text structure code media].freeze
  EMBEDS = %i[basics services community blocks].freeze
  PROVIDER_NOTES = { "GitHub" => :github, "GitHub Gist" => :gist, "Vimeo" => :vimeo }.freeze

  def self.for_locale(locale)
    translations = I18n.t("editor_reference", locale: locale)
    labels = translations.fetch(:labels)
    topics = translations.fetch(:entries)
    groups = (MARKDOWN + EMBEDS).map do |key|
      entries = EXAMPLES.fetch(key).map do |name, code|
        entry = topics.fetch(name).merge(code: code)
        entry[:variants] = FeatureTag::ICONS.join(", ") if name == :features
        entry
      end
      group = { title: translations.fetch(:groups).fetch(key), markdown: MARKDOWN.include?(key), entries: entries }
      if key == :services
        group[:intro] = labels.fetch(:provider)
        group[:entries] = (entries + providers(labels)).sort_by { |entry| entry[:title].downcase }
      end
      group
    end

    { labels: labels, groups: groups }
  end

  def self.providers(labels)
    EXAMPLES.fetch(:providers).map do |name, provider|
      note = PROVIDER_NOTES[name.to_s]
      { title: name.to_s, description: note && labels.fetch(note), code: "{% embed #{provider.fetch(:url)} %}",
        variants: provider[:variants] }.compact
    end
  end
  private_class_method :providers
end
