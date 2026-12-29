require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Billboard do
  let(:organization) { build_stubbed(:organization, profile_image: nil) }
  let(:billboard) { build(:billboard) }

  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end

  def create(name, *traits_and_overrides, &block)
    overrides = traits_and_overrides.extract_options!
    case name
    when :billboard
      overrides[:name] = "Billboard" unless overrides.key?(:name)
    when :article
      overrides[:user] = user unless overrides.key?(:user) || overrides.key?(:user_id)
      unless overrides.key?(:tag_list) || overrides.key?(:tags) || overrides.key?(:with_tags)
        overrides[:with_tags] = false
      end
      overrides[:with_main_image] = false unless overrides.key?(:main_image) || overrides.key?(:with_main_image)
    end
    super(name, *traits_and_overrides, **overrides, &block)
  end

  def build(name, *traits_and_overrides, &block)
    overrides = traits_and_overrides.extract_options!
    overrides[:profile_image] = nil if name == :user && !overrides.key?(:profile_image)
    super(name, *traits_and_overrides, **overrides, &block)
  end

  def create_list(name, amount, *traits_and_overrides)
    return Array.new(amount) { create(name, *traits_and_overrides) } if name == :billboard

    super
  end

  it_behaves_like "Taggable"

  describe "factory" do
    it "returns attributes before column readers exist without persisting organizations", :aggregate_failures do
      described_class.reset_column_information

      expect do
        expect(attributes_for(:billboard)).to include(placement_area: "sidebar_left")
        expect(attributes_for(:billboard, type_of: :community)).to include(type_of: :community)
      end.not_to change(Organization, :count)
    end

    it "skips implicit organizations for non-community billboards and supplies them for community ones",
       :aggregate_failures do
      expect do
        [
          build(:billboard),
          build_stubbed(:billboard),
          create(:billboard),
          create(:billboard, type_of: :external),
        ].each { |record| expect(record.organization_id).to be_nil }
        expect(build(:billboard, type_of: :community).organization).to be_an(Organization)
        expect(build_stubbed(:billboard, type_of: :community).organization).to be_an(Organization)
        expect(build(:billboard, type_of: described_class.type_ofs[:community]).organization)
          .to be_an(Organization)
        expect(build(:billboard, type_of: :community, organization: nil)).not_to be_valid
      end.not_to change(Organization, :count)

      community_bb = nil
      expect { community_bb = create(:billboard, type_of: :community) }.to change(Organization, :count).by(1)
      existing_org = community_bb.organization
      expect do
        expect(create(:billboard, type_of: :community, organization: existing_org).organization_id)
          .to eq(existing_org.id)
        expect(create(:billboard, type_of: :community, organization_id: existing_org.id).organization_id)
          .to eq(existing_org.id)
      end.not_to change(Organization, :count)
    end
  end

  describe "#update_links_with_bb_param" do
    let_it_be(:billboard, refind: true) do
      create(:billboard,
             body_markdown: "Some content with [a link](https://example.com).",
             processed_html: '<p>Some content with <a href="https://example.com">a link</a>.</p>')
    end

    it "modifies links to include the bb param with the model id" do
      billboard.update_links_with_bb_param
      # Expecting href with bb= (URL encoded format)
      expect(billboard.processed_html).to include("href=\"https://example.com?bb=#{billboard.id}")
    end

    it "does not modify the processed_html if no links are present" do
      no_links_html = "<p>Some content with no links.</p>"
      billboard.update(processed_html: no_links_html)
      billboard.update_links_with_bb_param
      expect(billboard.processed_html).to eq(no_links_html)
    end

    it "Modifies instead of appending when bb already exists" do
      html_with_bb = "<p>Check this <a href='https://example.com?bb=123'>link</a>.</p>"
      billboard.update(processed_html: html_with_bb)
      billboard.update_links_with_bb_param
      # Expecting href with bb= and 123, encoded format for &
      expect(billboard.processed_html).to include("href=\"https://example.com?bb=#{billboard.id}\"")
    end

    it "properly appends the bb param when the URL already contains query params" do
      html_with_query = "<p>Check this <a href='https://example.com?foo=bar'>link</a>.</p>"
      billboard.update(processed_html: html_with_query)
      billboard.update_links_with_bb_param
      # Expecting href with bb= and foo=bar, encoded format for &
      expect(billboard.processed_html).to include('href="https://example.com?foo=bar&bb=')
    end

    it "does not modify non-http/https links" do
      non_http_html = "<p>Check this <a href='mailto:test@example.com'>email link</a>.</p>"
      billboard.update(processed_html: non_http_html)
      billboard.update_links_with_bb_param
      expect(billboard.processed_html).to eq("<p>Check this <a href=\"mailto:test@example.com\">email link</a>.</p>")
    end

    it "modifies relative links" do
      html_with_query = "<p>Check this <a href='/example.com?foo=bar'>link</a>.</p>"
      billboard.update(processed_html: html_with_query)
      billboard.update_links_with_bb_param
      # Expecting href with bb= and foo=bar, encoded format for &
      expect(billboard.processed_html).to include('href="/example.com?foo=bar&bb=')
    end
  end

  describe "after_save callback" do
    it "calls #update_links_with_bb_param after save" do
      # Set up the expectation
      allow(billboard).to receive(:update_links_with_bb_param).and_call_original

      # Update the markdown (which triggers processing of processed_html)
      new_markdown = "Some content with [a new link](https://newexample.com)"
      billboard.update(body_markdown: new_markdown)

      # Check if the method was called
      expect(billboard).to have_received(:update_links_with_bb_param).twice
    end
  end

  describe "validations" do
    let_it_be(:audience_segment) { create(:audience_segment) }

    describe "builtin validations" do
      subject { billboard }

      it { is_expected.to belong_to(:organization).optional }
      it { is_expected.to have_many(:billboard_events).dependent(:destroy) }

      it { is_expected.to validate_presence_of(:placement_area) }
      it { is_expected.to validate_presence_of(:body_markdown) }
      it { is_expected.to have_many(:tags) }
    end

    it "requires minimized_body_markdown if special_behavior is persistent" do
      billboard.special_behavior = "persistent"
      billboard.minimized_body_markdown = nil
      expect(billboard).not_to be_valid
      expect(billboard.errors[:minimized_body_markdown]).to include("can't be blank")

      billboard.minimized_body_markdown = "minimized content"
      expect(billboard).to be_valid
    end

    it "allows sidebar_right" do
      billboard.placement_area = "sidebar_right"
      expect(billboard).to be_valid
    end

    it "allows sidebar_left" do
      billboard.placement_area = "sidebar_left"
      expect(billboard).to be_valid
    end

    it "allows home_hero with in_house" do
      billboard.placement_area = "home_hero"
      billboard.type_of = "in_house"
      expect(billboard).to be_valid
    end

    it "does not allow home_hero with community" do
      billboard.placement_area = "home_hero"
      billboard.type_of = "community"
      expect(billboard).not_to be_valid
      expect(billboard.errors[:type_of])
        .to include("must be in_house if billboard is a Home Hero")
    end

    it "disallows unacceptable placement_area" do
      billboard.placement_area = "tsdsdsdds"
      expect(billboard).not_to be_valid
    end

    it "returns human readable name" do
      billboard.placement_area = "sidebar_left_2"
      expect(billboard.human_readable_placement_area).to eq("Sidebar Left (Second Position)")
    end

    it "allows secondary post placement areas" do
      %w[post_body_bottom_secondary post_sidebar_secondary post_comments_secondary].each do |area|
        billboard.placement_area = area
        expect(billboard).to be_valid
      end
    end

    it "returns human readable names for secondary post placement areas" do
      billboard.placement_area = "post_comments_secondary"
      expect(billboard.human_readable_placement_area).to eq("Below the comment section (Secondary)")
    end

    it "allows creator_id to be set" do
      billboard.creator = build(:user)
      expect(billboard).to be_valid
    end

    it "does not require creator to be valid" do
      billboard.creator = nil
      expect(billboard).to be_valid
    end

    it "requires organization_id for community-type ads" do
      expect(billboard).to be_valid

      billboard.type_of = "community"
      expect(billboard).not_to be_valid
      expect(billboard.errors[:organization]).not_to be_blank

      billboard.organization = organization
      expect(billboard).to be_valid
      expect(billboard.errors[:organization]).to be_blank
    end

    it "allows clear audience segment" do
      billboard.audience_segment_id = audience_segment.id
      expect(billboard).to be_valid

      billboard.audience_segment_id = audience_segment.id
      billboard.audience_segment_type = audience_segment.type_of
      expect(billboard).to be_valid
    end

    it "disallows invalid audience segment" do
      billboard.audience_segment_id = audience_segment.id
      billboard.audience_segment_type = "something_invalid_here"
      expect(audience_segment.type_of).not_to eq("something_invalid_here")
      expect(billboard).not_to be_valid
    end

    it "disallows valid but ambiguous audience segment & id mismatch" do
      billboard.audience_segment_id = audience_segment.id
      billboard.audience_segment_type = "posted"
      expect(audience_segment.type_of).not_to eq("posted")
      expect(billboard).not_to be_valid
    end

    it "disallows valid but imprecise manual audience segment type" do
      billboard.audience_segment = nil
      billboard.audience_segment_type = "manual"
      expect(billboard).not_to be_valid
    end

    describe "expiration validation" do
      it "allows setting approved to true when expires_at is nil" do
        billboard.expires_at = nil
        billboard.approved = true
        expect(billboard).to be_valid
      end

      it "allows setting approved to true when expires_at is in the future" do
        billboard.expires_at = 1.day.from_now
        billboard.approved = true
        expect(billboard).to be_valid
      end

      it "prevents setting approved to true when expires_at is in the past" do
        billboard.expires_at = 1.day.ago
        billboard.approved = true
        expect(billboard).not_to be_valid
        expect(billboard.errors[:approved]).to include("cannot be set to true if billboard has expired")
      end

      it "allows setting approved to false when expires_at is in the past" do
        billboard.expires_at = 1.day.ago
        billboard.approved = false
        expect(billboard).to be_valid
      end

      it "prevents updating approved to true when expires_at is in the past" do
        billboard.expires_at = 1.day.ago
        billboard.approved = false # First set to false to pass validation
        billboard.save!
        billboard.approved = true # Now try to set to true
        expect(billboard).not_to be_valid
        expect(billboard.errors[:approved]).to include("cannot be set to true if billboard has expired")
      end
    end
  end

  context "when range env var is set" do
    it "translates jiberrish to 0" do
      allow(ApplicationConfig).to receive(:[]).with("SELDOM_SEEN_MIN_FOR_SIDEBAR_LEFT").and_return("jibberish")
      expect(described_class.random_range_max("sidebar_left")).to eq 0
    end

    it "still performs query with number" do
      allow(ApplicationConfig).to receive(:[]).with("SELDOM_SEEN_MIN_FOR_SIDEBAR_LEFT").and_return("100")
      expect(described_class.random_range_max("sidebar_left")).to eq 100
    end

    it "falls back to broadly set range vars" do
      allow(ApplicationConfig).to receive(:[]).with("SELDOM_SEEN_MIN_FOR_SIDEBAR_LEFT").and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("SELDOM_SEEN_MIN").and_return("89")
      expect(described_class.random_range_max("sidebar_left")).to eq 89
    end
  end

  context "when parsing liquid tags" do
    it "renders username embed" do
      url = "#{URL.url}/#{user.username}"
      allow(UnifiedEmbed::Tag).to receive(:validate_link).with(any_args).and_return(url)
      username_ad = create(:billboard, body_markdown: "Hello! {% embed #{url}} %}")
      expect(username_ad.processed_html).to include("/#{user.username}")
      expect(username_ad.processed_html).to include("ltag__user__link")
      # reverse allow unified embed
    end

    it "renders survey tag" do
      survey = create(:survey)
      create(:poll, survey: survey)
      user.add_role(:admin)

      survey_billboard = create(:billboard,
                                body_markdown: "Take our survey! {% survey #{survey.id} %}",
                                creator: user)
      expect(survey_billboard.processed_html).to include("survey_#{survey.id}")
      expect(survey_billboard.processed_html).to include(survey.title)
    end
  end

  context "when render_mode is set to raw" do
    it "outputs processed html that matches the body input with appended param for links" do
      raw_input = "<style>.billyb { color: red }</style><div class=\"billyb\">This is a raw div <a href=\"https://example.com\">hello</a></div>"
      raw_billboard = create(:billboard, body_markdown: raw_input, render_mode: "raw")
      changed_input = "<style>.billyb { color: red }</style>\n<div class=\"billyb\">This is a raw div <a href=\"https://example.com?bb=#{raw_billboard.id}\">hello</a>\n</div>"
      expect(raw_billboard.processed_html).to eq changed_input
    end

    it "still processes images in raw mode" do
      raw_input = "<div class=\"bb\"><img src=\"https://dummyimage.com/100x100\" /></div>"
      raw_billboard = create(:billboard, body_markdown: raw_input, render_mode: "raw")
      expect(raw_billboard.processed_html).to include "dummyimage.com/100x100\" width=\"\" height=\"\" loading=\"lazy\""
    end

    it "normalizes stray closing tags and unclosed elements so raw HTML cannot break ancestor layout",
       :aggregate_failures do
      raw_input = '</div></aside></main><div class="unclosed-banner"><a href="https://example.com">Promo copy'
      raw_billboard = create(:billboard, body_markdown: raw_input, render_mode: "raw", template: "plain")

      expect(raw_billboard.processed_html).to eq(
        "<div class=\"unclosed-banner\"><a href=\"https://example.com?bb=#{raw_billboard.id}\">Promo copy</a></div>",
      )
      expect(raw_billboard.processed_html).not_to include("</aside>", "</main>")
    end
  end

  context "when render_mode is not set to raw" do
    it "outputs processed html that sanitizes raw html as if it were markdown" do
      raw_input = "<style>.bb { color: red }</style><div class=\"bb\">This is a raw div</div>"
      raw_billboard = create(:billboard, body_markdown: raw_input) # default render mode
      expect(raw_billboard.processed_html).to eq "<p>.bb { color: red }</p>This is a raw div"
    end
  end

  context "when callbacks are triggered before save" do
    let_it_be(:billboard, refind: true) { create(:billboard) }

    it "generates #processed_html from #body_markdown" do
      expect(billboard.processed_html).to start_with("<p>Hello <em>hey</em> Hey hey")
    end

    it "does not render <div>" do
      div_html = "<div>Good morning, how are you?</div>"
      p_html = "<p>Good morning, how are you?</p>"
      billboard.update(body_markdown: div_html)
      billboard.reload
      expect(billboard.processed_html).to eq(p_html)
    end

    it "does not render disallowed tags" do
      billboard.update(body_markdown: "<style>body { color: black}</style> Hey hey")
      expect(billboard.processed_html).to eq("<p>body { color: black} Hey hey</p>")
    end

    it "does not render disallowed attributes" do
      billboard.update(body_markdown: "<p style='margin-top:100px'>Hello <em>hey</em> Hey hey</p>")
      expect(billboard.processed_html).to start_with("<p>Hello <em>hey</em> Hey hey</p>")
    end
  end

  describe "#process_markdown" do
    # SafeFastImage.size is called when synchronous_detail_detection: true is passed to Html::Parser#prefix_all_images
    # which should be the case for Billboard
    # Images::Optimizer is also called with widht
    it "calls Html::Parser#prefix_all_images with parameters" do
      # Html::Parser.new(html).prefix_all_images(prefix_width, synchronous_detail_detection: true).html
      image_url = "https://dummyimage.com/100x100"
      allow(SafeFastImage).to receive(:size)
      allow(Images::Optimizer).to receive(:call).and_return(image_url)
      image_md = "![Image description](#{image_url})<p style='margin-top:100px'>Hello <em>hey</em> Hey hey</p>"
      create(:billboard, body_markdown: image_md, placement_area: "post_comments")
      options = { http_header: { "User-Agent" => "#{Settings::Community.community_name} (http://forem.test)" }, timeout: 10 }
      expect(SafeFastImage).to have_received(:size).with(image_url, options)
      # width is billboard.prefix_width
      expect(Images::Optimizer).to have_received(:call).with(image_url, width: Billboard::POST_WIDTH, quality: 100)
      # Images::Optimizer.call(source, width: width)
    end

    it "uses sidebar width for sidebar location" do
      image_url = "https://dummyimage.com/100x100"
      allow(SafeFastImage).to receive(:size)
      allow(Images::Optimizer).to receive(:call).and_return(image_url)
      image_md = "![Image description](#{image_url})<p style='margin-top:100px'>Hello <em>hey</em> Hey hey</p>"
      create(:billboard, body_markdown: image_md, placement_area: "post_sidebar")
      expect(Images::Optimizer).to have_received(:call).with(image_url, width: Billboard::SIDEBAR_WIDTH, quality: 100)
    end

    it "uses post width for feed location" do
      image_url = "https://dummyimage.com/100x100"
      allow(SafeFastImage).to receive(:size)
      allow(Images::Optimizer).to receive(:call).and_return(image_url)
      image_md = "![Image description](#{image_url})<p style='margin-top:100px'>Hello <em>hey</em> Hey hey</p>"
      create(:billboard, body_markdown: image_md, placement_area: "feed_second")
      expect(Images::Optimizer).to have_received(:call).with(image_url, width: Billboard::POST_WIDTH, quality: 100)
    end

    it "keeps the same processed_html if markdown was not changed" do
      billboard = create(:billboard)
      html = billboard.processed_html
      billboard.update(name: "Sample billboard")
      billboard.reload
      expect(billboard.processed_html).to eq(html)
    end

    it "processes minimized_body_markdown using the same render_mode" do
      billboard = create(:billboard, render_mode: "forem_markdown", minimized_body_markdown: "Minimized **bold**")
      expect(billboard.minimized_processed_html).to include("<strong>bold</strong>")

      billboard.update(render_mode: "raw", minimized_body_markdown: "<div>Raw minimized</div>")
      expect(billboard.minimized_processed_html).to eq("<div>Raw minimized</div>")
    end

    it "re-processes body_markdown and minimized_body_markdown when render_mode or placement_area changes" do
      billboard = create(:billboard, render_mode: "forem_markdown", body_markdown: "**bold**",
                                     minimized_body_markdown: "Minimized **bold**")
      expect(billboard.processed_html).to include("<strong>bold</strong>")
      expect(billboard.minimized_processed_html).to include("<strong>bold</strong>")

      billboard.update!(render_mode: "raw")
      expect(billboard.processed_html).to eq("**bold**")
      expect(billboard.minimized_processed_html).to eq("Minimized **bold**")
    end

    it "adds a validation error when body_markdown raises ContentParsingError" do
      invalid_billboard = build(:billboard, body_markdown: "{% cta invalid-url %}Click here{% endcta %}")

      expect(invalid_billboard).not_to be_valid
      expect(invalid_billboard.errors[:base]).to include(I18n.t("liquid_tags.invalid_url_scheme", option: "link"))
    end

    it "adds a validation error when minimized_body_markdown raises ContentParsingError" do
      invalid_billboard = build(
        :billboard,
        special_behavior: "persistent",
        minimized_body_markdown: "{% cta invalid-url %}Click here{% endcta %}",
      )

      expect(invalid_billboard).not_to be_valid
      expect(invalid_billboard.errors[:base]).to include(I18n.t("liquid_tags.invalid_url_scheme", option: "link"))
    end

    it "keeps rendered HTML synchronized when markdown is modified, validated, and restored before save" do
      billboard = create(
        :billboard,
        render_mode: "forem_markdown",
        body_markdown: "Original **body**",
        minimized_body_markdown: "Original **minimized**",
      )
      original_html = billboard.processed_html
      original_minimized_html = billboard.minimized_processed_html

      billboard.body_markdown = "Temporary **body**"
      billboard.minimized_body_markdown = "Temporary **minimized**"
      expect(billboard).to be_valid
      expect(billboard.processed_html).to include("Temporary")
      expect(billboard.minimized_processed_html).to include("Temporary")

      billboard.body_markdown = "Original **body**"
      billboard.minimized_body_markdown = "Original **minimized**"
      billboard.save!

      expect(billboard.processed_html).to eq(original_html)
      expect(billboard.minimized_processed_html).to eq(original_minimized_html)
    end
  end

  describe "after_save callbacks" do
    let!(:billboard) { create(:billboard, name: nil) }

    it "generates a name when one does not exist" do
      billboard_with_name = create(:billboard, name: "Test")

      expect(billboard.name).to eq("Billboard #{billboard.id}")
      expect(billboard_with_name.name).to eq("Test")
    end
  end

  describe ".search_ads" do
    let!(:billboard) do
      create(:billboard, name: "This is a billboard", body_markdown: "Billboard Body", placement_area: "post_comments")
    end

    it "finds ads by name, body, placement_area, or multiple criteria", :aggregate_failures do
      expect(described_class.search_ads("this").ids).to contain_exactly(billboard.id)
      expect(described_class.search_ads("body").ids).to contain_exactly(billboard.id)
      expect(described_class.search_ads("comment").ids).to contain_exactly(billboard.id)
      expect(described_class.search_ads("billboard").ids).to contain_exactly(billboard.id)
      expect(described_class.search_ads("foo")).to eq([])
    end
  end

  describe ".validate_tag" do
    it "rejects more than 10 tags" do
      twenty_six_tags = Array.new(26) { SecureRandom.alphanumeric(8) }.join(", ")
      expect(build(:billboard,
                   name: "This is a billboard",
                   body_markdown: "Billboard Body",
                   placement_area: "post_comments",
                   tag_list: twenty_six_tags).valid?).to be(false)
    end

    it "rejects tags with length > 30" do
      tags = "'testing tag length with more than 30 chars', tag"
      expect(build(:billboard,
                   name: "This is a billboard",
                   body_markdown: "Billboard Body",
                   placement_area: "post_comments",
                   tag_list: tags).valid?).to be(false)
    end

    it "rejects tag with non-alphanumerics" do
      expect do
        build(:billboard,
              name: "This is a billboard",
              body_markdown: "Billboard Body",
              placement_area: "post_comments",
              tag_list: "c++").validate!
      end.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "always downcase tags" do
      tags = "UPPERCASE, CAPITALIZE"
      billboard = create(:billboard, name: "This is a billboard",
                                     body_markdown: "Billboard Body",
                                     placement_area: "post_comments",
                                     tag_list: tags)
      expect(billboard.tag_list).to eq(tags.downcase.split(", "))
    end
  end

  describe ".validate_geolocations" do
    subject(:billboard) do
      build(
        :billboard,
        name: "This is a billboard",
        body_markdown: "Billboard Body",
        placement_area: "post_comments",
        target_geolocations: geo_input,
      )
    end

    let(:target_geolocations) do
      [
        Geolocation.new("US", "CA"),
        Geolocation.new("CA", "ON"),
        Geolocation.new("CA", "BC"),
      ]
    end

    context "with nil" do
      let(:geo_input) { nil }

      it "permits them" do
        expect(billboard).to be_valid
        expect(billboard.target_geolocations).to be_empty
      end
    end

    context "with empty string" do
      let(:geo_input) { "" }

      it "permits them" do
        expect(billboard).to be_valid
        expect(billboard.target_geolocations).to be_empty
      end
    end

    context "with empty array" do
      let(:geo_input) { [] }

      it "permits them" do
        expect(billboard).to be_valid
        expect(billboard.target_geolocations).to be_empty
      end
    end

    context "with comma-separated list of ISO 3166-2" do
      let(:geo_input) { "US-CA, CA-ON, CA-BC" }

      it "permits them" do
        expect(billboard).to be_valid
        expect(billboard.target_geolocations).to match_array(target_geolocations)
      end
    end

    context "with array of ISO 3166-2" do
      let(:geo_input) { %w[US-CA CA-ON CA-BC] }

      it "permits them" do
        expect(billboard).to be_valid
        expect(billboard.target_geolocations).to match_array(target_geolocations)
      end
    end

    context "with array of geolocations" do
      let(:geo_input) { [Geolocation.new("US", "CA"), Geolocation.new("CA", "ON"), Geolocation.new("CA", "BC")] }

      it "permits them" do
        expect(billboard).to be_valid
        expect(billboard.target_geolocations).to match_array(target_geolocations)
      end
    end

    context "with invalid comma-separated ISO 3166-2 codes" do
      let(:geo_input) { "US-CA, NOT-REAL" }

      it "does not permit them" do
        expect(billboard).not_to be_valid
        expect(billboard.errors_as_sentence).to include("NOT-REAL is not an enabled target ISO 3166-2 code")
      end
    end

    context "with invalid array of ISO 3166-2 codes" do
      let(:geo_input) { %w[CA-QC CA-FAKE] }

      it "does not permit them" do
        expect(billboard).not_to be_valid
        expect(billboard.errors_as_sentence).to include("CA-FAKE is not an enabled target ISO 3166-2 code")
      end
    end

    context "with valid ISO 3166-2 country codes that are not enabled" do
      let(:geo_input) { %w[MX NG] }

      it "does not permit them" do
        expect(billboard).not_to be_valid
        expect(billboard.errors_as_sentence).to include("MX is not an enabled target ISO 3166-2 code")
        expect(billboard.errors_as_sentence).to include("NG is not an enabled target ISO 3166-2 code")
      end
    end

    context "with countries that don't have region targeting enabled" do
      let(:geo_input) { %w[FR-BRE NL GB US-CA] }
      let(:enabled_countries) do
        {
          "US" => :with_regions,
          "FR" => :without_regions,
          "NL" => :without_regions,
          "GB" => :without_regions
        }
      end

      it "permits country-level targets but not region-level ones" do
        allow(Settings::General).to receive(:billboard_enabled_countries).and_return(enabled_countries)

        expect(billboard).not_to be_valid
        expect(billboard.errors_as_sentence).to include("FR-BRE is not an enabled target ISO 3166-2 code")

        # Remove faulty region targeting
        billboard.target_geolocations = %w[FR NL GB US-CA]
        expect(billboard).to be_valid

        # Allow French region targeting
        enabled_countries["FR"] = :with_regions
        billboard.target_geolocations = geo_input
        expect(billboard).to be_valid
      end
    end
  end

  describe "#exclude_articles_ids" do
    it "processes array of integer ids as expected" do
      billboard.exclude_article_ids = ["11"]
      expect(billboard.exclude_article_ids).to contain_exactly(11)

      billboard.exclude_article_ids = %w[11 12 13 14]
      expect(billboard.exclude_article_ids).to contain_exactly(11, 12, 13, 14)

      billboard.exclude_article_ids = "11,12,13,14"
      expect(billboard.exclude_article_ids).to contain_exactly(11, 12, 13, 14)

      billboard.exclude_article_ids = ""
      expect(billboard.exclude_article_ids).to eq([])

      billboard.exclude_article_ids = []
      expect(billboard.exclude_article_ids).to eq([])

      billboard.exclude_article_ids = ["", "", ""]
      expect(billboard.exclude_article_ids).to eq([])

      billboard.exclude_article_ids = [nil]
      expect(billboard.exclude_article_ids).to eq([])

      billboard.exclude_article_ids = nil
      expect(billboard.exclude_article_ids).to eq([])
    end

    it "round-trips to the database as expected" do
      billboard.exclude_article_ids = [11]
      billboard.save!
      expect(billboard.exclude_article_ids).to contain_exactly(11)

      billboard.update(exclude_article_ids: "11,12,13,14")
      expect(billboard.exclude_article_ids).to contain_exactly(11, 12, 13, 14)

      billboard.update(exclude_article_ids: nil)
      expect(billboard.exclude_article_ids).to eq([])
    end
  end

  describe "#update_exclude_article_ids" do
    let_it_be(:article) { create(:article) }

    it "extracts article IDs from internal/subforem links and ignores external or invalid paths", :aggregate_failures do
      app_url = URI.parse(URL.url)
      www_url = "#{app_url.scheme}://www.#{app_url.host}"
      subforem_domain = "subforem.customdomain.com"
      allow(Settings::General).to receive(:app_domain).and_return("customdomain.com")
      allow(Subforem).to receive(:cached_domains).and_return([subforem_domain])

      [
        { body_markdown: "Check out this great post: [link](#{article.path})" },
        { render_mode: "raw", body_markdown: "<a href=\"#{article.path}\">link</a>" },
        { body_markdown: "Check out this great post: [link](#{app_url}#{article.path})" },
        { body_markdown: "Check out this great post: [link](#{www_url}#{article.path})" },
        { body_markdown: "Check out this great post: [link](https://customdomain.com#{article.path})" },
        { body_markdown: "Check out this great post: [link](https://#{subforem_domain}#{article.path})" },
      ].each do |attrs|
        bb = build(:billboard, name: "Billboard", **attrs)
        expect { bb.save! }.to change(bb, :exclude_article_ids).from([]).to([article.id])
      end

      [
        "Check out this great post: [link](https://external-domain.com#{article.path})",
        "Check out this great post: [link](/not-a-real-path)",
      ].each do |markdown|
        bb = build(:billboard, name: "Billboard", body_markdown: markdown)
        expect { bb.save! }.not_to change(bb, :exclude_article_ids)
      end
    end

    it "removes IDs of linked articles if they are removed from the markdown" do
      billboard = create(:billboard, body_markdown: "Check out this great post: [link](#{article.path})")
      expect(billboard.exclude_article_ids).to eq([article.id])

      expect do
        billboard.update!(body_markdown: "Never mind, no links here!")
      end.to change(billboard, :exclude_article_ids).from([article.id]).to([])
    end

    it "only runs when the body_markdown is changed" do
      billboard = create(:billboard, body_markdown: "Check out this great post: [link](#{article.path})")

      allow(Article).to receive(:where).and_call_original

      # Now save without changing markdown
      billboard.update!(name: "A different name")

      expect(Article).not_to have_received(:where)
      expect(billboard.exclude_article_ids).to eq([article.id])
    end
  end

  describe "when a stale audience segment is associated" do
    let(:audience_segment) do
      Timecop.travel(5.days.ago) do
        create(:audience_segment)
      end
    end

    before { allow(AudienceSegmentRefreshWorker).to receive(:perform_async) }

    it "refreshes audience segment as an asynchronous callback" do
      billboard.save!
      expect(AudienceSegmentRefreshWorker).not_to have_received(:perform_async)

      billboard.update audience_segment: audience_segment
      expect(AudienceSegmentRefreshWorker).to have_received(:perform_async)
        .with(audience_segment.id)
    end
  end

  describe "when a fresh audience segment is associated" do
    let(:audience_segment) { create(:audience_segment) }

    before { allow(AudienceSegmentRefreshWorker).to receive(:perform_async) }

    it "does not need to refresh audience segment" do
      billboard.update audience_segment: audience_segment
      expect(AudienceSegmentRefreshWorker).not_to have_received(:perform_async)
    end
  end

  describe "seldom_seen scope" do
    let(:low_impression_count) { Billboard::LOW_IMPRESSION_COUNT }
    let!(:low_impression_ad) { create(:billboard, impressions_count: low_impression_count - 1) }
    let!(:high_impression_ad) { create(:billboard, impressions_count: low_impression_count + 1) }

    before { create(:billboard, priority: true, impressions_count: low_impression_count + 1) }

    it "includes ads below the default, global, or area-specific LOW_IMPRESSION_COUNT or marked priority",
       :aggregate_failures do
      expect(described_class.seldom_seen("sidebar_left")).to include(low_impression_ad)
      expect(described_class.seldom_seen("sidebar_left")).not_to include(high_impression_ad)
      expect(described_class.seldom_seen("sidebar_left").size).to be 2

      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT_FOR_SIDEBAR_LEFT").and_return("990")
      expect(described_class.seldom_seen("sidebar_left")).not_to include(low_impression_ad)

      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT_FOR_SIDEBAR_LEFT").and_return("1010")
      expect(described_class.seldom_seen("sidebar_left")).to include(low_impression_ad)

      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT_FOR_SIDEBAR_LEFT").and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT").and_return("990")
      expect(described_class.seldom_seen("sidebar_left")).not_to include(low_impression_ad)

      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT").and_return("1010")
      expect(described_class.seldom_seen("sidebar_left")).to include(low_impression_ad)

      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT").and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("LOW_IMPRESSION_COUNT_FOR_POST_COMMENTS").and_return("990")
      expect(described_class.seldom_seen("sidebar_left")).to include(low_impression_ad)
    end
  end

  describe ".weighted_random_selection" do
    context "when no target_article_id is provided" do
      it "samples with weights correctly" do
        described_class.delete_all
        bb1 = create(:billboard, weight: 5)
        bb2 = create(:billboard, weight: 1)
        bb3 = create(:billboard, weight: 1)
        bb4 = create(:billboard, weight: 2)
        bb5 = create(:billboard, weight: 1)

        # Cumulative weights (total = 10): bb1 [0..5], bb2 (5..6], bb3 (6..7], bb4 (7..9], bb5 (9..10]
        expect(described_class.weighted_random_selection(described_class.all)).to be_a(described_class)
        {
          [0.0, 0.5] => bb1,
          [0.501, 0.6] => bb2,
          [0.601, 0.7] => bb3,
          [0.701, 0.9] => bb4,
          [0.901, 0.999] => bb5
        }.each do |rand_bounds, expected_bb|
          rand_bounds.each do |r|
            allow(described_class).to receive(:rand).and_return(r)
            expect(described_class.weighted_random_selection(described_class.all)).to eq(expected_bb)
          end
        end
      end
    end

    context "when a target_article_id is provided" do
      it "favors records containing the target_article_id" do
        allow(FeatureFlag).to receive(:enabled?).with(:article_id_adjusted_weight).and_return(true)
        described_class.delete_all
        target_article_id = 123
        favored_weight_multiplier = 10

        # Create billboards with different weights and article_ids
        bb1 = create(:billboard, weight: 5, preferred_article_ids: [target_article_id])
        bb2 = create(:billboard, weight: 1, preferred_article_ids: [])
        bb3 = create(:billboard, weight: 1, preferred_article_ids: [target_article_id])
        bb4 = create(:billboard, weight: 2, preferred_article_ids: [])
        bb5 = create(:billboard, weight: 1, preferred_article_ids: [])

        # Adjusted cumulative weights (total = 64): bb1 [0..50], bb2 (50..51], bb3 (51..61], bb4 (61..63], bb5 (63..64]
        total_weight = (5.0 * favored_weight_multiplier) + 1 + (1.0 * favored_weight_multiplier) + 2 + 1
        expect(described_class.weighted_random_selection(described_class.all, target_article_id)).to be_present
        {
          [0.0, 50.0 / total_weight] => bb1,
          [50.01 / total_weight, 51.0 / total_weight] => bb2,
          [51.01 / total_weight, 61.0 / total_weight] => bb3,
          [61.01 / total_weight, 63.0 / total_weight] => bb4,
          [63.01 / total_weight, 63.99 / total_weight] => bb5
        }.each do |rand_bounds, expected_bb|
          rand_bounds.each do |r|
            allow(described_class).to receive(:rand).and_return(r)
            expect(described_class.weighted_random_selection(described_class.all, target_article_id)).to eq(expected_bb)
          end
        end
      end
    end
  end

  describe "#processed_html_final" do
    let(:prior_domain) { "https://old.cdn.com" }
    let(:new_domain) { "https://new.cdn.com" }

    before do
      allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(prior_domain)
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(new_domain)
    end

    context "when the prior domain and new domain are both present" do
      it "replaces instances of the prior domain with the new domain" do
        billboard.processed_html =
          "Here is an image <img src='#{prior_domain}/image1.jpg'> and another <img src='#{prior_domain}/image2.jpg'>."
        expect(billboard.processed_html_final).to eq(
          "Here is an image <img src='#{new_domain}/image1.jpg'> and another <img src='#{new_domain}/image2.jpg'>.",
        )
      end

      it "does not modify text if the prior domain is not present in the processed_html" do
        billboard.processed_html = "Content with no images or domains."
        expect(billboard.processed_html_final).to eq("Content with no images or domains.")
      end

      it "returns the stored processed_html without copying it when the prior domain is absent" do
        billboard.processed_html = "Content with no images or domains."
        expect(billboard.processed_html_final).to equal(billboard.processed_html)
      end

      it "falls back to String#gsub when the new domain contains a backslash" do
        backslash_domain = "https://new.cdn.com/\\0"
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(backslash_domain)
        html = "<img src='#{prior_domain}/image1.jpg'>"
        billboard.processed_html = html
        expect(billboard.processed_html_final).to eq(html.gsub(prior_domain, backslash_domain))
      end

      it "leaves legacy runkit markup untouched" do
        html = "<div class='runkit-element'><code>pre</code><code>body</code></div> #{prior_domain}/a.png"
        billboard.processed_html = html
        expect(billboard.processed_html_final).to eq(html.gsub(prior_domain, new_domain))
      end
    end

    context "when the application configuration for the domains is blank" do
      before do
        allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(nil)
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(nil)
      end

      it "returns the original processed_html unchanged" do
        billboard.processed_html = "Content with the old domain #{prior_domain}."
        expect(billboard.processed_html_final).to eq("Content with the old domain #{prior_domain}.")
      end
    end
  end

  describe "#update_event_counts_when_taking_down" do
    let_it_be(:active_billboard, refind: true) { create(:billboard, published: true, approved: true) }

    before do
      # Make sure Sidekiq is in fake mode and clear any existing jobs
      Sidekiq::Worker.clear_all
    end

    context "when transitioning from active to down" do
      it "enqueues a DataUpdateWorker when approved goes from true to false" do
        expect do
          active_billboard.update(approved: false)
        end.to change(Billboards::DataUpdateWorker.jobs, :size).by(1)
      end

      it "enqueues a DataUpdateWorker when published goes from true to false" do
        expect do
          active_billboard.update(published: false)
        end.to change(Billboards::DataUpdateWorker.jobs, :size).by(1)
      end

      it "enqueues only one DataUpdateWorker when both approved and published go from true to false" do
        expect do
          active_billboard.update(approved: false, published: false)
        end.to change(Billboards::DataUpdateWorker.jobs, :size).by(1)
      end
    end

    context "when the billboard is already down" do
      let_it_be(:active_billboard, refind: true) { create(:billboard, published: false, approved: false) }

      it "does not enqueue a worker if approved remains false" do
        expect do
          active_billboard.update(approved: false)
        end.not_to change(Billboards::DataUpdateWorker.jobs, :size)
      end

      it "does not enqueue a worker if published remains false" do
        expect do
          active_billboard.update(published: false)
        end.not_to change(Billboards::DataUpdateWorker.jobs, :size)
      end

      it "does not enqueue a worker when updating unrelated attributes" do
        expect do
          active_billboard.update(name: "New Name")
        end.not_to change(Billboards::DataUpdateWorker.jobs, :size)
      end
    end

    context "when no state changes occur" do
      it "does not enqueue a worker if approved and published both stay true" do
        expect do
          active_billboard.update(name: "Just Renaming")
        end.not_to change(Billboards::DataUpdateWorker.jobs, :size)
      end
    end
  end

  describe ".for_display" do
    let_it_be(:paired_bb) do
      create(
        :billboard,
        placement_area: "digest_second",
        published: true,
        approved: true,
      )
    end

    let_it_be(:other_bb) do
      create(
        :billboard,
        placement_area: "digest_second",
        published: true,
        approved: true,
      )
    end

    context "when delivery rate configuration is set" do
      let_it_be(:config, refind: true) do
        BillboardPlacementAreaConfig.create!(placement_area: "digest_second", signed_in_rate: 0, signed_out_rate: 50)
      end

      it "returns nil when delivery rate is 0%" do
        result = described_class.for_display(
          area: "digest_second",
          user_signed_in: true,
          user_tags: nil,
          user_id: nil,
        )

        expect(result).to be_nil
      end

      it "returns nil when delivery rate is 0% for signed out users" do
        config.update!(signed_out_rate: 0)

        result = described_class.for_display(
          area: "digest_second",
          user_signed_in: false,
          user_tags: nil,
          user_id: nil,
        )

        expect(result).to be_nil
      end

      it "returns a billboard when delivery rate is 100%" do
        config.update!(signed_in_rate: 100, signed_out_rate: 100)

        result = described_class.for_display(
          area: "digest_second",
          user_signed_in: true,
          user_tags: nil,
          user_id: nil,
        )

        expect(result).to be_present
        expect([paired_bb, other_bb]).to include(result)
      end

      it "respects different rates for signed in vs signed out users" do
        config.update!(signed_in_rate: 100, signed_out_rate: 0)

        # Signed in user should get a billboard
        signed_in_result = described_class.for_display(
          area: "digest_second",
          user_signed_in: true,
          user_tags: nil,
          user_id: nil,
        )
        expect(signed_in_result).to be_present

        # Signed out user should get nil
        signed_out_result = described_class.for_display(
          area: "digest_second",
          user_signed_in: false,
          user_tags: nil,
          user_id: nil,
        )
        expect(signed_out_result).to be_nil
      end

      it "uses default 100% rate when no config exists for placement area" do
        config.destroy!

        result = described_class.for_display(
          area: "digest_second",
          user_signed_in: true,
          user_tags: nil,
          user_id: nil,
        )

        expect(result).to be_present
        expect([paired_bb, other_bb]).to include(result)
      end
    end

    context "when prefer_paired_with_billboard_id is provided" do
      it "returns the billboard matching that ID", skip: "paired billboard preference not yet enabled" do
        result = described_class.for_display(
          area: "digest_second",
          user_signed_in: true,
          prefer_paired_with_billboard_id: paired_bb.id,
          user_tags: nil,
          user_id: nil,
        )

        expect(result).to eq(paired_bb)
      end

      it "falls back to normal selection if the paired ID isn't in the available set", skip: "not yet enabled" do
        # pick some ID that doesn't exist in billboards_for_display
        missing_id = other_bb.id + paired_bb.id + 1

        result = described_class.for_display(
          area: "digest_second",
          user_signed_in: true,
          prefer_paired_with_billboard_id: missing_id,
          user_tags: nil,
          user_id: nil,
        )

        # since only paired_bb and other_bb exist for this area, it must return one of them
        expect([paired_bb, other_bb]).to include(result)
      end
    end
  end

  describe "#check_and_handle_delivery_limits" do
    let_it_be(:billboard, refind: true) { create(:billboard, approved: true, published: true) }

    it "does nothing when expires_at is nil" do
      billboard.expires_at = nil
      expect { billboard.check_and_handle_delivery_limits }.not_to change { billboard.reload.approved }
    end

    it "does nothing when expires_at is in the future" do
      billboard.expires_at = 1.day.from_now
      expect { billboard.check_and_handle_delivery_limits }.not_to change { billboard.reload.approved }
    end

    it "does nothing when billboard is not approved" do
      billboard.update!(approved: false)
      billboard.expires_at = 1.day.ago
      expect { billboard.check_and_handle_delivery_limits }.not_to change { billboard.reload.approved }
    end

    it "marks billboard as not approved when expired and currently approved" do
      billboard.update_column(:expires_at, 1.day.ago)
      expect { billboard.check_and_handle_delivery_limits }.to change { billboard.reload.approved }.from(true).to(false)
    end

    it "busts caches if the billboard was published and on home page" do
      billboard.update!(placement_area: "feed_first")
      billboard.update_column(:expires_at, 1.day.ago)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.check_and_handle_delivery_limits
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(billboard.record_key)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts only billboard cache if the billboard was published but not on home page" do
      billboard.update!(placement_area: "sidebar_left")
      billboard.update_column(:expires_at, 1.day.ago)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.check_and_handle_delivery_limits
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(billboard.record_key)
      expect(EdgeCache::PurgeByKey).not_to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end
  end

  describe "delivery caps" do
    let_it_be(:billboard, refind: true) { create(:billboard, approved: true, published: true) }
    let_it_be(:draft, refind: true) { create(:billboard, approved: false, published: false) }

    it "takes the billboard down once it reaches its impression cap" do
      billboard.update_columns(max_impressions_count: 100, impressions_count: 100)
      expect { billboard.check_and_handle_delivery_limits }.to change { billboard.reload.approved }.from(true).to(false)
    end

    it "takes the billboard down once it reaches its click cap" do
      billboard.update_columns(max_clicks_count: 5, clicks_count: 5)
      expect { billboard.check_and_handle_delivery_limits }.to change { billboard.reload.approved }.from(true).to(false)
    end

    it "leaves the billboard up while it is under its caps" do
      billboard.update_columns(max_impressions_count: 100, impressions_count: 99, max_clicks_count: 5, clicks_count: 4)
      expect { billboard.check_and_handle_delivery_limits }.not_to change { billboard.reload.approved }
    end

    it "treats a cap of 0 as no cap" do
      billboard.update_columns(impressions_count: 1_000_000, clicks_count: 1_000)
      expect { billboard.check_and_handle_delivery_limits }.not_to change { billboard.reload.approved }
    end

    it "takes the billboard down once its campaign has expired" do
      campaign = BillboardCampaign.create!(name: "Launch", expires_at: 1.day.ago)
      billboard.update_column(:billboard_campaign_id, campaign.id)
      expect { billboard.check_and_handle_delivery_limits }.to change { billboard.reload.approved }.from(true).to(false)
    end

    it "takes the billboard and its approved campaign siblings down once the campaign reaches its cap",
       :aggregate_failures do
      campaign = BillboardCampaign.create!(name: "Launch", max_impressions_count: 150)
      billboard.update_columns(billboard_campaign_id: campaign.id, impressions_count: 100)
      sibling = create(:billboard, billboard_campaign: campaign, approved: true, published: true)
      sibling.update_column(:impressions_count, 50)

      expect { billboard.check_and_handle_delivery_limits }
        .to change { billboard.reload.approved }.from(true).to(false)
        .and change { sibling.reload.approved }.from(true).to(false)
    end

    it "immediately takes down an approved billboard when its own cap is lowered below its current counts",
       :aggregate_failures do
      billboard.update_column(:impressions_count, 200)

      expect(billboard.update(max_impressions_count: 150)).to be(true)
      expect(billboard.approved).to be(false)
      expect(billboard.reload.approved).to be(false)
    end

    it "immediately takes down approved campaign siblings when a joining billboard pushes the campaign over cap",
       :aggregate_failures do
      campaign = BillboardCampaign.create!(name: "Launch", max_impressions_count: 100)
      billboard.update_columns(billboard_campaign_id: campaign.id, impressions_count: 60)
      joining = draft
      joining.update_column(:impressions_count, 50)

      expect(joining.update(billboard_campaign: campaign)).to be(true)
      expect(billboard.reload.approved).to be(false)
    end

    it "does not allow approving a billboard that has reached its cap" do
      capped = draft
      capped.update_columns(max_clicks_count: 5, clicks_count: 5)
      expect(capped.update(approved: true)).to be(false)
      expect(capped.errors[:approved])
        .to include("cannot be set to true once the billboard or its campaign has ended or reached a cap")
    end

    it "allows approving a capped billboard when its cap is raised in the same save" do
      capped = draft
      capped.update_columns(max_clicks_count: 5, clicks_count: 5)
      expect(capped.update(approved: true, max_clicks_count: 10)).to be(true)
    end

    [nil, "", 1.5, 2**31].each do |value|
      it "rejects a cap of #{value.inspect} with a validation error when approving", :aggregate_failures do
        expect(draft.update(approved: true, max_impressions_count: value, max_clicks_count: value)).to be(false)
        expect(draft.errors.attribute_names).to include(:max_impressions_count, :max_clicks_count)
      end
    end

    it "counts the billboard being approved toward a campaign it is joining in the same save" do
      campaign = BillboardCampaign.create!(name: "Launch", max_impressions_count: 100)
      draft.update_column(:impressions_count, 100)

      expect(draft.update(approved: true, billboard_campaign: campaign)).to be(false)
      expect(draft.reload.billboard_campaign_id).to be_nil
    end

    it "allows joining and approving when the campaign stays under its cap" do
      campaign = BillboardCampaign.create!(name: "Launch", max_impressions_count: 101)
      draft.update_column(:impressions_count, 100)

      expect(draft.update(approved: true, billboard_campaign: campaign)).to be(true)
    end
  end

  describe "scopes" do
    describe ".approved_and_published" do
      let!(:active_billboard) { create(:billboard, approved: true, published: true) }
      let!(:expired_billboard) { create(:billboard, approved: false, published: true, expires_at: 1.day.ago) }
      let!(:future_expiry_billboard) { create(:billboard, approved: true, published: true, expires_at: 1.day.from_now) }

      it "includes billboards with no expiration or future expiration and excludes expired ones", :aggregate_failures do
        expect(described_class.approved_and_published).to include(active_billboard, future_expiry_billboard)
        expect(described_class.approved_and_published).not_to include(expired_billboard)
      end

      it "excludes billboards whose campaign has expired while including active campaign billboards",
         :aggregate_failures do
        expired_campaign = BillboardCampaign.create!(name: "Ended", expires_at: 1.minute.ago)
        active_campaign = BillboardCampaign.create!(name: "Active", expires_at: 1.day.from_now)

        expired_campaign_bb = create(:billboard, approved: true, published: true)
        expired_campaign_bb.update_column(:billboard_campaign_id, expired_campaign.id)
        active_campaign_bb = create(:billboard, approved: true, published: true, billboard_campaign: active_campaign)

        expect(described_class.approved_and_published).to include(active_billboard, active_campaign_bb)
        expect(described_class.approved_and_published).not_to include(expired_campaign_bb)
      end
    end
  end

  describe "#content_updated_at" do
    let_it_be(:billboard, refind: true) { create(:billboard) }

    it "is set on creation" do
      expect(billboard.content_updated_at).not_to be_nil
    end

    it "updates when body_markdown changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(body_markdown: "New content")
        expect(billboard.content_updated_at).to be > original_time
      end
    end

    it "updates when name changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(name: "New Name")
        expect(billboard.content_updated_at).to be > original_time
      end
    end

    it "updates when placement_area changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(placement_area: "sidebar_right")
        expect(billboard.content_updated_at).to be > original_time
      end
    end

    it "updates when color changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(color: "#FF0000")
        expect(billboard.content_updated_at).to be > original_time
      end
    end

    it "does not update when approved changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(approved: !billboard.approved)
        expect(billboard.content_updated_at).to eq(original_time)
      end
    end

    it "does not update when published changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(published: !billboard.published)
        expect(billboard.content_updated_at).to eq(original_time)
      end
    end

    it "does not update when impressions_count changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update_column(:impressions_count, 1000)
        billboard.reload
        expect(billboard.content_updated_at).to eq(original_time)
      end
    end

    it "does not update when seconds_visible changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update!(seconds_visible: 1000)
        billboard.reload
        expect(billboard.content_updated_at).to eq(original_time)
      end
    end

    it "does not update when clicks_count changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update_column(:clicks_count, 100)
        billboard.reload
        expect(billboard.content_updated_at).to eq(original_time)
      end
    end

    it "does not update when success_rate changes" do
      original_time = billboard.content_updated_at
      Timecop.travel(1.hour.from_now) do
        billboard.update_column(:success_rate, 0.5)
        billboard.reload
        expect(billboard.content_updated_at).to eq(original_time)
      end
    end
  end

  describe ".select_billboard_by_weighted_strategy edge cases" do
    let_it_be(:billboards) do
      create_list(:billboard, 3, approved: true, published: true, placement_area: "sidebar_left")
    end
    let(:area) { "sidebar_left" }

    before_all do
      # Create a config for the placement area
      BillboardPlacementAreaConfig.create!(
        placement_area: "sidebar_left",
        signed_in_rate: 100,
        signed_out_rate: 100,
        selection_weights: {
          "random_selection" => 10,
          "new_and_priority" => 20,
          "new_only" => 5,
          "weighted_performance" => 65
        },
      )
    end

    it "returns nil for nil or empty inputs without querying when already loaded", :aggregate_failures do
      expect(described_class.select_billboard_by_weighted_strategy(nil, area)).to be_nil
      expect(described_class.select_billboard_by_weighted_strategy([], area)).to be_nil
      expect(described_class.select_billboard_by_weighted_strategy(described_class.none, area)).to be_nil

      unloaded_empty = described_class.where(placement_area: "nonexistent_placement_area")
      expect(described_class.select_billboard_by_weighted_strategy(unloaded_empty, area)).to be_nil

      loaded_empty = unloaded_empty.load
      display_ad_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        display_ad_queries << sql if sql.include?('"display_ads"') && !payload[:cached]
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(described_class.select_billboard_by_weighted_strategy(loaded_empty, area)).to be_nil
      end
      expect(display_ad_queries).to be_empty
    end

    it "selects a valid billboard across weight configurations and fallback cases", :aggregate_failures do
      relation = described_class.where(id: billboards.map(&:id))
      config = BillboardPlacementAreaConfig.find_by(placement_area: area)

      result = described_class.select_billboard_by_weighted_strategy(relation, area)
      expect(result).to be_a(described_class)
      expect(billboards.map(&:id)).to include(result.id)

      results = Array.new(10) { described_class.select_billboard_by_weighted_strategy(relation, area) }
      expect(results).to all(be_a(described_class))
      expect(results.map(&:id)).to all(be_in(billboards.map(&:id)))

      expect(
        described_class.select_billboard_by_weighted_strategy(relation, "nonexistent_area"),
      ).to be_a(described_class)

      [
        { "random_selection" => 0, "new_and_priority" => 0, "new_only" => 0, "weighted_performance" => 0 },
        { "random_selection" => 0, "new_and_priority" => 0, "new_only" => 0, "weighted_performance" => 100 },
        {},
      ].each do |weights|
        config.update!(selection_weights: weights)
        expect(described_class.select_billboard_by_weighted_strategy(relation, area)).to be_a(described_class)
      end

      [
        { "random_selection" => -10, "new_and_priority" => 20, "new_only" => 5, "weighted_performance" => 65 },
        { "random_selection" => 10, "new_and_priority" => nil, "new_only" => 5, "weighted_performance" => 65 },
      ].each do |weights|
        config.update_column(:selection_weights, weights)
        expect(described_class.select_billboard_by_weighted_strategy(relation, area)).to be_a(described_class)
      end
    end

    it "executes only one display_ads query for weighted_performance instead of loading the relation upfront" do
      BillboardPlacementAreaConfig.find_by(placement_area: area).update!(
        selection_weights: {
          "random_selection" => 0,
          "new_and_priority" => 0,
          "new_only" => 0,
          "weighted_performance" => 100
        },
      )

      relation = described_class.where(id: billboards.map(&:id)).order(success_rate: :desc)
      display_ad_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        display_ad_queries << sql if sql.include?('"display_ads"') && !payload[:cached]
      end

      result = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        result = described_class.select_billboard_by_weighted_strategy(relation, area)
      end

      expect(result).to be_a(described_class)
      expect(display_ad_queries.size).to eq(1)
      expect(display_ad_queries.first).to include("LIMIT")
    end

    it "executes only one display_ads query for new_and_priority when a seldom_seen billboard exists" do
      BillboardPlacementAreaConfig.find_by(placement_area: area).update!(
        selection_weights: {
          "random_selection" => 0,
          "new_and_priority" => 100,
          "new_only" => 0,
          "weighted_performance" => 0
        },
      )

      relation = described_class.where(id: billboards.map(&:id)).order(success_rate: :desc)
      display_ad_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        display_ad_queries << sql if sql.include?('"display_ads"') && !payload[:cached]
      end

      result = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        result = described_class.select_billboard_by_weighted_strategy(relation, area)
      end

      expect(result).to be_a(described_class)
      expect(display_ad_queries.size).to eq(1)
      expect(display_ad_queries.first).to include("WITH base AS")
    end

    it "executes only one display_ads query for new_only when a low-impression billboard exists" do
      BillboardPlacementAreaConfig.find_by(placement_area: area).update!(
        selection_weights: {
          "random_selection" => 0,
          "new_and_priority" => 0,
          "new_only" => 100,
          "weighted_performance" => 0
        },
      )

      relation = described_class.where(id: billboards.map(&:id)).order(success_rate: :desc)
      display_ad_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        display_ad_queries << sql if sql.include?('"display_ads"') && !payload[:cached]
      end

      result = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        result = described_class.select_billboard_by_weighted_strategy(relation, area)
      end

      expect(result).to be_a(described_class)
      expect(display_ad_queries.size).to eq(1)
      expect(display_ad_queries.first).to include("impressions_count <")
    end

    it "executes only one display_ads query for new_and_priority and new_only when falling back" do
      described_class.where(id: billboards.map(&:id))
        .update_all(impressions_count: described_class::LOW_IMPRESSION_COUNT + 100, priority: false)
      relation = described_class.where(id: billboards.map(&:id)).order(success_rate: :desc)
      config = BillboardPlacementAreaConfig.find_by(placement_area: area)

      %w[new_and_priority new_only].each do |strategy|
        config.update!(selection_weights: { "random_selection" => 0, "new_and_priority" => 0,
                                            "new_only" => 0, "weighted_performance" => 0, strategy => 100 })
        display_ad_queries = []
        callback = lambda do |*, payload|
          display_ad_queries << payload[:sql] if payload[:sql].to_s.include?('"display_ads"') && !payload[:cached]
        end
        result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.select_billboard_by_weighted_strategy(relation, area)
        end

        expect(billboards).to include(result)
        expect(display_ad_queries.size).to eq(1)
      end
    end
  end

  describe "#bust_billboard_cache (when being taken down)" do
    let_it_be(:billboard, refind: true) { create(:billboard, approved: true, published: true) }

    it "purges the billboard surrogate key when approved is set to false" do
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(approved: false)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(billboard.record_key)
    end

    it "purges the billboard surrogate key when published is set to false" do
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(published: false)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(billboard.record_key)
    end

    it "does not purge the billboard surrogate key when billboard is not being taken down" do
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(name: "Updated name")
      expect(EdgeCache::PurgeByKey).not_to have_received(:call).with(billboard.record_key)
    end
  end

  describe "#should_bust_home_page_cache?" do
    let_it_be(:billboard, refind: true) do
      create(:billboard, placement_area: "feed_first", approved: false, published: false)
    end

    it "busts home page cache when feed_first billboard is approved from unapproved state" do
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(approved: true, published: true)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts home page cache when feed_first billboard is published from unpublished state while already approved" do
      billboard.update!(approved: true, published: false)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(published: true)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts home page cache when feed_first billboard is approved from unapproved state while already published" do
      billboard.update!(approved: false, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(approved: true)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts cache when billboard is being taken down (approved set to false)" do
      billboard.update!(approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(approved: false)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts cache when billboard is being taken down (published set to false)" do
      billboard.update!(approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(published: false)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts cache when active billboard content is updated" do
      billboard.update!(approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(name: "Updated name")
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "does not bust cache when active billboard unrelated attributes are updated" do
      billboard.update!(approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(weight: 100)
      expect(EdgeCache::PurgeByKey).not_to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts cache when placement_area is changed away from home page for an active billboard" do
      billboard.update!(approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.update!(placement_area: "post_sidebar")
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "does not bust cache when billboard is not a home page placement and is activated" do
      sidebar_billboard = create(:billboard, placement_area: "sidebar_left", approved: false, published: false)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      sidebar_billboard.update!(approved: true, published: true)
      expect(EdgeCache::PurgeByKey).not_to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "does not bust cache when billboard is not a home page placement and content is updated" do
      sidebar_billboard = create(:billboard, placement_area: "sidebar_left", approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      sidebar_billboard.update!(name: "Updated name")
      expect(EdgeCache::PurgeByKey).not_to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end
  end

  describe "after_destroy cache busting" do
    it "busts billboard and home page cache for active home page billboard" do
      billboard = create(:billboard, placement_area: "feed_first", approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.destroy
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(billboard.record_key)
      expect(EdgeCache::PurgeByKey).to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "busts billboard cache but not home page for active non-home page billboard" do
      billboard = create(:billboard, placement_area: "sidebar_left", approved: true, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.destroy
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(billboard.record_key)
      expect(EdgeCache::PurgeByKey).not_to have_received(:call).with("main_app_home_page", fallback_paths: "/")
    end

    it "does not bust cache for inactive billboard" do
      billboard = create(:billboard, placement_area: "feed_first", approved: false, published: true)
      allow(EdgeCache::PurgeByKey).to receive(:call)
      billboard.destroy
      expect(EdgeCache::PurgeByKey).not_to have_received(:call)
    end
  end

  describe "#sync_tags_array" do
    it "syncs tags_array perfectly when tags are updated using tag_list" do
      billboard = create(:billboard, tag_list: "javascript")
      expect(billboard.tags_array).to contain_exactly("javascript")

      billboard.update!(tag_list: "javascript, typescript, webdev")
      expect(billboard.tags_array).to contain_exactly("javascript", "typescript", "webdev")
    end

    it "handles empty tags gracefully natively" do
      billboard = create(:billboard, tag_list: "")
      expect(billboard.tags_array).to eq([])
    end
  end

  describe "database indexes" do
    it "defines a partial composite index on placement_area and success_rate for active billboards" do
      indexes = ActiveRecord::Base.connection.indexes(:display_ads)
      idx = indexes.detect { |i| i.name == "index_display_ads_on_placement_area_and_success_rate" }
      expect(idx).to have_attributes(
        columns: %w[placement_area success_rate],
        orders: { "success_rate" => :desc },
        where: "((approved = true) AND (published = true))",
      )
    end
  end

  describe "Liquid embed tracking and refresh" do
    let_it_be(:article, refind: true) { create(:article, title: "Original Post A") }

    it "enqueues SyncLiquidEmbedReferencesWorker when markdown contains Liquid tags" do
      allow(SyncLiquidEmbedReferencesWorker).to receive(:perform_async)

      billboard = create(:billboard, render_mode: :forem_markdown, body_markdown: "{% link #{article.path} %}")

      expect(SyncLiquidEmbedReferencesWorker).to have_received(:perform_async).with("Billboard", billboard.id)
    end

    it "re-renders stale embeds automatically when an inactive billboard is activated" do
      article.update_column(:title, "Draft Stage Title")
      billboard = create(
        :billboard,
        approved: false,
        published: false,
        render_mode: :forem_markdown,
        body_markdown: "{% link #{article.path} %}",
      )
      expect(billboard.processed_html).to include("Draft Stage Title")

      article.update_column(:title, "Live Stage Title")
      billboard.update!(approved: true, published: true)

      expect(billboard.reload.processed_html).to include("Live Stage Title")
      expect(billboard.processed_html).to include("bb=#{billboard.id}")
    end

    it "returns false without DB writes when refresh_embedded_markdown! produces identical HTML" do
      article.update_column(:title, "Stable Title")
      billboard = create(
        :billboard,
        approved: true,
        published: true,
        render_mode: :forem_markdown,
        body_markdown: "{% link #{article.path} %}",
      )

      expect(billboard.refresh_embedded_markdown!).to be(false)
    end

    it "enqueues SyncLiquidEmbedReferencesWorker even when name is nil and generated in after_save" do
      allow(SyncLiquidEmbedReferencesWorker).to receive(:perform_async)

      billboard = create(
        :billboard,
        name: nil,
        render_mode: :forem_markdown,
        body_markdown: "{% link #{article.path} %}",
      )

      expect(billboard.name).to eq("Billboard #{billboard.id}")
      expect(SyncLiquidEmbedReferencesWorker).to have_received(:perform_async).with("Billboard", billboard.id)
    end

    it "does not overwrite a concurrent admin markdown edit during refresh_embedded_markdown!" do
      article_a = article
      article_b = create(:article, title: "Concurrent Admin Post B")
      billboard = create(
        :billboard,
        approved: true,
        published: true,
        render_mode: :forem_markdown,
        body_markdown: "{% link #{article_a.path} %}",
      )

      stale_worker_copy = described_class.find(billboard.id)
      article_a.update_column(:title, "Updated Post A")

      # Admin concurrently switches the billboard to Post B while worker holds stale_worker_copy
      billboard.update!(body_markdown: "{% link #{article_b.path} %}")
      article_b.update_column(:title, "Refreshed Concurrent Admin Post B")

      expect(stale_worker_copy.refresh_embedded_markdown!).to be(true)
      expect(billboard.reload.body_markdown).to eq("{% link #{article_b.path} %}")
      expect(billboard.processed_html).to include("Refreshed Concurrent Admin Post B")
      expect(billboard.processed_html).not_to include("Updated Post A")
    end

    it "re-renders embeds when extending an expired billboard's expires_at back into the future" do
      article.update_column(:title, "Before Expiration Title")
      billboard = create(
        :billboard,
        approved: true,
        published: true,
        expires_at: 1.day.from_now,
        render_mode: :forem_markdown,
        body_markdown: "{% link #{article.path} %}",
      )

      # Simulate natural expiration before cron flips approved=false
      billboard.update_column(:expires_at, 1.hour.ago)
      article.update_column(:title, "Extended Campaign Title")

      billboard.update!(expires_at: 2.days.from_now)
      expect(billboard.reload.processed_html).to include("Extended Campaign Title")
    end
  end

  describe "#markdown_with_bb_param" do
    let(:billboard) { build_stubbed(:billboard, id: 42, placement_area: "agent_post") }

    it "preserves balanced parentheses, titles, angle-bracket destinations, and skips images" do
      markdown = [
        "[Offer](https://example.com/a_(b))",
        '[Titled](https://example.com/a_(b_(c)) "Promo Title")',
        "[Angle](<https://example.com/a_(b)>)",
        "[Query](https://example.com/path?x=1#section)",
        "[Entities](https://example.com/?a=1&amp;b=2)",
        "![Logo](https://example.com/logo.png)",
        "[Mail](mailto:info@example.com)",
      ].join(" | ")

      result = billboard.markdown_with_bb_param(markdown)

      expect(result).to include("[Offer](https://example.com/a_(b)?bb=42)")
      expect(result).to include('[Titled](https://example.com/a_(b_(c))?bb=42 "Promo Title")')
      expect(result).to include("[Angle](<https://example.com/a_(b)?bb=42>)")
      expect(result).to include("[Query](https://example.com/path?x=1&bb=42#section)")
      expect(result).to include("[Entities](https://example.com/?a=1&b=2&bb=42)")
      expect(result).to include("![Logo](https://example.com/logo.png)")
      expect(result).to include("[Mail](mailto:info@example.com)")
    end
  end

  describe ".active_placement_areas" do
    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(memory_store)
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    after do
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    it "caches active placement areas, short-circuits empty slots in for_display, and busts on commit",
       :aggregate_failures do
      create(:billboard, placement_area: "sidebar_right", approved: true, published: true)
      create(:billboard, placement_area: "feed_first", approved: false, published: true)

      expect(described_class.active_placement_areas).to eq(Set["sidebar_right"])

      allow(Billboards::FilteredAdsQuery).to receive(:call).and_call_original
      expect(described_class.for_display(area: "feed_first", user_signed_in: false)).to be_nil
      expect(Billboards::FilteredAdsQuery).not_to have_received(:call)

      # Second call within the same request serves from RequestStore without hitting DB
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "display_ads"') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(described_class.active_placement_areas).to eq(Set["sidebar_right"])
      end
      expect(queries).to be_empty

      # Creating an active billboard busts RequestStore and MemoryFirstCache immediately
      new_bb = create(:billboard, placement_area: "feed_first", approved: true, published: true)
      expect(described_class.active_placement_areas).to eq(Set["sidebar_right", "feed_first"])

      # Destroying it busts the cache again
      new_bb.destroy!
      expect(described_class.active_placement_areas).to eq(Set["sidebar_right"])
    end

    it "busts active_placement_areas when a governing BillboardCampaign updates expiration",
       :aggregate_failures do
      campaign = BillboardCampaign.create!(name: "Expiring Campaign", expires_at: 2.days.from_now)
      create(:billboard, placement_area: "home_hero", approved: true, published: true, billboard_campaign: campaign)

      expect(described_class.active_placement_areas).to include("home_hero")

      # Simulate a campaign expiring naturally before being extended again
      campaign.update_column(:expires_at, 1.hour.ago)
      described_class.bust_active_placement_areas_cache
      expect(described_class.active_placement_areas).not_to include("home_hero")

      campaign.update!(expires_at: 3.days.from_now)
      expect(described_class.active_placement_areas).to include("home_hero")
    end
  end
end
