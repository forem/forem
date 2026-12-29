require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Aspect-ratio and aesthetic prompt formatting matrices live in spec/services/ai/article_image_generator_spec.rb.
RSpec.describe "AiImageGenerations" do
  describe "POST /ai_image_generations" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, profile_image: nil)
    end
    let(:headers) { { "Content-Type": "application/json", Accept: "application/json" } }
    let(:valid_params) { { prompt: "A beautiful sunset over mountains" } }
    let(:image_url) { "https://example.com/generated-image.png" }
    let(:generator) do
      instance_double(
        Ai::ImageGenerator,
        generate: Ai::ImageGenerator::GenerationResult.new(url: image_url),
        failure_reason: nil,
      )
    end

    context "when not logged-in" do
      it "responds with 401" do
        post "/ai_image_generations", headers: headers, params: valid_params.to_json
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when logged-in" do
      before do
        sign_in user
        allow(Ai::ImageGenerator).to receive(:new).and_return(generator)
      end

      it "returns json" do
        post "/ai_image_generations", headers: headers, params: valid_params.to_json
        expect(response.media_type).to eq("application/json")
      end

      it "generates an image successfully with valid prompt" do
        post "/ai_image_generations", headers: headers, params: valid_params.to_json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["url"]).to eq(image_url)
      end

      it "falls back to default subforem aesthetic when current subforem value is blank" do
        # Create default subforem and set it up BEFORE any requests
        default_subforem = create(:subforem)
        default_aesthetic = "default subforem aesthetic style"

        # This will be called by the middleware
        allow(Subforem).to receive(:cached_default_id).and_return(default_subforem.id)

        # Set aesthetic for default subforem
        Settings::UserExperience.set_cover_image_aesthetic_instructions(
          default_aesthetic,
          subforem_id: default_subforem.id,
        )

        # Ensure global/current has blank aesthetic
        Settings::UserExperience.cover_image_aesthetic_instructions = ""
        Settings::UserExperience.clear_cache

        post "/ai_image_generations", headers: headers, params: valid_params.to_json

        expect(response).to have_http_status(:ok)
        # Should fall back to default subforem's aesthetic
        expect(Ai::ImageGenerator).to have_received(:new).with(
          /Style to use if not otherwise contradicted by the request: #{Regexp.escape(default_aesthetic)}/,
          anything,
        )
      end

      it "returns error when prompt is blank" do
        post "/ai_image_generations", headers: headers, params: { prompt: "" }.to_json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq(I18n.t("ai_image_generations_controller.prompt_required"))
      end

      it "returns error when prompt is missing" do
        post "/ai_image_generations", headers: headers, params: {}.to_json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq(I18n.t("ai_image_generations_controller.prompt_required"))
      end

      it "returns error when image generation fails" do
        allow(generator).to receive(:generate).and_return(nil)

        post "/ai_image_generations", headers: headers, params: valid_params.to_json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq(I18n.t("ai_image_generations_controller.generation_failed"))
      end

      it "asks the user to rephrase when the model refuses the prompt" do
        allow(generator).to receive_messages(generate: nil, failure_reason: :refused)

        post "/ai_image_generations", headers: headers, params: valid_params.to_json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq(I18n.t("ai_image_generations_controller.generation_refused"))
      end

      it "handles timeout errors gracefully" do
        allow(Timeout).to receive(:timeout).and_raise(Timeout::Error)

        post "/ai_image_generations", headers: headers, params: valid_params.to_json

        expect(response).to have_http_status(:request_timeout)
        expect(response.parsed_body["error"]).to eq(I18n.t("ai_image_generations_controller.timeout"))
      end

      it "handles unexpected errors gracefully" do
        allow(generator).to receive(:generate).and_raise(StandardError, "Unexpected error")

        post "/ai_image_generations", headers: headers, params: valid_params.to_json

        expect(response).to have_http_status(:internal_server_error)
        expect(response.parsed_body["error"]).to eq(I18n.t("ai_image_generations_controller.unexpected_error"))
      end
    end

    context "when rate limiting works" do
      let(:cache_store) { ActiveSupport::Cache::MemoryStore.new }
      let(:cache) { Rails.cache }
      let(:cache_key) { "#{user.id}_ai_image_generation" }

      before do
        sign_in user
        allow(Rails).to receive(:cache).and_return(cache_store)
        allow(Ai::ImageGenerator).to receive(:new).and_return(generator)
      end

      it "counts number of generations in cache" do
        post "/ai_image_generations", headers: headers, params: valid_params.to_json
        expect(cache.read(cache_key, raw: true).to_i).to eq(1)
      end

      it "responds with HTTP 429 with too many generations", :aggregate_failures do
        # RateLimitChecker checks `count > Settings::RateLimit.ai_image_generation` (default 5)
        6.times { post "/ai_image_generations", headers: headers, params: valid_params.to_json }
        expect(response).to have_http_status(:ok)
        post "/ai_image_generations", headers: headers, params: valid_params.to_json
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    context "when user is spam" do
      let_it_be(:spam_user, refind: true) { create(:user, :spam, :without_profile, profile_image: nil) }

      before do
        sign_in spam_user
      end

      it "does not allow spam users to generate images" do
        expect do
          post "/ai_image_generations", headers: headers, params: valid_params.to_json
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end
end
