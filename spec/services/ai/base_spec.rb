require "rails_helper"

RSpec.describe Ai::Base do
  describe "default models" do
    it "exposes OpenRouter's Gemini model defaults" do
      expect(described_class::DEFAULT_MODEL).to eq(ENV.fetch("OPENROUTER_MODEL", "google/gemini-3.1-pro-preview"))
      expect(described_class::DEFAULT_LITE_MODEL).to eq(ENV.fetch("OPENROUTER_LITE_MODEL",
                                                                  "google/gemini-3.1-flash-lite-preview"))
    end
  end

  describe "#call" do
    let(:api_key) { "test_api_key" }
    let(:model) { "google/gemini-3.1-pro-preview" }
    let(:client) { described_class.new(api_key: api_key, model: model) }
    let(:prompt) { "Hello world" }
    let(:prompt_block_raw) { { "promptFeedback" => { "blockReason" => "PROHIBITED_CONTENT" } }.to_json }
    let(:mock_response) do
      instance_double(HTTParty::Response,
                      success?: true, code: 200,
                      parsed_response: {
                        "choices" => [{ "message" => { "role" => "assistant", "content" => "Hello there" } }],
                        "usage" => { "prompt_tokens" => 3, "completion_tokens" => 2, "total_tokens" => 5 }
                      })
    end

    before do
      allow(described_class).to receive(:post).and_return(mock_response)
    end

    it "posts the prompt to OpenRouter's chat completions API and returns the reply" do
      expect(client.call(prompt)).to eq("Hello there")
      expect(described_class).to have_received(:post).with(
        "https://openrouter.ai/api/v1/chat/completions",
        hash_including(
          body: { model: model, messages: [{ role: "user", content: prompt }] }.to_json,
          headers: hash_including("Authorization" => "Bearer #{api_key}"),
        ),
      )
    end

    it "asks for a JSON object reply when given the JSON mime type" do
      client.call(prompt, response_mime_type: "application/json")
      expect(described_class).to have_received(:post).with(
        "https://openrouter.ai/api/v1/chat/completions",
        hash_including(body: a_string_including('"response_format":{"type":"json_object"}')),
      )
    end

    it "logs an AiAudit record exactly once" do
      expect { client.call(prompt) }.to change { AiAudit.count }.by(1)

      audit = AiAudit.last
      expect(audit.ai_model).to eq(model)
      expect(audit.wrapper_object_class).to be_nil
      expect(audit.response_body).to eq(mock_response.parsed_response)
      expect(audit.status_code).to eq(200)
      expect(audit.latency_ms).to be_a(Integer)
      expect(audit.prompt_token_count).to eq(3)
      expect(audit.candidates_token_count).to eq(2)
      expect(audit.total_token_count).to eq(5)
      expect(audit.error_message).to be_nil
    end

    def policy_block(provider_code, raw: nil, http_status: 403)
      metadata = { "error_type" => "content_policy_violation", "provider_code" => provider_code, "raw" => raw }
      instance_double(HTTParty::Response,
                      success?: http_status < 300, code: http_status,
                      parsed_response: { "error" => {
                        "code" => 403, "message" => "Request blocked by content policy", "metadata" => metadata.compact
                      } })
    end

    context "when Gemini blocks the prompt as PROHIBITED_CONTENT" do
      let(:mock_response) { policy_block("PROHIBITED_CONTENT", raw: prompt_block_raw) }

      it "raises ProhibitedContentError" do
        expect { client.call(prompt) }.to raise_error(described_class::ProhibitedContentError)
      end
    end

    context "when the prompt block arrives in a 200 error body" do
      let(:mock_response) { policy_block("PROHIBITED_CONTENT", raw: prompt_block_raw, http_status: 200) }

      it "raises ProhibitedContentError" do
        expect { client.call(prompt) }.to raise_error(described_class::ProhibitedContentError)
      end
    end

    context "when only Gemini's output was blocked as PROHIBITED_CONTENT" do
      let(:mock_response) do
        output_block_raw = { "candidates" => [{ "finishReason" => "PROHIBITED_CONTENT" }] }.to_json
        policy_block("PROHIBITED_CONTENT", raw: output_block_raw)
      end

      it "raises an ordinary API error, not ProhibitedContentError" do
        expect { client.call(prompt) }
          .to raise_error(RuntimeError, "API Error: 403 - Request blocked by content policy")
      end
    end

    context "when Gemini blocks the prompt for another policy reason" do
      let(:mock_response) { policy_block("SAFETY") }

      it "raises an ordinary API error, not ProhibitedContentError" do
        expect { client.call(prompt) }
          .to raise_error(RuntimeError, "API Error: 403 - Request blocked by content policy")
      end
    end

    context "when a 200 body holds only an error" do
      let(:mock_response) do
        instance_double(HTTParty::Response,
                        success?: true, code: 200,
                        parsed_response: { "error" => { "code" => 502, "message" => "Upstream died" } })
      end

      it "raises the embedded error with its status" do
        expect { client.call(prompt) }.to raise_error(RuntimeError, "API Error: 502 - Upstream died")
      end
    end

    context "when the generation failed partway" do
      let(:mock_response) do
        instance_double(HTTParty::Response,
                        success?: true, code: 200,
                        parsed_response: { "choices" => [{ "finish_reason" => "error",
                                                           "error" => { "message" => "Provider disconnected" },
                                                           "message" => { "content" => "A partial sum" } }] })
      end

      it "raises instead of returning the partial content" do
        expect { client.call(prompt) }
          .to raise_error(RuntimeError, "API Error: generation failed - Provider disconnected")
      end
    end

    context "when only the generated reply was filtered" do
      let(:mock_response) do
        instance_double(HTTParty::Response,
                        success?: true, code: 200,
                        parsed_response: { "choices" => [{ "finish_reason" => "content_filter",
                                                           "native_finish_reason" => "PROHIBITED_CONTENT",
                                                           "message" => { "content" => nil } }] })
      end

      it "does not treat the input as prohibited" do
        expect(client.call(prompt)).to be_nil
      end
    end

    context "with wrapper and affected user/content" do
      let(:user) { create(:user) }
      let(:wrapper) { DummyAiWrapper.new }
      let(:client_with_context) do
        described_class.new(api_key: api_key, model: model, wrapper: wrapper, affected_user: user,
                            affected_content: article)
      end
      let(:article) { create(:article, user: user) }

      before do
        stub_const("DummyAiWrapper", Class.new)
        DummyAiWrapper.const_set(:VERSION, "1.0")
      end

      it "logs AiAudit with provided context" do
        expect { client_with_context.call(prompt) }.to change { AiAudit.count }.by(1)

        audit = AiAudit.last
        expect(audit.wrapper_object_class).to eq("DummyAiWrapper")
        expect(audit.wrapper_object_version).to eq("1.0")
        expect(audit.affected_user).to eq(user)
        expect(audit.affected_content).to eq(article)
      end
    end

    context "when the API returns an error" do
      let(:error_response) do
        instance_double(HTTParty::Response, success?: false,
                                            parsed_response: { "error" => { "message" => "Rate Limit Exceeded" } }, code: 429)
      end

      before do
        allow(described_class).to receive(:post).and_return(error_response)
      end

      it "logs the audit with error details and raises exception" do
        expect { client.call(prompt) }.to raise_error(RuntimeError, "API Error: 429 - Rate Limit Exceeded")
          .and change { AiAudit.count }.by(1)

        audit = AiAudit.last
        expect(audit.status_code).to eq(429)
        expect(audit.error_message).to eq("API Error: 429 - Rate Limit Exceeded")
        expect(audit.latency_ms).to be_a(Integer)
        expect(audit.response_body).to eq(error_response.parsed_response)
      end
    end
  end

  describe "#call with only GEMINI_API_KEY (Google's API directly)" do
    let(:client) { described_class.new(api_key: "gemini-key", model: "gemini-2.5-pro") }
    let(:endpoint) do
      "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent?key=gemini-key"
    end

    before { stub_const("Ai::Base::OPENROUTER", false) }

    def stub_gemini(body, status: 200)
      stub_request(:post, endpoint)
        .to_return(status: status, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    it "posts the prompt to generateContent without a bearer header and returns the text" do
      stub_gemini({ "candidates" => [{ "content" => { "parts" => [{ "text" => "Hi" }] } }],
                    "usageMetadata" => { "promptTokenCount" => 3, "candidatesTokenCount" => 1,
                                         "totalTokenCount" => 4 } })

      expect(client.call("Hello", response_mime_type: "application/json")).to eq("Hi")
      expect(WebMock).to have_requested(:post, endpoint).with { |request|
        JSON.parse(request.body) == { "contents" => [{ "parts" => [{ "text" => "Hello" }] }],
                                      "generationConfig" => { "responseMimeType" => "application/json" } } &&
          !request.headers.key?("Authorization")
      }
      expect(AiAudit.last).to have_attributes(prompt_token_count: 3, candidates_token_count: 1, total_token_count: 4)
    end

    it "raises ProhibitedContentError when Gemini blocks the prompt as PROHIBITED_CONTENT" do
      stub_gemini({ "promptFeedback" => { "blockReason" => "PROHIBITED_CONTENT" } })

      expect { client.call("Hello") }.to raise_error(described_class::ProhibitedContentError)
    end
  end
end
