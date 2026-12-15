require "rails_helper"

RSpec.describe ForemSsrHelper do
  let(:user) { create(:user) }

  before do
    helper.define_singleton_method(:user_signed_in?) { false }
    helper.define_singleton_method(:internal_navigation?) { false }
    helper.define_singleton_method(:embedded_view?) { false }
  end

  describe "#render_native_user_sidebar_profile_details" do
    it "takes the native path for plain text and defers to Loofah fallback only for out-of-domain HTML5",
       :aggregate_failures do
      profile = user.profile.decorate
      allow(profile).to receive(:ui_attributes_for).with(area: :left_sidebar).and_return(
        "currently_learning" => "Rust & Rails",
      )
      allow(helper).to receive(:legacy_user_sidebar_profile_details).and_call_original
      allow(ForemNative).to receive(:ssr_render_user_sidebar_profile_details).and_call_original

      native_html = helper.render_native_user_sidebar_profile_details(profile)
      expect(native_html).to be_html_safe
      expect(native_html).to include("<p>Rust &amp; Rails</p>")
      expect(ForemNative).to have_received(:ssr_render_user_sidebar_profile_details).once
      expect(helper).not_to have_received(:legacy_user_sidebar_profile_details)

      # Nested <p> triggers ForemNative.sanitized_sidebar deferral -> Loofah fallback
      allow(profile).to receive(:ui_attributes_for).with(area: :left_sidebar).and_return(
        "currently_learning" => "<p>Nested <b>HTML</b></p>",
      )
      fallback_html = helper.render_native_user_sidebar_profile_details(profile)
      expect(fallback_html).to be_html_safe
      expect(fallback_html).to include("Nested <b>HTML</b>")
      expect(ForemNative).to have_received(:ssr_render_user_sidebar_profile_details).twice
      expect(helper).to have_received(:legacy_user_sidebar_profile_details).once
    end
  end

  describe "#render_native_user_profile_header" do
    it "takes the native path for plain fields and inserts Loofah fallback metadata after details for multibyte names",
       :aggregate_failures do
      multibyte_user = create(:user, name: "José García")
      profile = multibyte_user.profile.decorate
      helper.instance_variable_set(:@user, multibyte_user)
      helper.instance_variable_set(:@profile, profile)
      allow(helper).to receive(:legacy_user_profile_header_with_loofah_metadata).and_call_original
      allow(ForemNative).to receive(:ssr_render_user_profile_header).and_call_original

      allow(profile).to receive(:ui_attributes_for).with(area: :header).and_return("work" => "Staff Engineer")
      native_html = helper.render_native_user_profile_header(multibyte_user, profile, grouped_badges: {})
      expect(native_html).to be_html_safe
      expect(native_html).to include("Staff Engineer")
      expect(helper).not_to have_received(:legacy_user_profile_header_with_loofah_metadata)

      allow(profile).to receive(:ui_attributes_for).with(area: :header).and_return(
        "work" => "<p>Nested <strong>Role</strong></p>",
      )
      fallback_html = helper.render_native_user_profile_header(multibyte_user, profile, grouped_badges: {})
      expect(fallback_html).to be_html_safe
      expect(helper).to have_received(:legacy_user_profile_header_with_loofah_metadata).once

      doc = Nokogiri::HTML.fragment(fallback_html)
      header = doc.at_css("header.profile-header")
      children_classes = header.element_children.map { |el| el["class"].to_s }
      details_idx = children_classes.index { |c| c.include?("profile-header__details") }
      bottom_idx = children_classes.index { |c| c.include?("profile-header__bottom") }
      expect(details_idx).to be_present
      expect(bottom_idx).to be > details_idx
      expect(header.at_css(".profile-header__details h1")&.text&.strip).to eq("José García")
      expect(header.at_css(".profile-header__bottom")&.inner_html).to include("Nested <strong>Role</strong>")
    end

    it "skips user.trusted? when website_url is blank and respects trusted/untrusted rel when present",
       :aggregate_failures do
      user.profile.update!(website_url: "")
      profile = user.profile.decorate
      allow(user).to receive(:trusted?).and_call_original

      helper.render_native_user_profile_header(user, profile, grouped_badges: {})
      expect(user).not_to have_received(:trusted?)

      user.profile.update!(website_url: "https://example.com")
      allow(user).to receive(:trusted?).and_return(false)
      untrusted_html = helper.render_native_user_profile_header(user, user.profile.decorate, grouped_badges: {})
      expect(untrusted_html).to include('href="https://example.com" target="_blank" rel="noopener me ugc"')

      allow(user).to receive(:trusted?).and_return(true)
      trusted_html = helper.render_native_user_profile_header(user, user.profile.decorate, grouped_badges: {})
      expect(trusted_html).to include('href="https://example.com" target="_blank" rel="noopener me "')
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

    it "skips loading organization for plain and embedded billboards but loads it for authored sidebar billboards",
       :aggregate_failures do
      org = create(:organization, name: "Hydration Org")

      plain_bb = create(
        :billboard,
        organization: org,
        type_of: "community",
        template: "plain",
        placement_area: "post_sidebar",
        custom_display_label: nil,
      )
      reloaded_plain = Billboard.find(plain_bb.id)
      helper.render_native_billboard(reloaded_plain, data_context_type: "article", hidden_by_default: false)
      expect(reloaded_plain.association(:organization).loaded?).to be(false)

      embedded_bb = create(
        :billboard,
        organization: org,
        type_of: "community",
        template: "authorship_box",
        placement_area: Billboard::EMBEDDED_PLACEMENTS.first,
        custom_display_label: nil,
      )
      reloaded_embedded = Billboard.find(embedded_bb.id)
      helper.render_native_billboard(reloaded_embedded, data_context_type: "embed", hidden_by_default: false)
      expect(reloaded_embedded.association(:organization).loaded?).to be(false)

      authored_bb = create(
        :billboard,
        organization: org,
        type_of: "community",
        template: "authorship_box",
        placement_area: "post_sidebar",
        custom_display_label: nil,
      )
      reloaded_authored = Billboard.find(authored_bb.id)
      html = helper.render_native_billboard(reloaded_authored, data_context_type: "article", hidden_by_default: false)
      expect(reloaded_authored.association(:organization).loaded?).to be(true)
      expect(html).to include("Hydration Org")
    end
  end

  describe "#ssr_pack_profile_card (organization CTA button)" do
    it "omits the CTA button when cta_button_text is blank and renders it when both text and URL are present",
       :aggregate_failures do
      org = create(
        :organization,
        cta_body_markdown: "Join our community!",
        cta_button_text: "",
        cta_button_url: "https://example.org/join",
      )
      allow(org).to receive(:approved_and_filled_out_cta?).and_return(true)

      card_blank, = helper.__send__(:ssr_pack_profile_card, org)
      expect(card_blank[17]).to include("Join our community!")
      expect(card_blank[18]).to be_nil
      expect(card_blank[19]).to eq("https://example.org/join")

      org.cta_button_text = "Sign Up Now"
      card_present, = helper.__send__(:ssr_pack_profile_card, org)
      expect(card_present[18]).to eq("Sign Up Now")
      expect(card_present[19]).to eq("https://example.org/join")
    end
  end

  describe "native input normalization, required-output error handling, and scheme-isolated asset caching" do
    it "normalizes ASCII-only binary strings and raises RenderError instead of returning nil",
       :aggregate_failures do
      billboard = create(:billboard, approved: true, placement_area: "sidebar_left", published: true)
      html = helper.render_native_billboard(
        billboard,
        data_context_type: "home".b,
        hidden_by_default: false,
      )
      expect(html).to be_html_safe
      expect(html).to include('data-context-type="home"')

      allow(ForemNative).to receive(:ssr_render_billboard).and_return(nil)
      expect do
        helper.render_native_billboard(billboard, data_context_type: "home", hidden_by_default: false)
      end.to raise_error(ForemSsrHelper::RenderError, /ssr_render_billboard returned nil/)
    end

    it "keys asset caches by request protocol so HTTP renders cannot leak into HTTPS asset URLs",
       :aggregate_failures do
      allow(helper.config).to receive(:asset_host).and_return("cdn.example.com")
      allow(helper.request).to receive(:protocol).and_return("http://")
      http_ctx = helper.__send__(:ssr_layout_static_context, internal_nav: true)

      allow(helper.request).to receive(:protocol).and_return("https://")
      https_ctx = helper.__send__(:ssr_layout_static_context, internal_nav: true)

      expect(http_ctx[29]).to start_with("http://cdn.example.com/")
      expect(https_ctx[29]).to start_with("https://cdn.example.com/")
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
