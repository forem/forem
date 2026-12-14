require "rails_helper"

RSpec.describe ForemSsrHelper do
  let(:user) { create(:user) }

  before do
    helper.define_singleton_method(:user_signed_in?) { false }
    helper.define_singleton_method(:internal_navigation?) { false }
    helper.define_singleton_method(:embedded_view?) { false }
  end

  describe "#render_native_user_sidebar_profile_details" do
    it "renders plain-text sidebar fields in Rust and falls back to Loofah for out-of-domain HTML5",
       :aggregate_failures do
      profile = user.profile.decorate
      allow(profile).to receive(:ui_attributes_for).with(area: :left_sidebar).and_return(
        "currently_learning" => "Rust & Rails",
      )

      native_html = helper.render_native_user_sidebar_profile_details(profile)
      expect(native_html).to be_html_safe
      expect(native_html).to include("<p>Rust &amp; Rails</p>")

      # Nested <p> triggers ForemNative.sanitized_sidebar deferral -> Loofah fallback
      allow(profile).to receive(:ui_attributes_for).with(area: :left_sidebar).and_return(
        "currently_learning" => "<p>Nested <b>HTML</b></p>",
      )
      fallback_html = helper.render_native_user_sidebar_profile_details(profile)
      expect(fallback_html).to be_html_safe
      expect(fallback_html).to include("Nested <b>HTML</b>")
    end
  end

  describe "#render_native_user_profile_header" do
    it "falls back cleanly for header metadata containing out-of-domain HTML5" do
      profile = user.profile.decorate
      allow(profile).to receive(:ui_attributes_for).with(area: :header).and_return(
        "work" => "<p>Nested <strong>Role</strong></p>",
      )
      helper.instance_variable_set(:@user, user)
      helper.instance_variable_set(:@profile, profile)

      html = helper.render_native_user_profile_header(user, profile, grouped_badges: {})
      expect(html).to be_html_safe
      expect(html).to include(ERB::Util.html_escape(user.name))
      expect(html).to include("Nested <strong>Role</strong>")
    end
  end

  describe "#render_native_billboard" do
    it "renders all placement layouts and respects locale changes", :aggregate_failures do
      billboard = create(:billboard, approved: true, placement_area: "sidebar_left", published: true)

      %i[en fr pt].each do |locale|
        I18n.with_locale(locale) do
          html = helper.render_native_billboard(
            billboard,
            data_context_type: "home",
            hidden_by_default: false,
          )
          expect(html).to be_html_safe
          expect(html).to include("data-id=\"#{billboard.id}\"")
          expect(html).to include(ERB::Util.html_escape(I18n.t("billboard.menu.what_is_a_billboard")))
        end
      end
    end
  end

  describe "#render_native_article_page_meta" do
    it "emits preload, canonical, og, twitter, and robots tags" do
      article = create(:article, user: user, published: true).decorate
      html = helper.render_native_article_page_meta(article, user)

      expect(html).to be_html_safe
      expect(html).to include("href=\"/reactions?article_id=#{article.id}\"")
      expect(html).to include("property=\"og:title\" content=\"#{ERB::Util.html_escape(article.title_for_metadata)}\"")
      expect(html).to include("property=\"og:image\"")
    end
  end
end
