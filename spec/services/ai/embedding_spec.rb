require "rails_helper"

RSpec.describe Ai::Embedding do
  describe "#call" do
    let(:api_key) { "fake_key" }
    let(:text) { "hello world" }
    let(:service) { described_class.new(api_key: api_key) }
    let(:endpoint) { "https://openrouter.ai/api/v1/embeddings" }

    it "calls the OpenRouter embeddings API and returns embedding values" do
      stub_request(:post, endpoint)
        .with(
          headers: { "Authorization" => "Bearer fake_key" },
          body: hash_including(
            model: "google/gemini-embedding-2",
            input: text,
            dimensions: 768,
          ),
        )
        .to_return(
          status: 200,
          body: { data: [{ embedding: [0.1, 0.2, 0.3] }], usage: { prompt_tokens: 2, total_tokens: 2 } }.to_json,
          headers: { "Content-Type" => "application/json" },
        )

      expect(service.call(text)).to eq([0.1, 0.2, 0.3])
      expect(AiAudit.last.prompt_token_count).to eq(2)
    end

    it "sends no input_type, which OpenRouter would turn into a prompt prefix the stored vectors lack" do
      stub_request(:post, endpoint)
        .with { |request| !JSON.parse(request.body).key?("input_type") }
        .to_return(status: 200, body: { data: [{ embedding: [0.4] }] }.to_json,
                   headers: { "Content-Type" => "application/json" })

      expect(service.call(text, task_type: "RETRIEVAL_QUERY")).to eq([0.4])
    end

    it "raises an error on failure" do
      stub_request(:post, endpoint)
        .to_return(status: 400, body: { error: { message: "Bad Request" } }.to_json,
                   headers: { "Content-Type" => "application/json" })

      expect { service.call(text) }.to raise_error(/API Error: 400 - Bad Request/)
    end

    it "raises when the response has no embedding" do
      stub_request(:post, endpoint)
        .to_return(status: 200, body: { data: [] }.to_json, headers: { "Content-Type" => "application/json" })

      expect { service.call(text) }.to raise_error(/"embedding" key not found/)
    end

    it "forwards an explicit timeout option to HTTParty options" do
      custom_service = described_class.new(api_key: api_key, timeout: 1.2)
      expect(custom_service.instance_variable_get(:@options)[:timeout]).to eq(1.2)
    end
  end

  describe "#call with only GEMINI_API_KEY (Google's API directly)" do
    it "calls embedContent with Gemini's task type and returns embedding values" do
      stub_const("Ai::Base::OPENROUTER", false)
      endpoint = "https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-2:embedContent?key=fake_key"
      stub_request(:post, endpoint)
        .with(body: { model: "models/gemini-embedding-2", content: { parts: [{ text: "hi" }] },
                      outputDimensionality: 768, taskType: "RETRIEVAL_QUERY" }.to_json)
        .to_return(status: 200, body: { embedding: { values: [0.5] } }.to_json,
                   headers: { "Content-Type" => "application/json" })

      service = described_class.new(api_key: "fake_key", model: "gemini-embedding-2")
      expect(service.call("hi", task_type: "RETRIEVAL_QUERY")).to eq([0.5])
    end
  end
end
