require "rails_helper"

RSpec.describe "Api::V1::Analytics" do
  let(:api_secret) { create(:api_secret, user: create(:user, :without_profile, profile_image: nil)) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json", "api-key" => api_secret.secret } }

  # The shared "authorization examples" omit the v1 Accept header, so they route to
  # Api::V0::AnalyticsController and already run per endpoint in spec/requests/api/v0/analytics_spec.rb.
  # Here the v1 routes are exercised directly, with one set of fixtures.
  describe "authorization across GET /api/analytics/:endpoint" do
    let(:v1_accept) { { "Accept" => "application/vnd.forem.api-v1+json" } }
    let(:endpoints) do
      {
        "totals" => "", "historical" => "&start=2019-03-29", "past_day" => "", "referrers" => "",
        "top_contributors" => "", "follower_engagement" => "", "dashboard" => "&start=2019-03-29"
      }
    end

    def expect_v1_status(endpoint, query, status, api_key: nil)
      request_headers = api_key ? v1_accept.merge("api-key" => api_key) : v1_accept
      get "/api/analytics/#{endpoint}?#{query}", headers: request_headers
      expect(response).to have_http_status(status), "#{endpoint}?#{query} returned #{response.status}"
      expect(response.media_type).to eq("application/json"), "#{endpoint}?#{query} was not JSON"
      expect(response.parsed_body).to include("error" => "unauthorized") if status == :unauthorized && api_key
    end

    it "authorizes users, organization members, and article owners on every v1 endpoint", :aggregate_failures do
      user = create(:user, :without_profile, profile_image: nil)
      org = create(:organization)
      org_member = create(:user, :without_profile, profile_image: nil)
      create(:organization_membership, user: org_member, organization: org, type_of_user: "member")
      other_org = create(:organization)
      article = create(:article, user: user, organization: org, with_tags: false, with_main_image: false)
      user_key = create(:api_secret, user: user).secret
      member_key = create(:api_secret, user: org_member).secret

      # The authentication and organization filters are controller-wide before_actions.
      params = endpoints["historical"]
      expect_v1_status("historical", "article_id=#{article.id}#{params}", :unauthorized)
      expect_v1_status("historical", params, :unauthorized, api_key: "abadskajdlsak")
      expect_v1_status("historical", "organization_id=#{org.id}#{params}", :unauthorized, api_key: user_key)
      expect_v1_status("historical", "organization_id=#{other_org.id}#{params}", :unauthorized, api_key: member_key)

      endpoints.each do |endpoint, endpoint_params|
        expect_v1_status(endpoint, endpoint_params.delete_prefix("&"), :unauthorized)
        expect_v1_status(endpoint, endpoint_params, :ok, api_key: user_key)
        expect_v1_status(endpoint, "organization_id=#{org.id}#{endpoint_params}", :ok, api_key: member_key)
      end

      sign_in user
      endpoints.each do |endpoint, endpoint_params|
        expect_v1_status(endpoint, "article_id=#{article.id}#{endpoint_params}", :ok)
      end

      sign_in org_member
      endpoints.each do |endpoint, endpoint_params|
        expect_v1_status(endpoint, "article_id=#{article.id}#{endpoint_params}&organization_id=#{org.id}", :ok)
      end
    end
  end

  describe "shared cache headers across GET /api/analytics/:endpoint" do
    let(:v1_accept) { { "Accept" => "application/vnd.forem.api-v1+json" } }
    let(:queries) do
      {
        "totals" => "", "historical" => "start=2019-03-29", "past_day" => "", "referrers" => "",
        "top_contributors" => "", "follower_engagement" => "", "dashboard" => "start=2019-03-29&end=2019-04-01",
        "heatmap" => "end=2019-04-01"
      }
    end

    def expect_uncacheable(status, request_headers, endpoint, query)
      get "/api/analytics/#{endpoint}?#{query}", headers: request_headers
      expect(response).to have_http_status(status), "#{endpoint}?#{query} returned #{response.status}"
      expect(response.headers["Cache-Control"]).to include("no-store"), "#{endpoint} Cache-Control"
      expect(response.headers["Surrogate-Control"]).to eq("no-store"), "#{endpoint} Surrogate-Control"
      expect(response.headers["Cache-Control"]).not_to include("public"), "#{endpoint} Cache-Control"
    end

    # Fastly ignores a bare `no-store` and its cache key does not include the api-key header, so an
    # authenticated payload must be marked private and Surrogate-Control: no-store to stay out of the
    # shared cache; otherwise an anonymous request for the same URL receives it.
    it "marks authenticated and rejected responses as private and never edge-cacheable", :aggregate_failures do
      queries.each do |endpoint, query|
        expect_uncacheable(:ok, headers, endpoint, query)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect_uncacheable(:unauthorized, v1_accept, endpoint, query)
        expect(response.parsed_body).to eq("error" => "unauthorized", "status" => 401)
      end

      sign_in api_secret.user
      queries.each do |endpoint, query|
        expect_uncacheable(:ok, v1_accept, endpoint, query)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
      end

      expect_uncacheable(:unprocessable_entity, v1_accept, "dashboard", "start=2019/3/29")
      expect_uncacheable(:unprocessable_entity, v1_accept, "heatmap", "end=not-a-date")
    end
  end

  describe "GET /api/analytics/historical" do
    it "fails with 422 when start is missing or has an incorrect format", :aggregate_failures do
      get "/api/analytics/historical", headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to eq("Required 'start' parameter is missing")

      get "/api/analytics/historical?start=2019/2/2", headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to eq(
        "Date parameters 'start' or 'end' must be in the format of 'yyyy-mm-dd'",
      )
    end
  end

  describe "GET /api/analytics/dashboard" do
    context "when authenticated" do
      let(:user) { create(:user, :without_profile, profile_image: nil) }
      let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

      before { sign_in user }

      it "returns all five panels with no-store headers, defaults start to registration date, and validates dates",
         :aggregate_failures do
        allow(Rails.cache).to receive(:fetch).and_call_original

        get "/api/analytics/dashboard?start=2019-03-29", headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.parsed_body.keys).to match_array(
          %w[historical totals referrers top_contributors follower_engagement start_date_floor],
        )

        get "/api/analytics/dashboard?start=2019-03-29", headers: v1_headers
        expect(Rails.cache).not_to have_received(:fetch).with(
          a_string_starting_with("analytics-dashboard-v3-"),
          anything,
        )
        expect(Rails.cache).not_to have_received(:fetch).with(
          a_string_starting_with("analytics-for-dates-v3-"),
          anything,
        )

        get "/api/analytics/dashboard", headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["start_date_floor"]).to eq(user.registered_at.to_date.iso8601)

        get "/api/analytics/dashboard?start=2019/3/29", headers: v1_headers
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "uses the article's published_at as start_date_floor when article_id is set" do
        # Cross-post case: article was published before the owner's account
        # existed, so the owner-registration floor would silently chop off
        # pre-account activity. The endpoint must surface the article's own
        # publish date instead.
        article = create(
          :article,
          :past,
          user: user,
          published: true,
          with_tags: false,
          with_main_image: false,
          past_published_at: user.registered_at - 2.years,
        )

        get "/api/analytics/dashboard?article_id=#{article.id}", headers: v1_headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["start_date_floor"]).to eq(article.published_at.to_date.iso8601)
      end

      it "allows super_admins to fetch per-article analytics for another user's or organization's post",
         :aggregate_failures do
        other_author = create(:user, :without_profile, profile_image: nil)
        other_article = create(
          :article,
          user: other_author,
          published: true,
          with_tags: false,
          with_main_image: false,
        )
        other_article.update_columns(page_views_count: 42)

        org = create(:organization)
        org_article = create(
          :article,
          user: other_author,
          organization: org,
          published: true,
          with_tags: false,
          with_main_image: false,
        )
        org_article.update_columns(page_views_count: 19)

        # Non-super-admin cannot fetch another user's article analytics
        get "/api/analytics/dashboard?article_id=#{other_article.id}", headers: v1_headers
        expect(response).to have_http_status(:unprocessable_entity)

        user.add_role(:super_admin)

        get "/api/analytics/dashboard?article_id=#{other_article.id}", headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig("totals", "page_views", "total")).to eq(42)

        get "/api/analytics/dashboard?article_id=#{org_article.id}&organization_id=#{org.id}", headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig("totals", "page_views", "total")).to eq(19)
      end

      it "loads dashboard analytics for previously published unpublished articles and drafts", :aggregate_failures do
        unpublished = create(
          :article,
          :past,
          user: user,
          published: true,
          with_tags: false,
          with_main_image: false,
          past_published_at: 5.days.ago,
        )
        create(:page_view, article: unpublished, counts_for_number_of_views: 25)
        unpublished.update_columns(published: false, page_views_count: 25)

        get "/api/analytics/dashboard?article_id=#{unpublished.id}", headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig("totals", "page_views", "total")).to eq(25)
        expect(response.parsed_body["start_date_floor"]).to eq(unpublished.published_at.to_date.iso8601)

        draft = create(:unpublished_article, user: user)
        get "/api/analytics/dashboard?article_id=#{draft.id}", headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.dig("totals", "page_views", "total")).to eq(0)
        expect(response.parsed_body["start_date_floor"]).to eq(draft.created_at.to_date.iso8601)
      end

      it "loads ArticleActivity rows only once per dashboard request and returns all-time totals" do
        article = create(
          :article,
          :past,
          user: user,
          published: true,
          with_tags: false,
          with_main_image: false,
          past_published_at: Time.zone.parse("2019-01-01"),
        )
        ArticleActivity.create!(
          article: article,
          total_page_views: 150,
          daily_page_views: {
            "2019-01-10" => { "total" => 100, "sum_read_seconds" => 200, "logged_in_count" => 10 },
            "2019-03-30" => { "total" => 50, "sum_read_seconds" => 100, "logged_in_count" => 5 }
          },
          daily_reactions: {},
          daily_comments: { "2019-01-10" => 3, "2019-03-30" => 2 },
          daily_referrers: {},
        )

        activity_queries = 0
        callback = lambda do |*, payload|
          next if %w[SCHEMA TRANSACTION].include?(payload[:name])

          activity_queries += 1 if payload[:sql].include?('"article_activities"')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/api/analytics/dashboard?start=2019-03-29&end=2019-04-01&article_id=#{article.id}", headers: v1_headers
        end

        expect(response).to have_http_status(:ok)
        expect(activity_queries).to eq(1)
        body = response.parsed_body
        expect(body.dig("totals", "page_views", "total")).to eq(150)
        expect(body.dig("totals", "comments", "total")).to eq(5)
        expect(body.dig("historical", "2019-03-30", "page_views", "total")).to eq(50)
      end
    end
  end

  describe "GET /api/analytics/heatmap" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }
    let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

    it "rejects unauthenticated requests and authenticates with a valid API key", :aggregate_failures do
      get "/api/analytics/heatmap", headers: v1_headers
      expect(response).to have_http_status(:unauthorized)

      api_secret = create(:api_secret, user: user)
      get "/api/analytics/heatmap", headers: v1_headers.merge("api-key" => api_secret.secret)
      expect(response).to have_http_status(:ok)
    end

    it "returns the expected JSON shape, honors the end param, and rejects malformed dates for a session user",
       :aggregate_failures do
      sign_in user
      get "/api/analytics/heatmap", headers: v1_headers

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
      body = response.parsed_body
      expect(body.keys).to match_array(%w[start_date end_date days totals max])
      expect(body["days"].length).to eq(365)
      expect(body["totals"].keys).to match_array(%w[articles comments reactions total])

      get "/api/analytics/heatmap", params: { end: "2024-12-31" }, headers: v1_headers
      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["end_date"]).to eq("2024-12-31")
      expect(body["start_date"]).to eq("2024-01-02")

      get "/api/analytics/heatmap", params: { end: "not-a-date" }, headers: v1_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
