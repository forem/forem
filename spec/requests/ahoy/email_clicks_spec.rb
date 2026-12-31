require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "AhoyEmailClicks" do
  describe "POST /email_clicks" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:article, refind: true) do
      create(:article, user: author, with_tags: false, with_main_image: false)
    end
    let_it_be(:billboard, refind: true) do
      create(:billboard, placement_area: "digest_first", published: true, approved: true)
    end
    let_it_be(:feed_config) { create(:feed_config) }

    let(:token) { "test_token" }
    let(:campaign) { "test_campaign" }
    let(:url) { "http://example.com" }
    let(:signature) { AhoyEmail::Utils.signature(token: token, campaign: campaign, url: url) }

    before do
      # Stub the publish method
      allow(AhoyEmail::Utils).to receive(:publish).and_return(true)
    end

    context "with a valid signature" do
      it "publishes a click event and returns http ok" do
        # Stub the publish method to prevent external calls
        controller = an_instance_of(Ahoy::EmailClicksController)
        allow(AhoyEmail::Utils).to receive(:publish).and_return(true)

        post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature }

        expect(response).to have_http_status(:ok)
        expect(AhoyEmail::Utils).to have_received(:publish)
          .with(:click,
                hash_including(token: token, campaign: campaign, url: url, controller: controller))
      end

      it "Records billboard event if params[:bb] present" do
        bb_1 = billboard
        # Stub the publish method to prevent external calls
        controller = an_instance_of(Ahoy::EmailClicksController)
        allow(AhoyEmail::Utils).to receive(:publish).and_return(true)

        post ahoy_email_clicks_path,
             params: { t: token, c: campaign, u: url, s: signature, bb: bb_1.id },
             headers: { "User-Agent" => "EmailClientBrowser/1.0" }

        expect(response).to have_http_status(:ok)
        expect(AhoyEmail::Utils).to have_received(:publish)
          .with(:click,
                hash_including(token: token, campaign: campaign, url: url, controller: controller))
        event = BillboardEvent.find_by(billboard_id: bb_1.id, category: "click")
        expect(event).to be_present
        expect(event.user_agent).to eq("EmailClientBrowser/1.0")
        expect(bb_1.reload.clicks_count).to be(1)
      end

      it "re-tallies the billboard's impressions, clicks, seconds visible and success rate", :aggregate_failures do
        bb_1 = billboard
        create(:billboard_event, billboard: bb_1, category: "impression", counts_for: 3, seconds_visible: 7)
        create(:billboard_event, billboard: bb_1, category: "impression", counts_for: 1, seconds_visible: 5)
        create(:billboard_event, billboard: bb_1, category: "click", counts_for: 1, seconds_visible: 11)
        create(:billboard_event, billboard: bb_1, category: "signup", counts_for: 2)
        create(:billboard_event, category: "impression", counts_for: 50, seconds_visible: 50)

        post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature, bb: bb_1.id }

        bb_1.reload
        expect(bb_1.impressions_count).to eq(4)
        expect(bb_1.clicks_count).to eq(2)
        expect(bb_1.seconds_visible).to eq(12)
        expect(bb_1.success_rate).to eq(0.5)
      end

      it "records a zero success rate when the billboard has no impressions", :aggregate_failures do
        bb_1 = billboard

        post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature, bb: bb_1.id }

        bb_1.reload
        expect(bb_1.impressions_count).to eq(0)
        expect(bb_1.clicks_count).to eq(1)
        expect(bb_1.seconds_visible).to eq(0)
        expect(bb_1.success_rate).to eq(0)
      end

      it "records feed event if article with url path exists" do
        url = "#{URL.article(article)}?context=digest&fc=#{feed_config.id}"
        signature = AhoyEmail::Utils.signature(token: token, campaign: campaign, url: url)
        controller = an_instance_of(Ahoy::EmailClicksController)
        allow(AhoyEmail::Utils).to receive(:publish).and_return(true)

        post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature }

        expect(response).to have_http_status(:ok)
        expect(AhoyEmail::Utils).to have_received(:publish)
          .with(:click,
                hash_including(token: token, campaign: campaign, url: url, controller: controller))
        expect(FeedEvent.where(article_id: article.id, category: "click", context_type: "email",
                               feed_config_id: feed_config.id).size).to be(1)
      end

      it "enqueues UpdateUserInterestEmbeddingWorker with weight 0.025 if user and article are present" do
        create(:email_message, user: user, token: token)
        url = URL.article(article)
        signature = AhoyEmail::Utils.signature(token: token, campaign: campaign, url: url)

        allow(AhoyEmail::Utils).to receive(:publish).and_return(true)

        sidekiq_assert_enqueued_with(job: UpdateUserInterestEmbeddingWorker,
                                     args: [user.id, article.id,
                                            Ahoy::EmailClicksController::EMAIL_CLICK_INTEREST_BLEND_FACTOR]) do
          post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature }
        end
      end

      it "updates the user's presence" do
        user.update_column(:last_presence_at, 2.hours.ago)
        create(:email_message, user: user, token: token)

        expect { post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature } }
          .to change { user.reload.last_presence_at }
      end

      it "enqueues a Users::RecordFieldTestEventWorker" do
        create(:email_message, user: user, token: token)

        sidekiq_assert_enqueued_with(job: Users::RecordFieldTestEventWorker,
                                     args: [user.id,
                                            AbExperiment::GoalConversionHandler::USER_CLICKS_EMAIL_LINK_GOAL]) do
          post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: signature }
        end
      end
    end

    # The decorator moved this URL construction out of the AhoyEmail::Processor
    # patch and into Emails::AhoyLinkTracking. What has to survive that move is
    # not a particular string but this controller's willingness to accept it, so
    # build the URL the way a Customer.io email would carry it and put it
    # through the same journey baseTracking.js sends a real click on.
    context "with a URL built by Emails::AhoyLinkDecorator" do
      it "verifies the signature and records the click", :aggregate_failures do
        user.update_column(:last_presence_at, 2.hours.ago)
        create(:email_message, user: user, token: token)
        href = "#{URL.article(article)}?context=digest&fc=#{feed_config.id}"

        decorated = Emails::AhoyLinkDecorator.call(
          { "url" => href }, ahoy_data: { token: token, campaign: campaign }
        ).fetch("url")

        # URLSearchParams decodes once and baseTracking.js calls
        # decodeURIComponent on the result, so "u" reaches us twice-decoded.
        params = Rack::Utils.parse_query(Addressable::URI.parse(decorated).query)

        expect do
          post ahoy_email_clicks_path, params: {
            t: params["t"], c: params["c"], u: CGI.unescape(params["u"]), s: params["s"]
          }
        end.to change { user.reload.last_presence_at }

        expect(response).to have_http_status(:ok)
        expect(FeedEvent.where(article_id: article.id, category: "click", context_type: "email").size).to be(1)
      end

      # The encoding depth only matters when the destination itself contains
      # percent sequences: with a plain URL, an extra or missing unescape is a
      # no-op and a single-encoded "u" would still verify. This is the case that
      # actually pins it.
      it "survives a destination carrying percent-encoded characters" do
        href = "#{URL.url}/search?q=100%25%20ruby&tag=c%2B%2B"

        decorated = Emails::AhoyLinkDecorator.call(
          { "url" => href }, ahoy_data: { token: token, campaign: campaign }
        ).fetch("url")

        params = Rack::Utils.parse_query(Addressable::URI.parse(decorated).query)

        post ahoy_email_clicks_path, params: {
          t: params["t"], c: params["c"], u: CGI.unescape(params["u"]), s: params["s"]
        }

        expect(response).to have_http_status(:ok)
      end

      it "sends the recipient to the original destination, not the tracked URL" do
        href = "#{URL.url}/ben/some-post?context=digest"

        decorated = Emails::AhoyLinkDecorator.call(
          { "url" => href }, ahoy_data: { token: token, campaign: campaign }
        ).fetch("url")

        params = Rack::Utils.parse_query(Addressable::URI.parse(decorated).query)

        expect(CGI.unescape(params["u"])).to eq(href)
        expect(decorated).to start_with("#{URL.url}/ben/some-post?context=digest&")
      end
    end

    context "with an invalid signature" do
      it "returns http forbidden" do
        # Use a clearly invalid signature
        invalid_signature = "invalid"

        post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: invalid_signature }

        expect(response).to have_http_status(:forbidden)
        expect(response.body).to eq("Invalid signature")
        # Ensure publish method was not called
        expect(AhoyEmail::Utils).not_to have_received(:publish)
      end
    end

    context "with rotated secret tokens" do
      it "verifies signatures from current and retained secrets", :aggregate_failures do
        original_secret = AhoyEmail.secret_token
        retained_signature = AhoyEmail::Utils.signature(token: token, campaign: campaign, url: url)

        begin
          AhoyEmail.secret_token = ["rotated_secret_token", original_secret]
          current_signature = AhoyEmail::Utils.signature(token: token, campaign: campaign, url: url)

          post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: current_signature }
          expect(response).to have_http_status(:ok)

          post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: retained_signature }
          expect(response).to have_http_status(:ok)
          expect(AhoyEmail::Utils).to have_received(:publish)
            .with(:click, hash_including(token: token, campaign: campaign, url: url))
            .twice
        ensure
          AhoyEmail.secret_token = original_secret
        end
      end

      it "rejects invalid and legacy SHA1 signatures", :aggregate_failures do
        original_secret = AhoyEmail.secret_token
        legacy_sha1_signature = OpenSSL::HMAC.hexdigest("SHA1", original_secret, url)

        begin
          AhoyEmail.secret_token = ["rotated_secret_token", original_secret]

          post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: "invalid" }
          expect(response).to have_http_status(:forbidden)
          expect(response.body).to eq("Invalid signature")

          post ahoy_email_clicks_path, params: { t: token, c: campaign, u: url, s: legacy_sha1_signature }
          expect(response).to have_http_status(:forbidden)
          expect(response.body).to eq("Invalid signature")
          expect(AhoyEmail::Utils).not_to have_received(:publish)
        ensure
          AhoyEmail.secret_token = original_secret
        end
      end
    end
  end

  describe "GET /ahoy/click" do
    let(:token) { "test_token" }
    let(:campaign) { "digest" }
    let(:external_url) { "https://example.com/article?ref=forem" }

    it "preserves Rails secret_key_base as AhoyEmail.secret_token and verifies real signatures", :aggregate_failures do
      expect(AhoyEmail.secret_token).to eq(Rails.application.config.secret_key_base)

      valid_signature = AhoyEmail::Utils.signature(token: token, campaign: campaign, url: external_url)
      get "/ahoy/click", params: { t: token, c: campaign, u: external_url, s: valid_signature }

      expect(response).to have_http_status(:redirect)
      expect(response).to redirect_to(external_url)
    end

    it "returns not_found for an invalid signature", :aggregate_failures do
      get "/ahoy/click", params: { t: token, c: campaign, u: external_url, s: "invalid_signature" }

      expect(response).to have_http_status(:not_found)
      expect(response.body).to eq("Link expired")
    end

    it "verifies signatures across rotated secret tokens", :aggregate_failures do
      original_secret = AhoyEmail.secret_token
      legacy_signature = AhoyEmail::Utils.signature(token: token, campaign: campaign, url: external_url)

      begin
        AhoyEmail.secret_token = ["rotated_secret_token", original_secret]
        get "/ahoy/click", params: { t: token, c: campaign, u: external_url, s: legacy_signature }

        expect(response).to have_http_status(:redirect)
        expect(response).to redirect_to(external_url)
      ensure
        AhoyEmail.secret_token = original_secret
      end
    end
  end
end
