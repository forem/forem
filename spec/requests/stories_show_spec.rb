# spec/requests/stories_show_spec.rb

require "rails_helper"
require "request_store"

RSpec.describe "StoriesShow" do
  let(:user) { create(:user) }
  let(:org)  { create(:organization) }
  let(:article) { create(:article, user: user) }

  def create(name, *traits, **options)
    return super(:user, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:user] ||= user unless options.key?(:user_id)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    Array.new(amount) { create(name, *traits, **options) }
  end

  describe "GET /:username/:slug (articles)" do
    it "renders default article metadata, share link, narrow SQL projection, and date classes", :aggregate_failures do
      path_queries = []
      negative_comment_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        path_queries << payload[:sql] if payload[:sql].include?(%("articles"."path" =))
        negative_comment_queries << payload[:sql] if payload[:sql].include?("score < 0")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get article.path }

      share_url = "https://s2f.kytta.dev/?text=#{CGI.escape(URL.article(article))}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(article.title), share_url, "date-no-year")
      expect(response.body).not_to include("noindex", %("canonical" href=""))
      expect(path_queries).not_to be_empty
      expect(path_queries).to all(
        include(%("articles"."processed_html"))
          .and(exclude("semantic_embedding"))
          .and(exclude("reading_list_document"))
          .and(include(%("articles"."cached_user")))
          .and(include(%("articles"."cached_organization"))),
      )
      expect(negative_comment_queries).to be_empty

      article.update_column(:published_at, 1.year.ago)
      get article.path
      expect(response.body).not_to include("date-no-year")
    end

    it "redirects user-path requests for org articles with surrogate keys, narrow slug query, and ?i=i handling",
       :aggregate_failures do
      old_path = article.path
      article.update(organization: org)
      slug_queries = []
      callback = lambda do |*, payload|
        slug_queries << payload[:sql] if payload[:sql].include?(%("articles"."slug" =))
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get old_path }

      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(article.path)
      expect(response.body).not_to redirect_to("#{article.path}?i=i")
      expect(response.headers["Surrogate-Key"]).to include(article.record_key, org.record_key)
      expect(slug_queries).not_to be_empty
      expect(slug_queries).to all(exclude("body_markdown").and(exclude(%("articles".*))))

      get "#{old_path}?i=i"
      expect(response).to have_http_status(:moved_permanently)
      expect(response.body).to redirect_to("#{article.path}?i=i")

      get "#{old_path}?i=j"
      expect(response).to have_http_status(:moved_permanently)
      expect(response.body).to redirect_to(article.path)
      expect(response.body).not_to redirect_to("#{article.path}?i=j")
    end

    # Full SQL projection edge cases (blank, Unicode whitespace, threshold) are covered in
    # spec/decorators/article_decorator_spec.rb.
    it "projects long_markdown without loading Markdown on article paths and custom domains", :aggregate_failures do
      organization = create(:organization, custom_domain: "blog.example.com")
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
      org_article = create(:article, user: user, organization: organization, published: true)
      markdown_cases = ["a" * 900, "a" * 901]

      [[article, article.path], [org_article, "http://blog.example.com/#{org_article.slug}"]].each do |record, url|
        markdown_cases.each do |markdown|
          record.update_column(:body_markdown, markdown)
          get url

          expect(response).to have_http_status(:ok)
          loaded_article = controller.instance_variable_get(:@article).object
          expected_long_markdown = markdown.size > ArticleDecorator::LONG_MARKDOWN_THRESHOLD
          expect(loaded_article.has_attribute?(:body_markdown)).to be(false)
          expect(loaded_article[:long_markdown]).to eq(expected_long_markdown)
          expect(response.body.include?("below-post-bb")).to eq(expected_long_markdown)
        end
      end
    end

    it "skips discussion_locks and context_notes queries when absent and loads them when present",
       :aggregate_failures do
      queries = []
      callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get article.path }

      expect(response).to have_http_status(:ok)
      expect(queries.none? { |sql| sql.include?('FROM "discussion_locks"') }).to be(true)
      expect(queries.none? { |sql| sql.include?('FROM "context_notes"') }).to be(true)
      loaded_article = controller.instance_variable_get(:@article).object
      expect(loaded_article.association(:discussion_lock)).to be_loaded
      expect(loaded_article.association(:context_notes)).to be_loaded

      discussion_lock = create(:discussion_lock, article: article, locking_user: user, reason: "Locked for testing")
      context_note = create(:context_note, article: article, content: "<p>Helpful context note</p>")

      get article.path

      expect(response).to have_http_status(:ok)
      expect(controller.instance_variable_get(:@discussion_lock)).to eq(discussion_lock)
      expect(controller.instance_variable_get(:@context_note)).to eq(context_note)
      expect(response.body).to include("Locked for testing", "Helpful context note")
    end

    it "preserves the article JSON response with the narrower show projection" do
      article.update_column(:body_html, "<p>Legacy article HTML</p>")

      get article.path, headers: { "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(
        "id" => article.id,
        "title" => article.title,
        "body_html" => "<p>Legacy article HTML</p>",
        "created_at" => article.created_at.as_json,
        "updated_at" => article.updated_at.as_json,
      )
    end

    it "renders organization and author details without the serialized feed snapshots" do
      article.update!(organization: org)

      get article.path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(org.name), CGI.escapeHTML(user.name))
      expect(response.body).to include(article.processed_html_final)
      expect(response.headers["Surrogate-Key"].split).to include(article.record_key, org.record_key)
    end

    # Full preamble/auth matrix is unit-tested in spec/decorators/article_decorator_spec.rb.
    it "renders title tag and search_optimized_title_preamble based on auth state", :aggregate_failures do
      default_title = "<title>#{CGI.escapeHTML(article.title)} - #{community_name}</title>"
      preamble_title = "<title>Hey this is a test: #{CGI.escapeHTML(article.title)} - #{community_name}</title>"
      preamble_span = '<span class="fs-xl color-base-70 block">Hey this is a test</span>'

      article.update_column(:search_optimized_title_preamble, "Hey this is a test")
      sign_in user
      get article.path
      expect(response.body).to include(default_title)
      expect(response.body).not_to include(preamble_span)

      sign_out user
      get article.path
      expect(response.body).to include(preamble_title, preamble_span)
    end

    it "renders wrapper content classes and reads the article's tag colors in one cache batch", :aggregate_failures do
      tagged_article = create(:article, user: user, with_tags: true)
      allow(Rails.cache).to receive(:fetch).and_call_original
      allow(Rails.cache).to receive(:fetch_multi).and_call_original

      get tagged_article.path

      tags = tagged_article.decorate.cached_tag_list_array
      tag_color_keys = tags.map { |tag| "view-helper-#{tag}/tag_colors" }
      expect(Rails.cache).to have_received(:fetch_multi).with(*tag_color_keys, expires_in: 5.hours).once
      expect(Rails.cache).not_to have_received(:fetch).with(a_string_ending_with("/tag_colors"), any_args)
      expect(response.body).to include(*tags.map { |tag| %(href="/t/#{tag}") })
      expect(response.body).to include(" #{tags.map { |tag| "articletag-#{tag}" }.join(' ')}")
      expect(response.body).to include(" articleuser-#{tagged_article.user_id}")
    end

    it "renders second and third users if present" do
      # 3rd user doesn't seem to get rendered for some reason
      user2 = create(:user)
      article.update(co_author_ids: [user2.id])
      get article.path
      expect(response.body).to include %(with <a class="crayons-link" href="#{user2.path}">)
    end

    # Title length classification tiers are unit-tested in spec/decorators/article_decorator_spec.rb.
    it "renders articles of long length without breaking" do
      article.update_column(:title, (0...118).map { rand(65..90).chr }.join)
      get article.path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include "title"
    end

    it "redirects renamed users via existence query across single and double renames, and 404s on missing slugs",
       :aggregate_failures do
      old_username = user.username
      middle_username = "new_hotness_#{rand(10_000)}"
      user.update_columns(username: middle_username, old_username: old_username, old_old_username: user.old_username)

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?(%("articles"."slug")) }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get "/#{old_username}/#{article.slug}"
      end

      expect(response).to have_http_status(:moved_permanently)
      expect(response.body).to redirect_to("/#{middle_username}/#{article.slug}")
      scoped_to_user = /FROM "articles" WHERE "articles"."user_id"/
      expect(queries).to include(a_string_matching(/SELECT 1 AS one #{scoped_to_user.source}/))
      expect(queries).not_to include(a_string_matching(/SELECT "articles"\.\* #{scoped_to_user.source}/))

      newest_username = "new_new_username_#{rand(10_000)}"
      user.update_columns(username: newest_username, old_username: middle_username, old_old_username: old_username)
      article.update_column(:path, "/#{newest_username}/#{article.slug}")

      [old_username, middle_username].each do |previous_username|
        get "/#{previous_username}/#{article.slug}"
        expect(response).to have_http_status(:moved_permanently)
        expect(response.body).to redirect_to("/#{newest_username}/#{article.slug}")
      end

      other_user = create(:user)
      other_old_username = other_user.username
      other_user.update_columns(username: "other_new_#{rand(10_000)}", old_username: other_old_username)
      expect { get "/#{other_old_username}/#{article.slug}" }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "renders canonical url when present" do
      article.update_column(:canonical_url, "https://example.com/canonical-post")
      get article.path
      expect(response.body).to include(%("canonical" href="https://example.com/canonical-post"))
    end

    it "handles invalid slug characters" do
      path = article.path
      relation = instance_double(ActiveRecord::Relation)
      allow(Article).to receive(:includes).with(:organization, user: :profile).and_return(relation)
      excluded_columns = %w[body_markdown semantic_embedding reading_list_document]
      selected_columns = Article.column_names - excluded_columns
      allow(relation).to receive(:select).with(*selected_columns, *StoriesController::ARTICLE_SHOW_PROJECTIONS)
        .and_return(relation)
      allow(relation).to receive(:find_by).with(path: path).and_raise(ArgumentError)
      get path

      expect(response).to have_http_status(:bad_request)
    end

    # Full skip_indexing? matrix is unit-tested in spec/models/article_spec.rb.
    it "renders noindex for low-score articles and omits it for commented intermediate scores", :aggregate_failures do
      article.update_column(:score, -5)
      get article.path
      expect(response.body).to include("noindex")

      article.update_column(:score, 3)
      user.update_column(:comments_count, 1)
      get article.path
      expect(response.body).not_to include("noindex")
    end

    it "renders og:image with main image if present ahead of social", :aggregate_failures do
      main_image = "https://example.com/main.jpg"
      social_image = "https://example.com/image.jpg"
      article.update_columns(main_image: main_image, social_image: social_image)

      get article.path
      expect(response.body).to include(%(property="og:image" content="#{main_image}"))

      article.update_column(:main_image, nil)
      get article.path
      expect(response.body).to include(%(property="og:image" content="#{social_image}"))
    end

    it "marks only the pinned article as pinned while looking up PinnedArticle.id once", :aggregate_failures do
      PinnedArticle.set(article)
      allow(PinnedArticle).to receive(:id).and_call_original

      get article.path
      expect(response.body).to match(/data-pinned[\s>]/)
      expect(PinnedArticle).to have_received(:id).once

      PinnedArticle.set(create(:article))
      get article.path
      expect(response.body).not_to match(/data-pinned[\s>]/)
    end

    it "reuses the loaded comment tree for the hidden negative comments notice without a score < 0 query" do
      create(:comment, commentable: article, score: -5)
      article.reload

      negative_comment_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        negative_comment_queries << payload[:sql] if payload[:sql].include?("score < 0")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get article.path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Some comments may only be visible to logged-in visitors")
      expect(negative_comment_queries).to be_empty
    end

    it "loads the series articles with a single query when rendering the series switcher" do
      collection = create(:collection, user: user)
      series_article = create(:article, user: user, with_collection: collection)
      base_attributes = series_article.attributes.except("id", "tag_list")
      inserted_paths = Array.new(5) do |index|
        slug = "series-part-#{index + 2}"
        path = "/#{user.username}/#{slug}"
        Article.insert!(base_attributes.merge("title" => "Series Part #{index + 2}", "slug" => slug, "path" => path))
        path
      end

      collection_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        collection_queries << payload[:sql] if payload[:sql].include?(%("articles"."collection_id" =))
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get series_article.path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("series-switcher")
      expect(response.body).to include("6 Part Series")
      ([series_article.path] + inserted_paths).each { |path| expect(response.body).to include(path) }
      expect(collection_queries.size).to eq(1)
    end

    context "when subforem logic is triggered by RequestStore" do
      let!(:subforem) { create(:subforem, domain: "www.example.com") }
      let!(:default_subforem) { create(:subforem) }

      before do
        RequestStore.store[:default_subforem_id] = default_subforem.id
      end

      after do
        RequestStore.store[:subforem_id] = nil
        RequestStore.store[:default_subforem_id] = nil
        RequestStore.store[:subforem_domain] = nil
      end

      it "redirects only when the article subforem mismatches RequestStore", :aggregate_failures do
        other_subforem = create(:subforem, domain: "other.com")

        article.update_column(:subforem_id, other_subforem.id)
        get article.path
        expect(response).to have_http_status(:moved_permanently)
        expect(response.body).to redirect_to URL.article(article)

        article.update_column(:subforem_id, subforem.id)
        RequestStore.store[:subforem_id] = subforem.id
        RequestStore.store[:subforem_domain] = subforem.domain
        get article.path
        expect(response).to have_http_status(:ok)

        RequestStore.store[:subforem_id] = nil
        RequestStore.store[:subforem_domain] = nil
        article.update_column(:subforem_id, nil)
        allow(Subforem).to receive(:cached_id_by_domain).with("www.example.com").and_return(other_subforem.id)
        get article.path
        expect(response).to have_http_status(:moved_permanently)

        allow(Subforem).to receive(:cached_id_by_domain).and_call_original
        allow(Subforem).to receive(:cached_default_id).and_return(subforem.id)
        get article.path
        expect(response).not_to have_http_status(:moved_permanently)
      end
    end
  end

  describe "GET /:username/:slug (unpublished or scheduled preview redirect)" do
    let(:unpublished_article) { create(:article, user: user, published: false) }
    let(:scheduled_article) { create(:article, user: user, published: true, published_at: 1.day.from_now) }
    let(:other_user) { create(:user) }
    let(:admin_user) { create(:user, :admin) }

    context "when user is not signed in" do
      it "raises 404 without a valid preview param and renders uncached with a valid preview param",
         :aggregate_failures do
        expect { get unpublished_article.path }.to raise_error(ActiveRecord::RecordNotFound)
        expect { get "#{unpublished_article.path}?preview=invalid" }.to raise_error(ActiveRecord::RecordNotFound)
        expect { get scheduled_article.path }.to raise_error(ActiveRecord::RecordNotFound)

        get "#{unpublished_article.path}?preview=#{unpublished_article.password}"
        expect(response).to have_http_status(:ok)
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")
      end
    end

    context "when user is signed in without edit permissions" do
      before { sign_in other_user }

      it "raises 404 for unpublished and scheduled articles without a valid preview param", :aggregate_failures do
        expect { get unpublished_article.path }.to raise_error(ActiveRecord::RecordNotFound)
        expect { get "#{unpublished_article.path}?preview=invalid" }.to raise_error(ActiveRecord::RecordNotFound)
        expect { get scheduled_article.path }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "when user is signed in as the author" do
      before { sign_in user }

      it "redirects unpublished and scheduled articles to the preview URL while preserving query params",
         :aggregate_failures do
        get unpublished_article.path
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("#{unpublished_article.path}?preview=#{unpublished_article.password}")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")

        get "#{unpublished_article.path}?preview=wrong_token"
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("#{unpublished_article.path}?preview=#{unpublished_article.password}")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")

        get "#{unpublished_article.path}?i=i"
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("#{unpublished_article.path}?i=i&preview=#{unpublished_article.password}")

        get scheduled_article.path
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("#{scheduled_article.path}?preview=#{scheduled_article.password}")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")
      end
    end

    context "when user is signed in as an admin" do
      before { sign_in admin_user }

      it "redirects unpublished article without preview param to preview URL" do
        get unpublished_article.path
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("#{unpublished_article.path}?preview=#{unpublished_article.password}")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")
      end
    end

    context "when user is an organization admin for an org unpublished article" do
      let(:org_admin) { create(:user) }
      let(:org_unpublished_article) { create(:article, user: user, organization: org, published: false) }

      before do
        create(:organization_membership, user: org_admin, organization: org, type_of_user: :admin)
        sign_in org_admin
      end

      it "redirects unpublished article to preview URL" do
        get org_unpublished_article.path
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("#{org_unpublished_article.path}?preview=#{org_unpublished_article.password}")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")
      end
    end

    context "when author is suspended" do
      before do
        user.add_role(:suspended)
        sign_in user
      end

      it "raises 404 for unpublished article without preview param" do
        expect { get unpublished_article.path }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "when on a custom domain" do
      let(:custom_org) { create(:organization, custom_domain: "custom.example.com") }
      let(:custom_article) { create(:article, user: user, organization: custom_org, published: false) }

      before do
        sign_in user
      end

      it "redirects to custom domain preview URL for authorized user" do
        get "/#{custom_article.slug}",
            headers: { "Host" => "custom.example.com" },
            env: { "forem.custom_domain_org" => custom_org }
        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("/#{custom_article.slug}?preview=#{custom_article.password}")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).to include("private")
      end

      it "scopes darkened custom-domain search icon color to light theme and preserves dark theme color" do
        custom_org.update!(bg_color_hex: "#d7ff64", text_color_hex: "#111111")
        published_article = create(:article, user: user, organization: custom_org, published: true)

        get "/#{published_article.slug}",
            headers: { "Host" => "custom.example.com" },
            env: { "forem.custom_domain_org" => custom_org }

        expect(response).to have_http_status(:ok)
        expect(response.body).to match(
          /body:not\(\.dark-theme\)\s+#topbar\s+\.crayons-header--search\s+\.c-btn\s*\{\s*color:\s*#61732d/i,
        )
        expect(response.body).to match(
          /body\.dark-theme\s+#topbar\s+\.crayons-header--search\s+\.c-btn\s*\{\s*color:\s*#d7ff64/i,
        )
      end
    end
  end

  describe "GET /:username (org)" do
    it "redirects to the appropriate page if given an organization's old slug" do
      original_slug = org.slug
      org.update(slug: "somethingnew")
      get "/#{original_slug}"
      expect(response.body).to redirect_to org.path
      expect(response).to have_http_status(:moved_permanently)
    end

    it "redirects to the appropriate page if given an organization's old old slug" do
      original_slug = org.slug
      org.update(slug: "somethingnew")
      org.update(slug: "anothernewslug")
      get "/#{original_slug}"
      expect(response.body).to redirect_to org.path
      expect(response).to have_http_status(:moved_permanently)
    end

    context "when the organization has a cover image" do
      before { org.update!(cover_image: fixture_file_upload("800x600.png", "image/png")) }

      it "serves the cover at 1600px for 1x screens and 3200px for 2x screens" do
        allow(Images::Optimizer).to receive(:call).and_call_original

        get org.path

        expect(response).to have_http_status(:ok)
        expect(Images::Optimizer).to have_received(:call)
          .with(a_string_including("organization/cover_image/#{org.id}"), hash_including(width: 1600))
        expect(Images::Optimizer).to have_received(:call)
          .with(a_string_including("organization/cover_image/#{org.id}"), hash_including(width: 3200))
        expect(response.body).to include("image-set(")
      end
    end

    context "with comment cue popup data attributes" do
      it "renders cue data attributes when the flag is fully enabled globally" do
        allow(FeatureFlag).to receive(:enabled?).and_call_original
        allow(FeatureFlag).to receive(:enabled?).with(:comment_cue_popup).and_return(true)

        get article.path

        expect(response.body).to include("data-cue-message=")
        expect(response.body).to include("data-cue-close-label=")
      end

      it "omits cue data attributes when the flag is off" do
        allow(FeatureFlag).to receive(:enabled?).and_call_original
        allow(FeatureFlag).to receive(:enabled?).with(:comment_cue_popup).and_return(false)

        get article.path

        expect(response.body).not_to include("data-cue-message=")
        expect(response.body).not_to include("data-cue-close-label=")
      end
    end

    it "renders the organization's generated social_image in og:image and twitter:image:src when present" do
      org.update_column(:social_image, "https://example.com/org-social-card.png")

      get org.path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('property="og:image" content="https://example.com/org-social-card.png"')
      expect(response.body).to include('name="twitter:image:src" content="https://example.com/org-social-card.png"')
    end

    it "projects author roles without separate users_roles queries or role_names cache reads",
       :aggregate_failures do
      FeatureFlag.enable(:subscriber_icon)
      FeatureFlag.enable(:community_favorites)
      article_path = article.path
      memory_cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_cache)
      allow(memory_cache).to receive(:fetch).and_call_original

      role_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        role_queries << payload[:sql] if payload[:sql].include?('"users_roles"')
      end

      # Cold cache: zero separate users_roles queries and zero role_names cache reads
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get article_path }

      expect(response).to have_http_status(:ok)
      expect(role_queries).to be_empty
      expect(memory_cache).not_to have_received(:fetch).with("user-#{user.id}/role_names", any_args)
      expect(response.body).not_to include(
        "c-indicator--danger",
        'class="subscription-icon"',
        'class="community-leader-icon"',
      )

      # Subscriber and community leader icons render from projected roles without Redis/SQL lookups
      user.add_role(:base_subscriber)
      user.add_role(:community_leader_level_1)
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get article_path }
      expect(response).to have_http_status(:ok)
      expect(role_queries).to be_empty
      expect(memory_cache).not_to have_received(:fetch).with("user-#{user.id}/role_names", any_args)
      expect(response.body).to include('class="subscription-icon"', 'class="community-leader-icon"')

      # Resource-scoped :spam role and stale positive cache do not falsely block or badge the author
      user.add_role(:spam, article)
      memory_cache.write("user-#{user.id}/role_names", ["spam"])
      get article.path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("c-indicator--danger")

      # Global :spam author is still hidden from public visitors even if role_names has a stale negative
      user.add_role(:spam)
      memory_cache.write("user-#{user.id}/role_names", [])
      expect { get article.path }.to raise_error(ActiveRecord::RecordNotFound)

      admin = create(:user, :super_admin)
      sign_in admin
      get article.path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("c-indicator--danger")
    ensure
      FeatureFlag.disable(:subscriber_icon)
      FeatureFlag.disable(:community_favorites)
    end

    it "projects author brand_color1 and adjacent_sponsors_permitted without a separate users_settings query",
       :aggregate_failures do
      BillboardPlacementAreaConfig.create!(placement_area: "post_comments", fully_cached: true)
      user.setting.update_column(:brand_color1, "#123456")

      setting_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        setting_queries << payload[:sql] if payload[:sql].include?('FROM "users_settings"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get article.path }

      expect(response).to have_http_status(:ok)
      expect(setting_queries).to be_empty
      expected_custom = Color::CompareHex.new(["#123456", "#ffffff"]).brightness(0.88)
      expect(response.body).to include("border-top-color: #{expected_custom};")
      expect(response.body).to include("\"#{billboard_path(placement_area: :post_comments)}\"")

      user.setting.update_columns(brand_color1: "", permit_adjacent_sponsors: false)
      setting_queries.clear
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get article.path }

      expect(response).to have_http_status(:ok)
      expect(setting_queries).to be_empty
      assigned = user.decorate.assigned_color
      expected_fallback = Color::CompareHex.new([assigned[:bg], assigned[:text]]).brightness(0.88)
      expect(response.body).to include("border-top-color: #{expected_fallback};")
      opted_out_url = article_billboard_path(
        username: article.username,
        slug: article.slug,
        placement_area: :post_comments,
      )
      expect(response.body).to include("\"#{opted_out_url}\"")

      org_article = create(:article, user: user, organization: org)
      setting_queries.clear
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get org_article.path }

      expect(response).to have_http_status(:ok)
      expect(setting_queries).to be_empty
      org_colors = org.decorate.enriched_colors
      expected_org = Color::CompareHex.new([org_colors[:bg], org_colors[:text]]).brightness(0.88)
      expect(response.body).to include("border-top-color: #{expected_org};")
    end
  end

  describe "CSRF tokens on edge-cached signed-in pages" do
    around do |example|
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = original
    end

    before do
      sign_in user
      cookies["remember_user_token"] = "remember-token"
    end

    # The comment form ships a static "NOTHING" placeholder that client code replaces at runtime.
    def embedded_authenticity_tokens
      response.body.scan(/name="authenticity_token" value="([^"]*)"/).flatten - ["NOTHING"]
    end

    it "does not embed a per-session authenticity_token in a cached article page", :aggregate_failures do
      get article.path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Control"]).to be_present
      expect(response.headers["Cache-Control"]).to eq("public, no-cache")
      expect(response.body).to include('id="hide-comments-modal__form"')
      expect(embedded_authenticity_tokens).to be_empty
      expect(response.body).not_to include('name="csrf-token"')
    end

    it "does not embed a per-session authenticity_token in a cached profile page", :aggregate_failures do
      get user.path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Control"]).to be_present
      expect(embedded_authenticity_tokens).to be_empty
      expect(response.body).not_to include('name="csrf-token"')
    end
  end

  describe "GET /:username (user)" do
    it "renders the user's generated social_image in og:image and twitter:image:src when present" do
      user.profile.update_column(
        :data,
        user.profile.data.merge("social_image" => "https://example.com/user-social-card.png"),
      )

      get user.path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('property="og:image" content="https://example.com/user-social-card.png"')
      expect(response.body).to include('name="twitter:image:src" content="https://example.com/user-social-card.png"')
    end

    it "falls back to Settings::General.main_social_image when social_image is blank" do
      allow(Settings::General).to receive(:main_social_image).and_return("https://example.com/default-main-social.png")

      get user.path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('property="og:image" content="https://example.com/default-main-social.png"')
    end
  end
end
