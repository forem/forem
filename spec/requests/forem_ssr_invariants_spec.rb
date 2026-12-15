require "rails_helper"

RSpec.describe "Forem SSR security and cache isolation invariants" do
  let(:author) do
    create(
      :user,
      name: %(Ada <O'Reilly> "Lovelace" — naïve 🚀),
      profile_image: nil,
    )
  end

  let(:article) do
    create(
      :article,
      user: author,
      title: %(Safe <script>alert('xss')</script> "quoted" — café 🚀),
      with_tags: false,
      with_main_image: false,
    )
  end

  describe "plain-text contextual escaping and raw-slot boundaries" do
    it "escapes quotes, angle brackets, and Unicode in article titles and campaign banners", :aggregate_failures do
      get article.path

      expect(response).to have_http_status(:ok)
      article_doc = Nokogiri::HTML(response.body)
      expect(article_doc.at_css("h1")&.text&.strip).to include(
        %(Safe <script>alert('xss')</script> "quoted" — café 🚀),
      )
      executable_scripts = article_doc.css("script:not([type='application/ld+json'])").map(&:text).join
      expect(executable_scripts).not_to include("alert('xss')")

      hero_name = %(Builder's "Weekend" </script> & Co)
      create(
        :html_variant,
        user_id: author.id,
        group: "campaign",
        name: hero_name,
        html: %(<div class="campaign-body">Welcome</div>),
        published: true,
        approved: true,
      )
      campaign = Campaign.current
      allow(Campaign).to receive(:current).and_return(campaign)
      allow(campaign).to receive(:hero_html_variant_name).and_return(hero_name)

      get root_path

      expect(response).to have_http_status(:ok)
      home_doc = Nokogiri::HTML(response.body)
      hero = home_doc.at_css("#hero-html-wrapper")
      expect(hero).to be_present
      expect(hero["data-name"]).to eq(hero_name)

      hero_script = hero.at_css("script")&.text.to_s
      expect(hero_script).to include("el.dataset.name")
      expect(hero_script).not_to include("Builder's")
    end

    it "escapes user profile text and sanitizes out-of-domain HTML5 metadata via Loofah", :aggregate_failures do
      author.profile.update!(
        summary: %(Bio <img src=x onerror=alert(1)> "quote" & café 🚀),
        location: %(<script>alert('loc')</script> Montréal),
      )
      field_group = create(:profile_field_group, name: "Extra")
      field = create(
        :profile_field,
        label: "Portfolio",
        attribute_name: "portfolio_ssr_invariant",
        profile_field_group: field_group,
        display_area: :left_sidebar,
      )
      Profile.refresh_attributes!
      ProfileField.clear_request_store_cache
      author.profile.update!(
        field.attribute_name => %(<strong onclick="alert(1)">Portfolio</strong> <script>alert('meta')</script>),
      )

      get author.path

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)

      expect(doc.at_css("h1")&.text&.strip).to eq(%(Ada <O'Reilly> "Lovelace" — naïve 🚀))
      expect(doc.css("script:not([type='application/ld+json'])").map(&:text).join).not_to include("alert('loc')")
      expect(doc.css("script:not([type='application/ld+json'])").map(&:text).join).not_to include("alert('meta')")
      expect(doc.css("[onclick], [onerror]:not(script[onerror='this.remove()'])")).to be_empty

      strong_el = doc.css("strong").detect { |el| el.text.strip == "Portfolio" }
      expect(strong_el).to be_present
      expect(strong_el["onclick"]).to be_nil
    end
  end

  describe "process-wide cache isolation across viewers, locales, and site theme" do
    let(:viewer) { create(:user, profile_image: nil) }

    around do |example|
      I18n.with_locale(I18n.default_locale) { example.run }
    end

    it "isolates signed-in vs signed-out state, locale, and brand color across consecutive requests",
       :aggregate_failures do
      allow(Settings::UserExperience).to receive(:primary_brand_color_hex).and_return("#3b49df")

      # 1. Signed-out request in English
      get article.path
      expect(response).to have_http_status(:ok)
      doc_out_en = Nokogiri::HTML(response.body)
      expect(doc_out_en.at_css("#i18n-translations")["data-locale"]).to eq("en")
      expect(doc_out_en.at_css("body")["data-user-status"]).to eq("logged-out")
      expect(doc_out_en.css("style").map(&:text).join).to include("--accent-brand-rgb: 59, 73, 223;")

      # 2. Signed-in request in the same process (exercises USER_CONFIG_CACHE)
      sign_in viewer
      get article.path
      expect(response).to have_http_status(:ok)
      doc_in_en = Nokogiri::HTML(response.body)
      expect(doc_in_en.at_css("body")["data-user-status"]).to eq("logged-in")
      expect(doc_in_en.at_css("#member-menu-button")).to be_present
      expect(doc_in_en.at_css("#light-mode-style")&.text).to include("--accent-brand-rgb: 59, 73, 223;")

      # 3. Signed-in request with updated brand color in the same process
      allow(Settings::UserExperience).to receive(:primary_brand_color_hex).and_return("#ff0000")
      get article.path
      expect(response).to have_http_status(:ok)
      doc_in_red = Nokogiri::HTML(response.body)
      expect(doc_in_red.at_css("#light-mode-style")&.text).to include("--accent-brand-rgb: 255, 0, 0;")

      # 4. Signed-out request in French in the same process (no signed-in leakage, fresh locale)
      sign_out viewer
      allow(Settings::UserExperience).to receive(:default_locale).and_return("fr")
      get article.path
      expect(response).to have_http_status(:ok)
      doc_out_fr = Nokogiri::HTML(response.body)
      expect(doc_out_fr.at_css("#i18n-translations")["data-locale"]).to eq("fr")
      expect(doc_out_fr.at_css("body")["data-user-status"]).to eq("logged-out")
      expect(doc_out_fr.at_css("#member-menu-button")).to be_nil
      expected_fr_search = I18n.t("views.search.find_related_posts", locale: :fr)
      expect(doc_out_fr.at_css("#search-input")&.[]("placeholder")).to eq(expected_fr_search)
      expect(doc_out_fr.css("style").map(&:text).join).to include("--accent-brand-rgb: 255, 0, 0;")
    end

    it "keeps viewer-specific avatar brand colors out of edge-cached signed-in responses", :aggregate_failures do
      allow(Settings::UserExperience).to receive_messages(public: true, primary_brand_color_hex: "#3b49df")
      viewer_a = create(:user, profile_image: nil)
      viewer_a.setting.update!(brand_color1: "#112233")
      viewer_b = create(:user, profile_image: nil)
      viewer_b.setting.update!(brand_color1: "#cc4400")

      sign_in viewer_a
      cookies[:remember_user_token] = "present"
      get article.path
      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Control"]).to include("max-age=")
      avatar_a = Nokogiri::HTML(response.body).at_css("#member-menu-button .crayons-avatar")
      expect(avatar_a["style"]).to eq("--profile-brand-color: #3b49df;")
      expect(avatar_a["style"]).not_to include(viewer_a.decorate.darker_color)

      sign_out viewer_a
      sign_in viewer_b
      cookies[:remember_user_token] = "present"
      get article.path
      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Control"]).to include("max-age=")
      avatar_b = Nokogiri::HTML(response.body).at_css("#member-menu-button .crayons-avatar")
      expect(avatar_b["style"]).to eq("--profile-brand-color: #3b49df;")
      expect(avatar_b["style"]).not_to include(viewer_b.decorate.darker_color)
    end

    it "preserves HTTP Link stylesheet preload headers on consecutive full GETs and skips them on InstantClick",
       :aggregate_failures do
      2.times do
        get article.path
        expect(response).to have_http_status(:ok)
        link_header = response.headers["Link"].to_s
        expect(link_header).to include("rel=preload; as=style")
        %w[minimal views crayons].each do |sheet|
          expect(link_header).to match(/<[^>]*#{sheet}[^>]*\.css>; rel=preload; as=style/)
        end
      end

      get "#{article.path}?i=i"
      expect(response).to have_http_status(:ok)
      expect(response.headers["Link"].to_s).not_to include("rel=preload; as=style")
    end

    it "keeps article owner username and individual author byline distinct on organization posts",
       :aggregate_failures do
      org = create(:organization, slug: "acmeorg", name: "Acme Org")
      writer = create(:user, username: "writerhandle", name: "Writer Person", profile_image: nil)
      create(:organization_membership, user: writer, organization: org, type_of_user: "member")
      org_article = create(
        :article,
        user: writer,
        organization: org,
        with_tags: false,
        with_main_image: false,
      )

      get org_article.path

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      container = doc.at_css("#article-show-container")
      expect(container["data-author-username"]).to eq("acmeorg")
      expect(container["data-path"]).to start_with("/acmeorg/")
      expect(doc.at_css('header .crayons-article__header__meta a[href="/writerhandle"]')).to be_present
    end

    it "respects distinct sub-URI mounts across consecutive requests in the same process", :aggregate_failures do
      tagged_article = create(:article, user: author, tags: "rustlang", with_main_image: false)

      get tagged_article.path, env: { "SCRIPT_NAME" => "/mount-a" }
      expect(response).to have_http_status(:ok)
      doc_a = Nokogiri::HTML(response.body)
      expect(doc_a.at_css('a.crayons-tag[href="/mount-a/t/rustlang"]')).to be_present
      expect(doc_a.at_css("form#new_comment")["action"]).to eq("/mount-a/comments")
      expect(doc_a.at_css("#article-show-container")["data-pin-path"]).to start_with("/mount-a/")

      get tagged_article.path, env: { "SCRIPT_NAME" => "/mount-b" }
      expect(response).to have_http_status(:ok)
      doc_b = Nokogiri::HTML(response.body)
      expect(doc_b.at_css('a.crayons-tag[href="/mount-b/t/rustlang"]')).to be_present
      expect(doc_b.at_css("form#new_comment")["action"]).to eq("/mount-b/comments")
      expect(doc_b.at_css("#article-show-container")["data-pin-path"]).to start_with("/mount-b/")
    end
  end
end
