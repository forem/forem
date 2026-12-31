require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Ai::ProfileModerationLabeler, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end

  before do
    allow(Settings::RateLimit).to receive(:internal_content_description_spec).and_return(nil)
    allow(Settings::Community).to receive(:community_description).and_return("A community for developers.")
  end

  describe "#label with Gemini (default)" do
    it "parses the label from the response" do
      ai_client = instance_double(Ai::Base, call: "clear_and_obvious_spam")

      expect(described_class.new(user, ai_client: ai_client).label).to eq("clear_and_obvious_spam")
    end

    it "does not false-match a negated clear_and_obvious_spam mention before the chosen label" do
      response = "This profile is not clear_and_obvious_spam; the appropriate label is okay_and_on_topic."
      ai_client = instance_double(Ai::Base, call: response)

      expect(described_class.new(user, ai_client: ai_client).label).to eq("okay_and_on_topic")
    end

    it "returns no_moderation_label when the only mentioned label is negated" do
      response = "This is not clear_and_obvious_spam."
      ai_client = instance_double(Ai::Base, call: response)

      expect(described_class.new(user, ai_client: ai_client).label).to eq("no_moderation_label")
    end

    it "includes non-blank custom profile fields from onboarding in the prompt" do
      user.profile.update_columns(
        data: {
          "skills_languages" => "TypeScript, Rust, PostgreSQL",
          "currently_learning" => "Distributed systems",
          "social_image" => "https://example.com/ignored.png"
        },
      )
      captured_prompt = nil
      ai_client = instance_double(Ai::Base)
      allow(ai_client).to receive(:call) do |prompt|
        captured_prompt = prompt
        "no_moderation_label"
      end

      expect(described_class.new(user, ai_client: ai_client).label).to eq("no_moderation_label")
      expect(captured_prompt).to include("Skills languages: TypeScript, Rust, PostgreSQL")
      expect(captured_prompt).to include("Currently learning: Distributed systems")
      expect(captured_prompt).not_to include("ignored.png")
    end
  end

  describe "#label with Jev selected" do
    before { enable_jev_for(:profile_moderation) }

    it "returns no label when nothing is flagged" do
      requests = stub_jev

      expect(described_class.new(user).label).to eq("no_moderation_label")
      expect(requests.first[:state][:profile]).to include(username: user.username)
      expect(requests.first[:state][:profile]).not_to have_key(:fields)
      expect(requests.first[:questions]).not_to have_key(:spam_articles)
    end

    it "includes non-blank custom profile fields in the Jev profile state" do
      user.profile.update_columns(
        data: {
          "skills_languages" => "Go, React",
          "work" => "Backend Engineer",
          "social_image" => "https://example.com/social.png"
        },
      )
      requests = stub_jev

      expect(described_class.new(user).label).to eq("no_moderation_label")
      expect(requests.first[:state][:profile][:fields]).to eq(
        "skills_languages" => "Go, React",
        "work" => "Backend Engineer",
      )
    end

    it "labels clear SEO spam" do
      stub_jev(keyword_stuffed_identity: 0.92)

      expect(described_class.new(user).label).to eq("clear_and_obvious_spam")
    end

    it "does not label profile-only spam when the profile plausibly belongs to a real person or organization" do
      stub_jev(keyword_stuffed_identity: 0.92, promotional_profile: 0.95, plausible_profile: 0.6)

      expect(described_class.new(user).label).to eq("no_moderation_label")
    end

    it "gives safety labels precedence over spam" do
      stub_jev(harmful: 0.9, promotional_profile: 0.95)

      expect(described_class.new(user).label).to eq("clear_and_obvious_harmful")
    end

    it "returns likely labels for the uncertain band, which Spam::Handler does not act on" do
      stub_jev(inciting: 0.7)

      expect(described_class.new(user).label).to eq("likely_inciting")
    end

    it "checks recent articles when the user has published" do
      create(:article, user: user, published: true, with_tags: false, with_main_image: false)
      requests = stub_jev(spam_articles: 0.9)

      expect(described_class.new(user).label).to eq("clear_and_obvious_spam")
      expect(requests.first[:state][:recent_articles].size).to eq(1)
    end

    it "includes email_domain and identity-backed oauth_providers in the Jev profile state", :aggregate_failures do
      user.update_columns(email: "builder@acme-dev.io", github_username: "unlinked_handle")
      create(:identity, user: user, provider: :github, auth_data_dump: {})
      create(:identity, user: user, provider: :mlh, auth_data_dump: {})
      requests = stub_jev

      expect(described_class.new(user).label).to eq("no_moderation_label")
      expect(requests.first[:state][:profile][:email_domain]).to eq("acme-dev.io")
      expect(requests.first[:state][:profile][:oauth_providers]).to eq(%w[github mlh])
    end

    it "does not report unlinked username handles as connected oauth_providers" do
      user.update_columns(github_username: "unlinked_handle")
      requests = stub_jev

      expect(described_class.new(user).label).to eq("no_moderation_label")
      expect(requests.first[:state][:profile][:oauth_providers]).to eq([])
    end

    describe "bounded avatar streaming" do
      let(:fragment_class) do
        Class.new(String) do
          attr_reader :code

          def initialize(bytes, code: 200)
            super(bytes)
            @code = code
          end
        end
      end
      let(:response_class) do
        Class.new do
          attr_reader :headers

          def initialize(success:, content_type:)
            @success = success
            @headers = { "content-type" => content_type }
          end

          def success?
            @success
          end
        end
      end

      before do
        user.update_columns(profile_image: "custom-avatar.png")
        allow(user).to receive(:profile_image_90).and_return("https://cdn.example.com/avatar.png")
      end

      it "skips default backup avatars when the user has no stored profile_image" do
        user.update_columns(profile_image: nil)
        allow(SafeHttp).to receive(:get)

        expect(described_class.new(user).__send__(:profile_image_parts)).to eq([])
        expect(SafeHttp).not_to have_received(:get)
      end

      it "streams and attaches a valid avatar image within the byte limit" do
        allow(SafeHttp).to receive(:get) do |_url, **_opts, &block|
          block.call(fragment_class.new("\x89PNG\r\n", code: 200))
          response_class.new(success: true, content_type: "image/png; charset=binary")
        end

        parts = described_class.new(user).__send__(:profile_image_parts)

        expect(parts).to eq(
          [{ type: "image", data: Base64.strict_encode64("\x89PNG\r\n"), mime_type: "image/png", resolution: "low" }],
        )
      end

      it "aborts streaming and falls back to text-only when the avatar exceeds MAX_IMAGE_BYTES" do
        stub_const("#{described_class}::MAX_IMAGE_BYTES", 10)
        chunks_yielded = 0
        allow(SafeHttp).to receive(:get) do |_url, **_opts, &block|
          chunks_yielded += 1
          block.call(fragment_class.new("123456", code: 200))
          chunks_yielded += 1
          block.call(fragment_class.new("789012", code: 200))
          chunks_yielded += 1
          block.call(fragment_class.new("should_not_read", code: 200))
          response_class.new(success: true, content_type: "image/png")
        end

        parts = described_class.new(user).__send__(:profile_image_parts)

        expect(parts).to eq([])
        expect(chunks_yielded).to eq(2)
      end

      it "aborts streaming when the overall wall-clock deadline expires" do
        labeler = described_class.new(user)
        now = 100.0
        allow(labeler).to receive(:monotonic_now) { now }
        allow(SafeHttp).to receive(:get) do |_url, **_opts, &block|
          now += described_class::IMAGE_FETCH_TIMEOUT + 0.5
          block.call(fragment_class.new("late-chunk", code: 200))
          response_class.new(success: true, content_type: "image/png")
        end

        expect(labeler.__send__(:profile_image_parts)).to eq([])
      end

      it "falls back to text-only evaluation on non-retryable multimodal errors" do
        stub_const("Ai::Base::DEFAULT_KEY", "test-key")
        Settings::AiFunctions.set_global_function_models("profile_moderation" => "gemini_decision")
        client = instance_double(Ai::GeminiDecision::Client)
        allow(Ai::GeminiDecision::Client).to receive(:new).and_return(client)
        allow(SafeHttp).to receive(:get) do |_url, **_opts, &block|
          block.call(fragment_class.new("\x89PNG\r\n", code: 200))
          response_class.new(success: true, content_type: "image/png")
        end
        text_result = Ai::TypeSafe::Result.new(
          "model" => "google/gemini-decision-2",
          "answers" => {
            "keyword_stuffed_identity" => { "type" => "noul", "noul" => 0.95 },
            "promotional_profile" => { "type" => "noul", "noul" => 0.1 },
            "plausible_profile" => { "type" => "noul", "noul" => 0.1 },
            "harmful" => { "type" => "noul", "noul" => 0.0 },
            "inciting" => { "type" => "noul", "noul" => 0.0 }
          },
        )
        allow(client).to receive(:evaluate) do |**kwargs|
          raise Ai::GeminiDecision::Client::Error.new("bad image", status_code: 400) if kwargs.key?(:images)

          text_result
        end

        expect(described_class.new(user).label).to eq("clear_and_obvious_spam")
        expect(client).to have_received(:evaluate).with(hash_including(:images)).once
        expect(client).to have_received(:evaluate).with(hash_excluding(:images)).once
      end

      it "does not fall back to text-only on retryable outage errors (503)" do
        stub_const("Ai::Base::DEFAULT_KEY", "test-key")
        Settings::AiFunctions.set_global_function_models("profile_moderation" => "gemini_decision")
        client = instance_double(Ai::GeminiDecision::Client)
        allow(Ai::GeminiDecision::Client).to receive(:new).and_return(client)
        allow(SafeHttp).to receive(:get) do |_url, **_opts, &block|
          block.call(fragment_class.new("\x89PNG\r\n", code: 200))
          response_class.new(success: true, content_type: "image/png")
        end
        allow(client).to receive(:evaluate)
          .and_raise(Ai::GeminiDecision::Client::Error.new("overloaded", status_code: 503))

        expect(described_class.new(user).label).to eq("no_moderation_label")
        expect(client).to have_received(:evaluate).once
      end
    end

    it "uses an injected Gemini client instead of Jev" do
      ai_client = instance_double(Ai::Base, call: "no_moderation_label")
      allow(Ai::TypeSafe::Client).to receive(:new)

      described_class.new(user, ai_client: ai_client).label

      expect(Ai::TypeSafe::Client).not_to have_received(:new)
    end
  end
end
