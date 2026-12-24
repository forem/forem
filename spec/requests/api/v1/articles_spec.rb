require "rails_helper"
require "requests/shared_examples/featured_api_article"

RSpec.describe "Api::V1::Articles" do
  let(:default_user) { create(:user) }
  let(:organization) { create(:organization) } # not used by every spec but lower times overall
  let(:tag) { Tag.find_by(name: "discuss") || create(:tag, name: "discuss") }
  let(:article) { create(:article, featured: true, tags: "discuss") }
  let(:new_article) { create(:article) }
  let(:api_secret) { create(:api_secret) }
  let(:listener) { :admin_api }
  let(:headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_headers) { headers.merge({ "api-key" => api_secret.secret }) }

  def create(name, *traits, **options)
    case name
    when :user
      options = { profile_image: nil }.merge(options)
    when :api_secret
      options = options.merge(user: create(:user)) unless options.key?(:user) || options.key?(:user_id)
    when :article
      defaults = { with_tags: false, with_main_image: false }
      defaults[:user] = default_user unless options.key?(:user) || options.key?(:user_id)
      defaults.delete(:with_tags) if options.key?(:tag_list) || options.key?(:tags)
      defaults.delete(:with_main_image) if options.key?(:main_image)
      options = defaults.merge(options)
    end

    super(name, *traits, **options)
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user api_secret article].include?(name)

    super
  end

  def stub_flare_tag
    stub_const("FlareTag::FLARE_TAG_IDS_HASH", { "discuss" => tag.id })
  end

  def put_article(**params)
    put path, params: { article: params }.to_json, headers: auth_headers
  end

  describe "GET /api/articles" do
    include_context "with a featured API article"

    it "returns CORS headers" do
      origin = "http://example.com"
      get api_articles_path, headers: headers.merge({ origin: origin })

      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "has correct keys in the response" do
      stub_flare_tag
      article.update_columns(organization_id: organization.id)
      get api_articles_path, headers: headers

      index_keys = %w[
        type_of id title description cover_image readable_publish_date social_image
        tag_list tags slug path url canonical_url comments_count public_reactions_count positive_reactions_count
        collection_id created_at edited_at crossposted_at published_at last_comment_at
        published_timestamp user organization flare_tag reading_time_minutes language subforem_id
        ai_disclosure_level ai_disclosure_label
      ]

      expect(response.parsed_body.first.keys).to match_array index_keys
    end

    context "without params" do
      it "returns featured articles as JSON with tag fields, flare tag, and edge caching surrogate key",
         :aggregate_failures do
        stub_flare_tag
        article.update_column(:featured, true)
        get api_articles_path, headers: headers

        expect(response.media_type).to eq("application/json")
        expect(response.parsed_body.size).to eq(1)
        response_article = response.parsed_body.first
        expect(response_article["tag_list"]).to be_a Array
        expect(response_article["tags"]).to be_a String
        expect(response_article["flare_tag"]).to be_present
        expect(response_article["flare_tag"].keys).to eq(%w[name bg_color_hex text_color_hex])
        expect(response_article["flare_tag"]["name"]).to eq("discuss")
        expect(response.headers["surrogate-key"].split.to_set).to eq(["articles", article.record_key].to_set)
      end

      it "returns nothing if params state=all is not found" do
        get api_articles_path(state: "all"), headers: headers
        expect(response.parsed_body.size).to eq(0)
      end

      it "supports pagination" do
        create_list(:article, 2, featured: true)
        get api_articles_path, params: { page: 1, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path, params: { page: 2, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "rejects requests with page greater than 1000 without an API key" do
        get api_articles_path, params: { page: 1001 }, headers: headers
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq("Page depth limited to 1000 without an API key")
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end

      it "allows requests with page greater than 1000 with a valid API key" do
        get api_articles_path, params: { page: 1001 }, headers: auth_headers
        expect(response).to have_http_status(:ok)
      end

      it "rejects requests whose pagination offset exceeds 30000 without an API key", :aggregate_failures do
        get "/api/articles/latest", params: { page: 32, per_page: 1000 }, headers: headers
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq("Pagination offset limited to 30000 without an API key")
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end

      it "rejects username state=all requests whose implicit offset exceeds 30000 without an API key" do
        get api_articles_path, params: { username: article.user.username, state: "all", page: 32 }, headers: headers
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq("Pagination offset limited to 30000 without an API key")
      end

      it "allows requests within the 30000 pagination offset limit without an API key", :aggregate_failures do
        get "/api/articles/latest", params: { page: 31, per_page: 1000 }, headers: headers
        expect(response).to have_http_status(:ok)

        get api_articles_path, params: { page: 1000 }, headers: headers
        expect(response).to have_http_status(:ok)
      end

      it "allows requests whose pagination offset exceeds 30000 with a valid API key" do
        get "/api/articles/latest", params: { page: 32, per_page: 1000 }, headers: auth_headers
        expect(response).to have_http_status(:ok)
      end

      it "only returns flare tags for articles that have one" do
        stub_flare_tag
        other_article = create(:article, featured: true, tags: "ruby")
        get api_articles_path, headers: headers
        articles_by_id = response.parsed_body.index_by { |a| a["id"] }
        expect(articles_by_id[article.id]["flare_tag"]["name"]).to eq("discuss")
        expect(articles_by_id[other_article.id]).not_to have_key("flare_tag")
      end

      it "tags latest-articles responses with the api-articles-latest surrogate key", :aggregate_failures do
        get "/api/articles/latest", params: { per_page: 10 }, headers: headers
        expect(response.headers["Surrogate-Key"].split).to include("articles", article.record_key, "api-articles-latest")

        get api_articles_path, params: { state: "recent" }, headers: headers
        expect(response.headers["Surrogate-Key"].split).to include("api-articles-latest")

        get api_articles_path, headers: headers
        expect(response.headers["Surrogate-Key"].split).not_to include("api-articles-latest")
      end
    end

    context "with username param" do
      it "returns user's articles for the given username" do
        create(:article, user: article.user)
        get api_articles_path(username: article.user.username), headers: headers
        expect(response.parsed_body.size).to eq(2)
      end

      it "returns nothing if given user is not found" do
        get api_articles_path(username: "foobar"), headers: headers
        expect(response.parsed_body.size).to eq(0)
      end

      it "returns org's articles if org's slug is given" do
        create(:article, user: article.user, organization: organization)
        get api_articles_path(username: organization.slug), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "supports pagination" do
        create_list(:article, 2, user: article.user)
        get api_articles_path(username: article.user.username), params: { page: 1, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(username: article.user.username), params: { page: 2, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        new_article = create(:article, user: article.user)
        get api_articles_path(username: article.user.username), headers: headers

        expected_key = ["articles", article.record_key, new_article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with tag param" do
      it "returns tag's articles" do
        get api_articles_path(tag: article.tag_list.first), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns top tag articles if tag and top param is present" do
        get api_articles_path(tag: article.tag_list.first, top: "7"), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns not tag articles if article and tag are not approved" do
        article.update_column(:approved, false)
        tag = Tag.find_by(name: article.tag_list.first)
        tag.update(requires_approval: true)

        get api_articles_path(tag: tag.name), headers: headers
        expect(response.parsed_body.size).to eq(0)
      end

      it "returns approved tag articles if tag requires approval" do
        article.update_column(:approved, true)
        Tag.find_by(name: article.tag_list.first).update(requires_approval: true)

        get api_articles_path(tag: article.tag_list.first), headers: headers
        expect(response.parsed_body.pluck("id")).to eq([article.id])
      end

      it "supports pagination" do
        create_list(:article, 2, tags: "discuss")
        get api_articles_path(tag: article.tag_list.first), params: { page: 1, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(tag: article.tag_list.first), params: { page: 2, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        get api_articles_path(tag: article.tag_list.first), headers: headers

        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end

      it "returns 404 Not Found for invalid tag parameters", :aggregate_failures do
        ["c++", ".help", "' OR 1=1; --", "[a-zA-Z]+", "ruby on rails", "ruby💎"].each do |invalid_tag|
          get api_articles_path(tag: invalid_tag), headers: headers
          expect(response).to have_http_status(:not_found)
        end
      end

      it "returns articles for tag names with numbers" do
        create(:article, published: true, tags: "ruby3")
        get api_articles_path(tag: "ruby3"), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns 200 OK for tag names with multiple hyphens even if they don't exist" do
        get api_articles_path(tag: "my-cool-tag"), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(0)
      end
    end

    context "with tags param" do
      it "returns articles with any of the specified tags" do
        create(:article, published: true, tags: "javascript")
        get api_articles_path(tags: "javascript, css, not-existing-tag"), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns 404 Not Found for invalid tags parameters", :aggregate_failures do
        ["javascript, c++, css", "$$$, @@", "ruby, css, ruby on rails"].each do |invalid_tags|
          get api_articles_path(tags: invalid_tags), headers: headers
          expect(response).to have_http_status(:not_found)
        end
      end

      it "returns 200 OK when tags have numbers and hyphens even if they don't exist" do
        get api_articles_path(tags: "custom-tag-one, custom-tag-two, ruby3"), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(0)
      end

      it "returns articles and ignores multiple commas and blank tags" do
        create(:article, published: true, tags: "ruby")
        get api_articles_path(tags: ",,ruby, ,  "), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
      end
    end

    context "with tags_exclude param" do
      it "returns articles that do not contain any of excluded tag" do
        create(:article, published: true)
        get api_articles_path(tags_exclude: "node, java"), headers: headers
        expect(response.parsed_body.size).to eq(2)

        create(:article, published: true, tags: "node")
        get api_articles_path(tags_exclude: "node, java"), headers: headers
        expect(response.parsed_body.size).to eq(2)
      end

      it "returns 404 Not Found for invalid excluded tags parameters", :aggregate_failures do
        ["ruby, c#, elixir", "ruby, css, ' OR 1=1"].each do |invalid_tags|
          get api_articles_path(tags_exclude: invalid_tags), headers: headers
          expect(response).to have_http_status(:not_found)
        end
      end

      it "returns articles and ignores spaces around valid tags" do
        create(:article, published: true, tags: "java")
        create(:article, published: true, tags: "node")
        get api_articles_path(tags_exclude: "  node  , java  "), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
        expect(response.parsed_body.first["tags"]).not_to include("java", "node")
      end
    end

    context "with tags and tags_exclude params" do
      it "returns proper scope" do
        create(:article, published: true, tags: "javascript")
        get api_articles_path(tags: "javascript, css", tags_exclude: "node, java"), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns 404 Not Found when either tags or tags_exclude has invalid syntax", :aggregate_failures do
        get api_articles_path(tags: "javascript, css", tags_exclude: "b*d_tag"), headers: headers
        expect(response).to have_http_status(:not_found)

        get api_articles_path(tags: ".NET, css", tags_exclude: "node"), headers: headers
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when tags and tags_exclude contain the same tag" do
      it "returns empty set" do
        create(:article, published: true, tags: "java")
        get api_articles_path(tags: "java", tags_exclude: "java"), headers: headers
        expect(response.parsed_body.size).to eq(0)
      end
    end

    context "with top param" do
      it "only returns fresh top articles if top param is present" do
        # TODO: slight duplication, test should be removed
        old_article = create(:article)
        old_article.update_column(:published_at, 10.days.ago)
        get api_articles_path(top: "7"), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "supports pagination" do
        old_articles = create_list(:article, 2, featured: true)
        old_articles.each do |old_article|
          old_article.update_column(:published_at, 10.days.ago)
        end
        get api_articles_path(top: "11"), params: { page: 1, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(top: "11"), params: { page: 2, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        get api_articles_path(top: "7"), headers: headers

        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with collection_id param" do
      it "returns a collection id" do
        collection = create(:collection, user: article.user)
        article.update_columns(collection_id: collection.id)
        get api_articles_path(collection_id: collection.id), headers: headers
        expect(response.parsed_body[0]["collection_id"]).to eq collection.id
      end

      it "supports pagination" do
        collection = create(:collection, user: article.user)
        article.update_columns(collection_id: collection.id)
        collection_articles = create_list(:article, 2, featured: true)
        collection_articles.each do |collection_article|
          collection_article.update_columns(collection_id: collection.id)
        end
        get api_articles_path(collection_id: collection.id), params: { page: 1, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(collection_id: collection.id), params: { page: 2, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        collection = create(:collection, user: article.user)
        article.update_columns(collection_id: collection.id)
        get api_articles_path(collection_id: collection.id), headers: headers

        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with state param" do
      it "returns fresh articles" do
        article.update_columns(public_reactions_count: 1, score: 1)

        get api_articles_path(state: "fresh"), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns rising articles" do
        article.update_columns(public_reactions_count: 32, score: 1, published_at: 2.days.ago)

        get api_articles_path(state: "rising"), headers: headers
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns articles sorted by publish date" do
        article.update_columns(published_at: 500.years.ago)
        new_article.update_columns(published_at: 1.minute.ago)

        get latest_api_articles_path, headers: headers
        first_article_published_at = response.parsed_body.first["published_at"]
        last_article_published_at = response.parsed_body.last["published_at"]
        expect(first_article_published_at.to_date).to be > last_article_published_at.to_date
      end

      it "returns nothing if the state is unknown" do
        get api_articles_path(state: "foobar"), headers: headers

        expect(response.parsed_body).to be_empty
      end

      it "supports pagination" do
        create_list(:article, 2, tags: "discuss", public_reactions_count: 1, score: 1)

        get api_articles_path(state: "fresh"), params: { page: 1, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(state: "fresh"), params: { page: 2, per_page: 2 }, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        article.update_columns(public_reactions_count: 1, score: 1)

        get api_articles_path(state: "fresh"), headers: headers
        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with regression tests" do
      it "works if both the social image and the main image are missing" do
        article.update_columns(social_image: nil, main_image: nil)

        get api_articles_path, headers: headers
        expect(response).to have_http_status(:ok)
      end

      it "respects API_PER_PAGE_MAX limit set in ENV variable" do
        allow(ApplicationConfig).to receive(:[]).and_return(nil)
        allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
        allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

        create_list(:article, 3, tags: "discuss", public_reactions_count: 1, score: 1, published: true, featured: true)
        get api_articles_path, params: { per_page: 10 }, headers: headers
        expect(response.parsed_body.count).to eq(2)
      end

      it "matches the Jbuilder fallback bit-for-bit on V1 index including surrogate keys", :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_results = []
          allow(ForemNative).to receive(:serialize_api_articles_json).and_wrap_original do |original, *args|
            original.call(*args).tap { |result| native_results << result }
          end

          stub_flare_tag
          org = create(:organization)
          article.user.profile.update_column(:website_url, "  https://example.com/dev  ")
          article.update!(organization: org, ai_disclosure_level: :fully_autonomous, crossposted_at: 1.day.ago)

          get api_articles_path, headers: headers
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)
          native_body = response.body
          native_media_type = response.media_type
          native_keys = response.headers["surrogate-key"].split.to_set

          allow(ForemNative).to receive(:available?).and_return(false)
          get api_articles_path, headers: headers
          expect(response.media_type).to eq(native_media_type)
          expect(response.body).to eq(native_body)
          expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
        end
      end

      it "preserves sub-second precision for the Cloudflare social_image cutoff and matches Jbuilder",
         :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_results = []
          allow(ForemNative).to receive(:serialize_api_articles_json).and_wrap_original do |original, *args|
            original.call(*args).tap { |result| native_results << result }
          end
          allow(ApplicationConfig).to receive(:[]).and_call_original
          allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return("media2.dev.to")
          allow(Images::Optimizer).to receive_messages(imgproxy_enabled?: false, cloudinary_enabled?: false)

          subsecond_article = create(
            :article,
            published: true,
            featured: true,
            hotness_score: 200,
            main_image: "https://img.example.com/subsecond.png",
          )
          subsecond_article.update_column(:published_at, Time.utc(2026, 3, 1, 0, 0, 0, 500_000))

          exact_cutoff_article = create(
            :article,
            published: true,
            featured: true,
            hotness_score: 100,
            main_image: "https://img.example.com/midnight.png",
          )
          exact_cutoff_article.update_column(:published_at, Time.utc(2026, 3, 1, 0, 0, 0))

          get api_articles_path, headers: headers
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)
          native_body = response.body
          parsed = response.parsed_body.index_by { |entry| entry["id"] }
          expect(parsed[subsecond_article.id]["social_image"]).to include("width=1200,height=627")
          expect(parsed[exact_cutoff_article.id]["social_image"]).to include("width=1000,height=500")

          allow(ForemNative).to receive(:available?).and_return(false)
          get api_articles_path, headers: headers
          expect(response.body).to eq(native_body)
        end
      end

      it "uses video_thumbnail_url ahead of stored social_image for coverless video posts and matches Jbuilder",
         :aggregate_failures do
        video_thumb = "https://image.mux.com/abc123/thumbnail.webp"
        video_article = create(:article, published: true, featured: true, with_main_image: false)
        video_article.update_columns(
          main_image: nil,
          social_image: "https://example.com/old-card.png",
          video_thumbnail_url: video_thumb,
        )

        get api_article_path(video_article.id), headers: headers
        native_body = response.body
        expect(response.parsed_body["social_image"]).to include(video_thumb)

        allow(ForemNative).to receive(:available?).and_return(false)
        get api_article_path(video_article.id), headers: headers
        expect(response.body).to eq(native_body)
      end

      it "skips FlareTag.tags_by_id when no article on the page has a configured flare tag", :aggregate_failures do
        stub_flare_tag
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          article.update_column(:cached_tag_list, "ruby, rails")
          allow(FlareTag).to receive(:tags_by_id).and_call_original

          get api_articles_path, headers: headers
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body.first).not_to have_key("flare_tag")
          expect(FlareTag).not_to have_received(:tags_by_id)
        end
      end

      it "falls back to Jbuilder for unmapped ai_disclosure_level enum values", :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          article.update_column(:ai_disclosure_level, 2)

          get api_articles_path, headers: headers
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body.first["ai_disclosure_level"]).to be_nil
        end
      end

      it "falls back to Jbuilder outside UTC time zones without calling the native serializer",
         :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("America/New_York")

        Time.use_zone("America/New_York") do
          allow(ForemNative).to receive(:serialize_api_articles_json).and_call_original

          get api_articles_path, headers: headers
          expect(response).to have_http_status(:ok)
          expect(ForemNative).not_to have_received(:serialize_api_articles_json)
        end
      end
    end
  end

  describe "GET /api/articles/:id" do
    it "returns CORS headers" do
      origin = "http://example.com"
      get api_article_path(article.id), headers: headers.merge({ origin: origin })

      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "has correct keys in the response" do
      stub_flare_tag
      article.update_columns(organization_id: organization.id)
      get api_article_path(article.id), headers: headers

      show_keys = %w[
        type_of id title description cover_image readable_publish_date social_image
        tag_list tags slug path url canonical_url comments_count public_reactions_count positive_reactions_count
        collection_id created_at edited_at crossposted_at published_at last_comment_at
        published_timestamp body_html body_markdown user organization flare_tag reading_time_minutes
        language subforem_id ai_disclosure_level ai_disclosure_label
      ]

      expect(response.parsed_body.keys).to match_array show_keys
    end

    it "returns proper article with tag fields and edge caching surrogate key", :aggregate_failures do
      get api_article_path(article.id), headers: headers

      expect(response.parsed_body["tag_list"]).to be_a String
      expect(response.parsed_body["tags"]).to be_a Array
      expect(response.parsed_body).to include(
        "title" => article.title,
        "body_markdown" => article.body_markdown,
        "tags" => article.decorate.cached_tag_list_array,
      )
      expect(response.headers["surrogate-key"].split.to_set).to eq([article.record_key].to_set)
    end

    it "returns all the relevant datetimes" do
      article.update_columns(
        edited_at: 1.minute.from_now, crossposted_at: 2.minutes.ago, last_comment_at: 30.seconds.ago,
      )
      get api_article_path(article.id), headers: headers
      expect(response.parsed_body).to include(
        "created_at" => article.created_at.utc.iso8601,
        "edited_at" => article.edited_at.utc.iso8601,
        "crossposted_at" => article.crossposted_at.utc.iso8601,
        "published_at" => article.published_at.utc.iso8601,
        "last_comment_at" => article.last_comment_at.utc.iso8601,
      )
    end

    it "fails with an unpublished article" do
      article.update_columns(published: false, published_at: nil)
      get api_article_path(article.id), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "fails with an unknown article ID" do
      get api_article_path("9999"), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "matches the Jbuilder fallback bit-for-bit on V1 show including headers", :aggregate_failures do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_results = []
        allow(ForemNative).to receive(:serialize_api_article_show_json).and_wrap_original do |original, *args|
          original.call(*args).tap { |result| native_results << result }
        end

        stub_flare_tag
        org = create(:organization)
        article.user.profile.update_column(:website_url, "  https://example.com/dev  ")
        article.update!(organization: org, ai_disclosure_level: :fully_autonomous, crossposted_at: 1.day.ago)

        get api_article_path(article.id), headers: headers
        expect(response).to have_http_status(:ok)
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)
        native_body = response.body
        native_media_type = response.media_type
        native_keys = response.headers["surrogate-key"].split.to_set
        native_cache = response.headers["Cache-Control"]

        allow(ForemNative).to receive(:available?).and_return(false)
        get api_article_path(article.id), headers: headers
        expect(response.media_type).to eq(native_media_type)
        expect(response.body).to eq(native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
        expect(response.headers["Cache-Control"]).to eq(native_cache)
      end
    end
  end

  describe "GET /api/articles/:username/:slug" do
    it "returns CORS headers" do
      origin = "http://example.com"
      get "/api/articles/#{article.username}/#{article.slug}", headers: headers.merge({ origin: origin })
      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "returns proper article with tag fields and edge caching surrogate key", :aggregate_failures do
      get "/api/articles/#{article.username}/#{article.slug}", headers: headers

      expect(response.parsed_body["tags"]).to eq(article.tag_list)
      expect(response.parsed_body["tag_list"]).to eq(article.tags[0].name)
      expect(response.parsed_body).to include(
        "title" => article.title,
        "body_markdown" => article.body_markdown,
        "tags" => article.decorate.cached_tag_list_array,
      )
      expect(response.headers["surrogate-key"].split.to_set).to eq([article.record_key].to_set)
    end

    it "returns all the relevant datetimes" do
      article.update_columns(
        edited_at: 1.minute.from_now, crossposted_at: 2.minutes.ago, last_comment_at: 30.seconds.ago,
      )
      get "/api/articles/#{article.username}/#{article.slug}", headers: headers
      expect(response.parsed_body).to include(
        "created_at" => article.created_at.utc.iso8601,
        "edited_at" => article.edited_at.utc.iso8601,
        "crossposted_at" => article.crossposted_at.utc.iso8601,
        "published_at" => article.published_at.utc.iso8601,
        "last_comment_at" => article.last_comment_at.utc.iso8601,
      )
    end

    it "fails with an unpublished article" do
      article.update_columns(published: false, published_at: nil)
      get "/api/articles/#{article.username}/#{article.slug}", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "fails with an unknown article path" do
      get "/api/articles/chrisevans/#{article.slug}", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "matches the Jbuilder fallback bit-for-bit on V1 show_by_slug including headers", :aggregate_failures do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_results = []
        allow(ForemNative).to receive(:serialize_api_article_show_json).and_wrap_original do |original, *args|
          original.call(*args).tap { |result| native_results << result }
        end

        get "/api/articles/#{article.username}/#{article.slug}", headers: headers
        expect(response).to have_http_status(:ok)
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)
        native_body = response.body
        native_media_type = response.media_type
        native_keys = response.headers["surrogate-key"].split.to_set

        allow(ForemNative).to receive(:available?).and_return(false)
        get "/api/articles/#{article.username}/#{article.slug}", headers: headers
        expect(response.media_type).to eq(native_media_type)
        expect(response.body).to eq(native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
      end
    end
  end

  describe "GET /api/articles/me(/:status)" do
    context "when request is unauthenticated" do
      # Regression test for https://github.com/forem/forem/issues/23675
      # A 401 from an unauthenticated request must never be cached by Fastly or any
      # intermediate proxy. Without no-store, the Fastly edge can serve a cached 401 to
      # subsequent api-key-authenticated requests that share the same X-Loggedin cache bucket.
      it "returns unauthorized and sets no-store cache headers on the 401 response", :aggregate_failures do
        get "/api/articles/me", headers: { "Accept" => "application/vnd.forem.api-v1+json" }
        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end
    end

    context "when request is authenticated" do
      let(:user) { api_secret.user }

      it "returns proper response specification" do
        get "/api/articles/me", headers: auth_headers
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "returns success when requesting published articles with public token" do
        get "/api/articles/me/published", headers: auth_headers
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "return only user's articles including markdown" do
        create(:article, user: user)
        create(:article)
        get "/api/articles/me", headers: auth_headers
        expect(response.parsed_body.length).to eq(1)
        expect(response.parsed_body[0]["body_markdown"]).not_to be_nil
      end

      it "matches the Jbuilder fallback bit-for-bit on V1 /me/all including headers", :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_results = []
          allow(ForemNative).to receive(:serialize_api_articles_me_json).and_wrap_original do |original, *args|
            original.call(*args).tap { |result| native_results << result }
          end

          create(:article, user: user, organization: organization)
          create(:article, user: user, published: false)
          create(:article)

          get "/api/articles/me/all", headers: auth_headers
          expect(response).to have_http_status(:ok)
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)
          native_body = response.body
          native_media_type = response.media_type
          native_cache = response.headers["Cache-Control"]

          allow(ForemNative).to receive(:available?).and_return(false)
          get "/api/articles/me/all", headers: auth_headers
          expect(response.media_type).to eq(native_media_type)
          expect(response.body).to eq(native_body)
          expect(response.headers["Cache-Control"]).to eq(native_cache)
        end
      end

      it "falls back to Jbuilder on /me when use_standard_json_time_format is false", :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")
        allow(ActiveSupport::JSON::Encoding).to receive(:use_standard_json_time_format).and_return(false)

        Time.use_zone("UTC") do
          create(:article, user: user)
          allow(ForemNative).to receive(:serialize_api_articles_me_json).and_call_original

          get "/api/articles/me", headers: auth_headers
          expect(response).to have_http_status(:ok)
          expect(ForemNative).not_to have_received(:serialize_api_articles_me_json)
        end
      end

      it "supports pagination" do
        create_list(:article, 3, user: user)
        get "/api/articles/me", headers: auth_headers, params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "has correct keys in the response" do
        stub_flare_tag
        article = create(:article, user: user, tags: "discuss")
        article.update_columns(organization_id: organization.id)

        get "/api/articles/me", headers: auth_headers

        keys = %w[
          type_of id title description published published_at slug path url
          comments_count public_reactions_count page_views_count
          published_timestamp body_markdown positive_reactions_count cover_image
          tag_list canonical_url reading_time_minutes user organization flare_tag
        ]

        expect(response.parsed_body.first.keys).to match_array(keys)
      end

      it "filters published and unpublished articles by endpoint", :aggregate_failures do
        create(:article, published: false, published_at: nil, user: user)

        get "/api/articles/me", headers: auth_headers
        expect(response.parsed_body.length).to eq(0)

        get "/api/articles/me/published", headers: auth_headers
        expect(response.parsed_body.length).to eq(0)

        get "/api/articles/me/unpublished", headers: auth_headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "orders unpublished articles by reverse order when asking for unpublished articles" do
        older = create(:article, published: false, published_at: nil, user: user)
        newer = nil
        Timecop.travel(1.day.from_now) do
          newer = create(:article, published: false, published_at: nil, user: user)
        end
        get "/api/articles/me/unpublished", headers: auth_headers
        expected_order = response.parsed_body.pluck("id")
        expect(expected_order).to eq([newer.id, older.id])
      end

      it "puts unpublished articles at the top when asking for all articles" do
        create(:article, user: user)
        create(:article, published: false, published_at: nil, user: user)
        get "/api/articles/me/all", headers: auth_headers
        expected_order = response.parsed_body.pluck("published")
        expect(expected_order).to eq([false, true])
      end

      it "correctly returns reading time in minutes" do
        create(:article, user: user)

        get "/api/articles/me", headers: auth_headers
        expect(response.parsed_body.first["reading_time_minutes"]).to eq(article.reading_time)
      end
    end
  end

  describe "POST /api/articles" do
    # As written, it's envisioned that the subject and these "let" statements create a valid
    # authentication and authorization.
    subject(:the_response) do
      # This looks a bit funny, I want to issue the request but test the response.  The "post"
      # method does not return a "response" object.
      post api_articles_path, params: { article: params }.to_json, headers: post_headers
      response
    end

    let(:user) { api_secret.user }
    let(:post_headers) do
      { "api-key" => api_secret.secret, "Accept" => "application/vnd.forem.api-v1+json",
        "content-type" => "application/json" }
    end
    let(:params) { {} }

    context "when user suspended" do
      before { user.add_role(:suspended) }

      it { is_expected.to have_http_status(:unauthorized) }
    end

    context "when no api key provided" do
      let(:post_headers) { { "Accept" => "application/vnd.forem.api-v1+json", "content-type" => "application/json" } }

      it { is_expected.to have_http_status(:unauthorized) }
    end

    context "when given invalid api key" do
      let(:post_headers) do
        { "api-key" => "no you're never gonna get it", "Accept" => "application/vnd.forem.api-v1+json",
          "content-type" => "application/json" }
      end

      it { is_expected.to have_http_status(:unauthorized) }
    end

    context "when security comparision fails" do
      before { allow(ActiveSupport::SecurityUtils).to receive(:secure_compare).and_return(false) }

      it { is_expected.to have_http_status(:unauthorized) }
    end

    context "when only admins can post to site" do
      # [@jeremyf] Part of me loaths the idea of writing this specific policy implementation.
      #            Another option is to do some "allow_any_instance_of" antics.  For now, this is
      #            the concession, but as we move through further policy changes, I'm uncertain if
      #            we want our requests to bombard the nuances of policy.
      before { allow(ArticlePolicy).to receive(:limit_post_creation_to_admins?).and_return(true) }

      it { is_expected.to have_http_status(:unauthorized) }
    end

    describe "when authorized" do
      let(:default_params) { { body_markdown: "", main_image: "" } }
      let(:tomorrow) { Date.tomorrow }
      let(:formatted_date) { tomorrow.strftime("%Y-%m-%d") }

      def post_article(**params)
        params = default_params.merge params
        post api_articles_path, params: { article: params }.to_json, headers: post_headers
      end

      it "returns a 429 status code if the rate limit is reached" do
        rate_limit_checker = instance_double(RateLimitChecker)
        retry_after_val = Settings::RateLimit.published_article_creation_window_seconds
        rate_limit_error = RateLimitChecker::LimitReached.new(retry_after_val)
        allow(RateLimitChecker).to receive(:new).and_return(rate_limit_checker)
        allow(rate_limit_checker).to receive(:check_limit!).and_raise(rate_limit_error)

        post_article

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["retry-after"]).to eq(retry_after_val)
      end

      it "fails if no params are given" do
        post_article
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "fails if missing required params" do
        tags = %w[meta discussion]
        post_article(body_markdown: "Yo ho ho", tags: tags)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "fails if article contains tags with non-alphanumeric characters" do
        tags = %w[#discuss .help]
        post_article(title: "Test Article Title", tags: tags)
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "fails if params are not a Hash" do
        # Not using the nifty post_article helper method because it expects a Hash
        string_params = "this_string_is_definitely_not_a_hash"
        post api_articles_path, params: { article: string_params }.to_json, headers: post_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "fails if params are unwrapped" do
        post api_articles_path, params: { body_markdown: "Body", title: "Title" }.to_json, headers: post_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "creates an article belonging to the user" do
        post_article(title: Faker::Book.title)
        expect(response).to have_http_status(:created)
        expect(Article.find(response.parsed_body["id"]).user).to eq(user)
      end

      it "records that the article was created with an API key, whatever the client sends" do
        post_article(title: Faker::Book.title, created_via: "web")
        expect(response).to have_http_status(:created)
        expect(Article.find(response.parsed_body["id"])).to be_created_via_api
      end

      it "records that the article was created with a delegated token" do
        identity = Identity.create!(user: user, provider: Authentication::Providers.available.first.to_s, uid: "sub-1")
        verifier = instance_double(DelegatedAccess::Verifier)
        allow(verifier).to receive(:verify).with("token")
          .and_return(DelegatedAccess::Verifier::Claims.new(subject: identity.uid, owner_id: user.id))
        config = ActiveSupport::OrderedOptions.new.merge!(
          enabled: true, identity_provider: identity.provider, verifier: verifier,
        )
        allow(Rails.application.config.x).to receive(:delegated_access).and_return(config)

        post api_articles_path, params: { article: default_params.merge(title: "Hi") }.to_json,
                                headers: post_headers.except("api-key").merge("Authorization" => "Bearer token")

        expect(response).to have_http_status(:created)
        expect(Article.find(response.parsed_body["id"])).to be_created_via_delegated_access
      end

      it "creates an unpublished article by default" do
        post_article(title: Faker::Book.title)
        expect(response).to have_http_status(:created)
        expect(Article.find(response.parsed_body["id"]).published).to be(false)
      end

      it "returns the location of the article" do
        post_article(title: Faker::Book.title)
        expect(response).to have_http_status(:created)
        expect(response.location).not_to be_blank
      end

      it "creates an article with only a title" do
        title = Faker::Book.title
        expect do
          post_article(title: title)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).title).to eq(title)
      end

      it "creates a published article" do
        title = Faker::Book.title
        expect do
          post_article(title: title, published: true)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).published).to be(true)
      end

      it "creates an article with a title and the markdown body" do
        body_markdown = "Yo ho ho"
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: body_markdown,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).body_markdown).to eq(body_markdown)
      end

      it "creates an article with a title, body and a list of tags" do
        tags = %w[meta discussion]
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "Yo ho ho",
            tags: tags,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).cached_tag_list).to eq(tags.join(", "))
      end

      it "creates an unpublished article with the front matter in the body" do
        body_markdown = file_fixture("article_unpublished.txt").read
        expect do
          post_article(body_markdown: body_markdown)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        article = Article.find(response.parsed_body["id"])
        expect(article.title).to eq("Sample Article")
        expect(article.published).to be(false)
      end

      it "creates published article with the front matter in the body" do
        body_markdown = file_fixture("article_published.txt").read
        expect do
          post_article(body_markdown: body_markdown)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        article = Article.find(response.parsed_body["id"])
        expect(article.title).to eq("Sample Article")
        expect(article.published).to be(true)
      end

      it "creates an article within a series" do
        series = "a series"
        post_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
          series: series,
        )
        expect(response).to have_http_status(:created)
        article = Article.find(response.parsed_body["id"])
        expect(article.collection).to eq(Collection.find_by(slug: series))
        expect(article.collection.user).to eq(user)
      end

      it "creates an article belonging to a subforem" do
        create(:subforem)
        second_subforem = create(:subforem, domain: "other-domain.com")
        post_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
          subforem_id: second_subforem.id,
        )
        expect(response).to have_http_status(:created)
        article = Article.find(response.parsed_body["id"])
        expect(article.subforem).to eq(second_subforem)
      end

      it "creates article within a series using the front matter" do
        body_markdown = file_fixture("article_published_series.txt").read
        expect do
          post_article(body_markdown: body_markdown)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        article = Article.find(response.parsed_body["id"])
        expect(article.collection).to eq(Collection.find_by(slug: "a series"))
        expect(article.collection.user).to eq(user)
      end

      it "creates an article on behalf of an organization" do
        organization = create(:organization)
        create(:organization_membership, user: user, organization: organization)
        expect do
          post_article(
            title: Faker::Book.title,
            organization_id: organization.id,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).organization).to eq(organization)
      end

      it "creates an article with a main/cover image" do
        image_url = "https://dummyimage.com/100x100"
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "Yo ho ho",
            main_image: image_url,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).main_image).to eq(image_url)
      end

      it "creates an article with a main/cover image in the front matter" do
        image_url = "https://dummyimage.com/100x100"
        body_markdown = file_fixture("article_published_cover_image.txt").read
        expect do
          post_article(body_markdown: body_markdown)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).main_image).to eq(image_url)
      end

      it "creates an article with a canonical url" do
        canonical_url = "https://example.com/"
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "Yo ho ho",
            canonical_url: canonical_url,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).canonical_url).to eq(canonical_url)
      end

      it "creates an article with a canonical url in the front matter" do
        canonical_url = "https://example.com/"
        body_markdown = file_fixture("article_published_canonical_url.txt").read
        expect do
          post_article(body_markdown: body_markdown)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).canonical_url).to eq(canonical_url)
      end

      it "creates an article with the given description" do
        description = "this is a very interesting article"
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "Yo ho ho",
            description: description,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).description).to eq(description)
      end

      it "creates an article with description in the front matter" do
        description = "this is a very interesting article"
        body_markdown = file_fixture("article_published_canonical_url.txt").read
        expect do
          post_article(
            body_markdown: body_markdown,
            description: description,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).description).not_to eq(description)
      end

      it "creates an article with a part of the body as a description" do
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "yoooo" * 100,
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        expect(Article.find(response.parsed_body["id"]).description).to eq("#{'yoooo' * 20}y...")
      end

      it "creates an articles with published_at in the future" do
        formatted_published_at = "#{formatted_date} 18:00 MSK"
        published_at = DateTime.parse(formatted_published_at)
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "yoooo" * 100,
            published_at: formatted_published_at,
          )
        end.to change(Article, :count).by(1)
        created_article = Article.find(response.parsed_body["id"])
        expect(created_article.published_at).to be_present
        expect(created_article.published_at).to be_within(1.minute).of(published_at)
      end

      it "creates an article when publushed_at in the future without time is passed" do
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "yoooo" * 100,
            published_at: formatted_date,
          )
        end.to change(Article, :count).by(1)
        created_article = Article.find(response.parsed_body["id"])
        expect(created_article.published_at.strftime("%Y-%m-%d")).to eq(formatted_date)
      end

      it "does not raise an error if article params are missing" do
        expect do
          post api_articles_path, params: {}.to_json, headers: post_headers
        end.not_to raise_error
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "fails with a nil body markdown" do
        post_article(title: Faker::Book.title, body_markdown: nil)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "allows video_source_url if youtube.com is passed" do
        user.update_column(:created_at, 1.year.ago)
        video_source_url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        post_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
          video_source_url: video_source_url,
        )
        expect(Article.last.video_source_url).to eq(video_source_url)
      end

      it "does not allow video_source_url if not youtube.com" do
        user.update_column(:created_at, 1.year.ago)
        video_source_url = "https://www.vimeo.com/watch?v=dQw4w9WgXcQ"
        post_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
          video_source_url: video_source_url,
        )
        expect(Article.find(response.parsed_body["id"]).video_source_url).to be_nil
      end
    end
  end

  describe "PUT /api/articles/:id" do
    let(:user) { api_secret.user }
    let(:article)       { create(:article, user: user, published: false, published_at: nil) }
    let(:path)          { api_article_path(article.id) }
    let(:organization) { create(:organization) }
    let(:tomorrow) { Date.tomorrow }
    let(:formatted_future_time) { "#{tomorrow.strftime('%Y-%m-%d')} 18:00 UTC" }

    describe "when unauthorized" do
      it "fails with no api key" do
        put path, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end

      it "fails with the wrong api key" do
        put path, headers: headers.merge({ "api-key" => "foobar" })
        expect(response).to have_http_status(:unauthorized)
      end

      it "fails with a failing secure compare" do
        allow(ActiveSupport::SecurityUtils)
          .to receive(:secure_compare).and_return(false)
        put path, headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    describe "when authorized" do
      it "returns a 429 status code if the rate limit is reached" do
        rate_limit_checker = instance_double(RateLimitChecker)
        retry_after_val = RateLimitChecker::ACTION_LIMITERS.dig(:article_update, :retry_after)
        rate_limit_error = RateLimitChecker::LimitReached.new(retry_after_val)
        allow(RateLimitChecker).to receive(:new).and_return(rate_limit_checker)
        allow(rate_limit_checker).to receive(:check_limit!).and_raise(rate_limit_error)

        put_article(title: Faker::Book.title, body_markdown: "foobar")

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["retry-after"]).to eq(retry_after_val)
      end

      it "returns not found if the article does not belong to the user" do
        article = create(:article, user: create(:user))
        params = { article: { title: "foobar" } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(response).to have_http_status(:not_found)
      end

      it "lets a super admin update an article belonging to another user" do
        user.add_role(:super_admin)
        article = create(:article, user: create(:user))
        params = { article: { title: "foobar" } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(response).to have_http_status(:ok)
      end

      it "lets a super admin update an article's clickbait_score" do
        user.add_role(:super_admin)
        article = create(:article, user: create(:user))
        params = { article: { title: "foobar", clickbait_score: 0.3 } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(article.reload.clickbait_score).to eq(0.3)
      end

      it "does not update clickbait_score for non super-admins" do
        article = create(:article, user: create(:user))
        params = { article: { title: "foobar", clickbait_score: 0.3 } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(article.reload.clickbait_score).not_to eq(0.3)
      end

      it "lets a super admin update an article's compellingness_score" do
        user.add_role(:super_admin)
        article = create(:article, user: create(:user))
        params = { article: { title: "foobar", compellingness_score: 0.3 } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(article.reload.compellingness_score).to eq(0.3)
      end

      it "does not update compellingness_score for non super-admins" do
        article = create(:article, user: create(:user))
        params = { article: { title: "foobar", compellingness_score: 0.3 } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(article.reload.compellingness_score).not_to eq(0.3)
      end

      it "does not update title if only given a title because the article has a front matter" do
        put_article(title: Faker::Book.title)
        expect(response).to have_http_status(:ok)
        expect(article.reload.title).to eq(article.title)
        expect(response.parsed_body["title"]).to eq(article.title)
      end

      it "updates the title and the body if given a title and a body" do
        title = Faker::Book.title
        body_markdown = "foobar"
        put_article(title: title, body_markdown: body_markdown)
        expect(response).to have_http_status(:ok)
        expect(article.reload.title).to eq(title)
        expect(article.body_markdown).to eq(body_markdown)
      end

      it "updates the main_image to be empty if given an empty cover_image" do
        image = Faker::Avatar.image
        article.update(main_image: image)
        expect(article.main_image).to eq(image)

        body_markdown = file_fixture("article_published_empty_cover_image.txt").read
        put_article(
          title: Faker::Book.title,
          body_markdown: body_markdown,
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.main_image).to be_nil
      end

      it "updates the main_image to be empty if given a different cover_image" do
        image = Faker::Avatar.image
        article.update(main_image: image)
        expect(article.main_image).to eq(image)

        body_markdown = file_fixture("article_published_cover_image.txt").read
        put_article(
          title: Faker::Book.title,
          body_markdown: body_markdown,
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.main_image).to eq("https://dummyimage.com/100x100")
      end

      it "removes video_source_url when given an empty string" do
        article.update!(video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        expect(article.reload.video).to be_present

        put_article(video_source_url: "")
        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.video_source_url).to be_nil
        expect(article.video).to be_nil
      end

      it "removes video_source_url when given nil" do
        article.update!(video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        expect(article.reload.video).to be_present

        put_article(video_source_url: nil)
        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.video_source_url).to be_nil
        expect(article.video).to be_nil
      end

      it "does not touch video_source_url when the key is absent" do
        article.update!(video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        put_article(title: "New title")
        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.video_source_url).to eq("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        expect(article.video).to be_present
      end

      it "updates the tags" do
        expect do
          put_article(
            body_markdown: "something else here",
            tags: %w[meta discussion],
          )
          article.reload
        end.to change(article, :body_markdown) && change(article, :cached_tag_list)
      end

      it "does not update the tags if not included in the request" do
        article.update_column(:cached_tag_list, "meta, discussion")
        expect do
          put_article(
            body_markdown: "something here",
          )
          article.reload
        end.not_to change(article, :cached_tag_list)
      end

      it "does update the tags if empty string is provided" do
        article.update_column(:cached_tag_list, "meta, discussion")
        expect do
          put_article(
            body_markdown: "something here",
            tags: %w[],
          )
          article.reload
        end.to change(article, :cached_tag_list)
      end

      it "assigns the article to a new series belonging to the user" do
        expect do
          put_article(
            title: Faker::Book.title,
            body_markdown: "Yo ho ho",
            series: "a series",
          )
        end.to change(Collection, :count).by(1)
        expect(response).to have_http_status(:ok)
        expect(article.reload.collection).not_to be_nil
      end

      it "assigns the article to an existing series belonging to the user" do
        collection = create(:collection, user: user)
        expect do
          put_article(
            title: Faker::Book.title,
            body_markdown: "Yo ho ho",
            series: collection.slug,
          )
        end.not_to change(Collection, :count)
        expect(response).to have_http_status(:ok)
        expect(article.reload.collection).to eq(collection)
      end

      it "does not remove the article from a series" do
        collection = create(:collection, user: user)
        body_markdown = "Yo ho ho"
        article.update!(body_markdown: body_markdown, collection: collection)
        expect(article.collection).not_to be_nil

        put_article(
          title: Faker::Book.title,
          body_markdown: body_markdown,
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.collection).to eq(collection)
      end

      it "removes the article from a series if asked explicitly" do
        body_markdown = "Yo ho ho"

        article.update!(body_markdown: body_markdown, collection: create(:collection, user: user))
        expect(article.collection).not_to be_nil

        put_article(
          title: Faker::Book.title,
          body_markdown: body_markdown,
          series: nil, # nil will assign the article to no collections
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.collection).to be_nil
      end

      it "assigns the article to a series belonging to the article's owner, not the admin" do
        user.add_role(:super_admin)
        article = create(:article, user: create(:user))
        params = { article: { title: Faker::Book.title,
                              body_markdown: "Yo ho ho",
                              series: "a series" } }
        expect do
          put "/api/articles/#{article.id}", params: params.to_json, headers: auth_headers
          expect(response).to have_http_status(:ok)
        end.to change(Collection, :count).by(1)
        expect(article.reload.collection.user).to eq(article.user)
      end

      it "publishes an article" do
        expect(article.published).to be(false)
        put_article(body_markdown: "Yo ho ho", published: true)
        expect(response).to have_http_status(:ok)
        expect(article.reload.published).to be(true)
      end

      it "does not update the editing time when updated before publication" do
        article.update_columns(edited_at: nil)
        expect(article.published).to be(false)
        put_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.edited_at).to be_nil
      end

      it "updates the editing time when updated after publication" do
        article.update_columns(published: true)
        put_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.edited_at).not_to be_nil
      end

      it "does not update the editing time before publication if changed by an admin" do
        article.update_columns(edited_at: nil)
        expect(article.published).to be(false)
        user.add_role(:super_admin)
        article = create(:article, user: create(:user))
        params = { article: { title: Faker::Book.title,
                              body_markdown: "Yo ho ho" } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(article.reload.edited_at).to be_nil
      end

      it "does not update the editing time after publication if changed by an admin" do
        user.add_role(:super_admin)
        new_article = create(:article, user: create(:user))
        params = { article: { title: Faker::Book.title } }.to_json
        expect do
          put "/api/articles/#{new_article.id}", params: params, headers: auth_headers
          article.reload
        end.not_to change(article, :edited_at)
      end

      it "updates the editing time when updated after publication if the owner is an admin" do
        user.add_role(:super_admin)
        article.update_columns(edited_at: nil, published: true)
        put_article(
          title: Faker::Book.title,
          body_markdown: "Yo ho ho",
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.edited_at).not_to be_nil
      end

      it "updates a description" do
        description = "this is a very interesting article"
        put_article(
          body_markdown: "Yo ho ho bsddsdsobo",
          description: description,
        )
        expect(response).to have_http_status(:ok)
        expect(article.reload.description).to eq(description)
      end

      it "assigns the article to the organization" do
        expect(article.organization).to be_nil
        create(:organization_membership, user: user, organization: organization)
        put_article(organization_id: organization.id)
        expect(response).to have_http_status(:ok)
        expect(article.reload.organization).to eq(organization)
      end

      it "updates published_at draft => scheduled" do
        put_article(published_at: formatted_future_time, published: true)
        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.published_at > Time.current).to be true
      end

      it "updates published_at sheduled => scheduled" do
        article.update_columns(published_at: 2.days.from_now, published: true)
        future_time = DateTime.parse(formatted_future_time)
        put_article(published_at: formatted_future_time)
        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.published_at).to be_within(1.minute).of(future_time)
      end

      it "doesn't allow to update published_at of a scheduled article to a past date" do
        future = 2.days.from_now
        article.update_columns(published_at: future, published: true)
        put_article(published_at: "2020-02-02 19:00 UTC")
        expect(response).to have_http_status(:unprocessable_entity)
        article.reload
        expect(article.published_at).to be_within(1.minute).of(future)
      end

      # published_at is immutable after publishing
      it "doesn't update published_at for a published article (but doesn't raise an error)" do
        time = 1.day.ago
        article.update_columns(published_at: time, published: true)
        put_article(published_at: formatted_future_time)
        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.published_at).to be_within(1.minute).of(time)
      end

      it "fails if params are not a Hash" do
        # Not using the nifty put_article helper method because it expects a Hash
        string_params = "this_string_is_definitely_not_a_hash"
        put path, params: { article: string_params }.to_json, headers: auth_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "fails when article is not saved" do
        put_article(title: nil, body_markdown: nil)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "does not update the label because not admin" do
        expect do
          put_article(
            body_markdown: "something else here",
            labels: %w[meta discussion],
          )
          article.reload
        end.not_to change(article, :cached_label_list)
      end
    end

    describe "when authorized as super_admin" do
      before { user.add_role(:super_admin) }

      it "creates an audit log when updating another user's article" do
        Audit::Subscribe.listen listener
        other_article = create(:article, user: create(:user))

        put "/api/articles/#{other_article.id}", params: { article: { body_markdown: "New body" } }.to_json,
                                                 headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(AuditLog.last.data).to include("action" => "api_article_update", "article_id" => other_article.id)
      ensure
        Audit::Subscribe.forget listener
      end

      it "updates the labels" do
        expect do
          put_article(
            body_markdown: "something else here",
            labels: %w[meta discussion],
          )
          article.reload
        end.to change(article, :body_markdown) && change(article, :cached_label_list)
      end

      it "updates the labels when given a string" do
        expect do
          put_article(
            body_markdown: "something else here",
            labels: "meta, discussion",
          )
          article.reload
        end.to change(article, :body_markdown) && change(article, :cached_label_list)
      end

      it "does not update the labels if not included in the request" do
        article.update_column(:cached_label_list, %w[meta discussion])
        expect do
          put_article(
            body_markdown: "something here",
          )
          article.reload
        end.not_to change(article, :cached_label_list)
      end

      it "does update the labels if empty string is provided" do
        article.update_column(:cached_label_list, %w[meta discussion])
        expect do
          put_article(
            body_markdown: "something here",
            labels: %w[],
          )
          article.reload
        end.to change(article, :cached_label_list)
      end
    end
  end

  describe "PUT /api/articles/:id when the editor is not the author", :aggregate_failures do
    let(:user) { api_secret.user }
    let(:path) { api_article_path(article.id) }
    let(:author) { create(:user) }
    let(:article) do
      create(:article, user: author, organization: organization, published: false, published_at: nil)
    end
    let(:new_body) { "An edit made through the API" }

    before do
      create(:organization_membership, user: author, organization: organization, type_of_user: "member")
      Audit::Subscribe.listen listener
    end

    after { Audit::Subscribe.forget listener }

    context "when the user is an admin of the article's organization" do
      before do
        create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
      end

      it "updates the article and keeps the original author" do
        put_article(title: "Edited by an org admin", body_markdown: new_body, user_id: user.id)

        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.title).to eq("Edited by an org admin")
        expect(article.body_markdown).to eq(new_body)
        expect(article.user).to eq(author)
      end

      it "creates an audit log of the update" do
        expect { put_article(title: "Edited by an org admin", body_markdown: new_body) }
          .to change(AuditLog, :count).by(1)

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.user_id).to eq(user.id)
        expect(log.data["action"]).to eq("api_article_update")
        expect(log.data["article_id"]).to eq(article.id)
        expect(log.data["organization_id"]).to eq(organization.id)
        expect(log.data["changed_attributes"]).to include("title", "body_markdown")
        expect(log.data["changed_attributes"]).not_to include("updated_at")
      end

      it "does not move the article to an organization the author does not belong to" do
        other_organization = create(:organization)
        create(:organization_membership, user: user, organization: other_organization, type_of_user: "admin")

        put_article(body_markdown: new_body, organization_id: other_organization.id)

        expect(response).to have_http_status(:ok)
        expect(article.reload.organization).to eq(organization)
      end

      it "does not move the article to an organization the editor does not administer", :aggregate_failures do
        other_organization = create(:organization)
        create(:organization_membership, user: author, organization: other_organization)

        put_article(body_markdown: new_body, organization_id: other_organization.id)

        expect(response).to have_http_status(:ok)
        expect(article.reload.organization).to eq(organization)

        create(:organization_membership, user: user, organization: other_organization, type_of_user: "member")
        put_article(body_markdown: new_body, organization_id: other_organization.id)

        expect(response).to have_http_status(:ok)
        expect(article.reload.organization).to eq(organization)
      end

      it "moves the article when the editor administers the target organization and the author belongs to it" do
        other_organization = create(:organization)
        create(:organization_membership, user: author, organization: other_organization)
        create(:organization_membership, user: user, organization: other_organization, type_of_user: "admin")

        put_article(body_markdown: new_body, organization_id: other_organization.id)

        expect(response).to have_http_status(:ok)
        expect(article.reload.organization).to eq(other_organization)
      end

      it "does not create an audit log when the update fails" do
        expect { put_article(title: nil, body_markdown: nil) }.not_to change(AuditLog, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    context "when the user is an admin of a different organization" do
      before do
        create(:organization_membership, user: user, organization: create(:organization), type_of_user: "admin")
      end

      it "returns not found and does not update the article" do
        expect { put_article(body_markdown: new_body) }.not_to change(AuditLog, :count)

        expect(response).to have_http_status(:not_found)
        expect(article.reload.body_markdown).not_to eq(new_body)
      end
    end

    context "when the user is a regular member of the article's organization" do
      before do
        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
      end

      it "returns not found and does not update the article" do
        expect { put_article(body_markdown: new_body) }.not_to change(AuditLog, :count)

        expect(response).to have_http_status(:not_found)
        expect(article.reload.body_markdown).not_to eq(new_body)
      end
    end

    context "when the user is the author" do
      let(:article) { create(:article, user: user, organization: organization, published: false) }

      it "updates the article without creating an audit log" do
        expect { put_article(body_markdown: new_body) }.not_to change(AuditLog, :count)

        expect(response).to have_http_status(:ok)
        expect(article.reload.body_markdown).to eq(new_body)
      end
    end
  end

  describe "PUT /api/articles/:id/unpublish", :aggregate_failures do
    let(:user) { api_secret.user }
    let(:published_article) { create(:article, published: true) }
    let(:path) { api_article_unpublish_path(published_article.id) }

    before { Audit::Subscribe.listen listener }

    after { Audit::Subscribe.forget listener }

    context "when unauthorized" do
      it "fails with no api key" do
        put path, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end

      it "fails with the wrong api key" do
        put path, headers: headers.merge({ "api-key" => "foobar" })
        expect(response).to have_http_status(:unauthorized)
      end

      it "fails without elevated_user?" do
        put path, headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authorized as moderator" do
      before { user.add_role(:super_moderator) }

      it "unpublishes an article" do
        expect(published_article.published).to be true
        put path, headers: auth_headers
        expect(response).to have_http_status(:no_content)
        expect(published_article.reload.published).to be false
      end
    end

    context "when authorized as super_admin" do
      before { user.add_role(:super_admin) }

      it "unpublishes an article" do
        expect(published_article.published).to be true
        put path, headers: auth_headers
        expect(response).to have_http_status(:no_content)
        expect(published_article.reload.published).to be false
      end

      it "creates an audit log of the action taken" do
        put path, headers: auth_headers

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.data["action"]).to eq("api_article_unpublish")
        expect(log.data["article_id"]).to eq(published_article.id)
        expect(log.user_id).to eq(user.id)
      end
    end
  end

  describe "GET /api/articles/search" do
    include_context "with a featured API article"

    it "returns CORS headers" do
      origin = "http://example.com"
      get "/api/articles/search", headers: { origin: origin }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "sets Fastly Surrogate-Key, 1-hour cache control headers, and flare tag in the response", :aggregate_failures do
      stub_flare_tag
      get "/api/articles/search"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Key"]).to include("articles", article.record_key)
      expect(response.headers["Surrogate-Control"]).to include("max-age=3600")
      response_article = response.parsed_body.first
      expect(response_article["flare_tag"]).to be_present
      expect(response_article["flare_tag"].keys).to eq(%w[name bg_color_hex text_color_hex])
      expect(response_article["flare_tag"]["name"]).to eq("discuss")
    end

    it "matches the Jbuilder fallback bit-for-bit on V1 search (single-hit and multi-hit)", :aggregate_failures do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_results = []
        allow(ForemNative).to receive(:serialize_api_articles_search_json).and_wrap_original do |original, *args|
          original.call(*args).tap { |result| native_results << result }
        end

        article.update_columns(organization_id: organization.id)
        get "/api/articles/search", headers: headers
        expect(response).to have_http_status(:ok)
        expect(native_results.length).to eq(1)
        single_native_body = response.body
        single_native_keys = response.headers["surrogate-key"].split.to_set

        allow(ForemNative).to receive(:available?).and_return(false)
        get "/api/articles/search", headers: headers
        expect(response.body).to eq(single_native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(single_native_keys)

        allow(ForemNative).to receive(:available?).and_return(true)
        # The unfiltered search orders only by hotness_score, so break the default 1000 tie
        # to keep both runs in the same order.
        create(:article, organization: organization, hotness_score: article.hotness_score - 1)
        get "/api/articles/search", headers: headers
        expect(native_results.length).to eq(2)
        multi_native_body = response.body
        multi_native_keys = response.headers["surrogate-key"].split.to_set

        allow(ForemNative).to receive(:available?).and_return(false)
        get "/api/articles/search", headers: headers
        expect(response.body).to eq(multi_native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(multi_native_keys)
      end
    end

    context "when there is one article returned" do
      it "has correct keys in the response" do
        stub_flare_tag
        article.update_columns(organization_id: organization.id)
        get "/api/articles/search"

        index_keys = %w[
          type_of id title description cover_image readable_publish_date social_image
          tag_list tags slug path url canonical_url comments_count public_reactions_count positive_reactions_count
          collection_id created_at edited_at crossposted_at published_at last_comment_at
          published_timestamp user organization flare_tag reading_time_minutes body_markdown
          language subforem_id ai_disclosure_level ai_disclosure_label
        ]

        expect(response.parsed_body.first.keys).to match_array index_keys
      end

      it "runs the full-text search only once and returns body_markdown" do
        article.update_columns(title: "Quuxlefrobnicator")
        create(:article)
        search_queries = []
        callback = lambda do |*, payload|
          search_queries << payload[:sql] if payload[:sql].include?("to_tsquery")
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/api/articles/search", params: { q: "Quuxlefrobnicator" }
        end

        expect(response.parsed_body.pluck("id")).to eq([article.id])
        expect(response.parsed_body.first["body_markdown"]).to eq(article.body_markdown)
        expect(search_queries.size).to eq(1)
      end
    end

    context "when there are no articles returned" do
      it "returns an empty array after a single full-text search" do
        search_queries = []
        callback = lambda do |*, payload|
          search_queries << payload[:sql] if payload[:sql].include?("to_tsquery")
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/api/articles/search", params: { q: "zzznomatchzzz" }
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])
        expect(search_queries.size).to eq(1)
      end
    end

    context "when there is more than one article returned" do
      it "has correct keys in the response" do
        stub_flare_tag
        new_article = create(:article, tags: "discuss")
        article.update_columns(organization_id: organization.id)
        new_article.update_columns(organization_id: organization.id)

        get "/api/articles/search"

        keys = %w[
          type_of id title description cover_image readable_publish_date social_image
          tag_list tags slug path url canonical_url comments_count public_reactions_count positive_reactions_count
          collection_id created_at edited_at crossposted_at published_at last_comment_at
          published_timestamp user organization flare_tag reading_time_minutes language subforem_id
          ai_disclosure_level ai_disclosure_label
        ]

        expect(response.parsed_body.first.keys).to match_array keys
      end

      it "does not run a separate COUNT query" do
        create(:article)

        count_queries = []
        callback = lambda do |*, payload|
          count_queries << payload[:sql] if payload[:sql].include?("subquery_for_count")
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/api/articles/search"
        end

        expect(response.parsed_body.length).to eq(2)
        expect(count_queries).to be_empty
      end
    end

    it "supports pagination" do
      create_list(:article, 2)
      get "/api/articles/search", params: { page: 1, per_page: 2 }
      expect(response.parsed_body.length).to eq(2)
      get "/api/articles/search", params: { page: 2, per_page: 2 }
      expect(response.parsed_body.length).to eq(1)
    end

    it "rejects requests with page greater than 1000 without an API key" do
      get "/api/articles/search", params: { page: 1001 }, headers: headers
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]).to eq("Page depth limited to 1000 without an API key")
    end

    it "allows requests with page greater than 1000 with a valid API key" do
      get "/api/articles/search", params: { page: 1001 }, headers: auth_headers
      expect(response).to have_http_status(:ok)
    end

    it "rejects requests whose pagination offset exceeds 30000 without an API key", :aggregate_failures do
      get "/api/articles/search", params: { page: 32, per_page: 1000 }, headers: headers
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]).to eq("Pagination offset limited to 30000 without an API key")
      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end

    it "allows requests whose pagination offset exceeds 30000 with a valid API key" do
      get "/api/articles/search", params: { page: 32, per_page: 1000 }, headers: auth_headers
      expect(response).to have_http_status(:ok)
    end

    context "with regression tests" do
      it "works if both the social image and the main image are missing" do
        article.update_columns(social_image: nil, main_image: nil)

        get "/api/articles/search"
        expect(response).to have_http_status(:ok)
      end

      it "respects API_PER_PAGE_MAX limit set in ENV variable" do
        allow(ApplicationConfig).to receive(:[]).and_return(nil)
        allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
        allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

        create_list(:article, 3, tags: "discuss", public_reactions_count: 1, score: 1, published: true, featured: true)
        get "/api/articles/search", params: { per_page: 10 }
        expect(response.parsed_body.count).to eq(2)
      end
    end
  end

  describe "GET /api/articles/semantic_search" do
    let(:query_embedding) { [1.0] + Array.new(767, 0.0) }
    let(:embedded_article) do
      create(:article, published: true).tap do |record|
        record.update_column(:semantic_embedding, Array.new(768, 0.1))
      end
    end

    before do
      allow(Ai::Embedding).to receive(:new).and_wrap_original do |constructor, **options|
        constructor.call(**options).tap do |embedding|
          allow(embedding).to receive(:call).and_return(query_embedding)
        end
      end
    end

    it "requires api-key" do
      get "/api/articles/semantic_search", headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "requires q parameter" do
      get "/api/articles/semantic_search", headers: auth_headers
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to eq("q parameter is required")
    end

    it "returns semantically matching articles with distance and similarity metrics" do
      embedded_article
      get "/api/articles/semantic_search", params: { q: "testing query" }, headers: auth_headers
      expect(response).to be_successful
      json = response.parsed_body
      expect(json.length).to eq(1)
      expect(json[0]["id"]).to eq(embedded_article.id)
      expect(json[0]).to have_key("distance")
      expect(json[0]).to have_key("similarity")
    end

    it "returns keyword-matching articles even if they have no semantic embedding" do
      keyword_article = create(:article, title: "An amazing fable of anthropic fable", published: true)
      # Ensure it matches the index minimum score check if necessary
      keyword_article.update_column(:score, 100)
      keyword_article.update_column(:semantic_embedding, nil)

      # The search query has "fable" which matches keyword_article
      get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
      expect(response).to be_successful
      json = response.parsed_body

      # The keyword match should be present
      matching_item = json.detect { |item| item["id"] == keyword_article.id }
      expect(matching_item).to be_present
      expect(matching_item["distance"]).to be_nil
      expect(matching_item["similarity"]).to be_nil
    end

    it "ranks articles matching both keyword and semantic criteria higher using RRF" do
      # Create one pure keyword match
      keyword_article = create(:article, title: "UniqueKeywordMatch", published: true)
      keyword_article.update_column(:score, 100)
      keyword_article.update_column(:semantic_embedding, nil)

      # Create one article that is both keyword and semantic match
      both_match_article = create(:article, title: "UniqueKeywordMatch and semantic", published: true)
      both_match_article.update_column(:score, 100)
      both_match_article.update_column(:semantic_embedding, Array.new(768, 0.1))

      # The current stub returns query_embedding for any query.
      # both_match_article will be at the top of semantic search, and also present in keyword search.
      get "/api/articles/semantic_search", params: { q: "UniqueKeywordMatch" }, headers: auth_headers
      expect(response).to be_successful
      json = response.parsed_body

      # both_match_article should be ranked first (since it appears in both lists)
      expect(json.first["id"]).to eq(both_match_article.id)
    end

    it "ranks more recent articles higher than older articles, all else being equal" do
      # Create two keyword-matching articles with the same score
      older_article = create(:article, title: "RecencyMatch Older", published: true)
      older_article.update_columns(score: 100, semantic_embedding: nil, published_at: 10.days.ago)

      newer_article = create(:article, title: "RecencyMatch Newer", published: true)
      newer_article.update_columns(score: 100, semantic_embedding: nil, published_at: 1.day.ago)

      get "/api/articles/semantic_search", params: { q: "RecencyMatch" }, headers: auth_headers
      expect(response).to be_successful
      json = response.parsed_body

      # The newer article should be ranked before the older article
      newer_index = json.index { |item| item["id"] == newer_article.id }
      older_index = json.index { |item| item["id"] == older_article.id }
      expect(newer_index).to be_present
      expect(older_index).to be_present
      expect(newer_index).to be < older_index
    end

    it "ranks articles with higher quality scores higher, all else being equal" do
      # Create two keyword-matching articles published at the same time
      common_time = 2.days.ago
      lower_score_article = create(:article, title: "QualityMatch Lower", published: true)
      lower_score_article.update_columns(score: 10, semantic_embedding: nil, published_at: common_time)

      higher_score_article = create(:article, title: "QualityMatch Higher", published: true)
      higher_score_article.update_columns(score: 500, semantic_embedding: nil, published_at: common_time)

      get "/api/articles/semantic_search", params: { q: "QualityMatch" }, headers: auth_headers
      expect(response).to be_successful
      json = response.parsed_body

      # The higher score article should be ranked before the lower score article
      higher_index = json.index { |item| item["id"] == higher_score_article.id }
      lower_index = json.index { |item| item["id"] == lower_score_article.id }
      expect(higher_index).to be_present
      expect(lower_index).to be_present
      expect(higher_index).to be < lower_index
    end

    it "respects similarity threshold param" do
      embedded_article
      get "/api/articles/semantic_search", params: { q: "testing query", threshold: 0.001 }, headers: auth_headers
      expect(response).to be_successful
      json = response.parsed_body
      expect(json).to eq([])
    end

    it "allows requesting up to 100 articles with per_page" do
      get "/api/articles/semantic_search", params: { q: "testing query", per_page: 100 }, headers: auth_headers
      expect(response).to be_successful
    end

    context "when Algolia is available" do
      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("ALGOLIA_APPLICATION_ID").and_return("test_app_id")
        allow(ApplicationConfig).to receive(:[]).with("ALGOLIA_API_KEY").and_return("test_api_key")
        allow(Settings::General).to receive(:algolia_search_enabled?).and_return(true)
      end

      it "routes the query through Algolia and validates results against the database" do
        algolia_article = create(:article, title: "Algolia Match Title", published: true)
        algolia_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1))

        allow(Article).to receive(:raw_search)
          .with("fable", hash_including(hitsPerPage: 250))
          .and_return({ "hits" => [{ "objectID" => algolia_article.id.to_s }] })

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(Article).to have_received(:raw_search).once
        expect(response).to be_successful
        json = response.parsed_body
        expect(json.length).to eq(1)
        expect(json[0]["id"]).to eq(algolia_article.id)
      end

      it "filters out unpublished or low-score articles returned by Algolia" do
        draft_article = create(:article, title: "Algolia Draft", published: false)
        low_score_article = create(:article, title: "Algolia Low Score", published: true)
        low_score_article.update_columns(score: -10)

        hits = [{ "objectID" => draft_article.id.to_s }, { "objectID" => low_score_article.id.to_s }]
        allow(Article).to receive(:raw_search).and_return({ "hits" => hits })

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(Article).to have_received(:raw_search).once
        expect(response).to be_successful
        json = response.parsed_body
        expect(json).to eq([])
      end

      it "verifies that articles returned still exist and are published, discarding drifted or deleted results" do
        valid_article = create(:article, title: "Valid Published Fable", published: true)
        valid_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1))

        future_article = create(:article, title: "Scheduled Future Fable", published: true)
        future_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1), published_at: 1.day.from_now)

        deleted_article = create(:article, title: "Deleted Fable", published: true)
        deleted_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1))
        deleted_id = deleted_article.id
        deleted_article.destroy!

        hits = [
          { "objectID" => valid_article.id.to_s },
          { "objectID" => future_article.id.to_s },
          { "objectID" => deleted_id.to_s },
        ]
        allow(Article).to receive(:raw_search).and_return({ "hits" => hits })

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(response).to be_successful
        expect(response.parsed_body.length).to eq(1)
        expect(response.parsed_body[0]["id"]).to eq(valid_article.id)
      end

      it "passes advanced contextual query parameters and typo-size guards to Algolia raw_search" do
        allow(Article).to receive(:raw_search)
          .with(
            "best rust async runtime",
            hash_including(
              hitsPerPage: 250,
              removeStopWords: true,
              ignorePlurals: true,
              advancedSyntax: true,
              distinct: true,
              typoTolerance: true,
              minWordSizefor1Typo: 5,
              minWordSizefor2Typos: 9,
              removeWordsIfNoResults: "allOptional",
              restrictSearchableAttributes: %w[title tag_list body],
              optionalWords: %w[best rust async runtime],
            ),
          )
          .and_return({ "hits" => [] })

        get "/api/articles/semantic_search", params: { q: "What is the best Rust async runtime?" },
                                             headers: auth_headers
        expect(response).to be_successful
        expect(Article).to have_received(:raw_search)
      end

      it "preserves single-character and symbol-bearing technical tokens like C, R, C++, and F# in Algolia queries" do
        allow(Article).to receive(:raw_search)
          .with(
            "use c arrays c++ f# r tutorial",
            hash_including(optionalWords: %w[use c arrays c++ f# r tutorial]),
          )
          .and_return({ "hits" => [] })

        get "/api/articles/semantic_search", params: { q: "How do I use C arrays, C++, and F# in an R tutorial?" },
                                             headers: auth_headers
        expect(response).to be_successful
        expect(Article).to have_received(:raw_search)
      end

      it "contextually boosts slightly more recent articles in Algolia search results" do
        older_article = create(:article, title: "Older Algolia Fable", published: true)
        older_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1), published_at: 180.days.ago)

        recent_article = create(:article, title: "Recent Algolia Fable", published: true)
        recent_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1), published_at: 2.days.ago)

        hits = [
          { "objectID" => older_article.id.to_s },
          { "objectID" => recent_article.id.to_s },
        ]
        allow(Article).to receive(:raw_search).and_return({ "hits" => hits })

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(response).to be_successful
        expect(response.parsed_body.first["id"]).to eq(recent_article.id)
      end

      it "promotes strong semantic matches over noisy lexical matches in Stage 2 pre-ranking" do
        common_time = 5.days.ago
        noisy_lexical_article = create(:article, title: "Roasting coffee beans", published: true)
        # Perpendicular to query_embedding ([1.0, 0.0, ...]) -> cosine distance = 1.0 (> 0.45 penalty threshold)
        noisy_lexical_article.update_columns(
          score: 100,
          published_at: common_time,
          semantic_embedding: [0.0, 1.0] + Array.new(766, 0.0),
        )

        strong_semantic_article = create(:article, title: "Rust async deep dive", published: true)
        # Identical to query_embedding ([1.0, 0.0, ...]) -> cosine distance = 0.0
        strong_semantic_article.update_columns(
          score: 100,
          published_at: common_time,
          semantic_embedding: [1.0, 0.0] + Array.new(766, 0.0),
        )

        hits = [
          { "objectID" => noisy_lexical_article.id.to_s },
          { "objectID" => strong_semantic_article.id.to_s },
        ]
        allow(Article).to receive(:raw_search).and_return({ "hits" => hits })

        get "/api/articles/semantic_search", params: { q: "rust" }, headers: auth_headers
        expect(response).to be_successful
        expect(response.parsed_body.pluck("id")).to eq([strong_semantic_article.id, noisy_lexical_article.id])
      end

      it "still returns Algolia results when query embedding times out or fails" do
        algolia_article = create(:article, title: "Fast Algolia Hit", published: true)
        algolia_article.update_columns(score: 100, semantic_embedding: Array.new(768, 0.1))

        embedding_mock = instance_double(Ai::Embedding)
        allow(Ai::Embedding).to receive(:new).and_return(embedding_mock)
        allow(embedding_mock).to receive(:call).and_raise(Timeout::Error.new("embedding timed out"))
        allow(Article).to receive(:raw_search).and_return({ "hits" => [{ "objectID" => algolia_article.id.to_s }] })

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(response).to be_successful
        expect(response.parsed_body.length).to eq(1)
        expect(response.parsed_body.first["id"]).to eq(algolia_article.id)
      end

      it "falls back to DB hybrid search when Algolia exceeds the parallel timeout" do
        stub_const("Api::V1::ArticlesController::PARALLEL_FETCH_TIMEOUT_SECONDS", 0.05)
        db_article = create(:article, title: "Database Fallback Fable", published: true)
        db_article.update_columns(score: 100, semantic_embedding: nil)

        allow(Article).to receive(:raw_search) do
          sleep 0.25
          { "hits" => [] }
        end

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(response).to be_successful
        expect(response.parsed_body.detect { |item| item["id"] == db_article.id }).to be_present
      end

      it "re-ranks the top 50 shortlist with Jev in Stage 3 when :semantic_search_reranking is enabled" do
        enable_jev_for(:semantic_search_reranking)

        common_time = 2.days.ago
        first_pre_ranked = create(:article, title: "Superficial match", published: true)
        first_pre_ranked.update_columns(score: 100, published_at: common_time, semantic_embedding: Array.new(768, 0.1))

        second_pre_ranked = create(:article, title: "Authoritative guide to Rust Tokio", published: true)
        second_pre_ranked.update_columns(score: 100, published_at: common_time, semantic_embedding: Array.new(768, 0.1))

        hits = [
          { "objectID" => first_pre_ranked.id.to_s },
          { "objectID" => second_pre_ranked.id.to_s },
        ]
        allow(Article).to receive(:raw_search).and_return({ "hits" => hits })

        stub_jev(
          "candidate::#{first_pre_ranked.id}" => 0.05,
          "candidate::#{second_pre_ranked.id}" => 0.98,
        )

        get "/api/articles/semantic_search", params: { q: "rust tokio" }, headers: auth_headers
        expect(response).to be_successful
        expect(response.parsed_body.pluck("id")).to eq([second_pre_ranked.id, first_pre_ranked.id])
      end

      it "applies Jev re-ranking consistently across pages in the database fallback path" do
        enable_jev_for(:semantic_search_reranking)
        allow(Article).to receive(:raw_search).and_return({ "hits" => [] })

        first_db = create(:article, title: "DB Jev Fable One", published: true)
        first_db.update_columns(score: 500, published_at: 1.day.ago, semantic_embedding: Array.new(768, 0.1))

        second_db = create(:article, title: "DB Jev Fable Two", published: true)
        second_db.update_columns(score: 10, published_at: 30.days.ago, semantic_embedding: Array.new(768, 0.1))

        stub_jev(
          "candidate::#{first_db.id}" => 0.05,
          "candidate::#{second_db.id}" => 0.98,
        )

        get "/api/articles/semantic_search", params: { q: "fable", per_page: 1, page: 1 }, headers: auth_headers
        expect(response).to be_successful
        page_one_ids = response.parsed_body.pluck("id")

        get "/api/articles/semantic_search", params: { q: "fable", per_page: 1, page: 2 }, headers: auth_headers
        expect(response).to be_successful
        page_two_ids = response.parsed_body.pluck("id")

        expect(page_one_ids).to eq([second_db.id])
        expect(page_two_ids).to eq([first_db.id])
      end

      it "falls back to DB hybrid search if Algolia search fails" do
        db_article = create(:article, title: "Database Match Fable", published: true)
        db_article.update_columns(score: 100, semantic_embedding: nil)

        allow(Article).to receive(:raw_search).and_raise(StandardError.new("Algolia Error"))

        get "/api/articles/semantic_search", params: { q: "fable" }, headers: auth_headers
        expect(Article).to have_received(:raw_search).once
        expect(response).to be_successful
        json = response.parsed_body
        expect(json.detect { |item| item["id"] == db_article.id }).to be_present
      end
    end

    it "caches the embedding API call for identical queries" do
      memory_store = ActiveSupport::Cache.lookup_store(:memory_store)
      allow(Rails).to receive(:cache).and_return(memory_store)

      embedding_mock = instance_double(Ai::Embedding, call: query_embedding)
      allow(Ai::Embedding).to receive(:new).and_return(embedding_mock)

      # First request: should call the service
      get "/api/articles/semantic_search", params: { q: "cache query" }, headers: auth_headers
      expect(response).to be_successful

      # Second request: should read from cache and not call the service again
      get "/api/articles/semantic_search", params: { q: "cache query" }, headers: auth_headers
      expect(response).to be_successful
      expect(Ai::Embedding).to have_received(:new).once
      expect(embedding_mock).to have_received(:call).once
    end

    it "strips stop words and contractions from database keyword query" do
      allow(Settings::General).to receive(:algolia_search_enabled?).and_return(false)

      embedding_mock = instance_double(Ai::Embedding)
      allow(Ai::Embedding).to receive(:new).and_return(embedding_mock)
      allow(embedding_mock).to receive(:call)
        .with("what's the latest with anthropic fable", task_type: "RETRIEVAL_QUERY", output_dimensionality: 768)
        .and_return(query_embedding)

      keyword_article = create(:article, title: "An amazing latest news fable by anthropic", published: true)
      keyword_article.update_columns(score: 100, semantic_embedding: nil)

      get "/api/articles/semantic_search", params: { q: "what's the latest with anthropic fable" },
                                           headers: auth_headers
      expect(embedding_mock).to have_received(:call).once
      expect(response).to be_successful
      json = response.parsed_body

      matching_item = json.detect { |item| item["id"] == keyword_article.id }
      expect(matching_item).to be_present
    end
  end

  describe "AI disclosure visibility for automated clients" do
    let(:api_secret) { create(:api_secret) }
    let(:user) { api_secret.user }
    let(:auth_headers) do
      { "api-key" => api_secret.secret, "Accept" => "application/vnd.forem.api-v1+json",
        "content-type" => "application/json" }
    end

    context "when ai disclosure is enabled" do
      before { allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true) }

      it "returns the disclosure level and label so a client can verify it" do
        article = create(:article, user: user, ai_disclosure_level: :some_ai)

        get api_article_path(article.id), headers: auth_headers

        expect(response.parsed_body["ai_disclosure_level"]).to eq("some_ai")
        expect(response.parsed_body["ai_disclosure_label"]).to be_present
      end

      it "warns when updating an undisclosed article" do
        article = create(:article, user: user, ai_disclosure_level: :not_disclosed)

        put api_article_path(article.id), params: { article: { title: "An edited title" } }.to_json,
                                          headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["warnings"].first).to include("not_disclosed")
      end

      it "sets a recognized level on create" do
        post api_articles_path, params: { article: { title: "Disclosed", body_markdown: "Hello",
                                                     ai_disclosure_level: "some_ai" } }.to_json,
                                headers: auth_headers

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["ai_disclosure_level"]).to eq("some_ai")
        expect(Article.last).to be_some_ai
      end

      it "returns 422 listing the allowed levels for an unrecognized level on create" do
        expect do
          post api_articles_path, params: { article: { title: "Bogus", body_markdown: "Hello",
                                                       ai_disclosure_level: "bogus" } }.to_json,
                                  headers: auth_headers
        end.not_to change(Article, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"])
          .to eq("ai_disclosure_level must be one of: not_disclosed, no_ai, some_ai, fully_autonomous")
      end

      it "returns 422 for an unrecognized level on update and leaves the article unchanged" do
        article = create(:article, user: user, ai_disclosure_level: :no_ai)

        put api_article_path(article.id), params: { article: { ai_disclosure_level: "bogus" } }.to_json,
                                          headers: auth_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(article.reload).to be_no_ai
      end

      it "preserves an existing disclosure when ai_disclosure_level is blank on update" do
        article = create(:article, user: user, ai_disclosure_level: :some_ai)

        put api_article_path(article.id),
            params: { article: { title: "An edited title", ai_disclosure_level: "" } }.to_json,
            headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(article.reload).to be_some_ai
        expect(response.parsed_body["ai_disclosure_level"]).to eq("some_ai")
        expect(response.parsed_body).not_to have_key("warnings")
      end

      it "returns 404 before validating ai_disclosure_level when the article is not editable" do
        other_article = create(:article, user: create(:user), ai_disclosure_level: :no_ai)

        put api_article_path(other_article.id), params: { article: { ai_disclosure_level: "bogus" } }.to_json,
                                                headers: auth_headers

        expect(response).to have_http_status(:not_found)
        expect(other_article.reload).to be_no_ai
      end

      it "omits warnings when the article is already disclosed" do
        article = create(:article, user: user, ai_disclosure_level: :some_ai)

        put api_article_path(article.id), params: { article: { title: "An edited title" } }.to_json,
                                          headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).not_to have_key("warnings")
      end
    end

    context "when ai disclosure is disabled" do
      before { allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false) }

      it "ignores ai_disclosure_level, including unrecognized values" do
        article = create(:article, user: user, ai_disclosure_level: :not_disclosed)

        put api_article_path(article.id), params: { article: { ai_disclosure_level: "bogus" } }.to_json,
                                          headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(article.reload).to be_not_disclosed
      end

      it "does not attach warnings on update" do
        article = create(:article, user: user, ai_disclosure_level: :not_disclosed)

        put api_article_path(article.id), params: { article: { title: "An edited title" } }.to_json,
                                          headers: auth_headers

        expect(response.parsed_body).not_to have_key("warnings")
      end
    end
  end

  describe "POST /api/articles/preview" do
    it "returns 401 when unauthenticated" do
      post "/api/articles/preview", params: { article: { body_markdown: "# Hello" } }.to_json, headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "renders markdown and parses front matter without persisting an article" do
      markdown = <<~MARKDOWN
        ---
        title: Preview Title
        description: Preview description
        tags: ruby, rails
        cover_image: https://example.com/cover.png
        ai_disclosure_level: some_ai
        ---

        **Bold preview content**
      MARKDOWN

      expect do
        post "/api/articles/preview",
             params: { article: { body_markdown: markdown } }.to_json,
             headers: auth_headers
      end.not_to change(Article, :count)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "title" => "Preview Title",
        "description" => "Preview description",
        "tags" => %w[ruby rails],
        "ai_disclosure_level" => "some_ai",
        "reading_time_minutes" => a_kind_of(Integer),
      )
      expect(response.parsed_body["processed_html"]).to include("<strong>Bold preview content</strong>")
      expect(response.parsed_body["body_html"]).to eq(response.parsed_body["processed_html"])
      expect(response.parsed_body["cover_image"]).to include("example.com/cover.png")
    end

    it "supports top-level article_body or body_markdown and fallback article attributes" do
      post "/api/articles/preview",
           params: {
             article: {
               title: "JSON Title",
               body_markdown: "_Italic body_",
               tags: %w[discuss webdev],
               ai_disclosure_level: "no_ai"
             }
           }.to_json,
           headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "title" => "JSON Title",
        "tags" => %w[discuss webdev],
        "ai_disclosure_level" => "no_ai",
      )
      expect(response.parsed_body["processed_html"]).to include("<em>Italic body</em>")
    end

    it "returns 422 when liquid tag parsing fails" do
      post "/api/articles/preview",
           params: { article: { body_markdown: "{% link invalid_link_that_does_not_exist %}" } }.to_json,
           headers: auth_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to be_present
    end
  end

  describe "AI disclosure warning on create" do
    let(:api_secret) { create(:api_secret) }
    let(:auth_headers) do
      { "api-key" => api_secret.secret, "Accept" => "application/vnd.forem.api-v1+json",
        "content-type" => "application/json" }
    end
    let(:article_params) { { title: "A title", body_markdown: "Some body copy." } }

    def create_article(**extra)
      post api_articles_path, params: { article: article_params.merge(extra) }.to_json, headers: auth_headers
    end

    it "creates the article and warns when no level is sent" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)

      expect { create_article }.to change(Article, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["warnings"].first).to include("not_disclosed", URL.url("llms.txt"))
    end

    it "warns with a request that fixes the article" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
      create_article
      article = Article.last
      warning = response.parsed_body["warnings"].first
      expect(warning).to include("PUT #{URL.url("api/articles/#{article.id}")}", "no_ai, some_ai or fully_autonomous")

      body = warning[/with (\{.*\}\}),/, 1].sub("LEVEL", "some_ai")
      put "/api/articles/#{article.id}", params: body, headers: auth_headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("warnings")
      expect(article.reload).to be_some_ai
    end

    it "does not warn when not_disclosed is sent on purpose, on create or update" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)

      create_article(ai_disclosure_level: "not_disclosed")
      expect(response).to have_http_status(:created)
      expect(response.parsed_body).not_to have_key("warnings")

      put "/api/articles/#{response.parsed_body['id']}",
          params: { article: { ai_disclosure_level: "not_disclosed" } }.to_json, headers: auth_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("warnings")
    end

    it "warns when front matter overrides the level that was sent" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
      body_markdown = "---\ntitle: A title\nai_disclosure_level: not_disclosed\n---\n\nSome body copy."

      create_article(body_markdown: body_markdown, ai_disclosure_level: "some_ai")

      expect(response.parsed_body["ai_disclosure_level"]).to eq("not_disclosed")
      expect(response.parsed_body["warnings"].first).to include("front matter in body_markdown")
    end

    it "warns when a blank level is sent" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)

      create_article(ai_disclosure_level: "")

      expect(response.parsed_body["warnings"]).to be_present
    end

    it "does not warn when a level is sent" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)

      create_article(ai_disclosure_level: "some_ai")

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).not_to have_key("warnings")
    end

    it "does not warn when AI disclosure is turned off" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false)

      create_article

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).not_to have_key("warnings")
    end
  end
end
