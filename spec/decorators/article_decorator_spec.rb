require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ArticleDecorator, type: :decorator do
  let_it_be(:shared_user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:shared_article, refind: true) do
    create(:article, user: shared_user, published: true, with_tags: false, with_main_image: false)
  end

  def create_article(*args, **kwargs)
    kwargs[:user] = shared_user unless kwargs.key?(:user) || kwargs.key?(:user_id)
    kwargs[:with_tags] = false unless kwargs.key?(:body_markdown) || kwargs.key?(:tags) || kwargs.key?(:with_tags)
    kwargs[:with_main_image] = false unless kwargs.key?(:main_image) || kwargs.key?(:with_main_image)
    create(:article, *args, **kwargs).decorate
  end

  # The article factory otherwise creates its author even with the build strategy.
  let(:user) { build_stubbed(:user, profile_image: nil) }
  let(:article) { build(:article, user: user, with_tags: false, with_main_image: false) }
  let(:published_article) { shared_article.decorate }
  let(:organization) { build(:organization) }

  context "with serialization" do
    it "serializes both the decorated object IDs and decorated methods" do
      article = published_article
      expected_result = { "id" => article.id, "published_at_int" => article.published_at_int }
      expect(article.as_json(only: [:id], methods: [:published_at_int])).to eq(expected_result)
    end

    it "serializes collections of decorated objects" do
      article = published_article
      decorated_collection = Article.published.decorate
      expected_result = [{ "id" => article.id, "published_at_int" => article.published_at_int }]
      expect(decorated_collection.as_json(only: [:id], methods: [:published_at_int])).to eq(expected_result)
    end
  end

  describe "#user_data_info_to_json" do
    it "returns an escaped JSON string" do
      user = build(:user, name: '\: Hello')
      allow(article).to receive(:cached_user).and_return(user)
      decorated = article.decorate
      expect(JSON.parse(decorated.user_data_info_to_json)).to be_a(Hash)
    end
  end

  describe "#current_state_path" do
    it "returns the path /:username/:slug when published" do
      article = published_article
      expect(article.current_state_path).to eq("/#{article.username}/#{article.slug}")
    end

    it "returns the path /:username/:slug?:password when draft" do
      article = create_article(published: false)
      expected_result = "/#{article.username}/#{article.slug}?preview=#{article.password}"
      expect(article.current_state_path).to eq(expected_result)
    end

    it "returns the path /:username/:slug?:password when scheduled" do
      article = create_article(published: true, published_at: Date.tomorrow)
      expected_result = "/#{article.username}/#{article.slug}?preview=#{article.password}"
      expect(article.current_state_path).to eq(expected_result)
    end
  end

  describe "has_recent_comment_activity?" do
    it "returns false if no comment activity" do
      article.last_comment_at = nil
      expect(article.decorate.has_recent_comment_activity?).to be(false)
    end

    it "returns true if more recent than passed in value" do
      article.last_comment_at = 1.week.ago
      expect(article.decorate.has_recent_comment_activity?(2.weeks.ago)).to be(true)
    end

    it "returns false if less recent than passed in value" do
      article.last_comment_at = 4.weeks.ago
      expect(article.decorate.has_recent_comment_activity?(2.weeks.ago)).to be(false)
    end
  end

  describe "#processed_canonical_url" do
    it "strips canonical_url" do
      article.canonical_url = " http://google.com "
      expect(article.decorate.processed_canonical_url).to eq("http://google.com")
    end

    it "returns the article url without a canonical_url" do
      article.canonical_url = ""
      expected_url = "#{ApplicationConfig['APP_PROTOCOL']}#{ApplicationConfig['APP_DOMAIN']}#{article.path}"
      expect(article.decorate.processed_canonical_url).to eq(expected_url)
    end
  end

  describe "#processed_canonical_url for an organization with a custom domain" do
    let_it_be(:organization, refind: true) { create(:organization, custom_domain: "blog.example.com") }
    let_it_be(:article, refind: true) do
      create(:article, user: shared_user, organization: organization, with_tags: false, with_main_image: false)
    end

    context "when the org_custom_domain feature flag is enabled" do
      before do
        FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      end

      it "returns the custom domain URL" do
        article.canonical_url = ""
        expected_url = "#{ApplicationConfig['APP_PROTOCOL']}blog.example.com/#{article.slug}"
        expect(article.decorate.processed_canonical_url).to eq(expected_url)
      end

      it "returns the custom user override canonical URL if present" do
        article.canonical_url = "http://google.com"
        expect(article.decorate.processed_canonical_url).to eq("http://google.com")
      end
    end

    context "when the org_custom_domain feature flag is disabled" do
      before do
        FeatureFlag.disable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      end

      it "returns the default app domain URL" do
        article.canonical_url = ""
        expected_url = "#{ApplicationConfig['APP_PROTOCOL']}#{ApplicationConfig['APP_DOMAIN']}#{article.path}"
        expect(article.decorate.processed_canonical_url).to eq(expected_url)
      end
    end
  end

  describe "#cached_tag_list_array" do
    it "returns no tags if the cached tag list is empty" do
      article.cached_tag_list = ""
      expect(article.decorate.cached_tag_list_array).to be_empty
    end

    it "returns cached tag list as an array" do
      article.cached_tag_list = "discuss, python"
      expect(article.decorate.cached_tag_list_array).to eq(%w[discuss python])
    end
  end

  describe "#url" do
    it "returns the article url" do
      expected_url = "#{ApplicationConfig['APP_PROTOCOL']}#{ApplicationConfig['APP_DOMAIN']}#{article.path}"
      expect(article.decorate.url).to eq(expected_url)
    end
  end

  describe "#title_length_classification" do
    it "returns article title length classifications" do
      article.title = "0" * 106
      expect(article.decorate.title_length_classification).to eq("longest")
      article.title = "0" * 81
      expect(article.decorate.title_length_classification).to eq("longer")
      article.title = "0" * 61
      expect(article.decorate.title_length_classification).to eq("long")
      article.title = "0" * 23
      expect(article.decorate.title_length_classification).to eq("medium")
      article.title = "0" * 20
      expect(article.decorate.title_length_classification).to eq("short")
    end
  end

  describe "#published_at_int" do
    it "returns the publication date as an integer" do
      expect(article.decorate.published_at_int).to eq(article.published_at.to_i)
    end
  end

  describe "#description_and_tags" do
    it "creates proper description when it is not present and body is present and short, and tags are present" do
      body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags: heytag\n---\n\nHey this is the article"
      expected_result = "Hey this is the article. Tagged with heytag."
      expect(create_article(body_markdown: body_markdown).description_and_tags).to eq(expected_result)
    end

    it "creates proper description when it is not present and body is present and short, and tags are not present" do
      body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags:\n---\n\nHey this is the article"
      expect(create_article(body_markdown: body_markdown).description_and_tags).to eq("Hey this is the article.")
    end

    it "creates proper description when it is not present and body is present and long, and tags are present" do
      paragraphs = Faker::Hipster.paragraph(sentence_count: 40)
      body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags: heytag\n---\n\n#{paragraphs}"
      expect(create_article(body_markdown: body_markdown).description_and_tags).to end_with("... Tagged with heytag.")
    end

    it "creates proper description when it is not present and body is not present and long, and tags are present" do
      body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags: heytag\n---\n\n"
      created_article = create_article(body_markdown: body_markdown)
      parsed_post_by_string = "A post by #{created_article.user.name}"
      parsed_post_by_string += "." unless created_article.user.name.end_with?(".")
      expect(created_article.description_and_tags).to eq("#{parsed_post_by_string} Tagged with heytag.")
    end

    it "returns search_optimized_description_replacement if it is present" do
      body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags: heytag\n---\n\nHey this is the article"
      search_optimized_description_replacement = "Hey this is the expected result"
      expect(create_article(body_markdown: body_markdown,
                            search_optimized_description_replacement: search_optimized_description_replacement)
        .description_and_tags).to eq(search_optimized_description_replacement)
    end
  end

  describe "#video_metadata" do
    it "responds with a hash representation of video metadata" do
      article_with_video = build_stubbed(:article,
                                         user: user, with_tags: false, with_main_image: false,
                                         video_code: "ABC",
                                         video_source_url: "https://cdn.com/ABC.m3u8",
                                         video_thumbnail_url: "https://cdn.com/ABC.png",
                                         video_closed_caption_track_url: "https://cdn.com/ABC_captions")

      expect(article_with_video.decorate.video_metadata).to eq(
        {
          id: article_with_video.id,
          video_code: article_with_video.video_code,
          video_source_url: article_with_video.video_source_url,
          video_thumbnail_url: article_with_video.cloudinary_video_url,
          video_closed_caption_track_url: article_with_video.video_closed_caption_track_url
        },
      )
    end
  end

  describe "#title_with_query_preamble" do
    it "prepends the preamble only when present and the viewer is signed out", :aggregate_failures do
      decorated = Article.new(title: "Plain Title", search_optimized_title_preamble: nil).decorate
      expect(decorated.title_with_query_preamble(false)).to eq("Plain Title")
      expect(decorated.title_with_query_preamble(true)).to eq("Plain Title")

      decorated.object.search_optimized_title_preamble = "Guide"
      expect(decorated.title_with_query_preamble(false)).to eq("Guide: Plain Title")
      expect(decorated.title_with_query_preamble(true)).to eq("Plain Title")
    end
  end

  describe "#long_markdown?" do
    it "returns false if body_markdown is nil" do
      article.body_markdown = nil
      expect(article.decorate.long_markdown?).to be false
    end

    it "returns false if body_markdown has fewer characters than LONG_MARKDOWN_THRESHOLD" do
      article.body_markdown = "---\ntitle: Title\n---\n\nHey this is the article"
      expect(article.decorate.long_markdown?).to be false
    end

    it "returns true if body_markdown has more characters than LONG_MARKDOWN_THRESHOLD" do
      additional_characters_length = (ArticleDecorator::LONG_MARKDOWN_THRESHOLD + 1) - article.body_markdown.length
      article.body_markdown << Faker::Hipster.paragraph_by_chars(characters: additional_characters_length)
      expect(article.decorate.long_markdown?).to be true
    end

    it "matches StoriesController::LONG_MARKDOWN_PROJECTION across length and Unicode whitespace edge cases",
       :aggregate_failures do
      record = shared_article
      markdown_cases = [
        nil, "", "a" * 900, "a" * 901, "word " * 200, " " * 950, "\u00A0" * 950, "#{' ' * 901}x"
      ]

      markdown_cases.each do |markdown|
        record.update_column(:body_markdown, markdown)
        projected = Article.select(:id, StoriesController::LONG_MARKDOWN_PROJECTION).find(record.id)
        expected = markdown.present? && markdown.size > ArticleDecorator::LONG_MARKDOWN_THRESHOLD

        expect(projected.has_attribute?(:body_markdown)).to be(false)
        expect(projected[:long_markdown]).to eq(expected)
        expect(projected.decorate.long_markdown?).to eq(expected)
      end
    end
  end

  describe "#discussion?" do
    it "returns false if it's not tagged with discuss" do
      article.cached_tag_list = "welcome"
      expect(article.decorate.discussion?).to be false
    end

    it "returns false if published_at is less than 35 hours ago" do
      Timecop.freeze(Time.current) do
        article.published_at = 35.hours.ago - 1
        expect(article.decorate.discussion?).to be false
      end
    end

    it "returns true if it's tagged with discuss and has a published_at greater than 35 hours ago" do
      Timecop.freeze(Time.current) do
        article.cached_tag_list = "welcome, discuss"
        article.published_at = 35.hours.ago + 1
        expect(article.decorate.discussion?).to be true
      end
    end
  end

  describe "#pinned?" do
    let(:article) { shared_article }

    it "returns false for an unsaved article" do
      article = build(:article, user: user, with_tags: false, with_main_image: false)

      expect(article.decorate.pinned?).to be(false)
    end

    it "returns false if no article is pinned" do
      expect(article.decorate.pinned?).to be(false)
    end

    it "returns false if another article is pinned" do
      PinnedArticle.set(create(:article, user: shared_user, with_tags: false, with_main_image: false))

      expect(article.decorate.pinned?).to be(false)
    end

    it "returns true if the article is pinned" do
      PinnedArticle.set(article)

      expect(article.decorate.pinned?).to be(true)
    end
  end

  describe "#permit_adjacent_sponsors" do
    let_it_be(:co_author, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let(:user) { shared_user }
    let(:article) { shared_article }

    it "returns true if there is a no user id" do
      expect(described_class.new(nil).permit_adjacent_sponsors?).to be(true)
    end

    it "returns the false if the author of the article has their setting set to false" do
      article.user.setting.update(permit_adjacent_sponsors: false)
      expect(article.decorate.permit_adjacent_sponsors?).to be(false)
    end

    it "returns false if the author's permit_adjacent_sponsors setting is nil" do
      article.user.setting.update_column(:permit_adjacent_sponsors, nil)
      expect(article.decorate.permit_adjacent_sponsors?).to be(false)
    end

    it "returns false if a co-author's permit_adjacent_sponsors setting is nil" do
      co_author.setting.update_column(:permit_adjacent_sponsors, nil)
      article.update!(co_author_ids: [co_author.id])
      expect(article.decorate.permit_adjacent_sponsors?).to be(false)
    end

    it "memoizes the result across repeated calls on the same decorated instance" do
      article.user.setting.update!(permit_adjacent_sponsors: false)
      decorated = Article.find(article.id).decorate
      allow(Users::Setting).to receive(:exists?).and_call_original

      expect(decorated.permit_adjacent_sponsors?).to be(false)
      expect(decorated.permit_adjacent_sponsors?).to be(false)
      expect(Users::Setting).to have_received(:exists?).once
    end

    context "when the author's setting is preloaded" do
      def preloaded_decorated_article
        Article.includes(user: :setting).find(article.id).decorate
      end

      before do
        allow(Users::Setting).to receive(:exists?).and_call_original
      end

      it "returns true without querying when the author permits adjacent sponsors" do
        expect(preloaded_decorated_article.permit_adjacent_sponsors?).to be(true)
        expect(Users::Setting).not_to have_received(:exists?)
      end

      it "returns false without querying when the author's setting is false or nil" do
        article.user.setting.update_column(:permit_adjacent_sponsors, false)
        expect(preloaded_decorated_article.permit_adjacent_sponsors?).to be(false)

        article.user.setting.update_column(:permit_adjacent_sponsors, nil)
        expect(preloaded_decorated_article.permit_adjacent_sponsors?).to be(false)
        expect(Users::Setting).not_to have_received(:exists?)
      end

      it "still queries co-authors' settings" do
        co_author.setting.update_column(:permit_adjacent_sponsors, nil)
        article.update!(co_author_ids: [co_author.id])

        expect(preloaded_decorated_article.permit_adjacent_sponsors?).to be(false)
        expect(Users::Setting).to have_received(:exists?).once
      end
    end
  end

  describe "delegated methods" do
    let(:article) do
      Article.new(
        type_of: "status",
        title: "Line one\nLine two\n\nParagraph two",
        body_markdown: nil,
      )
    end
    let(:decorated_article) { article.decorate }

    describe "#title_finalized" do
      it "delegates to the underlying article" do
        expect(decorated_article.title_finalized).to eq(article.title_finalized)
      end

      it "returns formatted HTML with paragraph tags" do
        expect(decorated_article.title_finalized).to include("<p class=\"quickie-paragraph\">")
      end
    end

    describe "#title_finalized_for_feed" do
      it "delegates to the underlying article" do
        expect(decorated_article.title_finalized_for_feed).to eq(article.title_finalized_for_feed)
      end
    end

    describe "#title_for_metadata" do
      it "delegates to the underlying article" do
        expect(decorated_article.title_for_metadata).to eq(article.title_for_metadata)
      end

      it "returns clean single-line title" do
        expect(decorated_article.title_for_metadata).to eq("Line one Line two Paragraph two")
      end
    end

    describe "#skip_indexing?" do
      it "delegates to the underlying article" do
        expect(decorated_article.skip_indexing?).to eq(article.skip_indexing?)
      end
    end

    describe "#displayable_published_at" do
      it "delegates to the underlying article" do
        expect(decorated_article.displayable_published_at).to eq(article.displayable_published_at)
      end
    end

    describe "#readable_publish_date" do
      it "delegates to the underlying article" do
        expect(decorated_article.readable_publish_date).to eq(article.readable_publish_date)
      end
    end

    describe "#video_duration_in_minutes" do
      it "delegates to the underlying article" do
        expect(decorated_article.video_duration_in_minutes).to eq(article.video_duration_in_minutes)
      end
    end

    describe "#flare_tag" do
      it "delegates to the underlying article" do
        expect(decorated_article.flare_tag).to eq(article.flare_tag)
      end
    end

    describe "#class_name" do
      it "delegates to the underlying article" do
        expect(decorated_article.class_name).to eq(article.class_name)
      end
    end

    describe "#cloudinary_video_url" do
      it "delegates to the underlying article" do
        expect(decorated_article.cloudinary_video_url).to eq(article.cloudinary_video_url)
      end
    end

    describe "#published_timestamp" do
      it "delegates to the underlying article" do
        expect(decorated_article.published_timestamp).to eq(article.published_timestamp)
      end
    end

    describe "#main_image_background_hex_color" do
      it "delegates to the underlying article" do
        expect(decorated_article.main_image_background_hex_color).to eq(article.main_image_background_hex_color)
      end
    end

    describe "#public_reaction_categories" do
      it "delegates to the underlying article" do
        expect(decorated_article.public_reaction_categories).to eq(article.public_reaction_categories)
      end
    end

    describe "#body_preview" do
      it "delegates to the underlying article" do
        expect(decorated_article.body_preview).to eq(article.body_preview)
      end
    end
  end

  describe "#co_author_name_and_path" do
    it "HTML-escapes co-author names to prevent stored XSS", :aggregate_failures do
      xss_payload = '<img src=x onerror="alert(1)">'
      co_author = create(:user, :without_profile, profile_image: nil, name: xss_payload)
      article = create_article(published: true, co_author_ids: [co_author.id])

      result = article.co_author_name_and_path

      expect(result).to be_html_safe
      expect(result).not_to include(xss_payload)
      expect(result).to include(ERB::Util.html_escape(xss_payload))
      expect(result).to include(%(href="#{co_author.path}"))
    end

    it "preserves co_author_ids order and formats multiple co-authors as a sentence" do
      first = create(:user, :without_profile, profile_image: nil, name: "Alice & Co")
      second = create(:user, :without_profile, profile_image: nil, name: "Bob")
      article = create_article(published: true, co_author_ids: [second.id, first.id])

      result = article.co_author_name_and_path

      expect(result).to eq(
        %(<a class="crayons-link" href="#{second.path}">Bob</a> and ) +
        %(<a class="crayons-link" href="#{first.path}">Alice &amp; Co</a>),
      )
    end
  end
end
