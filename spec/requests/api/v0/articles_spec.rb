require "rails_helper"

RSpec.describe "Api::V0::Articles" do
  let(:default_user) { create(:user) }
  let(:organization) { create(:organization) } # not used by every spec but lower times overall
  let(:tag) { Tag.find_by(name: "discuss") || create(:tag, name: "discuss") }
  let(:article) { create(:article, featured: true, tags: "discuss") }
  let(:new_article) { create(:article) }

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

  # Checks association state on the legacy Jbuilder fallback path before serialization can lazily load records.
  def expect_preloaded_articles_at_render(assignment, include_organization: false)
    allow(ForemNative).to receive(:available?).and_return(false)
    controller = Api::V0::ArticlesController.new
    allow(Api::V0::ArticlesController).to receive(:new).and_return(controller)
    allow(controller).to receive(:render).and_wrap_original do |render, *args|
      articles = Array.wrap(controller.view_assigns.fetch(assignment))
      expect(articles).not_to be_empty
      articles.each do |decorated_article|
        loaded_article = decorated_article.object
        expect(loaded_article.association(:user)).to be_loaded
        expect(loaded_article.user.association(:profile)).to be_loaded
        expect(loaded_article.association(:organization)).to be_loaded if include_organization
      end
      render.call(*args)
    end
    yield
    expect(controller).to have_received(:render)
  end

  describe "GET /api/articles" do
    before { article }

    it "returns CORS headers" do
      origin = "http://example.com"
      get api_articles_path, headers: { origin: origin }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "has correct keys in the response" do
      stub_flare_tag
      article.update_columns(organization_id: organization.id, canonical_url: nil)
      article.user.profile.update!(website_url: "https://example.com")
      get api_articles_path

      index_keys = %w[
        type_of id title description cover_image readable_publish_date social_image
        tag_list tags slug path url canonical_url comments_count public_reactions_count positive_reactions_count
        collection_id created_at edited_at crossposted_at published_at last_comment_at
        published_timestamp user organization flare_tag reading_time_minutes
        language subforem_id ai_disclosure_level ai_disclosure_label
      ]

      expect(response.parsed_body.first.keys).to match_array index_keys
      expect(response.parsed_body.first).to include("type_of" => "article", "canonical_url" => article.url)
      expect(response.parsed_body.first["user"]).to include(
        "user_id" => article.user_id, "website_url" => "https://example.com",
      )
      expect(response.parsed_body.first["organization"]["slug"]).to eq(organization.slug)
      index_item = response.parsed_body.first
      create(:article) # search omits body_markdown only when it returns more than one article
      get "/api/articles/search" # still rendered via the shared partials, so the payload must not drift from them
      search_item = response.parsed_body.detect { |item| item["id"] == article.id }
      expect(index_item.keys).to match_array(search_item.keys)
      %w[user organization flare_tag].each { |key| expect(index_item[key].keys).to match_array(search_item[key].keys) }
    end

    it "returns all the relevant datetimes" do
      article.update_columns(
        edited_at: 1.minute.ago, crossposted_at: 2.minutes.ago, last_comment_at: 30.seconds.ago,
      )
      get api_articles_path

      expect(response.parsed_body.first).to include(
        "created_at" => article.created_at.utc.iso8601,
        "edited_at" => article.edited_at.utc.iso8601,
        "crossposted_at" => article.crossposted_at.utc.iso8601,
        "published_at" => article.published_at.utc.iso8601,
        "last_comment_at" => article.last_comment_at.utc.iso8601,
      )
    end

    it "omits absent organization and flare tag and preserves null timestamps" do
      stub_flare_tag
      article.update_columns(
        organization_id: nil, cached_tag_list: "", edited_at: nil, crossposted_at: nil, last_comment_at: nil,
      )
      get api_articles_path

      expect(response.parsed_body.first).not_to have_key("organization")
      expect(response.parsed_body.first).not_to have_key("flare_tag")
      expect(response.parsed_body.first).to include(
        "edited_at" => nil, "crossposted_at" => nil, "last_comment_at" => nil,
      )
    end

    it "includes the tag top surrogate key when filtering by tag and top" do
      tagged_article = create(:article, tags: "ruby", score: 10, published: true)
      get api_articles_path, params: { tag: "ruby", top: 7 }

      expect(response.headers["Surrogate-Key"].split).to include(
        "articles",
        tagged_article.record_key,
        "api-articles-tag-ruby-top",
      )
    end

    it "omits multi-tag or invalid tag params from the single-tag top Surrogate-Key", :aggregate_failures do
      get api_articles_path, params: { tag: "ruby, rails", top: 7 }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Key"]).not_to include("rails-top")

      get api_articles_path, params: { tag: "ruby\r\ninjected", top: 7 }

      expect(response).to have_http_status(:not_found)
      expect(response.headers["Surrogate-Key"]).to be_nil
    end

    it "includes api-articles-latest surrogate key only on latest-articles index requests", :aggregate_failures do
      get "/api/articles/latest", params: { per_page: 10 }
      expect(response.headers["Surrogate-Key"].split).to include("articles", article.record_key, "api-articles-latest")

      get api_articles_path, params: { state: "recent" }
      expect(response.headers["Surrogate-Key"].split).to include("api-articles-latest")

      get api_articles_path
      expect(response.headers["Surrogate-Key"].split).not_to include("api-articles-latest")

      get "/api/articles/latest", params: { tag: "discuss" }
      expect(response.headers["Surrogate-Key"].split).not_to include("api-articles-latest")

      get api_articles_path, params: { top: 7 }
      expect(response.headers["Surrogate-Key"].split).not_to include("api-articles-latest")
    end

    context "without params" do
      it "returns featured articles as JSON with tag fields, flare tag, and edge caching surrogate key",
         :aggregate_failures do
        stub_flare_tag
        article.update_column(:featured, true)
        get api_articles_path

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
        get api_articles_path(state: "all")
        expect(response.parsed_body.size).to eq(0)
      end

      it "supports pagination" do
        create_list(:article, 2, featured: true)
        get api_articles_path, params: { page: 1, per_page: 2 }
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path, params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "rejects requests with page greater than 1000 without an API key" do
        get api_articles_path, params: { page: 1001 }
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq("Page depth limited to 1000 without an API key")
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end

      it "allows requests with page greater than 1000 with a valid API key" do
        user = create(:user)
        api_secret = create(:api_secret, user: user)
        get api_articles_path, params: { page: 1001 }, headers: { "api-key" => api_secret.secret }
        expect(response).to have_http_status(:ok)
      end

      it "rejects requests whose pagination offset exceeds 30000 without an API key", :aggregate_failures do
        get "/api/articles/latest", params: { page: 32, per_page: 1000 }
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq("Pagination offset limited to 30000 without an API key")
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end

      it "allows requests within the 30000 pagination offset limit without an API key", :aggregate_failures do
        get "/api/articles/latest", params: { page: 31, per_page: 1000 }
        expect(response).to have_http_status(:ok)

        get api_articles_path, params: { page: 1000 }
        expect(response).to have_http_status(:ok)
      end

      it "allows requests whose pagination offset exceeds 30000 with a valid API key" do
        user = create(:user)
        api_secret = create(:api_secret, user: user)
        get "/api/articles/latest", params: { page: 32, per_page: 1000 }, headers: { "api-key" => api_secret.secret }
        expect(response).to have_http_status(:ok)
      end
    end

    context "with username param" do
      it "returns user's articles for the given username" do
        create(:article, user: article.user)
        get api_articles_path(username: article.user.username)
        expect(response.parsed_body.size).to eq(2)
      end

      it "returns nothing if given user is not found" do
        get api_articles_path(username: "foobar")
        expect(response.parsed_body.size).to eq(0)
      end

      it "returns org's articles if org's slug is given" do
        create(:article, user: article.user, organization: organization)
        get api_articles_path(username: organization.slug)
        expect(response.parsed_body.size).to eq(1)
      end

      it "supports pagination" do
        create_list(:article, 2, user: article.user)
        get api_articles_path(username: article.user.username), params: { page: 1, per_page: 2 }
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(username: article.user.username), params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        new_article = create(:article, user: article.user)
        get api_articles_path(username: article.user.username)

        expected_key = ["articles", article.record_key, new_article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with tag param" do
      it "returns tag's articles" do
        get api_articles_path(tag: article.tag_list.first)
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns top tag articles if tag and top param is present" do
        get api_articles_path(tag: article.tag_list.first, top: "7")
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns not tag articles if article and tag are not approved" do
        article.update_column(:approved, false)
        tag = Tag.find_by(name: article.tag_list.first)
        tag.update(requires_approval: true)

        get api_articles_path(tag: tag.name)
        expect(response.parsed_body.size).to eq(0)
      end

      it "supports pagination" do
        create_list(:article, 2, tags: "discuss")
        get api_articles_path(tag: article.tag_list.first), params: { page: 1, per_page: 2 }
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(tag: article.tag_list.first), params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        get api_articles_path(tag: article.tag_list.first)

        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end

      it "returns 404 Not Found for invalid tag syntax, punctuation, spaces, emojis, or injection attempts",
         :aggregate_failures do
        ["c++", ".help", "' OR 1=1; --", "[a-zA-Z]+", "ruby on rails", "ruby💎"].each do |invalid_tag|
          get api_articles_path(tag: invalid_tag)
          expect(response).to have_http_status(:not_found)
        end
      end

      it "returns articles for tag names with numbers" do
        create(:article, published: true, tags: "ruby3")
        get api_articles_path(tag: "ruby3")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns 200 OK for tag names with multiple hyphens even if they don't exist" do
        get api_articles_path(tag: "my-cool-tag")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(0)
      end
    end

    context "with tags param" do
      it "returns articles with any of the specified tags" do
        create(:article, published: true, tags: "javascript")
        get api_articles_path(tags: "javascript, css, not-existing-tag")
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns 404 Not Found when any tag in the list is invalid", :aggregate_failures do
        ["javascript, c++, css", "$$$, @@", "ruby, css, ruby on rails"].each do |invalid_tags|
          get api_articles_path(tags: invalid_tags)
          expect(response).to have_http_status(:not_found)
        end
      end

      it "returns 200 OK when tags have numbers and hyphens even if they don't exist" do
        get api_articles_path(tags: "custom-tag-one, custom-tag-two, ruby3")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(0)
      end

      it "returns articles and ignores multiple commas and blank tags" do
        create(:article, published: true, tags: "ruby")
        get api_articles_path(tags: ",,ruby, ,  ")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
      end
    end

    context "with tags_exclude param" do
      it "returns articles that do not contain any of excluded tag" do
        create(:article, published: true)
        get api_articles_path(tags_exclude: "node, java")
        expect(response.parsed_body.size).to eq(2)

        create(:article, published: true, tags: "node")
        get api_articles_path(tags_exclude: "node, java")
        expect(response.parsed_body.size).to eq(2)
      end

      it "returns 404 Not Found when any excluded tag is invalid", :aggregate_failures do
        ["ruby, c#, elixir", "ruby, css, ' OR 1=1"].each do |invalid_tags|
          get api_articles_path(tags_exclude: invalid_tags)
          expect(response).to have_http_status(:not_found)
        end
      end

      it "returns articles and ignores spaces around valid tags" do
        create(:article, published: true, tags: "java")
        create(:article, published: true, tags: "node")
        get api_articles_path(tags_exclude: "  node  , java  ")
        expect(response).to have_http_status(:ok)

        # The test database already has one other globally defined article from `before { article }`
        expect(response.parsed_body.size).to eq(1)
        expect(response.parsed_body.first["tags"]).not_to include("java", "node")
      end
    end

    context "with tags and tags_exclude params" do
      it "returns proper scope" do
        create(:article, published: true, tags: "javascript")
        get api_articles_path(tags: "javascript, css", tags_exclude: "node, java")
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns 404 Not Found when either tags or tags_exclude contains invalid syntax", :aggregate_failures do
        get api_articles_path(tags: "javascript, css", tags_exclude: "b*d_tag")
        expect(response).to have_http_status(:not_found)

        get api_articles_path(tags: ".NET, css", tags_exclude: "node")
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when tags and tags_exclude contain the same tag" do
      it "returns empty set" do
        create(:article, published: true, tags: "java")
        get api_articles_path(tags: "java", tags_exclude: "java")
        expect(response.parsed_body.size).to eq(0)
      end
    end

    context "with top param" do
      it "only returns fresh top articles if top param is present" do
        # TODO: slight duplication, test should be removed
        old_article = create(:article)
        old_article.update_column(:published_at, 10.days.ago)
        get api_articles_path(top: "7")
        expect(response.parsed_body.size).to eq(1)
      end

      it "supports pagination" do
        old_articles = create_list(:article, 2, featured: true)
        old_articles.each do |old_article|
          old_article.update_column(:published_at, 10.days.ago)
        end
        get api_articles_path(top: "11"), params: { page: 1, per_page: 2 }
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(top: "11"), params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        get api_articles_path(top: "7")

        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with collection_id param" do
      it "returns a collection id" do
        collection = create(:collection, user: article.user)
        article.update_columns(collection_id: collection.id)
        get api_articles_path(collection_id: collection.id)
        expect(response.parsed_body[0]["collection_id"]).to eq collection.id
      end

      it "supports pagination" do
        collection = create(:collection, user: article.user)
        article.update_columns(collection_id: collection.id)
        collection_articles = create_list(:article, 2, featured: true)
        collection_articles.each do |collection_article|
          collection_article.update_columns(collection_id: collection.id)
        end
        get api_articles_path(collection_id: collection.id), params: { page: 1, per_page: 2 }
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(collection_id: collection.id), params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        collection = create(:collection, user: article.user)
        article.update_columns(collection_id: collection.id)
        get api_articles_path(collection_id: collection.id)

        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with state param" do
      it "returns fresh articles" do
        article.update_columns(public_reactions_count: 1, score: 1)

        get api_articles_path(state: "fresh")
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns rising articles" do
        article.update_columns(public_reactions_count: 32, score: 1, published_at: 2.days.ago)

        get api_articles_path(state: "rising")
        expect(response.parsed_body.size).to eq(1)
      end

      it "returns articles sorted by publish date" do
        article.update_columns(published_at: 500.years.ago)
        new_article.update_columns(published_at: 1.minute.ago)

        get latest_api_articles_path
        first_article_published_at = response.parsed_body.first["published_at"]
        last_article_published_at = response.parsed_body.last["published_at"]
        expect(first_article_published_at.to_date).to be > last_article_published_at.to_date
      end

      it "returns nothing if the state is unknown" do
        get api_articles_path(state: "foobar")

        expect(response.parsed_body).to be_empty
      end

      it "supports pagination" do
        create_list(:article, 2, tags: "discuss", public_reactions_count: 1, score: 1)

        get api_articles_path(state: "fresh"), params: { page: 1, per_page: 2 }
        expect(response.parsed_body.length).to eq(2)
        get api_articles_path(state: "fresh"), params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "sets the correct edge caching surrogate key" do
        article.update_columns(public_reactions_count: 1, score: 1)

        get api_articles_path(state: "fresh")
        expected_key = ["articles", article.record_key].to_set
        expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
      end
    end

    context "with regression tests" do
      it "works if both the social image and the main image are missing" do
        article.update_columns(social_image: nil, main_image: nil)

        get api_articles_path
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.first).to include("cover_image" => nil)
      end

      it "respects API_PER_PAGE_MAX limit set in ENV variable" do
        allow(ApplicationConfig).to receive(:[]).and_return(nil)
        allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
        allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

        create_list(:article, 3, tags: "discuss", public_reactions_count: 1, score: 1, published: true, featured: true)
        get api_articles_path, params: { per_page: 10 }
        expect(response.parsed_body.count).to eq(2)
      end

      it "matches the Jbuilder fallback bit-for-bit on V0 index including headers", :aggregate_failures do
        stub_flare_tag
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_results = []
          allow(ForemNative).to receive(:serialize_api_articles_json).and_wrap_original do |original, *args|
            original.call(*args).tap { |result| native_results << result }
          end

          org = create(:organization)
          article.user.profile.update_column(:website_url, "  https://example.com/author  ")
          article.update!(organization: org, ai_disclosure_level: :some_ai, crossposted_at: 2.days.ago)
          article.update_columns(main_image: "https://example.com/cover.png")

          get api_articles_path
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)
          native_body = response.body
          native_keys = response.headers["surrogate-key"].split.to_set
          native_warning = response.headers["Warning"]

          allow(ForemNative).to receive(:available?).and_return(false)
          get api_articles_path
          expect(response.body).to eq(native_body)
          expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
          expect(response.headers["Warning"]).to eq(native_warning)
        end
      end

      it "refetches by primary key in order instead of re-running the filtered query on native fallback",
         :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          low_score = create(:article, tags: "fallbacktag", published: true, hotness_score: 10)
          high_score = create(:article, tags: "fallbacktag", published: true, hotness_score: 90)
          allow(ForemNative).to receive(:serialize_api_articles_json).and_return(nil)

          queries = []
          callback = lambda do |_name, _start, _finish, _id, payload|
            next if payload[:name] == "SCHEMA"

            queries << payload[:sql]
          end

          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            get api_articles_path, params: { tag: "fallbacktag" }
          end

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body.pluck("id")).to eq([high_score.id, low_score.id])
          expect(queries.count { |sql| sql.match?(/tags_array @>|cached_tag_list ~/) }).to eq(1)
          expect(queries.any? { |sql| sql.include?('"articles"."id" IN') }).to be(true)
        end
      end

      it "preserves unsupported format rejection on V0 articles index" do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect do
            get api_articles_path(format: :xml)
          end.to raise_error(ActionController::UnknownFormat)
        end
      end
    end
  end

  describe "GET /api/articles/:id" do
    it "returns CORS headers" do
      origin = "http://example.com"
      get api_article_path(article.id), headers: { origin: origin }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "has correct keys in the response" do
      stub_flare_tag
      article.update_columns(organization_id: organization.id)
      get api_article_path(article.id)

      show_keys = %w[
        type_of id title description cover_image readable_publish_date social_image
        tag_list tags slug path url canonical_url comments_count public_reactions_count positive_reactions_count
        collection_id created_at edited_at crossposted_at published_at last_comment_at
        published_timestamp body_html body_markdown user organization flare_tag reading_time_minutes
        language subforem_id ai_disclosure_level ai_disclosure_label
      ]

      expect(response.parsed_body.keys).to match_array show_keys
    end

    it "returns the proper article, tag fields, and edge caching surrogate key", :aggregate_failures do
      get api_article_path(article.id)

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
      get api_article_path(article.id)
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
      get api_article_path(article.id)
      expect(response).to have_http_status(:not_found)
    end

    it "fails with an unknown article ID" do
      get api_article_path("9999")
      expect(response).to have_http_status(:not_found)
    end

    it "matches the Jbuilder fallback bit-for-bit on V0 show including headers", :aggregate_failures do
      stub_flare_tag
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_results = []
        allow(ForemNative).to receive(:serialize_api_article_show_json).and_wrap_original do |original, *args|
          original.call(*args).tap { |result| native_results << result }
        end

        org = create(:organization)
        article.user.profile.update_column(:website_url, "  https://example.com/author  ")
        article.update!(organization: org, ai_disclosure_level: :some_ai, crossposted_at: 2.days.ago)
        article.update_columns(main_image: "https://example.com/cover.png")

        get api_article_path(article.id)
        expect(response).to have_http_status(:ok)
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)
        native_body = response.body
        native_media_type = response.media_type
        native_keys = response.headers["surrogate-key"].split.to_set
        native_cache = response.headers["Cache-Control"]

        allow(ForemNative).to receive(:available?).and_return(false)
        get api_article_path(article.id)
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
      get "/api/articles/#{article.username}/#{article.slug}", headers: { origin: origin }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "returns correct tags" do
      get "/api/articles/#{article.username}/#{article.slug}"
      expect(response.parsed_body["tags"]).to eq(article.tag_list)
      expect(response.parsed_body["tag_list"]).to eq(article.tags[0].name)
    end

    it "returns proper article" do
      get "/api/articles/#{article.username}/#{article.slug}"
      expect(response.parsed_body).to include(
        "title" => article.title,
        "body_markdown" => article.body_markdown,
        "tags" => article.decorate.cached_tag_list_array,
      )
    end

    it "returns all the relevant datetimes" do
      article.update_columns(
        edited_at: 1.minute.from_now, crossposted_at: 2.minutes.ago, last_comment_at: 30.seconds.ago,
      )
      get "/api/articles/#{article.username}/#{article.slug}"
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
      get "/api/articles/#{article.username}/#{article.slug}"
      expect(response).to have_http_status(:not_found)
    end

    it "fails with an unknown article path" do
      get "/api/articles/chrisevans/#{article.slug}"
      expect(response).to have_http_status(:not_found)
    end

    it "sets the correct edge caching surrogate key" do
      get "/api/articles/#{article.username}/#{article.slug}"

      expected_key = [article.record_key].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "preloads user and profile before rendering" do
      expect_preloaded_articles_at_render("article") { get "/api/articles/#{article.username}/#{article.slug}" }

      expect(response).to have_http_status(:ok)
    end

    it "matches the Jbuilder fallback bit-for-bit on V0 show_by_slug including headers", :aggregate_failures do
      stub_flare_tag
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_results = []
        allow(ForemNative).to receive(:serialize_api_article_show_json).and_wrap_original do |original, *args|
          original.call(*args).tap { |result| native_results << result }
        end

        article.update_columns(main_image: "https://example.com/cover.png")
        get "/api/articles/#{article.username}/#{article.slug}"
        expect(response).to have_http_status(:ok)
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)
        native_body = response.body
        native_media_type = response.media_type
        native_keys = response.headers["surrogate-key"].split.to_set

        allow(ForemNative).to receive(:available?).and_return(false)
        get "/api/articles/#{article.username}/#{article.slug}"
        expect(response.media_type).to eq(native_media_type)
        expect(response.body).to eq(native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
      end
    end
  end

  describe "GET /api/articles/me(/:status)" do
    let(:api_secret) { create(:api_secret, user: user) }
    let(:headers) { { "api-key" => api_secret.secret } }

    context "when request is unauthenticated" do
      let(:user) { create(:user) }

      it "return unauthorized" do
        get "/api/articles/me"
        expect(response).to have_http_status(:unauthorized)
      end

      # Regression test for https://github.com/forem/forem/issues/23675
      it "sets no-store cache headers on the 401 response" do
        get "/api/articles/me"
        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end
    end

    context "when request is authenticated" do
      let(:user) { create(:user) }

      it "returns proper response specification" do
        get "/api/articles/me", headers: headers
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "returns success when requesting published articles with public token" do
        get "/api/articles/me/published", headers: headers
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "return only user's articles including markdown" do
        create(:article, user: user)
        create(:article)
        get "/api/articles/me", headers: headers
        expect(response.parsed_body.length).to eq(1)
        expect(response.parsed_body[0]["body_markdown"]).not_to be_nil
      end

      it "matches the Jbuilder fallback bit-for-bit on V0 /me/all including headers", :aggregate_failures do
        stub_flare_tag
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_results = []
          allow(ForemNative).to receive(:serialize_api_articles_me_json).and_wrap_original do |original, *args|
            original.call(*args).tap { |result| native_results << result }
          end

          create(:article, user: user, organization: organization, tags: "discuss", with_main_image: true)
          create(:article, user: user, published: false)
          create(:article)

          get "/api/articles/me/all", headers: headers
          expect(response).to have_http_status(:ok)
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)
          native_body = response.body
          native_media_type = response.media_type
          native_cache = response.headers["Cache-Control"]

          allow(ForemNative).to receive(:available?).and_return(false)
          get "/api/articles/me/all", headers: headers
          expect(response.media_type).to eq(native_media_type)
          expect(response.body).to eq(native_body)
          expect(response.headers["Cache-Control"]).to eq(native_cache)
        end
      end

      it "supports pagination" do
        create_list(:article, 3, user: user)
        get "/api/articles/me", headers: headers, params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "has correct keys in the response" do
        stub_flare_tag
        article = create(:article, user: user, tags: "discuss")
        article.update_columns(organization_id: organization.id)

        get "/api/articles/me", headers: headers

        keys = %w[
          type_of id title description published published_at slug path url
          comments_count public_reactions_count page_views_count
          published_timestamp body_markdown positive_reactions_count cover_image
          tag_list canonical_url reading_time_minutes user organization flare_tag
        ]

        expect(response.parsed_body.first.keys).to match_array(keys)
      end

      it "only returns flare tags for articles that have one" do
        stub_flare_tag
        flare_article = create(:article, user: user, tags: "discuss")
        other_article = create(:article, user: user, tags: "ruby")
        get "/api/articles/me", headers: headers
        articles_by_id = response.parsed_body.index_by { |a| a["id"] }
        expect(articles_by_id[flare_article.id]["flare_tag"]["name"]).to eq("discuss")
        expect(articles_by_id[other_article.id]).not_to have_key("flare_tag")
      end

      it "filters published vs unpublished articles across /me, /me/published, and /me/unpublished",
         :aggregate_failures do
        create(:article, published: false, published_at: nil, user: user)

        get "/api/articles/me", headers: headers
        expect(response.parsed_body.length).to eq(0)

        get "/api/articles/me/published", headers: headers
        expect(response.parsed_body.length).to eq(0)

        get "/api/articles/me/unpublished", headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "orders unpublished articles by reverse order when asking for unpublished articles" do
        older = create(:article, published: false, published_at: nil, user: user)
        newer = nil
        Timecop.travel(1.day.from_now) do
          newer = create(:article, published: false, published_at: nil, user: user)
        end
        get "/api/articles/me/unpublished", headers: headers
        expected_order = response.parsed_body.map.pluck("id")
        expect(expected_order).to eq([newer.id, older.id])
      end

      it "puts unpublished articles at the top when asking for all articles" do
        create(:article, user: user)
        create(:article, published: false, published_at: nil, user: user)
        get "/api/articles/me/all", headers: headers
        expected_order = response.parsed_body.pluck("published")
        expect(expected_order).to eq([false, true])
      end

      it "correctly returns reading time in minutes" do
        user_article = create(:article, user: user)

        get "/api/articles/me", headers: headers
        expect(response.parsed_body.first["reading_time_minutes"]).to eq(user_article.reading_time)
      end

      it "preloads user, profile, and organization before rendering" do
        user_article = create(:article, user: user)
        user_article.update_columns(organization_id: organization.id)

        expect_preloaded_articles_at_render("articles", include_organization: true) do
          get "/api/articles/me", headers: headers
        end

        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "POST /api/articles" do
    # As written, it's envisioned that the subject and these "let" statements create a valid
    # authentication and authorization.
    subject(:the_response) do
      # This looks a bit funny, I want to issue the request but test the response.  The "post"
      # method does not return a "response" object.
      post api_articles_path, params: { article: params }.to_json, headers: headers
      response
    end

    let(:api_secret) { create(:api_secret) }
    let(:user) { api_secret.user }
    let(:headers) { { "api-key" => api_secret.secret, "content-type" => "application/json" } }
    let(:params) { {} }

    context "when user suspended" do
      before { user.add_role(:suspended) }

      it { is_expected.to have_http_status(:unauthorized) }
    end

    context "when no api key provided" do
      let(:headers) { { "content-type" => "application/json" } }

      it { is_expected.to have_http_status(:unauthorized) }
    end

    context "when given invalid api key" do
      let(:headers) { { "api-key" => "no you're never gonna get it", "content-type" => "application/json" } }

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

      def post_article(**params)
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        params = default_params.merge params
        post api_articles_path, params: { article: params }.to_json, headers: headers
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
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        string_params = "this_string_is_definitely_not_a_hash"
        post api_articles_path, params: { article: string_params }.to_json, headers: headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "fails if params are unwrapped" do
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        post api_articles_path, params: { body_markdown: "Body", title: "Title" }.to_json, headers: headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "creates an unpublished article belonging to the user with only a title and returns its location",
         :aggregate_failures do
        title = Faker::Book.title
        expect do
          post_article(title: title)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)

        created_article = Article.find(response.parsed_body["id"])
        expect(created_article.user).to eq(user)
        expect(created_article.published).to be(false)
        expect(created_article.title).to eq(title)
        expect(response.location).not_to be_blank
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

      it "does not raise an error if article params are missing" do
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        expect do
          post api_articles_path, params: {}.to_json, headers: headers
        end.not_to raise_error
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "fails with a nil body markdown" do
        post_article(title: Faker::Book.title, body_markdown: nil)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "creates an article with ai_disclosure_level when enable_ai_disclosure is true" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "AI Post Body",
            ai_disclosure_level: "some_ai",
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        created_article = Article.find(response.parsed_body["id"])
        expect(created_article.ai_disclosure_level).to eq("some_ai")
        expect(response.parsed_body["ai_disclosure_level"]).to eq("some_ai")
        expect(response.parsed_body["ai_disclosure_label"]).to eq("AI-assisted")
      end

      it "ignores ai_disclosure_level param when enable_ai_disclosure is false" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false)
        expect do
          post_article(
            title: Faker::Book.title,
            body_markdown: "AI Post Body",
            ai_disclosure_level: "some_ai",
          )
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        created_article = Article.find(response.parsed_body["id"])
        expect(created_article.ai_disclosure_level).to eq("not_disclosed")
        expect(response.parsed_body["ai_disclosure_level"]).to eq("not_disclosed")
      end

      it "creates an article with ai_disclosure_level in front matter when enable_ai_disclosure is true" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
        body_markdown = "---\ntitle: Front Matter AI\nai_disclosure_level: fully_autonomous\n---\nPost content"
        expect do
          post_article(body_markdown: body_markdown)
          expect(response).to have_http_status(:created)
        end.to change(Article, :count).by(1)
        created_article = Article.find(response.parsed_body["id"])
        expect(created_article.ai_disclosure_level).to eq("fully_autonomous")
        expect(response.parsed_body["ai_disclosure_level"]).to eq("fully_autonomous")
        expect(response.parsed_body["ai_disclosure_label"]).to eq("Fully Autonomous")
      end
    end
  end

  describe "PUT /api/articles/:id" do
    let(:api_secret)   { create(:api_secret) }
    let(:user)         { api_secret.user }
    let(:article)      { create(:article, user: user, published: false, published_at: nil) }
    let(:path)         { api_article_path(article.id) }
    let(:organization) { create(:organization) }

    describe "when unauthorized" do
      it "fails with no api key" do
        put path, headers: { "content-type" => "application/json" }
        expect(response).to have_http_status(:unauthorized)
      end

      it "fails with the wrong api key" do
        put path, headers: { "api-key" => "foobar", "content-type" => "application/json" }
        expect(response).to have_http_status(:unauthorized)
      end

      it "fails with a failing secure compare" do
        allow(ActiveSupport::SecurityUtils)
          .to receive(:secure_compare).and_return(false)
        put path, headers: { "api-key" => api_secret.secret, "content-type" => "application/json" }
        expect(response).to have_http_status(:unauthorized)
      end
    end

    describe "when authorized" do
      let(:headers) { { "api-key" => api_secret.secret, "content-type" => "application/json" } }

      def put_article(**params)
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        put path, params: { article: params }.to_json, headers: headers
      end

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
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        params = { article: { title: "foobar" } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: headers
        expect(response).to have_http_status(:not_found)
      end

      it "lets a super admin update an article belonging to another user" do
        user.add_role(:super_admin)
        article = create(:article, user: create(:user))
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        params = { article: { title: "foobar" } }.to_json
        put "/api/articles/#{article.id}", params: params, headers: headers
        expect(response).to have_http_status(:ok)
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

      it "updates the tags" do
        expect do
          put_article(
            body_markdown: "something else here",
            tags: %w[meta discussion],
          )
          article.reload
        end.to change(article, :body_markdown) && change(article, :cached_tag_list)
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
          put "/api/articles/#{article.id}", params: params, headers: { "api-key" => api_secret.secret }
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
        article.update_columns(published: true, published_at: Time.current)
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
        put "/api/articles/#{article.id}", params: params, headers: headers
        expect(response).to have_http_status(:ok)
        expect(article.reload.edited_at).to be_nil
      end

      it "does not update the editing time after publication if changed by an admin" do
        user.add_role(:super_admin)
        new_article = create(:article, user: create(:user))
        params = { article: { title: Faker::Book.title } }.to_json
        expect do
          put "/api/articles/#{new_article.id}", params: params, headers: headers
          article.reload
        end.not_to change(article, :edited_at)
      end

      it "updates the editing time when updated after publication if the owner is an admin" do
        user.add_role(:super_admin)
        article.update_columns(edited_at: nil, published: true, published_at: Time.current)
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

      it "updates the ai_disclosure_level when enable_ai_disclosure is true" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
        expect do
          put_article(ai_disclosure_level: "some_ai")
          article.reload
        end.to change(article, :ai_disclosure_level).from("not_disclosed").to("some_ai")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["ai_disclosure_level"]).to eq("some_ai")
        expect(response.parsed_body["ai_disclosure_label"]).to eq("AI-assisted")
      end

      it "translates similar ai_disclosure_level terms like ai_generated on update" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
        expect do
          put_article(ai_disclosure_level: "ai_generated")
          article.reload
        end.to change(article, :ai_disclosure_level).from("not_disclosed").to("fully_autonomous")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["ai_disclosure_level"]).to eq("fully_autonomous")
        expect(response.parsed_body["ai_disclosure_label"]).to eq("Fully Autonomous")
      end

      it "does not update ai_disclosure_level when enable_ai_disclosure is false" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false)
        expect do
          put_article(ai_disclosure_level: "some_ai")
          article.reload
        end.not_to change(article, :ai_disclosure_level)
        expect(response).to have_http_status(:ok)
      end

      it "returns 422 for an unrecognized ai_disclosure_level when enable_ai_disclosure is true" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
        expect do
          put_article(ai_disclosure_level: "bogus")
          article.reload
        end.not_to change(article, :ai_disclosure_level)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"])
          .to eq("ai_disclosure_level must be one of: not_disclosed, no_ai, some_ai, fully_autonomous")
      end

      it "fails if params are not a Hash" do
        # Not using the nifty put_article helper method because it expects a Hash
        headers = { "api-key" => api_secret.secret, "content-type" => "application/json" }
        string_params = "this_string_is_definitely_not_a_hash"
        put path, params: { article: string_params }.to_json, headers: headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end

      it "fails when article is not saved" do
        put_article(title: nil, body_markdown: nil)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
      end
    end
  end

  describe "GET /api/articles/search" do
    before { article }

    it "returns CORS headers" do
      origin = "http://example.com"
      get "/api/articles/search", headers: { origin: origin }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(origin)
      expect(response.headers["Access-Control-Allow-Methods"]).to eq("HEAD, GET, OPTIONS")
      expect(response.headers["Access-Control-Expose-Headers"]).to be_empty
      expect(response.headers["Access-Control-Max-Age"]).to eq(2.hours.to_i.to_s)
    end

    it "sets Fastly Surrogate-Key and 1-hour cache control headers", :aggregate_failures do
      get "/api/articles/search"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Key"]).to include("articles", article.record_key)
      expect(response.headers["Surrogate-Control"]).to include("max-age=3600")
    end

    it "matches the Jbuilder fallback bit-for-bit on V0 search (single-hit and multi-hit)", :aggregate_failures do
      stub_flare_tag
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_results = []
        allow(ForemNative).to receive(:serialize_api_articles_search_json).and_wrap_original do |original, *args|
          original.call(*args).tap { |result| native_results << result }
        end

        article.update_columns(organization_id: organization.id, main_image: "https://example.com/cover.png")
        get "/api/articles/search"
        expect(response).to have_http_status(:ok)
        expect(native_results.length).to eq(1)
        single_native_body = response.body
        single_native_keys = response.headers["surrogate-key"].split.to_set

        allow(ForemNative).to receive(:available?).and_return(false)
        get "/api/articles/search"
        expect(response.body).to eq(single_native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(single_native_keys)

        allow(ForemNative).to receive(:available?).and_return(true)
        create(:article, organization: organization)
        get "/api/articles/search"
        expect(native_results.length).to eq(2)
        multi_native_body = response.body
        multi_native_keys = response.headers["surrogate-key"].split.to_set

        allow(ForemNative).to receive(:available?).and_return(false)
        get "/api/articles/search"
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
          published_timestamp user organization flare_tag reading_time_minutes
          language subforem_id ai_disclosure_level ai_disclosure_label
        ]

        expect(response.parsed_body.first.keys).to match_array keys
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
      get "/api/articles/search", params: { page: 1001 }
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]).to eq("Page depth limited to 1000 without an API key")
    end

    it "allows requests with page greater than 1000 with a valid API key" do
      user = create(:user)
      api_secret = create(:api_secret, user: user)
      get "/api/articles/search", params: { page: 1001 }, headers: { "api-key" => api_secret.secret }
      expect(response).to have_http_status(:ok)
    end

    it "rejects requests whose pagination offset exceeds 30000 without an API key", :aggregate_failures do
      get "/api/articles/search", params: { page: 32, per_page: 1000 }
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]).to eq("Pagination offset limited to 30000 without an API key")
      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end

    it "allows requests whose pagination offset exceeds 30000 with a valid API key" do
      user = create(:user)
      api_secret = create(:api_secret, user: user)
      get "/api/articles/search", params: { page: 32, per_page: 1000 }, headers: { "api-key" => api_secret.secret }
      expect(response).to have_http_status(:ok)
    end

    it "returns flare tag in the response" do
      stub_flare_tag
      get "/api/articles/search"
      response_article = response.parsed_body.first
      expect(response_article["flare_tag"]).to be_present
      expect(response_article["flare_tag"].keys).to eq(%w[name bg_color_hex text_color_hex])
      expect(response_article["flare_tag"]["name"]).to eq("discuss")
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
end
