require "rails_helper"

RSpec.describe I18nHelper do
  let(:helper_class) do
    Class.new do
      include I18nHelper

      attr_accessor :controller_name, :action_name

      def initialize(controller_name: "articles", action_name: "show", home_page: false)
        @controller_name = controller_name
        @action_name = action_name
        @home_page = home_page
      end
    end
  end

  describe "#i18n_translations_data_attribute" do
    it "matches HTML-escaped JSON output and caches the compiled string across calls", :aggregate_failures do
      view = helper_class.new
      expected = ERB::Util.html_escape(view.i18n_translations_for_javascript.to_json)

      first = view.i18n_translations_data_attribute
      second = view.i18n_translations_data_attribute

      expect(first).to eq(expected)
      expect(first).to be_html_safe
      expect(first).to be_frozen
      expect(second).to equal(first)
    end

    it "varies cache entries across locales and home feed context", :aggregate_failures do
      standard_view = helper_class.new
      home_view = helper_class.new(controller_name: "stories", action_name: "index", home_page: true)

      en_standard = standard_view.i18n_translations_data_attribute
      en_home = home_view.i18n_translations_data_attribute

      expect(en_home).not_to eq(en_standard)
      expect(CGI.unescapeHTML(en_home)).to include("no_results")
      expect(CGI.unescapeHTML(en_standard)).not_to include("no_results")

      fr_standard = I18n.with_locale(:fr) { standard_view.i18n_translations_data_attribute }
      expect(fr_standard).not_to eq(en_standard)
      expect(JSON.parse(CGI.unescapeHTML(fr_standard))).to have_key("fr")
    end
  end
end
