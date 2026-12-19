require "rails_helper"

RSpec.describe Rack, ".attack", :throttle, type: :request do
  around do |example|
    previous_store = Rack::Attack.cache.store
    previous_fastly_key = ENV.fetch("FASTLY_API_KEY", nil)
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    ENV["FASTLY_API_KEY"] = "12345"
    example.run
  ensure
    ENV["FASTLY_API_KEY"] = previous_fastly_key
    Rack::Attack.cache.store = previous_store
  end

  before { allow(Honeycomb).to receive(:add_field) }

  describe "search_throttle" do
    it "throttles signed-out /search endpoints after 4 requests per second based on IP" do
      Timecop.freeze do
        allow(Search::Username).to receive(:search_documents).and_return({})

        valid_responses = Array.new(4).map do
          get "/search/usernames", headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        throttled_response = get "/search/usernames", headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        new_ip_response = get "/search/usernames", headers: { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "allows up to 20 requests per second for signed-in users on /search endpoints", :aggregate_failures do
      sign_in create(:user)

      Timecop.freeze do
        allow(Search::Username).to receive(:search_documents).and_return({})

        valid_responses = Array.new(20).map do
          get "/search/usernames", headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        throttled_response = get "/search/usernames", headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "throttles signed-out /search and /search.json after 4 requests per second", :aggregate_failures do
      Timecop.freeze do
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }
        valid_responses = [
          get("/search", params: { q: "ruby" }, headers: headers),
          get("/search", params: { q: "rails" }, headers: headers),
          get("/search/", params: { q: "ruby" }, headers: headers),
          get("/search", params: { q: "forem" }, headers: headers),
        ]
        throttled_response = get "/search.json", params: { q: "ruby" }, headers: headers

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "throttles signed-out /search after 30 requests per minute", :aggregate_failures do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        valid_responses = (1..30).map do |i|
          Timecop.travel(start_time + (i * 1.5).seconds)
          get "/search", params: { q: "ruby" }, headers: headers
        end
        Timecop.travel(start_time + 46.seconds)
        throttled_response = get "/search", params: { q: "ruby" }, headers: headers
        new_ip_response = get "/search", params: { q: "ruby" }, headers: { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.2" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "does not throttle signed-in users on /search after 30 requests per minute" do
      sign_in create(:user)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        responses = (1..32).map do |i|
          Timecop.travel(start_time + (i * 1.5).seconds)
          get "/search", params: { q: "ruby" }, headers: headers
        end

        responses.each { |r| expect(r).not_to eq(429) }
      end
    end

    it "does not match unrelated paths starting with /search" do
      create(:user, username: "searching")

      Timecop.freeze do
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }
        responses = Array.new(6).map do
          get "/searching", headers: headers
        end

        responses.each { |r| expect(r).not_to eq(429) }
      end
    end
  end

  describe "search_feed_content_throttle" do
    let(:params) { { feed_params: { class_name: "Article", sort_by: "hotness_score" } } }

    before do
      allow(Homepage::FetchArticles).to receive(:call).and_return([])
      allow(Search::Article).to receive(:search_documents).and_return([])
    end

    it "throttles signed-out /search/feed_content after 10 requests per minute" do
      headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..10).map do |i|
          Timecop.travel(start_time + i.seconds)
          get "/search/feed_content", params: params, headers: headers
        end
        Timecop.travel(start_time + 11.seconds)
        throttled_response = get "/search/feed_content", params: params, headers: headers
        new_ip_response = get "/search/feed_content", params: params,
                                                      headers: { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.2" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "allows up to 60 requests per minute for signed-in users on /search/feed_content", :aggregate_failures do
      sign_in create(:user)
      headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..60).map do |i|
          Timecop.travel(start_time + (i * 0.5).seconds)
          get "/search/feed_content", params: params, headers: headers
        end
        Timecop.travel(start_time + 31.seconds)
        throttled_response = get "/search/feed_content", params: params, headers: headers

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "falls back to Rails remote_ip if HTTP_FASTLY_CLIENT_IP is blank/missing" do
      headers = { "REMOTE_ADDR" => "192.0.2.3" }

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..10).map do |i|
          Timecop.travel(start_time + i.seconds)
          get "/search/feed_content", params: params, headers: headers
        end
        Timecop.travel(start_time + 11.seconds)
        throttled_response = get "/search/feed_content", params: params, headers: headers
        new_ip_response = get "/search/feed_content", params: params, headers: { "REMOTE_ADDR" => "192.0.2.2" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "throttles /search/feed_content/ with trailing slash" do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        valid_responses = (1..10).map do |i|
          Timecop.travel(start_time + i.seconds)
          get "/search/feed_content/", params: params, headers: headers
        end
        Timecop.travel(start_time + 11.seconds)
        throttled_response = get "/search/feed_content/", params: params, headers: headers

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end
  end

  describe "api_search_throttle and api_search_throttle_per_minute" do
    before do
      allow(Articles::ApiSearchQuery).to receive(:call).and_return(Article.none)
    end

    it "throttles /api/articles/search after 2 requests per second per IP", :aggregate_failures do
      Timecop.freeze do
        valid_responses = Array.new(2).map do
          get "/api/articles/search", params: { q: "ruby" }, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        throttled_response = get "/api/articles/search",
                                 params: { q: "ruby" },
                                 headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        new_ip_response = get "/api/articles/search",
                              params: { q: "ruby" },
                              headers: { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "throttles /api/articles/search after 10 requests per minute per IP", :aggregate_failures do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..10).map do |i|
          Timecop.travel(start_time + (i * 2).seconds)
          get "/api/articles/search", params: { q: "ruby" }, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        Timecop.travel(start_time + 25.seconds)
        throttled_response = get "/api/articles/search",
                                 params: { q: "ruby" },
                                 headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        new_ip_response = get "/api/articles/search",
                              params: { q: "ruby" },
                              headers: { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "allows up to 30 requests per minute for signed-in users on /api/articles/search", :aggregate_failures do
      sign_in create(:user)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..30).map do |i|
          Timecop.travel(start_time + (i * 1.5).seconds)
          get "/api/articles/search", params: { q: "ruby" }, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        Timecop.travel(start_time + 46.seconds)
        throttled_response = get "/api/articles/search",
                                 params: { q: "ruby" },
                                 headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "throttles /api/articles/search after 30 requests per minute per API key across different IPs",
       :aggregate_failures do
      api_secret = create(:api_secret)
      another_api_secret = create(:api_secret)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..30).map do |i|
          Timecop.travel(start_time + (i * 1.5).seconds)
          get "/api/articles/search",
              params: { q: "ruby" },
              headers: { "HTTP_FASTLY_CLIENT_IP" => "10.0.0.#{i}", "api-key" => api_secret.secret }
        end
        Timecop.travel(start_time + 46.seconds)
        throttled_response = get "/api/articles/search",
                                 params: { q: "ruby" },
                                 headers: { "HTTP_FASTLY_CLIENT_IP" => "10.0.0.99", "api-key" => api_secret.secret }
        new_key_response = get "/api/articles/search",
                               params: { q: "ruby" },
                               headers: {
                                 "HTTP_FASTLY_CLIENT_IP" => "10.0.0.100",
                                 "api-key" => another_api_secret.secret
                               }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_key_response).not_to eq(429)
      end
    end

    it "does not throttle /api/articles/search when the API key belongs to an admin" do
      admin_api_key = create(:api_secret, user: create(:user, :admin))

      Timecop.freeze do
        headers = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => admin_api_key.secret }
        valid_responses = Array.new(12).map do
          get "/api/articles/search", params: { q: "ruby" }, headers: headers
        end

        valid_responses.each { |r| expect(r).not_to eq(429) }
      end
    end

    it "throttles /api/related_articles including locale-prefixed paths", :aggregate_failures do
      api_secret = create(:api_secret)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..30).map do |i|
          Timecop.travel(start_time + (i * 1.5).seconds)
          get "/locale/en/api/related_articles",
              params: { organization_id: 0, q: "ruby" },
              headers: {
                "Accept" => "application/vnd.forem.api-v1+json",
                "HTTP_FASTLY_CLIENT_IP" => "10.0.1.#{i}",
                "api-key" => api_secret.secret
              }
        end
        Timecop.travel(start_time + 46.seconds)
        throttled_response = get "/locale/en/api/related_articles",
                                 params: { organization_id: 0, q: "ruby" },
                                 headers: {
                                   "Accept" => "application/vnd.forem.api-v1+json",
                                   "HTTP_FASTLY_CLIENT_IP" => "10.0.1.99",
                                   "api-key" => api_secret.secret
                                 }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end
  end

  describe "api_throttle" do
    it "throttles signed-out api get endpoints after 2 requests per second based on IP" do
      Timecop.freeze do
        valid_responses = Array.new(2).map do
          get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        throttled_response = get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        new_ip_response = get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "allows up to 4 requests per second for signed-in users on api get endpoints", :aggregate_failures do
      sign_in create(:user)

      Timecop.freeze do
        valid_responses = Array.new(4).map do
          get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        throttled_response = get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "throttles api get endpoints after 4 requests per second based on IP and API key when key is present" do
      api_secret = create(:api_secret)
      another_api_secret = create(:api_secret)
      headers = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => api_secret.secret }
      dif_headers = { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1", "api-key" => another_api_secret.secret }

      Timecop.freeze do
        valid_responses = Array.new(4).map do
          get api_articles_path, headers: headers
        end
        throttled_response = get api_articles_path, headers: headers
        new_key_response = get api_articles_path, headers: dif_headers

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_key_response).not_to eq(429)
      end
    end

    it "throttles api get endpoints based strictly on API key across different IPs" do
      api_secret = create(:api_secret)
      headers_ip_1 = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => api_secret.secret }
      headers_ip_2 = { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1", "api-key" => api_secret.secret }

      Timecop.freeze do
        valid_responses = Array.new(4).map do
          get api_articles_path, headers: headers_ip_1
        end
        # 5th request from a different IP but with the same API key should be throttled
        throttled_response = get api_articles_path, headers: headers_ip_2

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "throttles when multiple API keys are used from the same IP" do
      api_secrets = create_list(:api_secret, 5)

      Timecop.freeze do
        # 4 allowed requests from same IP with different API keys
        api_secrets.first(4).each do |secret|
          get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => secret.secret }
        end

        # 5th request from same IP with a different API key should get throttled by signed-in IP limit
        throttled_response = get api_articles_path,
                                 headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => api_secrets.last.secret }
        expect(throttled_response).to eq(429)
      end
    end

    it "doesn't throttle when API key provided belongs to admin" do
      admin_api_key = create(:api_secret, user: create(:user, :admin))

      Timecop.freeze do
        headers = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => admin_api_key.secret }
        valid_responses = Array.new(10).map do
          get api_articles_path, headers: headers
        end

        valid_responses.each { |r| expect(r).not_to eq(429) }
        # Admin users bypass throttling, so no Honeycomb calls expected
      end
    end
  end

  describe "api_throttle_per_minute" do
    it "throttles signed-out api get endpoints after 25 requests per minute based on IP" do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..25).map do |i|
          Timecop.travel(start_time + (i * 1.5).seconds)
          get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        Timecop.travel(start_time + 40.seconds)
        throttled_response = get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        new_ip_response = get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "allows up to 40 requests per minute for signed-in users on api get endpoints", :aggregate_failures do
      sign_in create(:user)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..40).map do |i|
          Timecop.travel(start_time + i.seconds)
          get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        Timecop.travel(start_time + 41.seconds)
        throttled_response = get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end

    it "doesn't throttle when API key provided belongs to admin" do
      admin_api_key = create(:api_secret, user: create(:user, :admin))

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8", "api-key" => admin_api_key.secret }
        valid_responses = (1..45).map do |i|
          Timecop.travel(start_time + i.seconds)
          get api_articles_path, headers: headers
        end

        valid_responses.each { |r| expect(r).not_to eq(429) }
      end
    end
  end

  describe "api_key_throttle_per_minute" do
    it "throttles api get endpoints after 40 requests per minute based on API key across different IPs" do
      api_secret = create(:api_secret)
      another_api_secret = create(:api_secret)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..40).map do |i|
          Timecop.travel(start_time + i.seconds)
          get api_articles_path, headers: { "HTTP_FASTLY_CLIENT_IP" => "10.0.0.#{i}", "api-key" => api_secret.secret }
        end
        Timecop.travel(start_time + 41.seconds)
        throttled_response = get api_articles_path,
                                 headers: { "HTTP_FASTLY_CLIENT_IP" => "10.0.0.99", "api-key" => api_secret.secret }
        new_key_response = get api_articles_path,
                               headers: {
                                 "HTTP_FASTLY_CLIENT_IP" => "10.0.0.100", "api-key" => another_api_secret.secret
                               }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_key_response).not_to eq(429)
      end
    end
  end

  describe "api_write_throttle" do
    let(:api_secret) { create(:api_secret) }
    let(:another_api_secret) { create(:api_secret) }
    let(:headers) do
      { "api-key" => api_secret.secret, "content-type" => "application/json", "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
    end
    let(:dif_headers) do
      {
        "api-key" => another_api_secret.secret,
        "content-type" => "application/json",
        "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8"
      }
    end

    it "throttles api write endpoints based strictly on API key across different IPs" do
      params = { article: { body_markdown: "", title: Faker::Book.title } }.to_json
      headers_ip_2 = headers.merge("HTTP_FASTLY_CLIENT_IP" => "1.1.1.1")
      dif_headers_new_ip = dif_headers.merge("HTTP_FASTLY_CLIENT_IP" => "2.2.2.2")

      Timecop.freeze do
        valid_response = post api_articles_path, params: params, headers: headers
        throttled_response = post api_articles_path, params: params, headers: headers_ip_2
        new_api_response = post api_articles_path, params: params, headers: dif_headers_new_ip

        expect(valid_response).not_to eq(429)
        expect(throttled_response).to eq(429)
        expect(new_api_response).not_to eq(429)
        expect(Honeycomb).to have_received(:add_field).with("user_api_key", api_secret.secret).exactly(2).times
        expect(Honeycomb).to have_received(:add_field).with("user_api_key", another_api_secret.secret)
      end
    end

    it "throttles api write endpoints when multiple API keys are used from the same IP" do
      first_headers = headers
      second_headers = dif_headers
      params = { article: { body_markdown: "", title: Faker::Book.title } }.to_json

      Timecop.freeze do
        valid_response = post api_articles_path, params: params, headers: first_headers
        # Same IP, different API key - should be throttled by IP limit
        throttled_response = post api_articles_path, params: params, headers: second_headers

        expect(valid_response).not_to eq(429)
        expect(throttled_response).to eq(429)
      end
    end

    it "throttles api write endpoints based on IP if API key not present" do
      headers = { "content-type" => "application/json", "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
      dif_headers = { "content-type" => "application/json", "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }
      params = { article: { body_markdown: "", title: Faker::Book.title } }.to_json

      Timecop.freeze do
        valid_response = post api_articles_path, params: params, headers: headers
        throttled_response = post api_articles_path, params: params, headers: headers
        new_api_response = post api_articles_path, params: params, headers: dif_headers

        expect(valid_response).not_to eq(429)
        expect(throttled_response).to eq(429)
        expect(new_api_response).not_to eq(429)
      end
    end

    it "doesn't throttle api write endpoints when API key provided belongs to admin" do
      admin_api_key = create(:api_secret, user: create(:user, :admin))
      params = { article: { body_markdown: "", title: Faker::Book.title } }.to_json
      admin_headers = {
        "api-key" => admin_api_key.secret,
        "content-type" => "application/json",
        "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8"
      }

      Timecop.freeze do
        valid_responses = Array.new(10).map do
          post api_articles_path, params: params, headers: admin_headers
        end

        valid_responses.each { |r| expect(r).not_to eq(429) }
        # Admin users bypass throttling, so no Honeycomb calls expected
        expect(Honeycomb).to have_received(:add_field).with("user_api_key", admin_api_key.secret).exactly(10).times
      end
    end

    it "throttles PATCH api page updates by API key and IP for non-admin org credentials, including path variants",
       :aggregate_failures do
      organization = create(:organization)
      FeatureFlag.add(:org_readme)
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
      org_admin_one = create(:user).tap do |u|
        create(:organization_membership, user: u, organization: organization, type_of_user: "admin")
      end
      org_admin_two = create(:user).tap do |u|
        create(:organization_membership, user: u, organization: organization, type_of_user: "admin")
      end
      embed_page = create(:page, organization: organization, template: "embed_html", body_markdown: nil,
                                 body_html: "<p>v1</p>", slug: "#{organization.slug}/embed/widget")
      key_one = create(:api_secret, user: org_admin_one)
      key_two = create(:api_secret, user: org_admin_two)
      base_headers = { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" }
      params = { body_html: "<p>v2</p>" }.to_json

      Timecop.freeze do
        first = patch api_page_path(embed_page.id),
                      params: params,
                      headers: base_headers.merge("api-key" => key_one.secret, "HTTP_FASTLY_CLIENT_IP" => "10.1.0.1")
        # Same API key from a different IP hits api_write_key_throttle
        key_throttled = patch api_page_path(embed_page.id),
                              params: params,
                              headers: base_headers.merge("api-key" => key_one.secret,
                                                          "HTTP_FASTLY_CLIENT_IP" => "10.1.0.2")
        # Different API key from the same IP hits api_write_throttle
        ip_throttled = patch api_page_path(embed_page.id),
                             params: params,
                             headers: base_headers.merge("api-key" => key_two.secret,
                                                         "HTTP_FASTLY_CLIENT_IP" => "10.1.0.1")
        # Locale-prefixed and double-slash variants are also caught by the throttle
        locale_throttled = patch "/locale/en/api/pages/#{embed_page.id}",
                                 params: params,
                                 headers: base_headers.merge("api-key" => key_one.secret,
                                                             "HTTP_FASTLY_CLIENT_IP" => "10.1.0.3")
        slash_throttled = patch "//api/pages/#{embed_page.id}",
                                params: params,
                                headers: base_headers.merge("api-key" => key_one.secret,
                                                            "HTTP_FASTLY_CLIENT_IP" => "10.1.0.4")

        expect(first).to eq(200)
        expect(key_throttled).to eq(429)
        expect(ip_throttled).to eq(429)
        expect(locale_throttled).to eq(429)
        expect(slash_throttled).to eq(429)
      end
    ensure
      FeatureFlag.disable(:org_readme, FeatureFlag::Actor[organization])
    end

    it "keeps site admin API keys exempt from PATCH throttling" do
      admin_api_key = create(:api_secret, user: create(:user, :admin))
      page = create(:page)
      admin_headers = {
        "api-key" => admin_api_key.secret,
        "content-type" => "application/json",
        "Accept" => "application/vnd.forem.api-v1+json",
        "HTTP_FASTLY_CLIENT_IP" => "10.1.0.5"
      }
      params = { title: "Updated" }.to_json

      Timecop.freeze do
        responses = Array.new(3).map do
          patch api_page_path(page.id), params: params, headers: admin_headers
        end

        expect(responses).to all(eq(200))
      end
    end
  end

  describe "forgot_password_throttle" do
    it "throttles after 3 attempts" do
      params = { user: { email: "yo@email.com" } }
      admin_headers = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }

      Timecop.freeze do
        3.times do
          post "/users/password", params: params, headers: admin_headers
          expect(response).to have_http_status(:found)
        end
        3.times do
          post "/users/password", params: params, headers: admin_headers
          expect(response).to have_http_status(:too_many_requests)
        end
      end
    end
  end

  describe "calendar_throttle" do
    it "throttles /calendar after 20 requests per minute based on IP" do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        valid_responses = (1..20).map do |i|
          Timecop.travel(start_time + i.seconds)
          get "/calendar", headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        end
        Timecop.travel(start_time + 21.seconds)
        throttled_response = get "/calendar", headers: { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }
        new_ip_response = get "/calendar", headers: { "HTTP_FASTLY_CLIENT_IP" => "1.1.1.1" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "throttles /calendar/ with trailing slash" do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "5.6.7.8" }

        valid_responses = (1..20).map do |i|
          Timecop.travel(start_time + i.seconds)
          get "/calendar/", headers: headers
        end
        Timecop.travel(start_time + 21.seconds)
        throttled_response = get "/calendar/", headers: headers

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
      end
    end
  end

  describe "new_article_throttle" do
    it "throttles signed-out /new and /new/:template after 10 requests per minute per IP", :aggregate_failures do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        valid_responses = (1..10).map do |i|
          Timecop.travel(start_time + i.seconds)
          path = i.even? ? "/new/loggin" : "/new"
          get path, headers: headers
        end
        Timecop.travel(start_time + 11.seconds)
        throttled_response = get "/new", headers: headers
        new_ip_response = get "/new", headers: { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.2" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "does not throttle signed-in users on /new" do
      sign_in create(:user)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        responses = (1..12).map do |i|
          Timecop.travel(start_time + i.seconds)
          get "/new", headers: headers
        end

        responses.each { |r| expect(r).not_to eq(429) }
      end
    end

    it "does not match unrelated paths starting with /new" do
      create(:user, username: "newbie")

      Timecop.freeze do
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        responses = Array.new(12).map do
          get "/newbie", headers: headers
        end

        responses.each { |r| expect(r).not_to eq(429) }
      end
    end
  end

  describe "api_users_throttle_per_minute" do
    let!(:target_user) { create(:user) }

    it "throttles signed-out GET /api/users/* after 10 requests per minute per IP", :aggregate_failures do
      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1" }

        valid_responses = (1..10).map do |i|
          Timecop.travel(start_time + (i * 2).seconds)
          get "/api/users/by_username", params: { url: target_user.username }, headers: headers
        end
        Timecop.travel(start_time + 25.seconds)
        throttled_response = get "/api/users/by_username", params: { url: target_user.username }, headers: headers
        new_ip_response = get "/api/users/by_username",
                              params: { url: target_user.username },
                              headers: { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.2" }

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(new_ip_response).not_to eq(429)
      end
    end

    it "does not apply the 10/min signed-out limit to authenticated API key requests" do
      api_secret = create(:api_secret)

      Timecop.freeze do
        start_time = Time.current.beginning_of_minute
        headers = { "HTTP_FASTLY_CLIENT_IP" => "192.0.2.1", "api-key" => api_secret.secret }

        responses = (1..12).map do |i|
          Timecop.travel(start_time + (i * 2).seconds)
          get "/api/users/by_username", params: { url: target_user.username }, headers: headers
        end

        responses.each { |r| expect(r).not_to eq(429) }
      end
    end
  end

  describe "edge-cached pages" do
    let(:middleware) { Rack::Attack.new(->(_env) { [204, {}, []] }) }

    def expect_no_throttle(env)
      expect(env["rack.attack.called"]).to be(true)
      expect(env["rack.attack.throttle_data"]).to be_nil
    end

    def expect_unthrottled_get(path, ip: "192.0.2.1")
      get path, headers: { "HTTP_FASTLY_CLIENT_IP" => ip }
      expect(response).to have_http_status(:ok)
      expect_no_throttle(request.env)
    end

    def expect_unthrottled_burst(path, signed_in: false)
      aggregate_failures(path) do
        expect_unthrottled_get(path)

        # Exercise the same rules and counters between the first and last full Rails requests.
        headers = request.env.slice("HTTP_FASTLY_CLIENT_IP", "REMOTE_ADDR", "HTTP_COOKIE")
        headers["rack.session"] = request.session.to_hash
        48.times do
          env = Rack::MockRequest.env_for(path, headers)
          status, = middleware.call(env)
          expect(status).to eq(204)
          expect(Rack::Attack.user_signed_in?(Rack::Attack::Request.new(env))).to be(signed_in)
          expect_no_throttle(env)
        end

        expect_unthrottled_get(path)
      end
    end

    it "does not throttle signed-out home, latest, article or tag pages", :aggregate_failures do
      Timecop.freeze do
        expect_unthrottled_burst("/")
        expect_unthrottled_burst("/latest")

        article = create(:article, published: true)
        expect_unthrottled_burst("/#{article.user.username}/#{article.slug}")
        expect_unthrottled_burst("/t/#{create(:tag).name}")
      end
    end

    it "does not throttle signed-in tag requests from the same or a different IP", :aggregate_failures do
      sign_in create(:user)
      path = "/t/#{create(:tag).name}"
      expect_unthrottled_get(path)

      Timecop.freeze do
        expect_unthrottled_burst(path, signed_in: true)
        expect_unthrottled_get(path, ip: "192.0.2.2")
      end
    end
  end

  describe "agent_view_preview_throttle_per_minute" do
    let!(:article) { create(:article, published: true) }

    it "counts public Markdown URLs and Accept requests against the same budget as previews" do
      [Rack::MockRequest.env_for("/index.md", method: "GET"),
       Rack::MockRequest.env_for("/terms", method: "HEAD").merge("HTTP_ACCEPT" => "text/markdown")].each do |env|
        expect(Rack::Attack::Request.new(env)).to be_agent_view_request
      end
      expect(Rack::Attack::Request.new(Rack::MockRequest.env_for("/terms"))).not_to be_agent_view_request
      html_first = Rack::MockRequest.env_for("/terms").merge("HTTP_ACCEPT" => "text/html, text/markdown;q=0")
      expect(Rack::Attack::Request.new(html_first)).not_to be_agent_view_request
    end

    it "keeps authorized fetchers and enabled live agents out of the anonymous Markdown budget" do
      allow(AgentPages::Config).to receive(:fetcher_key).and_return("fetcher-secret")
      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_enabled_user_agents = ["chatgpt-user"]
      markdown = ->(headers) { Rack::Attack::Request.new(Rack::MockRequest.env_for("/index.md").merge(headers)) }

      expect(markdown.call("HTTP_X_FOREM_AGENT_FETCHER_KEY" => "fetcher-secret")).not_to be_agent_view_request
      expect(markdown.call("HTTP_USER_AGENT" => "Mozilla/5.0 (compatible; ChatGPT-User/1.0)"))
        .not_to be_agent_view_request
      expect(markdown.call("HTTP_X_FOREM_AGENT_FETCHER_KEY" => "wrong")).to be_agent_view_request
      expect(markdown.call("HTTP_USER_AGENT" => "Mozilla/5.0 (compatible; ClaudeBot/1.0)")).to be_agent_view_request
    end

    it "throttles unauthenticated ?agent_view=1 previews even with spoofed api-key or remember cookie" do
      Timecop.freeze do
        headers = {
          "HTTP_FASTLY_CLIENT_IP" => "198.51.100.77",
          "HTTP_API_KEY" => "invalid-key",
          "HTTP_COOKIE" => "remember_user_token=spoofed-token"
        }

        valid_responses = Array.new(30).map do
          get "#{article.path}?agent_view=1", headers: headers
        end
        throttled_response = get "#{article.path}?agent_view=1", headers: headers
        encoded_throttled = get "#{article.path}?%61gent_view=md", headers: headers

        valid_responses.each { |r| expect(r).not_to eq(429) }
        expect(throttled_response).to eq(429)
        expect(encoded_throttled).to eq(429)
      end
    end

    it "does not throttle verified signed-in sessions on ?agent_view=1 previews" do
      sign_in create(:user)

      Timecop.freeze do
        headers = { "HTTP_FASTLY_CLIENT_IP" => "198.51.100.78" }
        responses = Array.new(32).map do
          get "#{article.path}?agent_view=1", headers: headers
        end

        responses.each { |r| expect(r).not_to eq(429) }
      end
    end
  end
end
