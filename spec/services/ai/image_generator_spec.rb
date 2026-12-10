require "rails_helper"

RSpec.describe Ai::ImageGenerator do
  let(:prompt) { "A photorealistic cat eating a banana" }
  let(:api_key) { "test_api_key" }
  let(:endpoint) { "https://openrouter.ai/api/v1/images" }
  let(:json_headers) { { "Content-Type" => "application/json" } }
  let(:mock_image_data) { Base64.strict_encode64("fake_image_data") }
  let(:mock_api_response) do
    {
      "created" => 1_748_372_400,
      "data" => [{ "b64_json" => mock_image_data, "media_type" => "image/png" }],
      "usage" => { "prompt_tokens" => 0, "completion_tokens" => 1290, "total_tokens" => 1290, "cost" => 0.04 }
    }
  end
  let(:uploaded_url) { "https://example.com/uploads/generated_image.png" }

  # Keep expectations independent of OPENROUTER_IMAGE_MODEL / OPENROUTER_IMAGE_FALLBACK_MODEL overrides.
  before do
    stub_const("#{described_class}::IMAGE_MODEL", "google/gemini-nano-banana-2.1")
    stub_const("#{described_class}::IMAGE_FALLBACK_MODEL", "google/gemini-3.1-flash-lite-image")
  end

  def stub_uploader
    uploader = instance_double(ArticleImageUploader, url: uploaded_url)
    allow(ArticleImageUploader).to receive(:new).and_return(uploader)
    allow(uploader).to receive(:store!)
    uploader
  end

  def policy_error(error_type)
    { error: { code: 403, message: "Request blocked", metadata: { error_type: error_type } } }.to_json
  end

  describe "#initialize" do
    it "initializes with a prompt" do
      generator = described_class.new(prompt)
      expect(generator).to be_a(described_class)
    end

    it "raises error with blank prompt" do
      expect { described_class.new("") }.to raise_error(ArgumentError, "Prompt cannot be blank")
      expect { described_class.new(nil) }.to raise_error(ArgumentError, "Prompt cannot be blank")
    end

    it "accepts optional input images" do
      generator = described_class.new(prompt, input_images: ["/path/to/image.jpg"])
      expect(generator).to be_a(described_class)
    end

    it "raises error with invalid aspect ratio" do
      expect do
        described_class.new(prompt, aspect_ratio: "99:1")
      end.to raise_error(ArgumentError, /Invalid aspect ratio/)
    end

    it "accepts valid aspect ratios" do
      valid_ratios = ["1:1", "2:3", "3:2", "3:4", "4:3", "4:5", "5:4", "9:16", "16:9", "21:9"]
      valid_ratios.each do |ratio|
        expect { described_class.new(prompt, aspect_ratio: ratio) }.not_to raise_error
      end
    end
  end

  describe "#generate" do
    let(:generator) { described_class.new(prompt, api_key: api_key) }

    before do
      allow(Rails.logger).to receive(:info)
      allow(Rails.logger).to receive(:warn)
      allow(Rails.logger).to receive(:error)
    end

    context "when generation succeeds" do
      before do
        stub_request(:post, endpoint).to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)
        stub_uploader
      end

      it "generates and returns an image URL" do
        result = generator.generate

        expect(result).to be_a(Ai::ImageGenerator::GenerationResult)
        expect(result.url).to eq(uploaded_url)
      end

      it "posts the prompt to OpenRouter's Images API with the primary model and a bearer key" do
        generator.generate

        expect(WebMock).to have_requested(:post, endpoint)
          .with(headers: { "Authorization" => "Bearer #{api_key}" },
                body: { model: "google/gemini-nano-banana-2.1", prompt: prompt }.to_json)
      end

      it "records token usage in the audit log" do
        expect { generator.generate }.to change(AiAudit, :count).by(1)
        expect(AiAudit.last).to have_attributes(ai_model: "google/gemini-nano-banana-2.1",
                                                candidates_token_count: 1290, total_token_count: 1290)
      end

      it "logs the generation process" do
        generator.generate

        expect(Rails.logger).to have_received(:info).with("==== Starting Image Generation ====")
        expect(Rails.logger).to have_received(:info).with(/Prompt:/)
        expect(Rails.logger).to have_received(:info).with("✓ Image generated successfully: #{uploaded_url}")
      end
    end

    context "when API call fails" do
      before do
        stub_request(:post, endpoint)
          .to_return(status: 500, body: { error: { message: "Internal Server Error" } }.to_json)
      end

      it "returns nil and logs the error" do
        expect(generator.generate).to be_nil
        expect(Rails.logger).to have_received(:error).with(/Image generation failed/).at_least(:once)
      end
    end

    context "when the API returns no image data" do
      before do
        stub_request(:post, endpoint).to_return(status: 200, body: { "data" => [] }.to_json, headers: json_headers)
      end

      it "returns nil and logs it" do
        expect(generator.generate).to be_nil
        expect(Rails.logger).to have_received(:error).with("No image data in the API response").at_least(:once)
        expect(Rails.logger).to have_received(:warn).with("No image data in response")
      end
    end

    context "when image upload fails" do
      before do
        stub_request(:post, endpoint).to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)
        uploader = instance_double(ArticleImageUploader)
        allow(ArticleImageUploader).to receive(:new).and_return(uploader)
        allow(uploader).to receive(:store!).and_raise(StandardError, "Upload failed")
      end

      it "returns nil and reports an error" do
        expect(generator.generate).to be_nil
        expect(generator.failure_reason).to eq(:error)
        expect(Rails.logger).to have_received(:error).with(/Failed to upload image/).at_least(:once)
      end
    end
  end

  describe "#generate with input images and an aspect ratio" do
    let(:input_image_path) { Rails.root.join("spec/fixtures/files/test_image.jpg").to_s }
    let(:generator) do
      described_class.new(prompt, input_images: [input_image_path], aspect_ratio: "16:9", api_key: api_key)
    end

    before do
      allow(Rails.logger).to receive(:info)
      FileUtils.mkdir_p(File.dirname(input_image_path))
      File.write(input_image_path, "fake_image_content") unless File.exist?(input_image_path)
      stub_request(:post, endpoint).to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)
      stub_uploader
    end

    it "sends the aspect ratio and each input image as a data-URL reference" do
      generator.generate

      image_url = "data:image/jpeg;base64,#{Base64.strict_encode64(File.read(input_image_path))}"
      expect(WebMock).to(have_requested(:post, endpoint).with do |request|
        body = JSON.parse(request.body)
        body["aspect_ratio"] == "16:9" &&
          body["input_references"] == [{ "type" => "image_url", "image_url" => { "url" => image_url } }]
      end)
    end

    it "logs the number of input images and the aspect ratio" do
      generator.generate
      expect(Rails.logger).to have_received(:info).with("Input images: 1")
      expect(Rails.logger).to have_received(:info).with("Aspect ratio: 16:9")
    end
  end

  describe "fallback and refusal behavior" do
    let(:generator) { described_class.new(prompt, aspect_ratio: "16:9", api_key: api_key) }
    let(:primary) { { body: hash_including("model" => "google/gemini-nano-banana-2.1") } }
    let(:fallback) { { body: hash_including("model" => "google/gemini-3.1-flash-lite-image") } }
    let(:no_image) { { "data" => [] }.to_json }

    before do
      allow(Rails.logger).to receive(:info)
      allow(Rails.logger).to receive(:warn)
      allow(Rails.logger).to receive(:error)
      stub_uploader
    end

    it "retries on the fallback model when the primary model returns no image" do
      stub_request(:post, endpoint).with(primary).to_return(status: 200, body: no_image, headers: json_headers)
      stub_request(:post, endpoint).with(fallback)
        .to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)

      result = generator.generate

      expect(result.url).to eq(uploaded_url)
      expect(generator.failure_reason).to be_nil
      expect(WebMock).to have_requested(:post, endpoint).with(fallback).once
    end

    it "retries on the fallback model after a 429" do
      stub_request(:post, endpoint).with(primary)
        .to_return(status: 429, body: { error: { message: "Rate limited" } }.to_json, headers: json_headers)
      stub_request(:post, endpoint).with(fallback)
        .to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)

      expect(generator.generate.url).to eq(uploaded_url)
    end

    it "records each attempt's model and retry count in the audit log" do
      stub_request(:post, endpoint).with(primary).to_return(status: 200, body: no_image, headers: json_headers)
      stub_request(:post, endpoint).with(fallback)
        .to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)

      expect { generator.generate }.to change(AiAudit, :count).by(2)
      expect(AiAudit.order(:id).last(2).map { |audit| [audit.ai_model, audit.retry_count] })
        .to eq([["google/gemini-nano-banana-2.1", 0], ["google/gemini-3.1-flash-lite-image", 1]])
    end

    it "reports a transient failure when the fallback model also returns no image" do
      stub_request(:post, endpoint).to_return(status: 200, body: no_image, headers: json_headers)

      expect(generator.generate).to be_nil
      expect(generator.failure_reason).to eq(:transient)
    end

    %w[content_policy_violation refusal].each do |error_type|
      it "does not retry when OpenRouter reports a #{error_type}" do
        stub_request(:post, endpoint).with(primary)
          .to_return(status: 403, body: policy_error(error_type), headers: json_headers)
        stub_request(:post, endpoint).with(fallback)

        expect(generator.generate).to be_nil
        expect(generator.failure_reason).to eq(:refused)
        expect(WebMock).not_to have_requested(:post, endpoint).with(fallback)
      end
    end

    it "treats a refusal in a 200 error body as refused, without retrying" do
      stub_request(:post, endpoint).with(primary)
        .to_return(status: 200, body: policy_error("content_policy_violation"), headers: json_headers)
      stub_request(:post, endpoint).with(fallback)

      expect(generator.generate).to be_nil
      expect(generator.failure_reason).to eq(:refused)
      expect(WebMock).not_to have_requested(:post, endpoint).with(fallback)
      expect(AiAudit.last.error_message).to eq("API Error: 403 - Request blocked")
    end

    it "retries on the fallback model after a retryable error in a 200 body" do
      stub_request(:post, endpoint).with(primary)
        .to_return(status: 200, body: { error: { code: 503, message: "Overloaded" } }.to_json, headers: json_headers)
      stub_request(:post, endpoint).with(fallback)
        .to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)

      expect(generator.generate.url).to eq(uploaded_url)
    end

    it "does not retry a non-retryable API error" do
      stub_request(:post, endpoint).with(primary)
        .to_return(status: 400, body: { error: { message: "Invalid argument" } }.to_json, headers: json_headers)
      stub_request(:post, endpoint).with(fallback)

      expect(generator.generate).to be_nil
      expect(generator.failure_reason).to eq(:error)
      expect(WebMock).not_to have_requested(:post, endpoint).with(fallback)
    end

    it "does not retry when no fallback model is configured" do
      stub_const("#{described_class}::IMAGE_FALLBACK_MODEL", "")
      stub_request(:post, endpoint).to_return(status: 200, body: no_image, headers: json_headers)

      expect(generator.generate).to be_nil
      expect(generator.failure_reason).to eq(:transient)
      expect(WebMock).to have_requested(:post, endpoint).once
    end

    it "names the uploaded file after the returned image type" do
      jpeg = { "data" => [{ "b64_json" => Base64.strict_encode64("jpeg"), "media_type" => "image/jpeg" }] }
      stub_request(:post, endpoint).to_return(status: 200, body: jpeg.to_json, headers: json_headers)
      allow(Tempfile).to receive(:new).and_call_original

      generator.generate

      expect(Tempfile).to have_received(:new).with(["ai_generated", ".jpg"])
    end
  end

  describe "MIME type detection" do
    let(:generator) { described_class.new(prompt, api_key: api_key) }

    it "detects MIME types from the extension, defaulting to jpeg" do
      expect(generator.send(:detect_mime_type, "image.jpg")).to eq("image/jpeg")
      expect(generator.send(:detect_mime_type, "image.jpeg")).to eq("image/jpeg")
      expect(generator.send(:detect_mime_type, "image.png")).to eq("image/png")
      expect(generator.send(:detect_mime_type, "image.gif")).to eq("image/gif")
      expect(generator.send(:detect_mime_type, "image.webp")).to eq("image/webp")
      expect(generator.send(:detect_mime_type, "image.bmp")).to eq("image/jpeg")
    end
  end

  describe "temporary file cleanup" do
    let(:generator) { described_class.new(prompt, api_key: api_key) }

    before do
      allow(Rails.logger).to receive(:info)
      allow(Rails.logger).to receive(:debug)
      allow(Rails.logger).to receive(:warn)
      allow(Rails.logger).to receive(:error)
      stub_request(:post, endpoint).to_return(status: 200, body: mock_api_response.to_json, headers: json_headers)
    end

    def captured_tempfile_path
      temp_file_path = nil
      allow(Tempfile).to receive(:new).and_wrap_original do |method, *args|
        tempfile = method.call(*args)
        temp_file_path = tempfile.path
        tempfile
      end
      generator.generate
      temp_file_path
    end

    it "cleans up temporary files after successful upload" do
      stub_uploader
      path = captured_tempfile_path

      expect(path).not_to be_nil
      expect(File.exist?(path)).to be false
    end

    it "still cleans up temporary files when upload fails" do
      uploader = instance_double(ArticleImageUploader)
      allow(ArticleImageUploader).to receive(:new).and_return(uploader)
      allow(uploader).to receive(:store!).and_raise(StandardError, "Upload failed")
      path = captured_tempfile_path

      expect(path).not_to be_nil
      expect(File.exist?(path)).to be false
    end
  end

  describe "with only GEMINI_API_KEY (Google's API directly)" do
    let(:generator) { described_class.new(prompt, aspect_ratio: "16:9", api_key: api_key) }
    let(:google) { "https://generativelanguage.googleapis.com/v1beta/models" }
    let(:primary_endpoint) { "#{google}/gemini-nano-banana-2.1:generateContent?key=#{api_key}" }
    let(:fallback_endpoint) { "#{google}/gemini-3.1-flash-lite-image:generateContent?key=#{api_key}" }

    before do
      stub_const("Ai::Base::OPENROUTER", false)
      stub_const("#{described_class}::IMAGE_MODEL", "gemini-nano-banana-2.1")
      stub_const("#{described_class}::IMAGE_FALLBACK_MODEL", "gemini-3.1-flash-lite-image")
      allow(Rails.logger).to receive(:info)
      allow(Rails.logger).to receive(:warn)
      allow(Rails.logger).to receive(:error)
      stub_uploader
    end

    it "requests an image-only reply with minimal thinking and skips thought images" do
      parts = [{ inlineData: { mimeType: "image/png", data: "draft" }, thought: true },
               { inlineData: { mimeType: "image/jpeg", data: mock_image_data } }]
      stub_request(:post, primary_endpoint)
        .with(body: { contents: [{ parts: [{ text: prompt }] }],
                      generationConfig: { responseModalities: ["Image"], imageConfig: { aspectRatio: "16:9" },
                                          thinkingConfig: { thinkingLevel: "minimal" } } }.to_json)
        .to_return(status: 200, body: { candidates: [{ content: { parts: parts } }] }.to_json, headers: json_headers)

      expect(generator.generate.url).to eq(uploaded_url)
    end

    it "does not retry when Gemini refuses the prompt" do
      stub_request(:post, primary_endpoint)
        .to_return(status: 200, body: { candidates: [{ finishReason: "IMAGE_SAFETY" }] }.to_json,
                   headers: json_headers)

      expect(generator.generate).to be_nil
      expect(generator.failure_reason).to eq(:refused)
      expect(WebMock).not_to have_requested(:post, fallback_endpoint)
    end
  end
end
