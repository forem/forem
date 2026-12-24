require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V0::Analytics" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_token) { create(:api_secret, user: user) }
  let_it_be(:org) { create(:organization) }
  let_it_be(:org_member, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:org_membership) { create(:organization_membership, user: org_member, organization: org) }
  let_it_be(:org_member_token) { create(:api_secret, user: org_member) }
  let_it_be(:other_org) { create(:organization) }
  let_it_be(:article) { create(:article, user: user, organization: org, with_tags: false, with_main_image: false) }

  # Shares Api::AnalyticsController with V1; full per-endpoint matrix runs in api/v1/analytics_spec.rb.
  describe "v0 routing and authorization" do
    it "routes every v0 endpoint and enforces API token, session, and org authorization", :aggregate_failures do
      q = "start=2019-03-29"
      member_headers = { "api-key" => org_member_token.secret }
      [
        ["historical?#{q}", { "api-key" => "abadskajdlsak" }, :unauthorized, true],
        ["historical?article_id=#{article.id}&#{q}", {}, :unauthorized, false],
        ["historical?organization_id=#{org.id}&#{q}", { "api-key" => api_token.secret }, :unauthorized, true],
        ["historical?organization_id=#{other_org.id}&#{q}", member_headers, :unauthorized, false],
        ["historical?organization_id=#{org.id}&#{q}", member_headers, :ok, false],
      ].each do |path, req_headers, status, check_error|
        get "/api/analytics/#{path}", headers: req_headers
        expect(response).to have_http_status(status)
        expect(response.media_type).to eq("application/json")
        expect(response.parsed_body).to include("error" => "unauthorized") if check_error
      end

      {
        "totals" => "", "historical" => q, "past_day" => "", "referrers" => "",
        "top_contributors" => "", "follower_engagement" => "", "dashboard" => q
      }.each do |endpoint, query|
        get "/api/analytics/#{endpoint}?#{query}", headers: { "api-key" => api_token.secret }
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("application/json")
        expect(controller).to be_a(Api::V0::AnalyticsController)
      end

      [
        [user, "totals"],
        [user, "historical?article_id=#{article.id}&#{q}"],
        [org_member, "historical?article_id=#{article.id}&organization_id=#{org.id}&#{q}"],
      ].each do |account, path|
        sign_in account
        get "/api/analytics/#{path}"
        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "GET /api/analytics/historical" do
    it "fails with 422 when start is missing or has an incorrect format", :aggregate_failures do
      headers = { "api-key" => api_token.secret }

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
    it "keeps authenticated responses out of the shared edge cache", :aggregate_failures do
      url = "/api/analytics/dashboard?start=2019-03-29&end=2019-04-01"

      get url, headers: { "api-key" => api_token.secret }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")

      get url
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end
  end
end
