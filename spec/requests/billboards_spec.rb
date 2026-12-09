require "rails_helper"

RSpec.describe "Billboards" do
  let(:user)    { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

  let(:max_age) { 3.minutes.to_i }
  let(:stale_if_error) { 26_400 }

  def create_billboard(**options)
    defaults = {
      approved: true,
      published: true,
      display_to: :all,
      color: "#FF5733"
    }
    defaults[:organization] = nil unless options.key?(:organization) || options.key?(:organization_id)
    create(:billboard, **options.reverse_merge(defaults))
  end

  describe "billboard delivery columns" do
    it "omits unused columns across selection strategies and caching modes", :aggregate_failures do
      area = "post_fixed_bottom"
      billboard = create_billboard(placement_area: area, special_behavior: :persistent,
                                   minimized_body_markdown: "Synthetic minimized content")
      config = BillboardPlacementAreaConfig.create!(placement_area: area, fully_cached: false)
      allow(FeatureFlag).to receive(:enabled?).and_call_original
      allow(FeatureFlag).to receive(:enabled?).with(:article_id_adjusted_weight).and_return(true)

      [false, true].product(%w[random_selection weighted_performance new_and_priority new_only]) do |cached, strategy|
        config.update!(fully_cached: cached)
        allow(BillboardPlacementAreaConfig).to receive(:selection_weights_for).with(area)
          .and_return(strategy => 1)
        path = if cached
                 billboard_path(placement_area: area)
               else
                 article_billboard_path(username: article.username, slug: article.slug, placement_area: area)
               end
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "display_ads"') }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get path }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(billboard.processed_html, billboard.minimized_processed_html)
        expect(queries).not_to be_empty
        expect(queries.join("\n")).not_to include('"display_ads".*', '"body_markdown"', '"minimized_body_markdown"')
        projections = queries.filter_map { |sql| sql[/SELECT (.*?) FROM "display_ads"/m, 1] }
        expect(projections).not_to be_empty
        expect(projections.join("\n")).not_to include(
          '"display_ads"."name"', '"display_ads"."clicks_count"',
          '"display_ads"."exclude_article_ids"', '"display_ads"."target_role_names"'
        )
      end
    end
  end

  describe "GET /:username/:slug/billboards/:placement_area with role-based filtering" do
    before do
      allow(user).to receive(:cached_role_names).and_return(%w[editor moderator])
      sign_in user
    end

    it "filters billboards by target_role_names and exclude_role_names", :aggregate_failures do
      billboard = create_billboard(placement_area: "post_comments", target_role_names: ["editor"])
      path = article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")

      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(billboard.processed_html)

      billboard.update_columns(target_role_names: [], exclude_role_names: ["moderator"])
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(billboard.processed_html)

      billboard.update_columns(target_role_names: ["admin"], exclude_role_names: [])
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(billboard.processed_html)

      billboard.update_columns(target_role_names: [], exclude_role_names: ["admin"])
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(billboard.processed_html)

      billboard.update_columns(target_role_names: [], exclude_role_names: [])
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(billboard.processed_html)
    end
  end

  describe "GET /:username/:slug/billboards/:color" do
    it "includes the appropriate border style for fixed, non-fixed, and blank-color billboards", :aggregate_failures do
      billboard = create_billboard(placement_area: "post_fixed_bottom")
      get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_fixed_bottom")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("border: 1px solid #{billboard.color}; border-bottom: none")

      billboard.update_columns(placement_area: "post_comments")
      get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("border: 1px solid #{billboard.color}")

      billboard.update_columns(color: "")
      get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("border-top: calc(9px + 0.5vw) solid", "border: 1px solid")
    end
  end

  describe "GET /:username/:slug/billboards/:placement_area" do
    let(:billboard) { create_billboard(placement_area: "post_comments") }

    # rubocop:disable RSpec/NestedGroups
    context "when client geolocation is present" do
      let(:client_in_alberta_canada) { { "X-Client-Geo" => "CA-AB", "X-Cacheable-Client-Geo" => "CA" } }
      let(:client_in_california_usa) { { "X-Client-Geo" => "US-CA", "X-Cacheable-Client-Geo" => "US" } }

      let!(:canada_billboard) { create_billboard(placement_area: "sidebar_left", target_geolocations: "CA") }
      let!(:california_billboard) { create_billboard(placement_area: "sidebar_left", target_geolocations: "US-CA") }

      before do
        allow(FeatureFlag).to receive(:enabled?).with(:billboard_location_targeting).and_return(true)
      end

      context "with signed-in user" do
        before do
          sign_in user
        end

        it "returns only billboards targeting their location and does not set Vary header", :aggregate_failures do
          get article_billboard_path(username: article.username, slug: article.slug, placement_area: "sidebar_left"),
              headers: client_in_alberta_canada

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(canada_billboard.processed_html)
          expect(response.body).not_to include(california_billboard.processed_html)
          expect(response.headers["Vary"]).not_to include("X-Client-Geo", "X-Cacheable-Client-Geo")

          get article_billboard_path(username: article.username, slug: article.slug, placement_area: "sidebar_left"),
              headers: client_in_california_usa

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(california_billboard.processed_html)
          expect(response.body).not_to include(canada_billboard.processed_html)
        end
      end

      context "without signed-in user" do
        it "filters billboards more specific than cacheable geo and sets Vary header", :aggregate_failures do
          get article_billboard_path(username: article.username, slug: article.slug, placement_area: "sidebar_left"),
              headers: client_in_california_usa

          expect(response).to have_http_status(:ok)
          # X-Cacheable-Client-Geo is set to all of the US, so billboards targeted at a single state are filtered out
          expect(response.body).to be_empty
          expect(response.headers["Vary"]).not_to include("X-Client-Geo")
          expect(response.headers["Vary"]).to include("X-Cacheable-Client-Geo")

          get article_billboard_path(username: article.username, slug: article.slug, placement_area: "sidebar_left"),
              headers: { "X-Client-Geo" => "US-CA", "X-Cacheable-Client-Geo" => "US-CA" }

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(california_billboard.processed_html)
          expect(response.body).not_to include(canada_billboard.processed_html)
        end
      end
    end
    # rubocop:enable RSpec/NestedGroups

    context "when signed in" do
      it "does not set surrogate key, x-accel-expires, or Fastly cache control headers", :aggregate_failures do
        billboard
        sign_in user
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")

        expect(response.headers["Surrogate-key"]).to be_nil
        expect(response.headers["x-accel-expires"]).to be_nil
        expect(response.headers.to_hash).not_to include(
          "Cache-Control" => "public, no-cache",
          "Surrogate-Control" => "max-age=#{max_age}, stale-if-error=#{stale_if_error}",
        )
      end
    end

    context "when signed out" do
      it "renders the billboard without hidden attribute and sets edge cache headers", :aggregate_failures do
        billboard
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(billboard.processed_html, 'data-placement-area="post_comments"')
        expect(response.body).not_to include("data-placement-hidden")
        expect(response.headers["Surrogate-Key"].split).to eq(
          ["display_ads/#{billboard.id}", "billboard_responses", "billboard_responses/post_comments"],
        )
        expect(response.headers["X-Accel-Expires"]).to eq(max_age.to_s)
        expect(response.headers.to_hash).to include(
          "Cache-Control" => "public, no-cache",
          "Surrogate-Control" => "max-age=#{max_age}, stale-if-error=#{stale_if_error}",
        )
      end
    end

    context "when signed out with custom cache expiry config" do
      let(:custom_cache_expiry) { 600 } # 10 minutes

      before do
        BillboardPlacementAreaConfig.create!(
          placement_area: "post_comments",
          signed_in_rate: 100,
          signed_out_rate: 100,
          cache_expiry_seconds: custom_cache_expiry,
        )
      end

      it "applies configured, area-specific, zero, and default cache expiry headers", :aggregate_failures do
        billboard
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response.headers["X-Accel-Expires"]).to eq(custom_cache_expiry.to_s)
        expect(response.headers["Surrogate-Control"]).to eq(
          "max-age=#{custom_cache_expiry}, stale-if-error=#{stale_if_error}",
        )

        create_billboard(placement_area: "sidebar_left")
        BillboardPlacementAreaConfig.create!(
          placement_area: "sidebar_left",
          signed_in_rate: 100,
          signed_out_rate: 100,
          cache_expiry_seconds: 120,
        )
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "sidebar_left")
        expect(response.headers["X-Accel-Expires"]).to eq("120")
        expect(response.headers["Surrogate-Control"]).to eq("max-age=120, stale-if-error=#{stale_if_error}")

        BillboardPlacementAreaConfig.find_by(placement_area: "post_comments").update!(cache_expiry_seconds: 0)
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response.headers["X-Accel-Expires"]).to eq("0")
        expect(response.headers["Surrogate-Control"]).to eq("max-age=0, stale-if-error=#{stale_if_error}")

        create_billboard(placement_area: "post_sidebar")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_sidebar")
        default_expiry = BillboardPlacementAreaConfig::DEFAULT_BILLBOARD_CACHE_EXPIRY_SECONDS
        expect(response.headers["X-Accel-Expires"]).to eq(default_expiry.to_s)
        expect(response.headers["Surrogate-Control"]).to eq(
          "max-age=#{default_expiry}, stale-if-error=#{stale_if_error}",
        )
      end
    end

    # rubocop:disable RSpec/NestedGroups
    context "when the placement area is hidden by default" do
      before do
        BillboardPlacementAreaConfig.create!(placement_area: "post_comments", hidden_by_default: true)
      end

      it "renders data-placement-hidden across default, plain, persistent minimized, and area-specific templates",
         :aggregate_failures do
        billboard
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response.body).to include(
          billboard.processed_html, 'data-placement-area="post_comments"', 'data-placement-hidden="true"'
        )

        billboard.update_column(:template, "plain")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response.body).to include('data-placement-hidden="true"')

        %w[feed_first post_fixed_bottom post_body_bottom post_sidebar].each do |area|
          bb = create_billboard(placement_area: area)
          BillboardPlacementAreaConfig.create!(placement_area: area, hidden_by_default: true)
          get article_billboard_path(username: article.username, slug: article.slug, placement_area: area)
          expect(response.body).to include("data-placement-area=\"#{area}\"", 'data-placement-hidden="true"')
          bb.destroy! if area == "post_fixed_bottom"
        end

        create_billboard(placement_area: "post_fixed_bottom", special_behavior: "persistent",
                         minimized_body_markdown: "Minimized content")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_fixed_bottom")
        expect(response.body).to include("js-minimized-template")
        expect(response.body.scan('data-placement-hidden="true"').size).to eq(2)
      end

      context "with fragment caching enabled" do
        around do |example|
          original_cache_store = ActionController::Base.cache_store
          original_perform_caching = ActionController::Base.perform_caching

          ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new
          ActionController::Base.perform_caching = true

          example.run
        ensure
          ActionController::Base.perform_caching = original_perform_caching
          ActionController::Base.cache_store = original_cache_store
        end

        it "reflects a visibility change without waiting for the billboard cache to expire" do
          billboard
          get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
          expect(response.body).to include('data-placement-hidden="true"')

          BillboardPlacementAreaConfig.find_by(placement_area: "post_comments").update!(hidden_by_default: false)

          get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
          expect(response.body).to include(billboard.processed_html)
          expect(response.body).not_to include("data-placement-hidden")
        end
      end
    end
    # rubocop:enable RSpec/NestedGroups

    context "when billboard template is authorship_box or plain" do
      it "includes authorship box html and custom_display_label only for authorship_box", :aggregate_failures do
        billboard.update_columns(template: "authorship_box", custom_display_label: "My great custom label")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response.body).to include("crayons-bb__header relative")
        expect(response.body).to include("My great custom label")
        authorship_unit = Nokogiri::HTML.fragment(response.body).at_css("[data-display-unit]")
        expect(authorship_unit["class"]).not_to include("crayons-bb--plain")

        billboard.update_column(:template, "plain")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response.body).not_to include "crayons-bb__header relative"
        plain_unit = Nokogiri::HTML.fragment(response.body).at_css("[data-display-unit]")
        expect(plain_unit.at_css(".text-styles--billboard")).to be_nil
        expect(plain_unit["class"]).to eq("crayons-bb--plain")
        expect(response.body).to include(
          ":where(.crayons-layout__sidebar-left, .crayons-layout__sidebar-right)",
          ":where(.crayons-bb--plain, .text-styles--billboard:not(.popover-billboard__content))",
          ":where([data-display-unit]:not([data-context-type='embed'])) :where(img, video, canvas, iframe)",
          "img[width]:not([width=''])",
        )
      end

      it "preserves height-only badge.svg, ignored-prefix images, and height-only videos in plain raw billboards",
         :aggregate_failures do
        raw_creative = <<~HTML
          <img src="https://github.com/forem/forem/actions/workflows/ci.yml/badge.svg" height="20" alt="CI">
          <img src="https://example.com/icon.png" data-ignore-prefix="true" height="24" alt="Icon">
          <video src="https://example.com/demo.mp4" height="180"></video>
        HTML
        plain_raw_bb = create_billboard(
          placement_area: "post_sidebar",
          template: "plain",
          render_mode: "raw",
          body_markdown: raw_creative,
        )
        billboard.destroy!

        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_sidebar")

        expect(response).to have_http_status(:ok)
        fragment = Nokogiri::HTML.fragment(response.body)
        unit = fragment.at_css("[data-display-unit][data-id='#{plain_raw_bb.id}']")
        expect(unit["class"]).to eq("crayons-bb--plain")

        badge_img = unit.at_css("img[alt='CI']")
        expect(badge_img["height"]).to eq("20")
        expect(badge_img["width"]).to be_nil

        ignored_img = unit.at_css("img[alt='Icon']")
        expect(ignored_img["height"]).to eq("24")
        expect(ignored_img["width"]).to be_nil

        video_el = unit.at_css("video")
        expect(video_el["height"]).to eq("180")
        expect(video_el["width"]).to be_nil

        inline_style = fragment.at_css("style").text
        expect(inline_style).not_to match(/:where\(img,\s*video\)\s*\{\s*height:\s*auto/)
        expect(inline_style).to include("img[width]:not([width='']), video[width]:not([width=''])")
      end

      it "isolates raw billboards only when isolate_content is enabled",
         :aggregate_failures do
        billboard.destroy!
        raw_body = '<style>body { background: red; }</style><div id="hero">Raw</div><script>window.foo = 1;</script>'
        raw_bb = create_billboard(
          placement_area: "post_fixed_bottom",
          render_mode: "raw",
          template: "authorship_box",
          special_behavior: "persistent",
          body_markdown: raw_body,
          minimized_body_markdown: "<style>p { color: purple; }</style><p>Mini</p><script>window.bar = 2;</script>",
        )

        # Default (isolate_content: false) preserves legacy unwrapped rendering for existing billboards
        expect(raw_bb.isolate_content).to be(false)
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_fixed_bottom")
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("<script>window.foo = 1;</script>")
        expect(response.body).not_to include("data-billboard-shadow-host", "shadowrootmode")

        # Turning isolate_content on wraps both main and persistent minimized markup in Declarative Shadow DOM
        raw_bb.update!(isolate_content: true)
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_fixed_bottom")

        expect(response).to have_http_status(:ok)
        expect(response.body.scan('data-billboard-shadow-host="true"').size).to eq(2)
        expect(response.body.scan('<template shadowrootmode="open">').size).to eq(2)
        expect(response.body).to include(
          %(data-billboard-id="#{raw_bb.id}"),
          %(type="#{Billboards::ShadowDomWrapper::SCRIPT_MIME_TYPE}"),
          'data-billboard-script="true"',
          'data-billboard-shadow-bootstrap="true"',
        )
        expect(response.body).not_to include("<script>window.foo = 1;</script>")

        markdown_bb = create_billboard(
          placement_area: "post_sidebar",
          render_mode: "forem_markdown",
          isolate_content: true,
          body_markdown: "Hello **markdown**",
        )
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_sidebar")
        expect(response.body).to include(markdown_bb.processed_html)
        expect(response.body).not_to include("data-billboard-shadow-host")

        raw_embed = create_billboard(
          placement_area: "external_feed",
          render_mode: "raw",
          isolate_content: true,
          body_markdown: "<div class=\"embed-promo\">External</div>",
        )
        get billboard_path(placement_area: "external_feed"), headers: { "Origin" => "https://embed.example.com" }
        expect(response.body).to include(raw_embed.processed_html)
        expect(response.body).not_to include("data-billboard-shadow-host", "shadowrootmode")
      end
    end

    context "when rendering placement-area-specific controls and layouts" do
      it "renders close triggers, read-more classes, and secondary isolation for article areas", :aggregate_failures do
        fixed_bb = create_billboard(placement_area: "post_fixed_bottom")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_fixed_bottom")
        expect(response.body).to include("sponsorship-close-trigger-#{fixed_bb.id}")

        body_bb = create_billboard(placement_area: "post_body_bottom", body_markdown: "a " * 800)
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_body_bottom")
        expect(response.body).to include("text-styles--billboard long-bb-body")

        body_bb.update!(body_markdown: "a " * 100)
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_body_bottom")
        expect(response.body).not_to include("text-styles--billboard long-bb-body")

        secondary_body_bb = create_billboard(placement_area: "post_body_bottom_secondary", body_markdown: "a " * 800)
        get article_billboard_path(username: article.username, slug: article.slug,
                                   placement_area: "post_body_bottom_secondary")
        expect(response.body).to include("body-billboard", "text-styles--billboard long-bb-body",
                                         %(data-id="#{secondary_body_bb.id}"))

        sidebar_bb = create_billboard(placement_area: "post_sidebar")
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_sidebar")
        expect(response.body).not_to include("sponsorship-close-trigger-#{sidebar_bb.id}")

        %w[post_sidebar_secondary post_comments_secondary].each do |area|
          primary = area == "post_sidebar_secondary" ? sidebar_bb : billboard
          secondary = create_billboard(placement_area: area)
          get article_billboard_path(username: article.username, slug: article.slug, placement_area: area)
          expect(response.body).to include(%(data-id="#{secondary.id}"))
          expect(response.body).not_to include(%(data-id="#{primary.id}"))
        end
      end

      it "renders close triggers for page_fixed_bottom and dismissible feed_first placements", :aggregate_failures do
        page = create(:page)
        page_bb = create_billboard(placement_area: "page_fixed_bottom", page_id: page.id)
        get billboard_path(page_id: page.id, placement_area: "page_fixed_bottom")
        expect(response.body).to include("sponsorship-close-trigger-#{page_bb.id}")

        feed_bb = create_billboard(placement_area: "feed_first", dismissal_sku: "DISMISS_ME")
        get billboard_path(placement_area: "feed_first")
        expect(response.body).to include("sponsorship-close-trigger-#{feed_bb.id}")

        feed_bb.update_column(:dismissal_sku, nil)
        get billboard_path(placement_area: "feed_first")
        expect(response.body).not_to include("sponsorship-close-trigger-#{feed_bb.id}")
      end
    end

    context "when requesting test billboard" do
      let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
      let(:test_billboard) { create_billboard(id: 123, placement_area: "post_sidebar", approved: false) }

      before do
        sign_in admin
      end

      it "returns unapproved test billboards only to admins with proper params while allowing live billboards",
         :aggregate_failures do
        get article_billboard_path(
          username: article.username,
          slug: article.slug,
          placement_area: "post_sidebar",
          bb_test_placement_area: "post_sidebar",
          bb_test_id: test_billboard.id,
        )

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(test_billboard.processed_html)

        get article_billboard_path(
          username: article.username,
          slug: article.slug,
          placement_area: "post_sidebar",
          bb_test_id: test_billboard.id,
        )

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(test_billboard.processed_html)

        create_billboard(placement_area: "post_sidebar")
        get article_billboard_path(
          username: article.username,
          slug: article.slug,
          placement_area: "post_sidebar",
          bb_test_placement_area: "post_sidebar",
          bb_test_id: billboard.id,
        )

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(billboard.processed_html)

        sign_out admin
        sign_in user

        get article_billboard_path(
          username: article.username,
          slug: article.slug,
          placement_area: "post_sidebar",
          bb_test_placement_area: "post_sidebar",
          bb_test_id: test_billboard.id,
        )

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(test_billboard.processed_html)
      end
    end
  end

  describe "GET /:username/:slug/billboards/:placement_area with article exclusion" do
    let(:article2) do
      create(:article, user: create(:user, :without_profile, profile_image: nil),
                       slug: article.slug, with_tags: false, with_main_image: false)
    end

    context "when billboard excludes the current article" do
      let!(:billboard) { create_billboard(placement_area: "post_comments", exclude_article_ids: [article.id]) }

      it "excludes the billboard only for the excluded article when another shares its slug", :aggregate_failures do
        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
        expect(response).to have_http_status(:ok)
        expect(response.body).to be_empty

        get article_billboard_path(username: article2.username, slug: article2.slug, placement_area: "post_comments")
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(billboard.processed_html)
      end
    end
  end

  describe "GET /:username/:slug/billboards/:placement_area article targeting" do
    def get_article_billboard(target_article = article)
      get article_billboard_path(username: target_article.username, slug: target_article.slug,
                                 placement_area: "post_comments")
    end

    it "compiles the article targeting lookup with allow_retry enabled" do
      relation = Article.select(
        *BillboardsController::ARTICLE_TARGETING_COLUMNS,
        BillboardsController::ADJACENT_SPONSORS_PERMITTED,
      ).where(path: "/user/slug")

      _sql, _binds, _preparable, allow_retry = Article.connection.__send__(:to_sql_and_binds, relation.arel)
      expect(allow_retry).to be(true)
    end

    it "skips large article columns and applies tag, organization, and co-author opt-out targeting",
       :aggregate_failures do
      article
      default_bb = create_billboard(placement_area: "post_comments")
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "articles"') }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get_article_billboard }

      expect(queries).not_to be_empty
      expect(queries.join("\n")).not_to include('"articles".*', "processed_html", "body_markdown")

      default_bb.destroy!
      ruby_billboard = create_billboard(placement_area: "post_comments", tag_list: "ruby")
      get_article_billboard(create(:article, user: user, tags: "ruby", with_main_image: false))
      expect(response.body).to include(ruby_billboard.processed_html)
      ruby_billboard.destroy!

      organization = create(:organization)
      org_article = create(:article, user: user, organization: organization, with_tags: false, with_main_image: false)
      community_billboard = create_billboard(placement_area: "post_comments", type_of: :community,
                                             organization: organization)
      in_house_bb = create_billboard(placement_area: "post_comments", type_of: :in_house)
      get_article_billboard(org_article)
      expect(response.body).to include(community_billboard.processed_html)
      community_billboard.destroy!
      in_house_bb.destroy!

      co_author = create(:user, :without_profile, profile_image: nil)
      co_author.setting.update!(permit_adjacent_sponsors: false)
      article.update!(co_author_ids: [co_author.id])
      create_billboard(placement_area: "post_comments", type_of: :external)
      get_article_billboard
      expect(response.body).to be_empty
    end
  end

  describe "GET /:username/:slug/billboards/:placement_area viewer country and anonymous tracking" do
    let!(:billboard) { create_billboard(placement_area: "post_comments") }

    def billboard_element
      Nokogiri::HTML(response.body).at_css("[data-display-unit]")
    end

    def get_billboard(headers)
      get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments"),
          headers: headers
    end

    context "when signed in" do
      it "sends the country from viewer precise location and disallows anonymous tracking", :aggregate_failures do
        allow(Settings::General).to receive(:geos_with_allowed_anonymous_tracking).and_return(["CA"])
        sign_in user
        get_billboard("X-Client-Geo" => "CA-AB", "X-Cacheable-Client-Geo" => "")

        expect(billboard_element["data-id"]).to eq(billboard.id.to_s)
        expect(billboard_element["data-viewer-country"]).to eq("CA")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil
      end
    end

    context "when signed out without location targeting or anonymous tracking regions" do
      it "neither varies the edge cache on location nor sends location data" do
        get_billboard("X-Client-Geo" => "US-CA", "X-Cacheable-Client-Geo" => "US")

        expect(response.headers["Vary"].to_s).not_to include("X-Cacheable-Client-Geo")
        expect(billboard_element["data-id"]).to eq(billboard.id.to_s)
        expect(billboard_element["data-viewer-country"]).to be_nil
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil
      end
    end

    context "when signed out with location targeting enabled" do
      before do
        allow(FeatureFlag).to receive(:enabled?).and_call_original
        allow(FeatureFlag).to receive(:enabled?).with(Geolocation::FEATURE_FLAG).and_return(true)
      end

      it "sends the country from the cacheable location the response varies on" do
        get_billboard("X-Client-Geo" => "US-CA", "X-Cacheable-Client-Geo" => "US-CA")

        expect(response.headers["Vary"]).to include("X-Cacheable-Client-Geo")
        expect(billboard_element["data-viewer-country"]).to eq("US")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil
      end
    end

    context "when signed out with anonymous tracking regions" do
      before do
        allow(Settings::General).to receive(:geos_with_allowed_anonymous_tracking).and_return(%w[us GB-SCT])
      end

      it "varies on location, sends country, and disallows tracking outside allowed regions", :aggregate_failures do
        get_billboard("X-Client-Geo" => "FR", "X-Cacheable-Client-Geo" => "FR")

        expect(response.headers["Vary"]).to include("X-Cacheable-Client-Geo")
        expect(billboard_element["data-viewer-country"]).to eq("FR")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil
      end

      it "allows anonymous tracking only in allowed countries or regions with cacheable geo", :aggregate_failures do
        get_billboard("X-Client-Geo" => "US-NY", "X-Cacheable-Client-Geo" => "US-NY")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to eq("true")

        get_billboard("X-Client-Geo" => "GB-SCT", "X-Cacheable-Client-Geo" => "GB-SCT")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to eq("true")

        # Does not allow a whole country when only one of its regions is allowed
        get_billboard("X-Client-Geo" => "GB-ENG", "X-Cacheable-Client-Geo" => "GB")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil

        # Fastly leaves this blank for countries outside its active_geofencing_regions dictionary
        get_billboard("X-Client-Geo" => "US-NY", "X-Cacheable-Client-Geo" => "")
        expect(billboard_element["data-viewer-country"]).to be_nil
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil
      end
    end
  end

  describe "GET /bb/:placement_area for a fully cached placement area" do
    let!(:billboard) { create_billboard(placement_area: "post_comments") }
    let(:billboard_element) { Nokogiri::HTML(response.body).at_css("[data-display-unit]") }

    before do
      BillboardPlacementAreaConfig.create!(placement_area: "post_comments", fully_cached: true)
    end

    context "when signed in" do
      before do
        # Like a returning signed-in browser: the user is restored from their session rather than
        # freshly logged in, and the request carries the remember-me cookie Fastly uses to keep
        # signed-in and signed-out copies of every response apart.
        login_as(user, scope: :user, run_callbacks: false)
        cookies["remember_user_token"] = "token"
      end

      it "caches the response at the edge without setting any cookies" do
        get billboard_path(placement_area: "post_comments")

        expect(response.body).to include(billboard.processed_html)
        expect(response.headers.to_hash).to include(
          "Cache-Control" => "public, no-cache",
          "Surrogate-Control" => "max-age=#{max_age}, stale-if-error=#{stale_if_error}",
        )
        expect(response.headers["Surrogate-Key"].split).to include(billboard.record_key)
        expect(response.headers["Set-Cookie"]).to be_blank
      end

      it "does not cache a response that sets cookies, like a refreshed remember-me cookie" do
        # A fresh login (as from the remember-me cookie after a session expires) makes Devise
        # refresh that cookie, which must never reach other visitors through a cached response.
        login_as(user, scope: :user, event: :authentication)

        get billboard_path(placement_area: "post_comments")

        expect(response.headers["Set-Cookie"]).to include("remember_user_token")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).not_to include("public")
        expect(response.body).to include(billboard.processed_html)
      end

      it "does not serve billboards that target something about the individual request", :aggregate_failures do
        billboard.update!(tag_list: "ruby")

        get billboard_path(placement_area: "post_comments")

        expect(response.body).to be_empty

        billboard.update!(tag_list: "", display_to: :logged_out)

        get billboard_path(placement_area: "post_comments")

        expect(response.body).to be_empty
      end

      it "uses the same cacheable location as signed-out visitors and varies on it" do
        allow(FeatureFlag).to receive(:enabled?).and_call_original
        allow(FeatureFlag).to receive(:enabled?).with(Geolocation::FEATURE_FLAG).and_return(true)

        get billboard_path(placement_area: "post_comments"),
            headers: { "X-Client-Geo" => "CA-AB", "X-Cacheable-Client-Geo" => "US" }

        expect(response.headers["Vary"]).to include("X-Cacheable-Client-Geo")
        expect(billboard_element["data-viewer-country"]).to eq("US")
        expect(billboard_element["data-anonymous-tracking-allowed"]).to be_nil
      end

      it "serves requests that carry article context as before, uncached", :aggregate_failures do
        billboard.update!(tag_list: "ruby")

        get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")

        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.body).to be_empty # article isn't tagged ruby, so the article context applied

        # Such requests come from pages rendered while the area was fully cached, which can
        # outlive the switch. They have no article, so article-targeted billboards must stay out.
        BillboardPlacementAreaConfig.find_by(placement_area: "post_comments").update!(fully_cached: false)
        billboard.update!(tag_list: "ruby")

        get billboard_path(placement_area: "post_comments")

        expect(response.headers["Surrogate-Control"]).to eq("max-age=#{max_age}, stale-if-error=#{stale_if_error}")
        expect(response.body).to be_empty

        sidebar_billboard = create_billboard(placement_area: "sidebar_left", tag_list: "ruby")

        get billboard_path(placement_area: "sidebar_left")

        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.body).to include(sidebar_billboard.processed_html)
      end
    end

    context "when signed out" do
      it "tags even an empty response so the placement area's cached responses can be purged", :aggregate_failures do
        billboard.update!(tag_list: "ruby")

        get billboard_path(placement_area: "post_comments")

        expect(response.body).to be_empty
        expect(response.headers["Surrogate-Key"].split).to eq(%w[billboard_responses billboard_responses/post_comments])

        billboard.update!(tag_list: "")

        get billboard_path(placement_area: "post_comments"),
            headers: { "X-Client-Geo" => "US-CA", "X-Cacheable-Client-Geo" => "US" }

        expect(response.body).to include(billboard.processed_html)
        expect(response.headers["Surrogate-Control"]).to eq("max-age=#{max_age}, stale-if-error=#{stale_if_error}")
        expect(response.headers["Vary"].to_s).not_to include("X-Cacheable-Client-Geo")
        expect(billboard_element["data-viewer-country"]).to be_nil
      end
    end
  end

  describe "GET /bb/external_feed for an embedding site" do
    let!(:billboard) { create_billboard(placement_area: "external_feed", template: "authorship_box") }
    let(:billboard_element) { Nokogiri::HTML(response.body).at_css("[data-display-unit]") }

    it "renders the billboard without Forem's markup, tracked as an embed, and lets any origin read it",
       :aggregate_failures do
      get billboard_path(placement_area: "external_feed"), headers: { "Origin" => "https://embed.example.com" }

      expect(response.body).to include(billboard.processed_html)
      expect(response.body).not_to include(
        "crayons-bb__header",
        "crayons-bb--plain",
        ":where([data-display-unit]",
        ":where(.crayons-layout__sidebar-left",
      )
      expect(billboard_element["class"]).to be_nil
      expect(billboard_element["data-context-type"]).to eq(BillboardEvent::CONTEXT_TYPE_EMBED)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    end
  end

  describe "billboard and CSS Grid layout containment guardrails" do
    it "compiles zero-specificity billboard containment and sidebar min-width guardrails into CSS bundles",
       :aggregate_failures do
      stylesheets_dir = Rails.root.join("app/assets/stylesheets")
      expect(stylesheets_dir.join("minimal.scss").read).to include("@import 'billboards';")
      expect(stylesheets_dir.join("crayons.scss").read).to include("@import 'base/layout';")

      sass_opts = { syntax: :scss, load_paths: [stylesheets_dir.to_s] }
      minimal_css = SassC::Engine.new("@import 'billboards';", sass_opts).render
      crayons_css = SassC::Engine.new(
        "@import 'config/variables';\n@import 'config/colors';\n@import 'base/layout';",
        sass_opts,
      ).render

      expect(minimal_css).to match(/:where\(\s*\.bb-shuffle-group,\s*\.crayons-article-sticky/)
      clip_pattern = Regexp.new(
        ':where\(\s*\.crayons-bb--plain,\s*' \
        '\.text-styles--billboard:not\(\.popover-billboard__content\)\s*\)\s*' \
        '\{[^}]*overflow-x:\s*clip\b',
        Regexp::MULTILINE,
      )
      expect(minimal_css).to match(clip_pattern)

      media_max_width_pattern = Regexp.new(
        ':where\(\[data-display-unit\]:not\(\[data-context-type=.embed.\]\)\)\s*' \
        ':where\(img,\s*video,\s*canvas,\s*iframe\)\s*\{[^}]*max-width:\s*100%',
        Regexp::MULTILINE,
      )
      expect(minimal_css).to match(media_max_width_pattern)

      media_height_pattern = Regexp.new(
        ':where\(\[data-display-unit\]:not\(\[data-context-type=.embed.\]\)\)\s*' \
        ':where\(\s*img\[width\]:not\(\[width=..\]\),\s*video\[width\]:not\(\[width=..\]\),.*?' \
        '\{[^}]*height:\s*auto\b',
        Regexp::MULTILINE,
      )
      expect(minimal_css).to match(media_height_pattern)
      expect(minimal_css).to match(/:where\(\.billboard-shadow-host\)\s*\{[^}]*contain:\s*layout style\b/m)

      expect(crayons_css).to match(/\.crayons-layout__sidebar-left\s*\{[^}]*min-width:\s*0\b/m)
      expect(crayons_css).to match(/\.crayons-layout__sidebar-right\s*\{[^}]*min-width:\s*0\b/m)
      expect(crayons_css).to match(/\.crayons-layout__content\s*\{[^}]*min-width:\s*0\b/m)
      layout_children_pattern = Regexp.new(
        ':where\(\s*\.crayons-layout__content,\s*\.crayons-layout__sidebar-left,\s*' \
        '\.crayons-layout__sidebar-right,\s*\.sidebar-sticky-container\s*\)\s*>\s*' \
        ':where\(\*\)\s*\{[^}]*min-width:\s*0\b',
        Regexp::MULTILINE,
      )
      expect(crayons_css).to match(layout_children_pattern)
    end
  end

  describe "GET /:username/:slug/billboards/:placement_area with adjacent sponsor preferences" do
    let!(:external_billboard) { create_billboard(placement_area: "post_comments", type_of: :external) }

    def get_contextual_billboard
      get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")
    end

    it "shows external billboards when permitted without a users_settings query and hides on opt-out",
       :aggregate_failures do
      article
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get_contextual_billboard }

      expect(queries.grep(/FROM "users_settings"/)).to be_empty
      expect(response.body).to include(external_billboard.processed_html)

      user.setting.update_column(:permit_adjacent_sponsors, false)

      get_contextual_billboard

      expect(response.body).not_to include(external_billboard.processed_html)

      user.setting.update_column(:permit_adjacent_sponsors, true)
      co_author = create(:user, :without_profile, profile_image: nil)
      co_author.setting.update_column(:permit_adjacent_sponsors, nil)
      article.update_column(:co_author_ids, [co_author.id])

      get_contextual_billboard

      expect(response.body).not_to include(external_billboard.processed_html)
    end
  end

  describe "narrow session viewer resolution and zero SELECT \"users\".* hydration" do
    let(:cached_area_bb) { create_billboard(placement_area: "post_comments", display_to: :logged_in) }
    let(:feed_bb) { create_billboard(placement_area: "feed_first", display_to: :logged_in) }

    it "serves fully cached billboards to signed-in session users with zero users queries and skips session writes",
       :aggregate_failures do
      cached_area_bb
      sign_in user
      # Establish the session cookie on an initial request so the next request authenticates from session
      get billboard_path(placement_area: "post_comments")
      Warden::Manager._on_request.clear

      user_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        user_queries << sql if sql.include?('FROM "users"') && !payload[:cached]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get billboard_path(placement_area: "post_comments")
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(cached_area_bb.processed_html)
      expect(user_queries).to be_empty
      expect(request.session_options[:skip]).to be(true)
    end

    it "loads only narrow viewer columns on contextual signed-in requests and rejects stale session salts",
       :aggregate_failures do
      feed_bb
      sign_in user
      get billboard_path(placement_area: "feed_first")
      Warden::Manager._on_request.clear

      user_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        user_queries << sql if sql.include?('FROM "users"') && !payload[:cached]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get billboard_path(placement_area: "feed_first")
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(feed_bb.processed_html)
      expect(user_queries.size).to eq(1)
      expect(user_queries.first).not_to include('"users".*')
      expect(user_queries.first).to include('"users"."id"', '"users"."encrypted_password"')
      expect(request.session_options[:skip]).to be(true)

      # Invalidating the user's password salt must treat the session as signed out
      user.update_column(:encrypted_password, "invalidated_password_hash_00000000000000000")
      get billboard_path(placement_area: "feed_first")
      expect(response.body).not_to include(feed_bb.processed_html)
    end
  end

  describe "MemoryFirstCache fragment caching" do
    let(:l2_cache) { ActiveSupport::Cache::MemoryStore.new }
    let!(:billboard) { create_billboard(placement_area: "post_comments", body_markdown: "Initial billboard copy") }

    around do |example|
      original_caching = ActionController::Base.perform_caching
      ActionController::Base.perform_caching = true
      example.run
    ensure
      ActionController::Base.perform_caching = original_caching
    end

    it "serves repeat renders from L1 memory without hitting L2 Rails.cache and invalidates on update",
       :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(l2_cache)
      path = billboard_path(placement_area: "post_comments")

      get path
      first_body = response.body
      expect(first_body).to include("Initial billboard copy")

      fragment_reads = []
      allow(l2_cache).to receive(:read).and_wrap_original do |method, key, *args, **kwargs|
        fragment_reads << key if key.to_s.include?("billboard-#{billboard.id}-")
        method.call(key, *args, **kwargs)
      end

      get path
      expect(response.body).to eq(first_body)
      expect(fragment_reads).to be_empty

      Timecop.travel(1.minute.from_now) do
        billboard.update!(body_markdown: "Updated billboard copy")
      end
      get path
      expect(response.body).to include("Updated billboard copy")
      expect(response.body).not_to include("Initial billboard copy")
      expect(fragment_reads.size).to eq(1)
    end
  end

  describe "MemoryFirstCache article targeting lookup" do
    it "reuses cached targeting from L1/L2, rechecks opt-outs, and invalidates every key on destroy",
       :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      article = create(:article, user: user, tags: "ruby")
      create_billboard(placement_area: "post_sidebar", tag_list: "ruby", body_markdown: "Ruby sidebar billboard",
                       type_of: :external)
      path = article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_sidebar")
      get article_billboard_path(username: article.username, slug: article.slug, placement_area: "post_comments")

      article_queries = []
      callback = ->(*, payload) { article_queries << payload[:sql] if payload[:sql].to_s.include?('FROM "articles"') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get path }
      expect(article_queries).to be_empty
      expect(response.body).to include("Ruby sidebar billboard")
      MemoryFirstCache.clear
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get path }
      expect(article_queries).to be_empty
      expect(response.body).to include("Ruby sidebar billboard")
      user.setting.update_column(:permit_adjacent_sponsors, false)
      get path
      expect(response.body).not_to include("Ruby sidebar billboard")
      user.setting.update_column(:permit_adjacent_sponsors, true)
      upcased_path = path.sub(article.slug, article.slug.upcase)
      get upcased_path
      expect(response.body).to include("Ruby sidebar billboard")
      article.destroy!
      get upcased_path
      expect(response.body).not_to include("Ruby sidebar billboard")
    end
  end
end
