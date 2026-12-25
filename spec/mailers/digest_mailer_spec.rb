require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe DigestMailer do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:bb_1) do
    create(:billboard, placement_area: "digest_first", published: true, approved: true, organization: nil)
  end
  let_it_be(:bb_2) do
    create(:billboard, placement_area: "digest_second", published: true, approved: true, organization: nil)
  end
  let(:article) { digest_article("Test Article Title") }
  let(:from_email_address) { "custom_noreply@forem.com" }

  def digest_article(title)
    author = build_stubbed(:user, profile_image: nil)
    slug = title.parameterize
    build_stubbed(:published_article, user: author, title: title, slug: slug, path: "/#{author.username}/#{slug}",
                                      description: "Original description text.")
  end

  # Subforem selection changes the mailer host and link_mlh_identity registers a mock provider.
  around do |example|
    url_options = ActionMailer::Base.default_url_options.dup
    mock_auth = OmniAuth.config.mock_auth.dup
    example.run
  ensure
    ActionMailer::Base.default_url_options.replace(url_options)
    OmniAuth.config.mock_auth.replace(mock_auth)
  end

  describe "#digest_email" do
    before do
      allow(Settings::SMTP).to receive_messages(
        provided_minimum_settings?: true,
        from_email_address: from_email_address,
      )
      allow(ForemInstance).to receive(:sendgrid_enabled?).and_return(true)
    end

    it "sets the subject, recipient and digest sender", :aggregate_failures do
      email = described_class.with(user: user, articles: [article]).digest_email

      expect(email.subject).not_to be_nil
      expect(email.to).to eq([user.email])
      expect(email.from).to eq([from_email_address])
      expected_from = "#{Settings::Community.community_name} Digest <#{from_email_address}>"
      expect(email["from"].value).to eq(expected_from)
    end

    it "includes the correct X-SMTPAPI header for SendGrid", :aggregate_failures do
      email = described_class.with(user: user, articles: [article]).digest_email.deliver_now

      expect(email.header["X-SMTPAPI"]).not_to be_nil
      smtpapi_header = JSON.parse(email.header["X-SMTPAPI"].value)
      expect(smtpapi_header).to have_key("category")
      expect(smtpapi_header["category"]).to include("Digest Email")
    end

    it "renders the article ai_summary when present" do
      article.ai_summary = "An AI generated summary of the article."

      email = described_class.with(user: user, articles: [article]).digest_email

      expect(email.body.encoded).to include("An AI generated summary of the article.")
      expect(email.body.encoded).not_to include("Original description text.")
    end

    it "falls back to the truncated description when ai_summary is blank" do
      article.assign_attributes(ai_summary: nil, description: "Fallback description text.")

      email = described_class.with(user: user, articles: [article]).digest_email

      expect(email.body.encoded).to include("Fallback description text.")
    end

    it "includes billboard html in body" do
      email = described_class.with(user: user, articles: [article], billboards: [bb_1, bb_2]).digest_email

      expect(email.body.encoded).to include(bb_1.processed_html)
      expect(email.body.encoded).to include(bb_2.processed_html)
    end

    it "includes the feed_config_id in email links when present", :aggregate_failures do
      email = described_class.with(user: user, articles: [article], feed_config_id: 12_345).digest_email

      expect(email.body.encoded).to include("href=\"#{URL.article(article)}?context=digest")
      expect(email.body.encoded).to include("fc=12345")
    end

    it "does not include fc parameter in email links when feed_config_id is nil", :aggregate_failures do
      email = described_class.with(user: user, articles: [article], feed_config_id: nil).digest_email

      expect(email.body.encoded).to include("href=\"#{URL.article(article)}?context=digest")
      expect(email.body.encoded).not_to include("fc=")
    end

    it "renders valid href URLs on article links when articles are queried via DIGEST_ARTICLE_COLUMNS select" do
      created_article = create(:article, user_id: author.id, title: "Test Article Title", with_tags: false)
      partial_article = Article.select(EmailDigestArticleCollector::DIGEST_ARTICLE_COLUMNS).find(created_article.id)
      email = described_class.with(user: user, articles: [partial_article]).digest_email

      expect(email.body.encoded).to include("href=\"#{URL.article(created_article)}?context=digest")
    end

    it "renders custom domain URLs for org articles queried via DIGEST_ARTICLE_COLUMNS select" do
      org = create(:organization, custom_domain: "blog.example.com")
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org))
      org_article = create(:article, user_id: author.id, organization: org, with_tags: false, with_main_image: false)
      partial_article = Article.select(EmailDigestArticleCollector::DIGEST_ARTICLE_COLUMNS).find(org_article.id)

      email = described_class.with(user: user, articles: [partial_article]).digest_email

      expected_url = "#{ApplicationConfig['APP_PROTOCOL']}blog.example.com/#{org_article.slug}?context=digest"
      expect(email.body.encoded).to include(CGI.escape(expected_url))
    end

    it "renders valid href URLs for organization articles in digest email" do
      org = create(:organization)
      org_article = create(:article, user_id: author.id, organization: org, title: "Org Article Title",
                                     with_tags: false)
      email = described_class.with(user: user, articles: [org_article]).digest_email

      expect(email.body.encoded).to include("href=\"#{URL.article(org_article)}?context=digest")
    end

    it "does not raise error or produce blank href when articles are selected without organization_id" do
      created_article = create(:article, user_id: author.id, title: "No Org ID Selected", with_tags: false)
      partial = Article.select(:id, :title, :description, :path).find(created_article.id)

      expect do
        email = described_class.with(user: user, articles: [partial]).digest_email
        expect(email.body.encoded).to include("href=\"#{URL.article(created_article)}?context=digest")
      end.not_to raise_error
    end

    context "with one-click unsubscribe" do
      let(:email) { described_class.with(user: user, articles: [article]).digest_email }

      include_examples "#renders_one_click_unsubscribe_headers"
    end

    it "does not use Customer.io delivery when Customer.io is not configured" do
      email = described_class.with(user: user, articles: [article]).digest_email

      expect(email.message.delivery_method).not_to be_a(DeliveryMethods::CustomerIo)
    end

    context "when routed through Customer.io" do
      let_it_be(:mlh_identity) do
        create(:identity, provider: "mlh", user: user, uid: "core-#{user.id}",
                          auth_data_dump: OmniauthHelpers::OMNIAUTH_PAYLOAD_MLH.dup)
      end
      let(:article2) { digest_article("Second Article Title") }

      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      end

      after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

      it "still sets the X-SMTPAPI header for SendGrid alongside the Customer.io payload", :aggregate_failures do
        email = described_class.with(user: user, articles: [article]).digest_email

        expect(email.header["X-SMTPAPI"]).not_to be_nil
        expect(email.message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      end

      it "routes through the Customer.io digest campaign with the full payload", :aggregate_failures do
        article.assign_attributes(ai_summary: "An AI generated summary.", description: "Original description.")

        email = described_class.with(user: user, articles: [article, article2], feed_config_id: 12_345).digest_email

        settings = email.message.delivery_method.settings
        expect(settings[:customerio_event_name]).to eq("digest_ready")

        data = settings[:message_data]
        expect(data["subject"]).to eq(email.subject)
        expect(data["articles"].size).to eq(2)

        expected_url = ApplicationController.helpers.article_url(article, context: "digest", fc: 12_345)
        first_article = data["articles"].first
        expect(first_article["title"]).to eq(article.title.strip)
        expect(first_article["url"]).to eq(expected_url)
        expect(first_article["path"]).to eq(expected_url)
        expect(first_article["link"]).to eq(expected_url)
        expect(first_article["article_url"]).to eq(expected_url)
        expect(first_article["canonical_url"]).to eq(expected_url)
        expect(first_article["summary"]).to eq("An AI generated summary.")
        expect(data["articles"].second["title"]).to eq(article2.title.strip)

        expect(data["unsubscribe_url"]).to include("ut=")
        expect(data["user_follows_any_subforems"]).to be(false)
        expect(data).to have_key("smart_summary")
        expect(data["email_end_phrase"]).to be_present
      end

      it "reports whether the recipient has set an experience level", :aggregate_failures do
        payload = lambda {
          email = described_class.with(user: user, articles: [article]).digest_email
          email.message.delivery_method.settings[:message_data]
        }

        user.setting.update!(experience_level: nil)
        expect(payload.call["experience_level_set"]).to be(false)

        user.setting.update!(experience_level: 5)
        expect(payload.call["experience_level_set"]).to be(true)
      end

      it "falls back to the truncated description in the payload when ai_summary is blank" do
        article.assign_attributes(ai_summary: nil, description: "Fallback description text.")

        email = described_class.with(user: user, articles: [article]).digest_email

        data = email.message.delivery_method.settings[:message_data]
        expect(data["articles"].first["summary"]).to eq("Fallback description text.")
      end

      it "renders the smart_summary markdown as html in the payload" do
        email = described_class.with(user: user, articles: [article],
                                     smart_summary: "[Digest overview](https://dev.to/test)").digest_email

        data = email.message.delivery_method.settings[:message_data]
        expect(data["smart_summary"]).to include('<a href="https://dev.to/test"')
      end

      it "keys billboards_html by slot so the CIO template can tell first from second" do
        email = described_class.with(user: user, articles: [article], billboards: [bb_1, bb_2]).digest_email

        data = email.message.delivery_method.settings[:message_data]
        expect(data["billboards_html"]).to eq({ "first" => bb_1.processed_html, "second" => bb_2.processed_html })
      end

      it "sets both slots nil when no billboards are given" do
        email = described_class.with(user: user, articles: [article]).digest_email

        data = email.message.delivery_method.settings[:message_data]
        expect(data["billboards_html"]).to eq({ "first" => nil, "second" => nil })
      end

      it "preserves slot identity when only the second billboard is present" do
        email = described_class.with(user: user, articles: [article], billboards: [nil, bb_2]).digest_email

        data = email.message.delivery_method.settings[:message_data]
        expect(data["billboards_html"]).to eq({ "first" => nil, "second" => bb_2.processed_html })
      end

      it "preserves slot identity when only the first billboard is present" do
        email = described_class.with(user: user, articles: [article], billboards: [bb_1, nil]).digest_email

        data = email.message.delivery_method.settings[:message_data]
        expect(data["billboards_html"]).to eq({ "first" => bb_1.processed_html, "second" => nil })
      end
    end
  end

  describe "#generate_title" do
    before do
      allow(ForemInstance).to receive(:dev_to?).and_return(true)
    end

    context "with subforems enabled" do
      before { allow(Subforem).to receive_messages(disabled_by_env?: false, cached_default_id: 1) }

      it "uses DEV Digest when the user follows no subforems" do
        user.build_user_activity(alltime_subforems: [])

        email = described_class.with(user: user, articles: [article]).digest_email
        expect(email.subject).to include("| DEV Digest")
      end

      it "uses Forem Digest when the user follows one subforem" do
        user.build_user_activity(alltime_subforems: [2])

        email = described_class.with(user: user, articles: [article]).digest_email
        expect(email.subject).to include("| Forem Digest")
      end

      it "uses Forem Digest when the user follows multiple subforems" do
        user.build_user_activity(alltime_subforems: [2, 3])

        email = described_class.with(user: user, articles: [article]).digest_email
        expect(email.subject).to include("| Forem Digest")
      end
    end

    context "when not on DEV.to" do
      it "does not include digest suffix" do
        allow(ForemInstance).to receive(:dev_to?).and_return(false)

        email = described_class.with(user: user, articles: [article]).digest_email
        expect(email.subject).to eq("Test Article Title")
        expect(email.subject).not_to include("| DEV Digest")
        expect(email.subject).not_to include("| Forem Digest")
      end
    end

    context "when user has custom onboarding subforem" do
      let(:custom_onboarding_subforem) { create(:subforem, domain: "custom.test") }
      let(:default_subforem) { create(:subforem, domain: "default.test") }

      before do
        user.update!(onboarding_subforem_id: custom_onboarding_subforem.id)
        allow(Subforem).to receive(:cached_default_id).and_return(default_subforem.id)
      end

      it "uses Forem Digest in subject when onboarding subforem is not default" do
        # User has no followed subforems but has custom onboarding subforem
        # The method should return true due to custom onboarding subforem
        email = described_class.with(user: user, articles: [article]).digest_email
        expect(email.subject).to include("| Forem Digest")
      end

      it "uses DEV Digest in subject when onboarding subforem is default" do
        user.update!(onboarding_subforem_id: default_subforem.id)
        # User has no followed subforems and onboarding subforem is default
        # The method should return false
        email = described_class.with(user: user, articles: [article]).digest_email
        expect(email.subject).to include("| DEV Digest")
      end
    end
  end
end
