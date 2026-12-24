require "rails_helper"

RSpec.describe Ai::GeminiDecision::Client do
  let(:client) { described_class.new(api_key: "openrouter-key", model: "google/gemini-decision-1") }
  let(:endpoint) { "https://openrouter.ai/api/alpha/decisions" }
  let(:questions) do
    {
      is_urgent: Ai::TypeSafe::Questions.noul(
        { question: "Does `message` convey urgency?", focus: "Look for financial impact." },
        yes: "Time-sensitive issue",
        no: { includes: "Routine product inquiry" },
      ),
      severity: Ai::TypeSafe::Questions.score(
        "How severe is `message`?",
        ["Cosmetic", { what: "Degraded", examples: ["slow"] }, "Blocking"],
      ),
      team: Ai::TypeSafe::Questions.choice(
        "Which team handles `message`?",
        { billing: { scope: "Payments" }, technical: nil },
      )
    }
  end
  let(:state) { { message: "Payouts have failed for 3 days." } }
  let(:success_body) do
    {
      answers: {
        is_urgent: { type: "noul", noul: 0.95, confidence: 0.95 },
        severity: {
          type: "score",
          score: 1.5,
          legend: { "0" => "Cosmetic", "1" => '{"what":"Degraded","examples":["slow"]}', "2" => "Blocking" },
          probabilities: { "0" => 0.0, "1" => 0.5, "2" => 0.5 },
          confidence: 0.5
        },
        team: {
          type: "choice",
          choice: "billing",
          probabilities: { billing: 0.88, technical: 0.12 },
          confidence: 0.88
        }
      },
      usage: { input_tokens: 300, output_tokens: 0, cost: 0.0000384 }
    }.to_json
  end

  def stub_success(body = success_body)
    stub_request(:post, endpoint).to_return(status: 200, body: body,
                                            headers: { "Content-Type" => "application/json" })
  end

  it "posts serialized structured state and Decisions-formatted questions with a bearer key",
     :aggregate_failures do
    stub_success

    client.evaluate(state: state, questions: questions)

    expect(
      a_request(:post, endpoint).with do |request|
        body = JSON.parse(request.body)
        request.headers["Authorization"] == "Bearer openrouter-key" &&
          body["model"] == "google/gemini-decision-1" &&
          body["state"] == state.to_json &&
          body["questions"]["is_urgent"] == {
            "type" => "noul",
            "instructions" => {
              question: "Does `message` convey urgency?",
              focus: "Look for financial impact."
            }.to_json,
            "criteria" => {
              "true" => "Time-sensitive issue",
              "false" => { includes: "Routine product inquiry" }.to_json
            }
          } &&
          body["questions"]["team"]["criteria"] == {
            "billing" => { scope: "Payments" }.to_json,
            "technical" => ""
          } &&
          body["questions"]["severity"]["criteria"] == [
            "Cosmetic",
            { what: "Degraded", examples: ["slow"] }.to_json,
            "Blocking",
          ]
      end,
    ).to have_been_made.once
  end

  it "reads a partially refused response, reporting the refused question as unanswered" do
    stub_request(:post, endpoint).to_return(
      status: 200,
      body: { answers: { is_urgent: { type: "noul", noul: 0.9 }, severity: { type: "refusal" } }, usage: {} }.to_json,
      headers: { "Content-Type" => "application/json" },
    )

    result = client.evaluate(state: state, questions: questions)

    expect(result.noul(:is_urgent)).to eq(0.9)
    expect { result.score(:severity) }.to raise_error(Ai::TypeSafe::Result::MissingAnswerError)
  end

  it "raises Error without retrying or tripping the circuit breaker when every question is refused" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    answers = questions.keys.index_with { { type: "refusal" } }
    stub_request(:post, endpoint).to_return(status: 200, body: { answers: answers, usage: {} }.to_json,
                                            headers: { "Content-Type" => "application/json" })

    expect { client.evaluate(state: state, questions: questions) }
      .to raise_error(described_class::Error, /refused every question/)
    expect(a_request(:post, endpoint)).to have_been_made.once
    expect(described_class).not_to be_circuit_open
    expect(AiAudit.last.error_message).to include("refused every question")
  end

  it "normalizes question keys outside [A-Za-z0-9_-]{1,64} on the wire and restores original keys on Result",
     :aggregate_failures do
    long_key = "long_#{'x' * 80}"
    tricky_questions = {
      "tag::javascript" => Ai::TypeSafe::Questions.noul("Is it JavaScript?"),
      "tag::c++" => Ai::TypeSafe::Questions.noul("Is it C++?"),
      "tag::c#" => Ai::TypeSafe::Questions.noul("Is it C#?"),
      "candidate::1049" => Ai::TypeSafe::Questions.noul("Does candidate 1049 match?"),
      long_key => Ai::TypeSafe::Questions.noul("Long key?")
    }

    stub_request(:post, endpoint).to_return do |request|
      sent_keys = JSON.parse(request.body).fetch("questions").keys
      expect(sent_keys.size).to eq(5)
      expect(sent_keys).to all(match(/\A[A-Za-z0-9_-]{1,64}\z/))

      answers = sent_keys.index_with.with_index do |_key, index|
        { "type" => "noul", "noul" => (0.1 * (index + 1)).round(2), "confidence" => 0.9 }
      end
      {
        status: 200,
        body: { answers: answers, usage: { input_tokens: 50, output_tokens: 0 } }.to_json,
        headers: { "Content-Type" => "application/json" }
      }
    end

    result = client.evaluate(state: "Code sample", questions: tricky_questions)

    expect(result.nouls_with_prefix("tag::")).to eq("javascript" => 0.1, "c++" => 0.2, "c#" => 0.3)
    expect(result.noul("candidate::1049")).to eq(0.4)
    expect(result.noul(long_key)).to eq(0.5)
  end

  it "returns typed answers with the configured model name" do
    stub_success

    result = client.evaluate(state: state, questions: questions)

    expect(result.model).to eq("google/gemini-decision-1")
    expect(result.noul(:is_urgent)).to eq(0.95)
    expect(result.choice(:team)).to have_attributes(choice: "billing", confidence: 0.88)
    expect(result.score(:severity)).to have_attributes(score: 1.5, levels: 3, normalized: 0.75)
  end

  it "records an AiAudit with zero output tokens and input token usage" do
    stub_success
    wrapper = Ai::ArticleCheck.allocate

    expect do
      described_class.new(api_key: "openrouter-key", wrapper: wrapper).evaluate(state: state, questions: questions)
    end.to change(AiAudit, :count).by(1)

    audit = AiAudit.last
    expect(audit).to have_attributes(
      ai_model: "google/gemini-decision-2",
      wrapper_object_class: "Ai::ArticleCheck",
      wrapper_object_version: Ai::ArticleCheck::VERSION,
      prompt_token_count: 300,
      candidates_token_count: 0,
      total_token_count: 300,
      status_code: 200,
      error_message: nil,
    )
  end

  it "raises Error without retrying on content policy or validation errors" do
    stub_request(:post, endpoint).to_return(
      status: 403,
      body: { error: { code: 403, message: "Request blocked by content policy",
                       metadata: { error_type: "content_policy_violation" } } }.to_json,
      headers: { "Content-Type" => "application/json" },
    )

    expect { client.evaluate(state: state, questions: questions) }
      .to raise_error(described_class::Error, /403 - Request blocked by content policy/)
    expect(a_request(:post, endpoint)).to have_been_made.once
  end

  it "retries rate-limited and overloaded responses, then succeeds" do
    stub_request(:post, endpoint)
      .to_return(
        { status: 429, body: { error: { message: "Resource exhausted" } }.to_json,
          headers: { "Content-Type" => "application/json" } },
        { status: 503, body: "{}", headers: { "Content-Type" => "application/json" } },
      )
      .then.to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })

    expect(client.evaluate(state: state, questions: questions).noul(:is_urgent)).to eq(0.95)
    expect(a_request(:post, endpoint)).to have_been_made.times(3)
    expect(AiAudit.last(3).map(&:retry_count)).to eq([0, 1, 2])
  end

  it "does not retry when asked to fail fast" do
    stub_request(:post, endpoint).to_return(status: 503, body: "{}", headers: { "Content-Type" => "application/json" })
    fast_client = described_class.new(api_key: "openrouter-key", **described_class::FAIL_FAST)

    expect { fast_client.evaluate(state: state, questions: questions) }.to raise_error(described_class::Error, /503/)
    expect(a_request(:post, endpoint)).to have_been_made.once
  end

  context "with the circuit breaker" do
    let(:fast_client) { described_class.new(api_key: "openrouter-key", **described_class::FAIL_FAST) }

    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    def fail_outage_calls(count)
      count.times do
        fast_client.evaluate(state: state, questions: questions)
      rescue described_class::Error, *described_class::NETWORK_ERRORS
        nil
      end
    end

    it "opens after repeated outage failures without affecting TypeSafe's circuit breaker" do
      stub_request(:post, endpoint)
        .to_return(status: 503, body: "{}", headers: { "Content-Type" => "application/json" })
      fail_outage_calls(described_class::CIRCUIT_FAILURE_THRESHOLD)

      expect(described_class).to be_circuit_open
      expect(Ai::TypeSafe::Client).not_to be_circuit_open
      expect { fast_client.evaluate(state: state, questions: questions) }
        .to raise_error(described_class::CircuitOpenError)
    end
  end

  it "rejects a response without answers" do
    stub_request(:post, endpoint).to_return(status: 200, body: { usage: {} }.to_json,
                                            headers: { "Content-Type" => "application/json" })

    expect { client.evaluate(state: state, questions: questions) }.to raise_error(described_class::Error, /Malformed/)
  end

  it "requires at least one question" do
    expect { client.evaluate(state: state, questions: {}) }.to raise_error(ArgumentError)
  end

  it "sends OpenRouter multimodal image_url state parts when images are provided and omits data from AiAudit",
     :aggregate_failures do
    stub_success
    image_part = { type: "image", data: "ZmFrZWJ5dGVz", mime_type: "image/jpeg", resolution: "low" }

    client.evaluate(state: state, questions: questions, images: [image_part])

    request = a_request(:post, endpoint).with do |req|
      body = JSON.parse(req.body)
      body["state"].is_a?(Array) &&
        body["state"][0] == state.to_json &&
        body["state"][1] == { "type" => "image_url", "image_url" => { "url" => "data:image/jpeg;base64,ZmFrZWJ5dGVz" } }
    end
    expect(request).to have_been_made.once
    expect(AiAudit.last.request_body["state"][1]["image_url"]["url"]).to eq("[omitted]")
  end

  context "with only GEMINI_API_KEY (Google's API directly)" do
    let(:google_endpoint) { "https://generativelanguage.googleapis.com/v1beta/decisions" }

    before { stub_const("Ai::Base::OPENROUTER", false) }

    it "posts input and true/false descriptions with the Google key header" do
      stub_request(:post, google_endpoint)
        .to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })

      client.evaluate(state: state, questions: questions)

      request = a_request(:post, google_endpoint).with do |req|
        body = JSON.parse(req.body)
        req.headers["X-Goog-Api-Key"] == "openrouter-key" && body["input"] == state.to_json &&
          body.dig("questions", "is_urgent", "criteria").keys == %w[true_description false_description]
      end
      expect(request).to have_been_made.once
    end

    it "raises ProhibitedContentError for Google's prohibited_content error" do
      stub_request(:post, google_endpoint)
        .to_return(status: 400, body: { error: { code: "prohibited_content", message: "Blocked" } }.to_json,
                   headers: { "Content-Type" => "application/json" })

      expect { client.evaluate(state: state, questions: questions) }
        .to raise_error(Ai::Base::ProhibitedContentError)
    end

    it "normalizes Google image parts even if type is omitted and omits base64 data from AiAudit",
       :aggregate_failures do
      stub_request(:post, google_endpoint)
        .to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })
      image_part = { data: "ZmFrZWJ5dGVz", mime_type: "image/jpeg", resolution: "low" }

      client.evaluate(state: state, questions: questions, images: [image_part])

      request = a_request(:post, google_endpoint).with do |req|
        body = JSON.parse(req.body)
        body["input"].is_a?(Array) &&
          body["input"][0] == { "type" => "text", "text" => state.to_json } &&
          body["input"][1]["type"] == "image" &&
          body["input"][1]["data"] == "ZmFrZWJ5dGVz"
      end
      expect(request).to have_been_made.once
      expect(AiAudit.last.request_body["input"][1]["type"]).to eq("image")
      expect(AiAudit.last.request_body["input"][1]["data"]).to eq("[omitted]")
    end
  end
end
