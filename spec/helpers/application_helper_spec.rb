require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ApplicationHelper do
  include CloudinaryHelper

  describe "constant definitions" do
    it "defines LARGE_USERBASE_THRESHOLD" do
      expect(described_class::LARGE_USERBASE_THRESHOLD).to eq 1000
    end

    it "defines SUBTITLES" do
      subtitles = {
        "week" => "Top posts this week",
        "month" => "Top posts this month",
        "year" => "Top posts this year",
        "infinity" => "All posts",
        "latest" => "Latest posts"
      }

      expect(Class.new.include(described_class).new.subtitles).to eq subtitles
    end
  end

  describe "CSRF token output on edge-cached responses" do
    before { allow(helper).to receive(:protect_against_forgery?).and_return(true) }

    after { RequestStore.store[:edge_caching_in_place] = nil }

    it "omits the authenticity_token field and csrf meta tags when edge caching is in place", :aggregate_failures do
      RequestStore.store[:edge_caching_in_place] = true

      expect(helper.token_tag).to eq("")
      expect(helper.csrf_meta_tags).to be_nil
      expect(helper.button_to("Hide", "/comments/1/hide", method: :patch)).not_to include("authenticity_token")
    end

    it "keeps the authenticity_token field and csrf meta tags when the response is not edge cached",
       :aggregate_failures do
      RequestStore.store[:edge_caching_in_place] = false

      expect(helper.token_tag).to include('name="authenticity_token"')
      expect(helper.csrf_meta_tags).to include('name="csrf-token"')
    end
  end

  describe "#org_accent_on_white" do
    it "darkens bright low-contrast colors so they clear WCAG AA on white" do
      adjusted = helper.org_accent_on_white("#d7ff64")
      expect(adjusted).to eq("#61732d")
      expect(Color::Accessibility.new(adjusted)).not_to be_low_contrast
    end

    it "darkens white and shorthand white to a WCAG AA readable gray" do
      expect(helper.org_accent_on_white("#ffffff")).to eq("#737373")
      expect(helper.org_accent_on_white("#fff")).to eq("#737373")
      expect(Color::Accessibility.new("#737373")).not_to be_low_contrast
    end

    it "preserves already readable colors and expands valid 3-digit shorthand" do
      expect(helper.org_accent_on_white("#004488")).to eq("#004488")
      expect(helper.org_accent_on_white("#048")).to eq("#004488")
      expect(helper.org_accent_on_white(" #d7ff64 ")).to eq("#61732d")
    end

    it "returns nil, blank, and malformed values unchanged without raising" do
      [nil, "", "   ", "abcd", "red", "#12345678", "#zzzzzz"].each do |value|
        expect(helper.org_accent_on_white(value)).to eq(value)
      end
    end
  end

  describe "#org_brand_style" do
    it "gives links and accents readable contrast on white for a bright brand" do
      org = build(:organization, bg_color_hex: "#d7ff64", text_color_hex: "#111111")
      style = helper.org_brand_style(org)
      %w[--accent-brand --link-branded-color --link-branded-color-hover].each do |property|
        color = style.match(/#{property}: (#[0-9a-f]{6});/)[1]
        expect(Color::Accessibility.new(color)).not_to be_low_contrast
      end
      expect(style).to include(
        "--org-dark-accent-brand: #d7ff64;",
        "--org-dark-link-branded-color: #d7ff64;",
        "--org-dark-accent-brand-lighter: #d7ff64;",
        "--org-dark-accent-brand-lighter-rgb: 215, 255, 100;",
      )
    end

    it "preserves un-darkened dark-theme accents for mid-tone colors without regressing light contrast" do
      style = helper.org_brand_style(build(:organization, bg_color_hex: "#888888"))
      expect(style).to include(
        "--link-branded-color: #3d3d3d;",
        "--org-dark-link-branded-color: #888888;",
        "--org-dark-accent-brand-lighter: #b8b8b8;",
      )
    end

    it "preserves a readable shorthand brand in both hex and RGB properties without dark overrides" do
      style = helper.org_brand_style(build(:organization, bg_color_hex: "#048"))
      expect(style).to include("--link-branded-color: #004488;", "--accent-brand-rgb: 0, 68, 136;")
      expect(style).not_to include("--org-dark-accent-brand")
    end

    it "does not raise when an organization has a malformed bg_color_hex" do
      org = build(:organization, bg_color_hex: "#12345678")
      expect { helper.org_brand_style(org) }.not_to raise_error
    end
  end

  describe "#community_name" do
    it "equals to the community name" do
      allow(Settings::Community).to receive(:community_name).and_return("SLOAN")
      expect(helper.community_name).to eq("SLOAN")
    end
  end

  describe "#display_navigation_link?" do
    subject(:method_call) { helper.display_navigation_link?(link: link) }

    let(:link) { build(:navigation_link, display_to: display_to) }

    before do
      allow(helper).to receive(:user_signed_in?).and_return(user_signed_in)
      allow(helper).to receive(:navigation_link_is_for_an_enabled_feature?)
        .with(link: link)
        .and_return(navigation_link_is_for_an_enabled_feature)
    end

    context "when user signed in and link requires signin and feature enabled" do
      let(:navigation_link_is_for_an_enabled_feature) { true }
      let(:display_to) { :logged_in }
      let(:user_signed_in) { true }

      it { is_expected.to be_truthy }
    end

    context "when user signed in and link requires signin and feature disabled" do
      let(:display_to) { :all }
      let(:user_signed_in) { true }
      let(:navigation_link_is_for_an_enabled_feature) { false }

      it { is_expected.to be_falsey }
    end

    context "when user signed in and link **does not** require signin and feature enabled" do
      let(:navigation_link_is_for_an_enabled_feature) { true }
      let(:display_to) { :all }
      let(:user_signed_in) { true }

      it { is_expected.to be_truthy }
    end

    context "when user signed in and link requires signout and feature enabled" do
      let(:navigation_link_is_for_an_enabled_feature) { true }
      let(:display_to) { :logged_out }
      let(:user_signed_in) { true }

      it { is_expected.to be_falsey }
    end

    context "when user signed in and link requires signout and feature disabled" do
      let(:navigation_link_is_for_an_enabled_feature) { false }
      let(:display_to) { :logged_out }
      let(:user_signed_in) { true }

      it { is_expected.to be_falsey }
    end

    context "when user signed in and link **does not** require signin and feature disabled" do
      let(:navigation_link_is_for_an_enabled_feature) { false }
      let(:display_to) { :all }
      let(:user_signed_in) { true }

      it { is_expected.to be_falsey }
    end

    context "when user **not** signed in and link requires signin and feature enabled" do
      let(:navigation_link_is_for_an_enabled_feature) { true }
      let(:display_to) { :logged_in }
      let(:user_signed_in) { false }

      it { is_expected.to be_falsey }
    end

    context "when user **not** signed in and link **does not** require signin and feature enabled" do
      let(:navigation_link_is_for_an_enabled_feature) { true }
      let(:display_to) { :all }
      let(:user_signed_in) { false }

      it { is_expected.to be_truthy }
    end

    context "when user **not** signed in and link **does not** require signin and feature disabled" do
      let(:navigation_link_is_for_an_enabled_feature) { false }
      let(:display_to) { :all }
      let(:user_signed_in) { false }

      it { is_expected.to be_falsey }
    end

    context "when user **not** signed in and link requires signout and feature enabled" do
      let(:navigation_link_is_for_an_enabled_feature) { true }
      let(:display_to) { :logged_out }
      let(:user_signed_in) { false }

      it { is_expected.to be_truthy }
    end

    context "when user **not** signed in and link requires signout and feature disabled" do
      let(:navigation_link_is_for_an_enabled_feature) { false }
      let(:display_to) { :logged_out }
      let(:user_signed_in) { false }

      it { is_expected.to be_falsey }
    end
  end

  describe "#navigation_link_is_for_an_enabled_feature?" do
    subject(:method_call) { helper.navigation_link_is_for_an_enabled_feature?(link: link) }

    context "when the link does NOT point to /listings" do
      let(:link) { build(:navigation_link, url: URL.url("/some-other-path")) }

      # The method should now always return true for non-listing paths
      it { is_expected.to be_truthy }
    end

    context "when the link DOES point to /listings" do
      let(:link) { build(:navigation_link, url: URL.url("/listings")) }

      # The method should now always return false for the /listings path
      it { is_expected.to be_falsey }
    end

    # Optional: Add a test case if listings_path helper exists vs direct URL
    # context "when the link uses listings_path helper" do
    #   before do
    #     # Stub listings_path if it still exists and you want to test it,
    #     # otherwise this context isn't strictly needed if /listings URL covers it.
    #     allow(helper).to receive(:try).with(:listings_path).and_return("/listings")
    #   end
    #   let(:link) { build(:navigation_link, url: URL.url("/listings")) }
    #
    #   it { is_expected.to be_falsey }
    # end
  end

  describe "#beautified_url" do
    it "strips the protocol" do
      expect(helper.beautified_url("https://github.com")).to eq("github.com")
    end

    it "strips params" do
      expect(helper.beautified_url("https://github.com?a=3")).to eq("github.com")
    end

    it "strips the last forward slash" do
      expect(helper.beautified_url("https://github.com/")).to eq("github.com")
    end

    it "does not strip the path" do
      expect(helper.beautified_url("https://github.com/rails")).to eq("github.com/rails")
    end
  end

  describe "#release_adjusted_cache_key" do
    before { ForemInstance.instance_variable_set(:@deployed_at, nil) }
    after { ForemInstance.instance_variable_set(:@deployed_at, nil) }

    it "does nothing when RELEASE_FOOTPRINT is not set" do
      allow(ApplicationConfig).to receive(:[]).with("RELEASE_FOOTPRINT").and_return(nil)
      expect(helper.release_adjusted_cache_key("cache-me")).to include("cache-me")
    end

    it "appends the RELEASE_FOOTPRINT if it is set" do
      allow(ApplicationConfig).to receive(:[]).with("RELEASE_FOOTPRINT").and_return("abc123")
      expect(helper.release_adjusted_cache_key("cache-me")).to include("cache-me--abc123")
    end

    it "includes locale param if it is set" do
      allow(ApplicationConfig).to receive(:[]).with("RELEASE_FOOTPRINT").and_return("abc123")
      params[:locale] = "fr-ca"
      expect(helper.release_adjusted_cache_key("cache-me")).to include("cache-me-fr-ca-abc123")
    end

    it "includes Settings::General.admin_action_taken_at" do
      Timecop.freeze do
        allow(Settings::General).to receive(:admin_action_taken_at).and_return(5.minutes.ago)
        allow(ApplicationConfig).to receive(:[]).with("RELEASE_FOOTPRINT").and_return("abc123")
        expect(helper.release_adjusted_cache_key("cache-me"))
          .to include(Settings::General.admin_action_taken_at.rfc3339)
      end
    end
  end

  describe "#copyright_notice" do
    let(:current_year) { Time.current.year.to_s }

    context "when the start year and current year is the same" do
      it "returns the current year only" do
        allow(Settings::Community).to receive(:copyright_start_year).and_return(current_year)
        expect(helper.copyright_notice).to eq(current_year)
      end
    end

    context "when the start year and current year is different" do
      it "returns the start and current year" do
        allow(Settings::Community).to receive(:copyright_start_year).and_return("2014")
        expect(helper.copyright_notice).to eq("2014 - #{current_year}")
      end
    end

    context "when the start year is blank" do
      it "returns the current year" do
        allow(Settings::Community).to receive(:copyright_start_year).and_return(" ")
        expect(helper.copyright_notice).to eq(current_year)
      end
    end
  end

  describe "#app_url" do
    before do
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("https://")
      allow(ApplicationConfig).to receive(:[]).with("APP_DOMAIN").and_return("dev.to")
      allow(Settings::General).to receive(:app_domain).and_return("dev.to")
    end

    it "creates the correct base app URL" do
      expect(app_url).to eq("https://dev.to")
    end

    it "creates a URL with a path" do
      expect(app_url("admin")).to eq("https://dev.to/admin")
    end

    it "creates the correct URL even if the path starts with a slash" do
      expect(app_url("/admin")).to eq("https://dev.to/admin")
    end

    it "works when called with an URI object" do
      uri = URI::Generic.build(path: "resource_admin", fragment: "test").to_s
      expect(app_url(uri)).to eq("https://dev.to/resource_admin#test")
    end

    context "when subforem domain is in RequestStore" do
      before do
        RequestStore.store[:subforem_domain] = "community.example.com"
      end

      after do
        RequestStore.clear!
      end

      it "creates the correct base URL with subforem domain" do
        expect(app_url).to eq("https://community.example.com")
      end

      it "creates a URL with a path using subforem domain" do
        expect(app_url("/feed")).to eq("https://community.example.com/feed")
      end

      it "creates the correct URL for RSS feed with subforem domain" do
        expect(app_url("feed")).to eq("https://community.example.com/feed")
      end
    end

    context "when no subforem domain is in RequestStore" do
      before do
        RequestStore.store[:subforem_domain] = nil
      end

      after do
        RequestStore.clear!
      end

      it "falls back to default domain" do
        expect(app_url("/feed")).to eq("https://dev.to/feed")
      end
    end
  end

  describe "#collection_link" do
    let_it_be(:collection) do
      RequestStore.clear!
      author = create(:user, :without_profile, profile_image: nil)
      collection = create(:collection, user: author)
      create_list(:article, 3, user: author, with_collection: collection, with_tags: false, with_main_image: false)
      collection
    end

    it "returns an 'a' tag" do
      expect(helper.collection_link(collection)).to have_link
    end

    it "sets the correct href" do
      expect(helper.collection_link(collection)).to have_link(href: collection.path)
    end

    it "has the correct text in the a tag" do
      expect(helper.collection_link(collection))
        .to have_text("#{collection.slug} (#{collection.articles.published.size} Part Series)")
    end
  end

  describe "#contact_link" do
    let(:default_email) { "hi@dev.to" }

    before do
      allow(ForemInstance).to receive(:contact_email).and_return(default_email)
    end

    it "returns an 'a' tag" do
      expect(helper.contact_link).to have_link
    end

    it "sets the correct href" do
      expect(helper.contact_link).to have_link(href: "mailto:#{default_email}")
    end

    it "has the correct text in the a tag" do
      expect(helper.contact_link(text: "Link Name")).to have_text("Link Name")
      expect(helper.contact_link).to have_text(default_email)
    end

    it "returns an href with additional_info parameters" do
      additional_info = {
        subject: "This is a long subject",
        body: "This is a longer body with a question mark ? \n and a newline"
      }

      link = "<a href=\"mailto:#{default_email}?body=This%20is%20a%20longer%20body%20with%20a%20" \
             "question%20mark%20%3F%20%0A%20and%20a%20newline&amp;subject=This%20is%20a%20long%20subject\">text</a>"
      expect(contact_link(text: "text", additional_info: additional_info)).to eq(link)
    end
  end

  describe "#community_members_label" do
    before do
      allow(Settings::Community).to receive(:member_label).and_return("hobbyist")
    end

    it "returns the pluralized community_member_label" do
      expect(community_members_label).to eq("hobbyists")
    end
  end

  describe "#estimated_user_count" do
    it "runs the estimated count query once per view when also checking the display threshold" do
      allow(User).to receive(:estimated_count).and_return(ApplicationHelper::LARGE_USERBASE_THRESHOLD + 1)

      expect(display_estimated_user_count?).to be(true)
      expect(estimated_user_count).to eq(ApplicationHelper::LARGE_USERBASE_THRESHOLD + 1)
      expect(User).to have_received(:estimated_count).once
    end

    it "reuses the in-process cached estimate across separate renders" do
      allow(User).to receive(:estimated_count).and_return(ApplicationHelper::LARGE_USERBASE_THRESHOLD + 1)

      expect(estimated_user_count).to eq(ApplicationHelper::LARGE_USERBASE_THRESHOLD + 1)
      remove_instance_variable(:@estimated_user_count)

      expect(estimated_user_count).to eq(ApplicationHelper::LARGE_USERBASE_THRESHOLD + 1)
      expect(User).to have_received(:estimated_count).once
    end

    it "does not display the count for a small userbase" do
      allow(User).to receive(:estimated_count).and_return(0)

      expect(display_estimated_user_count?).to be(false)
      expect(estimated_user_count).to eq(0)
      expect(User).to have_received(:estimated_count).once
    end
  end

  describe "#cloudinary", :cloudinary do
    it "returns cloudinary-manipulated link" do
      image = helper.optimized_image_url(Faker::Placeholdit.image)
      expect(image).to start_with("https://res.cloudinary.com")
        .and include("image/fetch/", "/c_limit,f_auto,fl_progressive,q_80,w_500/")
    end

    it "returns an ASCII domain for Unicode input" do
      expect(helper.optimized_image_url("https://www.火.dev/IMAGE.png")).to include("https://www.xn--vnx.dev/IMAGE.png")
    end

    it "keeps an ASCII domain as ASCII" do
      expect(helper.optimized_image_url("https://www.xn--vnx.dev/image.png")).to include("https://www.xn--vnx.dev")
    end

    it "normalizes the URL like Addressable before optimizing it" do
      allow(Images::Optimizer).to receive(:call).and_call_original

      helper.optimized_image_url("HTTPS://Example.COM:443/a%7eb.png?x=%3d#")

      expect(Images::Optimizer).to have_received(:call)
        .with("https://example.com/a~b.png?x==", width: 500, quality: 80, fetch_format: "auto")
    end

    it "returns random fallback images as expected" do
      expect(helper.optimized_image_url("")).not_to be_nil
      expect(helper.optimized_image_url("", random_fallback: false)).to be_nil
    end
  end

  describe "#optimized_image_tag" do
    it "works just like cl_image_tag", :cloudinary do
      image_url = "https://i.imgur.com/fKYKgo4.png"
      cloudinary_image_tag = cl_image_tag(image_url,
                                          type: "fetch", crop: "fill",
                                          quality: "auto", flags: "progressive",
                                          fetch_format: "auto", sign_url: true,
                                          loading: "lazy", alt: "profile image",
                                          width: 100, height: 100)
      optimized_helper = helper.optimized_image_tag(image_url,
                                                    optimizer_options: { crop: "crop", width: 100,
                                                                         height: 100 },
                                                    image_options: { loading: "lazy", alt: "profile image" })
      expect(optimized_helper).to eq(cloudinary_image_tag)
    end
  end

  describe "#application_policy_content_tag" do
    subject(:content) do
      application_policy_content_tag("p", record: Article, query: :create?, class: "something") do
        "My Content"
      end
    end

    it "adds the policy related classes to the HTML tag element element" do
      expect(content).to include(%(<p class="something js-policy-article-create">My Content</p>))
    end
  end

  describe "#tag_colors" do
    context "when given a Tag object with color attributes" do
      let_it_be(:tag) { create(:tag, bg_color_hex: "#ff0000", text_color_hex: "#ffffff") }

      it "returns colors directly from the object" do
        expect(helper.tag_colors(tag)).to eq(background: "#ff0000", color: "#ffffff")
      end

      it "does not call Tag.find_by (no DB lookup)" do
        allow(Tag).to receive(:find_by)
        helper.tag_colors(tag)
        expect(Tag).not_to have_received(:find_by)
      end

      it "memoizes the tag's colors by name so subsequent string lookups skip cache and DB", :aggregate_failures do
        helper.tag_colors(tag)
        allow(Rails.cache).to receive(:fetch).and_call_original
        allow(Tag).to receive(:find_by).and_call_original

        expect(helper.tag_colors(tag.name)).to eq(background: "#ff0000", color: "#ffffff")
        expect(Rails.cache).not_to have_received(:fetch)
        expect(Tag).not_to have_received(:find_by)
      end
    end

    context "when given an ActsAsTaggableOn::Tag object (as returned by follow.followable)" do
      let_it_be(:forem_tag) { create(:tag, bg_color_hex: "#00ff00", text_color_hex: "#000000") }
      let(:acts_as_tag) { ActsAsTaggableOn::Tag.find(forem_tag.id) }

      it "returns colors directly from the object" do
        expect(helper.tag_colors(acts_as_tag)).to eq(background: "#00ff00", color: "#000000")
      end

      it "does not call Tag.find_by (no DB lookup)" do
        preloaded = acts_as_tag
        allow(Tag).to receive(:find_by)
        helper.tag_colors(preloaded)
        expect(Tag).not_to have_received(:find_by)
      end
    end

    context "when given a string tag name" do
      let_it_be(:tag) { create(:tag, name: "ruby", bg_color_hex: "#cc0000", text_color_hex: "#ffffff") }

      it "looks up color by name" do
        Rails.cache.delete("view-helper-ruby/tag_colors")
        expect(helper.tag_colors("ruby")).to eq(background: "#cc0000", color: "#ffffff")
      end

      it "caches the result to avoid repeated DB queries and cache reads" do
        Rails.cache.delete("view-helper-ruby/tag_colors")
        allow(Rails.cache).to receive(:fetch).and_call_original
        expect(helper.tag_colors("ruby")).to eq(background: "#cc0000", color: "#ffffff")
        allow(Tag).to receive(:find_by)
        expect(helper.tag_colors("ruby")).to eq(background: "#cc0000", color: "#ffffff")
        expect(Tag).not_to have_received(:find_by)
        expect(Rails.cache).to have_received(:fetch).with("view-helper-ruby/tag_colors", expires_in: 5.hours).once
      end

      it "returns default colors when the tag does not exist in DB" do
        Rails.cache.delete("view-helper-unknowntag/tag_colors")
        expect(helper.tag_colors("unknowntag")).to eq(background: "#d6d9e0", color: "#606570")
      end
    end

    context "when given an object with a name method but no color attributes" do
      let(:name_only_obj) { Struct.new(:name).new("python") }

      it "uses the name method to look up the tag in DB" do
        create(:tag, name: "python", bg_color_hex: "#3572a5", text_color_hex: "#ffffff")
        Rails.cache.delete("view-helper-python/tag_colors")
        expect(helper.tag_colors(name_only_obj)).to eq(background: "#3572a5", color: "#ffffff")
      end
    end

    context "when tag has nil color attributes" do
      let(:tag) { build_stubbed(:tag, bg_color_hex: nil, text_color_hex: nil) }

      it "returns nil background and color directly from the object" do
        allow(Tag).to receive(:find_by)
        expect(helper.tag_colors(tag)).to eq(background: nil, color: nil)
        expect(Tag).not_to have_received(:find_by)
      end
    end
  end

  describe "#preload_tag_colors" do
    let_it_be(:ruby_tag) { create(:tag, name: "ruby", bg_color_hex: "#cc0000", text_color_hex: "#ffffff") }

    let(:story) { build_stubbed(:article, cached_tag_list: "ruby, unknowntag").decorate }
    let(:other_story) { build_stubbed(:article, cached_tag_list: "ruby").decorate }
    let(:status_story) { build_stubbed(:article, type_of: "status", cached_tag_list: "python").decorate }

    it "reads every distinct tag's colors in one batch for the story list" do
      allow(Rails.cache).to receive(:fetch_multi).and_call_original
      helper.preload_tag_colors([story, other_story, status_story])
      expect(Rails.cache).to have_received(:fetch_multi)
        .with("view-helper-ruby/tag_colors", "view-helper-unknowntag/tag_colors", expires_in: 5.hours).once
    end

    it "batches database lookups into a single query when multiple tags miss the cache", :aggregate_failures do
      create(:tag, name: "javascript", bg_color_hex: "#f7df1e", text_color_hex: "#000000")
      Rails.cache.delete("view-helper-ruby/tag_colors")
      Rails.cache.delete("view-helper-javascript/tag_colors")
      Rails.cache.delete("view-helper-unknowntag/tag_colors")
      multi_tag_story = build_stubbed(:article, cached_tag_list: "ruby, javascript, unknowntag").decorate

      allow(Tag).to receive(:where).and_call_original
      allow(Tag).to receive(:find_by).and_call_original

      helper.preload_tag_colors([multi_tag_story])

      expect(Tag).to have_received(:where).with(name: %w[ruby javascript unknowntag]).once
      expect(Tag).not_to have_received(:find_by)
      expect(helper.tag_colors("ruby")).to eq(background: "#cc0000", color: "#ffffff")
      expect(helper.tag_colors("javascript")).to eq(background: "#f7df1e", color: "#000000")
      expect(helper.tag_colors("unknowntag")).to eq(background: "#d6d9e0", color: "#606570")
    end

    it "makes tag_colors return the same colors without another cache read or DB lookup" do
      helper.preload_tag_colors([story])
      allow(Rails.cache).to receive(:fetch).and_call_original
      allow(Tag).to receive(:select).and_call_original
      expect(helper.tag_colors("ruby")).to eq(background: "#cc0000", color: "#ffffff")
      expect(helper.tag_colors("unknowntag")).to eq(background: "#d6d9e0", color: "#606570")
      expect(Rails.cache).not_to have_received(:fetch)
      expect(Tag).not_to have_received(:select)
    end

    it "still looks up tags that were not preloaded" do
      helper.preload_tag_colors([story])
      create(:tag, name: "python", bg_color_hex: "#3572a5", text_color_hex: "#ffffff")
      expect(helper.tag_colors("python")).to eq(background: "#3572a5", color: "#ffffff")
    end

    it "skips the cache when there are no tags to preload" do
      allow(Rails.cache).to receive(:fetch_multi).and_call_original
      helper.preload_tag_colors([status_story])
      helper.preload_tag_colors(nil)
      expect(Rails.cache).not_to have_received(:fetch_multi)
    end
  end

  describe "#render_tag_link" do
    context "when given a string" do
      let_it_be(:tag) { create(:tag, name: "ruby", bg_color_hex: "#cc0000", text_color_hex: "#ffffff") }

      it "renders a tag link with the correct href" do
        Rails.cache.delete("view-helper-ruby/tag_colors")
        result = helper.render_tag_link("ruby")
        expect(result).to include('href="/t/ruby"')
      end

      it "renders the tag label with a # prefix" do
        Rails.cache.delete("view-helper-ruby/tag_colors")
        result = helper.render_tag_link("ruby")
        expect(result).to include("#").and include("ruby")
      end
    end

    context "when given a Tag object" do
      let_it_be(:tag, refind: true) { create(:tag, :with_colors) }

      it "renders the correct href using the tag name" do
        result = helper.render_tag_link(tag)
        expect(result).to include("href=\"/t/#{tag.name}\"")
      end

      it "does not call Tag.find_by for color lookup" do
        allow(Tag).to receive(:find_by)
        helper.render_tag_link(tag)
        expect(Tag).not_to have_received(:find_by)
      end

      it "uses accessible_name for the label when available" do
        allow(tag).to receive(:accessible_name).and_return("Ruby on Rails")
        result = helper.render_tag_link(tag)
        expect(result).to include("Ruby on Rails")
      end

      it "applies the crayons-tag class" do
        expect(helper.render_tag_link(tag)).to include("crayons-tag")
      end
    end

    context "when given an ActsAsTaggableOn::Tag object (as from follow.followable)" do
      let_it_be(:forem_tag) { create(:tag, bg_color_hex: "#00ff00", text_color_hex: "#000000") }
      let(:acts_as_tag) { ActsAsTaggableOn::Tag.find(forem_tag.id) }

      it "renders the correct href using the tag name" do
        result = helper.render_tag_link(acts_as_tag)
        expect(result).to include("href=\"/t/#{acts_as_tag.name}\"")
      end

      it "uses tag name for the label" do
        result = helper.render_tag_link(acts_as_tag)
        expect(result).to include(acts_as_tag.name)
      end

      it "does not call Tag.find_by for color lookup (avoids N+1)" do
        preloaded = acts_as_tag
        allow(Tag).to receive(:find_by)
        helper.render_tag_link(preloaded)
        expect(Tag).not_to have_received(:find_by)
      end

      it "applies the crayons-tag class" do
        expect(helper.render_tag_link(acts_as_tag)).to include("crayons-tag")
      end
    end

    context "with options" do
      let_it_be(:tag) { create(:tag, :with_colors) }

      it "includes the filled class when filled: true" do
        result = helper.render_tag_link(tag, filled: true)
        expect(result).to include("crayons-tag--filled")
      end

      it "does not include the filled class when filled: false" do
        result = helper.render_tag_link(tag, filled: false)
        expect(result).not_to include("crayons-tag--filled")
      end

      it "includes the monochrome class when monochrome: true" do
        result = helper.render_tag_link(tag, monochrome: true)
        expect(result).to include("crayons-tag--monochrome")
      end

      it "appends path_suffix to the href" do
        result = helper.render_tag_link(tag, path_suffix: "/edit")
        expect(result).to include("href=\"/t/#{tag.name}/edit\"")
      end

      it "adds custom classes to the link" do
        result = helper.render_tag_link(tag, classes: "my-custom-class")
        expect(result).to include("my-custom-class")
      end
    end
  end

  describe "#enabled_global_feature_flags" do
    before do
      RequestStore.store[:enabled_global_feature_flags] = nil
      MemoryFirstCache.clear
      Rails.cache.delete("enabled_global_feature_flags")
    end

    it "returns a space-separated list of globally enabled flag names" do
      allow(FeatureFlag).to receive(:all).and_return(
        { foo: :on, bar: :off, baz: :on },
      )
      expect(helper.enabled_global_feature_flags.split).to contain_exactly("foo", "baz")
    end

    it "returns an empty string when no flags are enabled" do
      allow(FeatureFlag).to receive(:all).and_return({ foo: :off })
      expect(helper.enabled_global_feature_flags).to eq("")
    end
  end

  describe "#community_leader_icon" do
    let_it_be(:leader) { create(:user, :community_leader_level_1, :without_profile, profile_image: nil) }
    let_it_be(:non_leader) { create(:user, :without_profile, profile_image: nil) }

    before do
      FeatureFlag.add(:community_favorites)
      FeatureFlag.enable(:community_favorites)
    end

    after { FeatureFlag.remove(:community_favorites) }

    it "renders the icon for a community leader" do
      expect(helper.community_leader_icon(leader)).to include("community-leader-icon")
    end

    it "renders nothing for a user who is not a leader" do
      expect(helper.community_leader_icon(non_leader)).to be_nil
    end

    it "renders nothing when the feature flag is disabled" do
      FeatureFlag.disable(:community_favorites)

      expect(helper.community_leader_icon(leader)).to be_nil
    end

    it "renders nothing for an object that cannot be a leader" do
      expect(helper.community_leader_icon(build_stubbed(:organization, profile_image: nil))).to be_nil
    end
  end

  describe "#should_render_favorited_marker?" do
    let_it_be(:leader) { create(:user, :community_leader_level_1, :without_profile, profile_image: nil) }
    let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:favorited) do
      RequestStore.clear!
      create(:article, user: author, with_tags: false, with_main_image: false).tap do |article|
        article.update_columns(favorited_by_user_id: leader.id, favorited_at: Time.current)
      end
    end

    before do
      FeatureFlag.add(:community_favorites)
      FeatureFlag.enable(:community_favorites)
    end

    after { FeatureFlag.remove(:community_favorites) }

    it "is true for favorited content" do
      expect(helper.should_render_favorited_marker?(favorited)).to be true
    end

    it "is true for favorited comments" do
      comment = build_stubbed(:comment, user: author, commentable: favorited,
                                        favorited_by_user_id: leader.id, favorited_at: Time.current)

      expect(helper.should_render_favorited_marker?(comment)).to be true
    end

    it "is false for content nobody has favorited" do
      expect(helper.should_render_favorited_marker?(build_stubbed(:article, user: author))).to be false
    end

    it "is false when the feature flag is disabled" do
      FeatureFlag.disable(:community_favorites)

      expect(helper.should_render_favorited_marker?(favorited)).to be false
    end

    it "is false when the column was not selected" do
      trimmed = Article.select(:id, :title).find(favorited.id)

      expect(helper.should_render_favorited_marker?(trimmed)).to be false
    end
  end

  describe "#custom_domain_main_app_url" do
    let(:organization) { build_stubbed(:organization, slug: "myorg", custom_domain: "blog.myorg.com") }

    before do
      allow(Settings::General).to receive(:app_domain).and_return("forem.com")
    end

    it "returns nil when custom_org is nil" do
      expect(helper.custom_domain_main_app_url(nil)).to be_nil
    end

    it "maps root path to organization profile on main domain" do
      request_double = instance_double(ActionDispatch::Request, path: "/", query_string: "")
      allow(helper).to receive(:request).and_return(request_double)

      expect(helper.custom_domain_main_app_url(organization)).to eq("http://forem.com/myorg")
    end

    it "preserves query string when mapping root path" do
      request_double = instance_double(ActionDispatch::Request, path: "/", query_string: "sort=top&page=2")
      allow(helper).to receive(:request).and_return(request_double)

      expect(helper.custom_domain_main_app_url(organization)).to eq("http://forem.com/myorg?sort=top&page=2")
    end

    it "maps custom page /p/:page_suffix" do
      request_double = instance_double(ActionDispatch::Request, path: "/p/about", query_string: "")
      allow(helper).to receive(:request).and_return(request_double)

      expect(helper.custom_domain_main_app_url(organization)).to eq("http://forem.com/myorg/p/about")
    end

    it "maps article path /:slug" do
      request_double = instance_double(ActionDispatch::Request, path: "/my-article", query_string: "")
      allow(helper).to receive(:request).and_return(request_double)

      expect(helper.custom_domain_main_app_url(organization)).to eq("http://forem.com/myorg/my-article")
    end

    it "handles article path already containing org slug /:org_slug/:slug" do
      request_double = instance_double(ActionDispatch::Request, path: "/myorg/my-article", query_string: "")
      allow(helper).to receive(:request).and_return(request_double)

      expect(helper.custom_domain_main_app_url(organization)).to eq("http://forem.com/myorg/my-article")
    end

    it "maps single-segment article slug equal to the org slug to /:org_slug/:org_slug" do
      request_double = instance_double(ActionDispatch::Request, path: "/myorg", query_string: "")
      allow(helper).to receive(:request).and_return(request_double)

      expect(helper.custom_domain_main_app_url(organization)).to eq("http://forem.com/myorg/myorg")
    end
  end

  describe "#subforem_aware_sign_up_url" do
    let_it_be(:default_subforem, refind: true) do
      RequestStore.clear!
      create(:subforem, domain: "default-forem.test")
    end
    let_it_be(:root_subforem) { create(:subforem, domain: "root-forem.test", root: true) }
    let_it_be(:other_subforem) { create(:subforem, domain: "other-forem.test") }
    let(:path) { "/enter?state=new-user" }

    def clear_subforem_cache
      %w[subforem_default_domain subforem_root_domain subforem_default_id].each { |k| MemoryFirstCache.delete(k) }
    end

    before do
      clear_subforem_cache
      RequestStore.store[:default_subforem_id] = Subforem.cached_default_id
    end

    after do
      RequestStore.clear!
      clear_subforem_cache
    end

    it "returns the path unchanged when no subforem is in the request" do
      expect(helper.subforem_aware_sign_up_url(path)).to eq(path)
    end

    it "links to the default subforem's domain when on the default subforem" do
      RequestStore.store[:subforem_id] = default_subforem.id

      expect(helper.subforem_aware_sign_up_url(path)).to eq("http://default-forem.test/enter?state=new-user")
    end

    it "matches the URL previously built from the default subforem record" do
      RequestStore.store[:subforem_id] = default_subforem.id

      expect(helper.subforem_aware_sign_up_url(path)).to eq(URL.url(path, default_subforem))
    end

    it "does not query subforems on repeated default-subforem renders" do
      RequestStore.store[:subforem_id] = default_subforem.id
      helper.subforem_aware_sign_up_url(path)

      subforem_queries = []
      subscriber = lambda do |*, payload|
        subforem_queries << payload[:sql] if payload[:sql].include?("subforems")
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        3.times { helper.subforem_aware_sign_up_url(path) }
      end

      expect(subforem_queries).to be_empty
    end

    it "reflects a changed default subforem domain after save" do
      RequestStore.store[:subforem_id] = default_subforem.id
      helper.subforem_aware_sign_up_url(path)

      default_subforem.update!(domain: "renamed-forem.test")

      expect(helper.subforem_aware_sign_up_url(path)).to eq("http://renamed-forem.test/enter?state=new-user")
    end

    it "links to the root subforem's domain when on a non-default subforem" do
      RequestStore.store[:subforem_id] = other_subforem.id

      expect(helper.subforem_aware_sign_up_url(path)).to eq("http://#{root_subforem.domain}/enter?state=new-user")
    end

    it "returns the path unchanged without querying subforems when Subforem.disabled_by_env? is true" do
      RequestStore.store[:subforem_id] = other_subforem.id
      allow(Subforem).to receive(:disabled_by_env?).and_return(true)
      allow(Subforem).to receive(:cached_root_domain)

      expect(helper.subforem_aware_sign_up_url(path)).to eq(path)
      expect(Subforem).not_to have_received(:cached_root_domain)
    end
  end

  describe "#main_stylesheets_fingerprint" do
    it "returns a deterministic hash based on minimal, views, and crayons stylesheet paths", :aggregate_failures do
      paths = { "minimal" => "/a/m-1.css", "views" => "/a/v-2.css", "crayons" => "/a/c-3.css" }
      allow(helper).to receive(:stylesheet_path) { |name| paths.fetch(name) }

      fingerprint = helper.main_stylesheets_fingerprint
      expect(fingerprint).to eq(Digest::MD5.hexdigest(paths.values.join)[0..9])
      expect(helper.main_stylesheets_fingerprint).to eq(fingerprint)
      paths.each_key { |name| expect(helper).to have_received(:stylesheet_path).with(name).once }

      helper.remove_instance_variable(:@main_stylesheets_fingerprint)
      paths["crayons"] = "/a/c-4.css"
      expect(helper.main_stylesheets_fingerprint).not_to eq(fingerprint)
    end
  end

  describe "#sanitize_rendered_markdown" do
    let(:fast_path_html) do
      '<div class="highlight"><pre class="highlight ruby" onclick="x()">' \
        '<code><span class="k">def</span></code></pre></div>' \
        '<table><tbody><tr><td style="text-align: center">x</td></tr></tbody></table>'
    end
    let(:fallback_html) { '<p>Hi <a href="javascript:alert(1)">xss</a></p>' }

    def legacy_sanitize(html)
      ActionController::Base.helpers.sanitize(html, scrubber: RenderedMarkdownScrubber.new).to_str
    end

    it "uses the native sanitizer for in-domain HTML and matches RenderedMarkdownScrubber" do
      expect(ForemNative.sanitize_rendered_markdown(fast_path_html)).not_to be_nil

      result = helper.sanitize_rendered_markdown(fast_path_html)

      expect(result).to be_html_safe
      expect(result.to_str).to eq(legacy_sanitize(fast_path_html))
    end

    it "falls back to RenderedMarkdownScrubber for out-of-domain HTML" do
      expect(ForemNative.sanitize_rendered_markdown(fallback_html)).to be_nil

      result = helper.sanitize_rendered_markdown(fallback_html)

      expect(result).to be_html_safe
      expect(result.to_str).to eq(legacy_sanitize(fallback_html))
      expect(result.to_str).not_to include("javascript:")
    end
  end

  describe "#memory_first_fragment_cache" do
    let(:l2_cache) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(l2_cache)
      helper.instance_variable_set(:@virtual_path, "layouts/application")
    end

    it "renders directly without caching when perform_caching is false" do
      allow(controller).to receive(:perform_caching).and_return(false)
      allow(MemoryFirstCache).to receive(:fetch)
      helper.output_buffer = ActionView::OutputBuffer.new

      helper.memory_first_fragment_cache("footer-test") { helper.concat(helper.tag.footer("uncached")) }

      expect(helper.output_buffer.to_s).to eq("<footer>uncached</footer>")
      expect(MemoryFirstCache).not_to have_received(:fetch)
    end

    it "serves repeat renders from L1 memory without hitting L2 Rails.cache" do
      allow(controller).to receive(:perform_caching).and_return(true)
      key = ActiveSupport::Cache.expand_cache_key(
        controller.combined_fragment_cache_key(helper.cache_fragment_name("footer-test")),
      )
      renders = 0

      2.times do
        helper.output_buffer = ActionView::OutputBuffer.new
        helper.memory_first_fragment_cache("footer-test", redis_expires_in: 24.hours) do
          helper.tag.footer("cached-#{renders += 1}")
        end
      end

      expect(renders).to eq(1)
      expect(helper.output_buffer.to_s).to eq("<footer>cached-1</footer>")
      expect(l2_cache.read(key)).to eq("<footer>cached-1</footer>")

      allow(l2_cache).to receive(:read).and_call_original
      helper.output_buffer = ActionView::OutputBuffer.new
      helper.memory_first_fragment_cache("footer-test", redis_expires_in: 24.hours) { helper.tag.footer("miss") }
      expect(helper.output_buffer.to_s).to eq("<footer>cached-1</footer>")
      expect(l2_cache).not_to have_received(:read)
    end

    it "promotes a warm L2 fragment into L1 memory without re-rendering the block" do
      allow(controller).to receive(:perform_caching).and_return(true)
      key = ActiveSupport::Cache.expand_cache_key(
        controller.combined_fragment_cache_key(helper.cache_fragment_name("footer-warm")),
      )
      l2_cache.write(key, "<footer>from-l2</footer>")
      renders = 0
      helper.output_buffer = ActionView::OutputBuffer.new

      helper.memory_first_fragment_cache("footer-warm", redis_expires_in: 24.hours) do
        helper.tag.footer("rebuilt-#{renders += 1}")
      end

      expect(renders).to eq(0)
      expect(helper.output_buffer.to_s).to eq("<footer>from-l2</footer>")
    end
  end
end
