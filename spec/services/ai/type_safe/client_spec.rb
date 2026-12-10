require "rails_helper"

RSpec.describe Ai::TypeSafe::Client do
  let(:client) { described_class.new(api_key: "or-key", model: "~typesafe/jev-latest") }
  let(:endpoint) { "https://openrouter.ai/api/alpha/decisions" }
  let(:questions) do
    {
      is_urgent: Ai::TypeSafe::Questions.noul("Does `message` convey urgency?"),
      severity: Ai::TypeSafe::Questions.score("How severe is `message`?", %w[Cosmetic Degraded Blocking]),
      team: Ai::TypeSafe::Questions.choice("Which team handles `message`?", { billing: "Payments", technical: nil })
    }
  end
  let(:state) { { message: "Payouts have failed for 3 days." } }
  let(:success_body) do
    {
      model: "typesafe/jev-1.14-20261014",
      answers: {
        is_urgent: { type: "noul", noul: 0.95 },
        severity: { type: "score", score: 1.5, legend: { "0" => "Cosmetic", "1" => "Degraded", "2" => "Blocking" },
                    probabilities: { "0" => 0.0, "1" => 0.5, "2" => 0.5 }, confidence: 0.5 },
        team: { type: "choice", choice: "billing", probabilities: { billing: 0.88, technical: 0.12 }, confidence: 0.81 }
      },
      usage: { input_tokens: 300, output_tokens: 20 }
    }.to_json
  end

  def stub_success
    stub_request(:post, endpoint).to_return(status: 200, body: success_body,
                                            headers: { "Content-Type" => "application/json" })
  end

  it "posts the model, state and typed questions with bearer auth" do
    stub_success

    client.evaluate(state: state, questions: questions)

    expect(
      a_request(:post, endpoint).with do |request|
        body = JSON.parse(request.body)
        request.headers["Authorization"] == "Bearer or-key" &&
          body["model"] == "~typesafe/jev-latest" &&
          body["state"] == { "message" => "Payouts have failed for 3 days." } &&
          body["questions"]["is_urgent"] == { "type" => "noul", "instructions" => "Does `message` convey urgency?" } &&
          body["questions"]["team"]["criteria"] == { "billing" => "Payments", "technical" => nil } &&
          body["questions"]["severity"]["criteria"] == %w[Cosmetic Degraded Blocking]
      end,
    ).to have_been_made.once
  end

  it "returns typed answers" do
    stub_success

    result = client.evaluate(state: state, questions: questions)

    expect(result.model).to eq("typesafe/jev-1.14-20261014")
    expect(result.noul(:is_urgent)).to eq(0.95)
    expect(result.choice(:team)).to have_attributes(choice: "billing", confidence: 0.81)
    expect(result.score(:severity)).to have_attributes(score: 1.5, levels: 3, normalized: 0.75)
  end

  it "records an AiAudit with the versioned model and token usage" do
    stub_success
    wrapper = Ai::ArticleCheck.allocate

    expect do
      described_class.new(api_key: "or-key", wrapper: wrapper).evaluate(state: state, questions: questions)
    end.to change(AiAudit, :count).by(1)

    audit = AiAudit.last
    expect(audit).to have_attributes(ai_model: "typesafe/jev-1.14-20261014", wrapper_object_class: "Ai::ArticleCheck",
                                     prompt_token_count: 300, candidates_token_count: 20, total_token_count: 320,
                                     status_code: 200, error_message: nil)
    expect(audit.request_body["questions"].keys).to match_array(%w[is_urgent severity team])
  end

  it "retries rate-limited and overloaded responses, then succeeds" do
    stub_request(:post, endpoint)
      .to_return(
        { status: 429, body: { error: { message: "slow down" } }.to_json,
          headers: { "Content-Type" => "application/json" } },
        { status: 529, body: "{}", headers: { "Content-Type" => "application/json" } },
      )
      .then.to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })

    expect(client.evaluate(state: state, questions: questions).noul(:is_urgent)).to eq(0.95)
    expect(a_request(:post, endpoint)).to have_been_made.times(3)
    expect(AiAudit.last(3).map(&:retry_count)).to eq([0, 1, 2])
  end

  it "raises without retrying on a validation error" do
    stub_request(:post, endpoint).to_return(status: 400, body: { error: { message: "bad question" } }.to_json,
                                            headers: { "Content-Type" => "application/json" })

    expect { client.evaluate(state: state, questions: questions) }
      .to raise_error(described_class::Error, /400 - bad question/)
    expect(a_request(:post, endpoint)).to have_been_made.once
    expect(AiAudit.last.error_message).to include("bad question")
  end

  it "gives up after the maximum number of retries" do
    stub_request(:post, endpoint).to_return(status: 529, body: "{}", headers: { "Content-Type" => "application/json" })

    expect { client.evaluate(state: state, questions: questions) }.to raise_error(described_class::Error, /529/)
    expect(a_request(:post, endpoint)).to have_been_made.times(described_class::MAX_RETRIES + 1)
  end

  it "does not retry when asked to fail fast" do
    stub_request(:post, endpoint).to_return(status: 529, body: "{}", headers: { "Content-Type" => "application/json" })
    fast_client = described_class.new(api_key: "or-key", **described_class::FAIL_FAST)

    expect { fast_client.evaluate(state: state, questions: questions) }.to raise_error(described_class::Error, /529/)
    expect(a_request(:post, endpoint)).to have_been_made.once
  end

  it "passes the per-request timeout to HTTParty" do
    allow(described_class).to receive(:post).and_raise(Net::ReadTimeout)

    expect do
      described_class.new(api_key: "or-key", timeout: 5, max_retries: 0).evaluate(state: state, questions: questions)
    end.to raise_error(Net::ReadTimeout)
    expect(described_class).to have_received(:post).with(described_class::API_URL, hash_including(timeout: 5)).once
  end

  context "with the circuit breaker" do
    let(:fast_client) { described_class.new(api_key: "or-key", **described_class::FAIL_FAST) }

    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    def fail_outage_calls(count)
      count.times do
        fast_client.evaluate(state: state, questions: questions)
      rescue described_class::Error, *described_class::NETWORK_ERRORS
        nil
      end
    end

    it "opens after repeated outage failures and then skips calls without a request" do
      stub_request(:post, endpoint)
        .to_return(status: 503, body: "{}", headers: { "Content-Type" => "application/json" })
      fail_outage_calls(described_class::CIRCUIT_FAILURE_THRESHOLD)

      expect(described_class).to be_circuit_open
      expect { fast_client.evaluate(state: state, questions: questions) }
        .to raise_error(described_class::CircuitOpenError)
      expect(a_request(:post, endpoint)).to have_been_made.times(described_class::CIRCUIT_FAILURE_THRESHOLD)
    end

    it "counts timeouts as outage failures" do
      stub_request(:post, endpoint).to_timeout
      fail_outage_calls(described_class::CIRCUIT_FAILURE_THRESHOLD)

      expect(described_class).to be_circuit_open
    end

    it "stops retrying once the circuit opens mid-call" do
      stub_request(:post, endpoint)
        .to_return(status: 529, body: "{}", headers: { "Content-Type" => "application/json" })
      fail_outage_calls(described_class::CIRCUIT_FAILURE_THRESHOLD - 1)

      expect { client.evaluate(state: state, questions: questions) }.to raise_error(described_class::Error, /529/)
      expect(a_request(:post, endpoint)).to have_been_made.times(described_class::CIRCUIT_FAILURE_THRESHOLD)
    end

    it "does not open on validation errors" do
      stub_request(:post, endpoint).to_return(status: 400, body: { error: { message: "bad question" } }.to_json,
                                              headers: { "Content-Type" => "application/json" })
      fail_outage_calls(described_class::CIRCUIT_FAILURE_THRESHOLD)

      expect(described_class).not_to be_circuit_open
    end

    it "closes again after the cooldown" do
      stub_request(:post, endpoint)
        .to_return(status: 503, body: "{}", headers: { "Content-Type" => "application/json" })
      fail_outage_calls(described_class::CIRCUIT_FAILURE_THRESHOLD)

      Timecop.travel(described_class::CIRCUIT_COOLDOWN.from_now + 1.second)

      expect(described_class).not_to be_circuit_open
    end
  end

  it "reads a refused question as a missing answer and keeps the others" do
    answers = { "is_urgent" => { "type" => "noul", "noul" => 0.95 }, "team" => { "type" => "refusal" } }
    body = JSON.parse(success_body).merge("answers" => answers)
    stub_request(:post, endpoint).to_return(status: 200, body: body.to_json,
                                            headers: { "Content-Type" => "application/json" })

    result = client.evaluate(state: state, questions: questions)

    expect(result.noul(:is_urgent)).to eq(0.95)
    expect { result.choice(:team) }.to raise_error(Ai::TypeSafe::Result::MissingAnswerError)
  end

  it "raises without retrying when every question is refused" do
    body = { model: "typesafe/jev-1.14-20261014", answers: { is_urgent: { type: "refusal" } } }.to_json
    stub_request(:post, endpoint).to_return(status: 200, body: body, headers: { "Content-Type" => "application/json" })

    expect { client.evaluate(state: state, questions: questions) }
      .to raise_error(described_class::Error, /refused every question/)
    expect(a_request(:post, endpoint)).to have_been_made.once
  end

  it "rejects a response without answers" do
    stub_request(:post, endpoint).to_return(status: 200, body: { model: "typesafe/jev-1.14-20261014" }.to_json,
                                            headers: { "Content-Type" => "application/json" })

    expect { client.evaluate(state: state, questions: questions) }.to raise_error(described_class::Error, /Malformed/)
  end

  it "requires at least one question" do
    expect { client.evaluate(state: state, questions: {}) }.to raise_error(ArgumentError)
  end
end
