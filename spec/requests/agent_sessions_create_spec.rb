require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "AgentSessions#create" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:valid_s3_key) { "agent_sessions/#{user.id}/#{SecureRandom.uuid}.jsonl" }

  before { sign_in user }

  def valid_curated_data
    {
      "messages" => [
        { "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Hello" }] },
        { "index" => 1, "role" => "assistant", "content" => [{ "type" => "text", "text" => "Hi" }] },
      ],
      "metadata" => { "tool_name" => "claude_code", "total_messages" => 2 }
    }
  end

  describe "POST /agent_sessions (curated_data mode)" do
    it "creates a session from curated_data with s3_key" do
      post agent_sessions_path, params: {
        agent_session: {
          title: "My S3 Session",
          tool_name: "claude_code",
          curated_data: valid_curated_data.to_json,
          s3_key: valid_s3_key
        }
      }, as: :json

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["success"]).to be true

      session = AgentSession.last
      expect(session.title).to eq("My S3 Session")
      expect(session.curated_data["messages"].size).to eq(2)
      expect(session.s3_key).to eq(valid_s3_key)
    end

    it "rejects session with invalid or foreign s3_key" do
      post agent_sessions_path, params: {
        agent_session: {
          title: "Attacker S3 Session",
          tool_name: "claude_code",
          curated_data: valid_curated_data.to_json,
          s3_key: "agent_sessions/#{other_user.id}/#{SecureRandom.uuid}.jsonl"
        }
      }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      json = response.parsed_body
      expect(json["error"]).to include("S3 key is invalid or does not belong to this user")
    end

    it "creates a session from curated_data without s3_key" do
      post agent_sessions_path, params: {
        agent_session: {
          title: "No S3 Session",
          tool_name: "claude_code",
          curated_data: valid_curated_data.to_json
        }
      }, as: :json

      expect(response).to have_http_status(:ok)
      session = AgentSession.last
      expect(session.curated_data["messages"].size).to eq(2)
      expect(session.s3_key).to be_nil
    end

    it "runs server-side secret scrubbing on curated_data" do
      data_with_secret = valid_curated_data.deep_dup
      data_with_secret["messages"][0]["content"][0]["text"] = "My key is ghp_abcdefghijklmnopqrstuvwxyz1234567890"

      post agent_sessions_path, params: {
        agent_session: {
          title: "Scrubbed Session",
          tool_name: "claude_code",
          curated_data: data_with_secret.to_json
        }
      }, as: :json

      expect(response).to have_http_status(:ok)
      session = AgentSession.last
      text = session.curated_data["messages"].first["content"].first["text"]
      expect(text).to include("[REDACTED]")
      expect(text).not_to include("ghp_")
    end

    it "preserves client-side redaction counts from already scrubbed uploads" do
      data_with_client_redaction = valid_curated_data.deep_dup
      data_with_client_redaction["messages"][0]["content"][0]["text"] = "My key is [REDACTED]"
      data_with_client_redaction["metadata"]["redactions"] = [{ "name" => "GitHub Token", "count" => 1 }]

      post agent_sessions_path, params: {
        agent_session: {
          title: "Client Scrubbed Session",
          tool_name: "claude_code",
          curated_data: data_with_client_redaction.to_json
        }
      }, as: :json

      expect(response).to have_http_status(:ok)
      session = AgentSession.last
      expect(session.redactions).to eq([{ "name" => "GitHub Token", "count" => 1 }])
      expect(session.total_redactions).to eq(1)
    end

    it "rejects invalid curated_data structure" do
      post agent_sessions_path, params: {
        agent_session: {
          title: "Bad Data",
          tool_name: "claude_code",
          curated_data: { "not_messages" => [] }.to_json
        }
      }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      json = response.parsed_body
      expect(json["error"]).to include("Missing required key: messages")
    end

    it "rejects messages with invalid roles" do
      bad_data = { "messages" => [{ "role" => "system", "content" => [{ "type" => "text", "text" => "x" }] }] }

      post agent_sessions_path, params: {
        agent_session: {
          title: "Bad Roles",
          tool_name: "claude_code",
          curated_data: bad_data.to_json
        }
      }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      json = response.parsed_body
      expect(json["error"]).to include("invalid role")
    end

    it "saves slices when provided" do
      post agent_sessions_path, params: {
        agent_session: {
          title: "Session with Slices",
          tool_name: "claude_code",
          curated_data: valid_curated_data.to_json,
          slices: [{ name: "intro", indices: [0] }].to_json
        }
      }, as: :json

      expect(response).to have_http_status(:ok)
      session = AgentSession.last
      expect(session.slices.size).to eq(1)
      expect(session.slices.first["name"]).to eq("intro")
    end
  end

  describe "POST /agent_sessions/presign" do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }

    before { allow(Rails).to receive(:cache).and_return(cache) }

    context "when S3 is enabled" do
      before do
        allow(AgentSessions::S3Storage).to receive_messages(
          enabled?: true,
          generate_key: "agent_sessions/1/test.jsonl",
          presigned_put_url: "https://s3.example.com/presigned",
        )
      end

      it "returns presigned URL, s3_key and upload headers for the declared size" do
        post presign_agent_sessions_path, params: { content_length: 2048 }, as: :json

        expect(response).to have_http_status(:ok)
        json = response.parsed_body
        expect(json["s3_key"]).to eq("agent_sessions/1/test.jsonl")
        expect(json["presigned_url"]).to eq("https://s3.example.com/presigned")
        expect(json["headers"]).to include("Content-Length" => "2048")
        expect(AgentSessions::S3Storage).to have_received(:presigned_put_url)
          .with("agent_sessions/1/test.jsonl", content_length: 2048)
      end

      it "returns 422 when content_length is missing or too large" do
        post presign_agent_sessions_path, as: :json
        expect(response).to have_http_status(:unprocessable_entity)

        post presign_agent_sessions_path, params: { content_length: AgentSession::MAX_CURATED_DATA_SIZE + 1 }, as: :json
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "returns 429 once the presign limit is reached" do
        allow(Settings::RateLimit).to receive(:agent_session_presign).and_return(1)

        post presign_agent_sessions_path, params: { content_length: 2048 }, as: :json
        expect(response).to have_http_status(:ok)

        post presign_agent_sessions_path, params: { content_length: 2048 }, as: :json
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    context "when S3 is not enabled" do
      before do
        allow(AgentSessions::S3Storage).to receive(:enabled?).and_return(false)
      end

      it "returns 503" do
        post presign_agent_sessions_path, params: { content_length: 2048 }, as: :json
        expect(response).to have_http_status(:service_unavailable)
      end
    end

    it "requires authentication" do
      sign_out user
      post presign_agent_sessions_path, params: { content_length: 2048 }, as: :json
      expect(response.status).to be_in([302, 401])
    end
  end

  describe "GET /agent_sessions/:id/raw_url" do
    let_it_be(:agent_session, refind: true) do
      AgentSession.create!(
        user: user, title: "Test", tool_name: "claude_code",
        curated_data: valid_curated_data,
        s3_key: "agent_sessions/#{user.id}/#{SecureRandom.uuid}.jsonl"
      )
    end

    context "when S3 is enabled" do
      before do
        allow(AgentSessions::S3Storage).to receive_messages(enabled?: true, presigned_get_url: "https://s3.example.com/get")
      end

      it "returns a presigned GET URL" do
        get raw_url_agent_session_path(agent_session), as: :json

        expect(response).to have_http_status(:ok)
        json = response.parsed_body
        expect(json["raw_url"]).to eq("https://s3.example.com/get")
      end
    end

    it "returns 404 when session has no s3_key" do
      session_without_s3 = AgentSession.create!(
        user: user, title: "No S3", tool_name: "claude_code",
        curated_data: valid_curated_data
      )

      get raw_url_agent_session_path(session_without_s3), as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "requires the session owner" do
      sign_in other_user

      expect do
        get raw_url_agent_session_path(agent_session), as: :json
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "PATCH /agent_sessions/:id (curated_data update)" do
    let_it_be(:agent_session, refind: true) do
      AgentSession.create!(
        user: user, title: "Test", tool_name: "claude_code",
        curated_data: valid_curated_data,
        s3_key: "agent_sessions/#{user.id}/#{SecureRandom.uuid}.jsonl"
      )
    end

    it "updates curated_data" do
      new_curated = {
        "messages" => [
          { "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Only this" }] },
        ],
        "metadata" => {}
      }

      patch agent_session_path(agent_session), params: {
        agent_session: { curated_data: new_curated.to_json }
      }, as: :json

      expect(response).to have_http_status(:ok)
      agent_session.reload
      expect(agent_session.curated_data["messages"].size).to eq(1)
    end

    it "preserves per-message redaction counts when updating already scrubbed curated_data" do
      new_curated = {
        "messages" => [
          {
            "index" => 0,
            "role" => "user",
            "content" => [{ "type" => "text", "text" => "My key is [REDACTED]" }],
            "metadata" => { "redactions" => [{ "pattern_name" => "GitHub Token", "match_count" => 1 }] }
          },
        ],
        "metadata" => { "total_messages" => 2, "curated_indices" => [0] }
      }

      patch agent_session_path(agent_session), params: {
        agent_session: { curated_data: new_curated.to_json }
      }, as: :json

      expect(response).to have_http_status(:ok)
      agent_session.reload
      expect(agent_session.redactions).to eq([{ "name" => "GitHub Token", "count" => 1 }])
      expect(agent_session.total_redactions).to eq(1)
    end
  end

  describe "GET /agent_sessions/:id/edit (parser layout rendering)" do
    let(:layout_messages) do
      [{ "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Hello" }] }]
    end

    context "with an attached parser layout" do
      let(:agent_session) do
        AgentSession.create!(
          user: user, title: "Layout Session", tool_name: "gemini_cli",
          curated_data: {
            "messages" => layout_messages,
            "metadata" => { "tool_name" => "gemini_cli", "parser_layout" => "attached-responses-v1" }
          },
          s3_key: valid_s3_key
        )
      end

      it "renders an attached parser layout as valid JavaScript" do
        get edit_agent_session_path(agent_session)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("&quot;attached-responses-v1&quot;")
        expect(response.body).to include('parserLayout: "attached-responses-v1"')
        expect(response.body).to include('legacyLayout: false')
      end
    end

    context "with saved messages but no parser layout" do
      let(:agent_session) do
        AgentSession.create!(
          user: user, title: "Layout Session", tool_name: "gemini_cli",
          curated_data: {
            "messages" => layout_messages,
            "metadata" => { "tool_name" => "gemini_cli" }
          },
          s3_key: valid_s3_key
        )
      end

      it "uses legacy layout" do
        get edit_agent_session_path(agent_session)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('legacyLayout: true')
        expect(response.body).to include('parserLayout: null')
      end
    end

    context "with nil metadata" do
      let(:agent_session) do
        AgentSession.create!(
          user: user, title: "Layout Session", tool_name: "gemini_cli",
          curated_data: { "messages" => layout_messages, "metadata" => nil },
          s3_key: valid_s3_key
        )
      end

      it "renders" do
        get edit_agent_session_path(agent_session)

        expect(response).to have_http_status(:ok)
      end
    end

    context "with slices but no saved messages" do
      let(:agent_session) do
        AgentSession.create!(
          user: user, title: "Layout Session", tool_name: "gemini_cli",
          curated_data: {}, slices: [{ "name" => "summary", "indices" => [1] }],
          s3_key: valid_s3_key
        )
      end

      it "does not switch a slices-only draft to legacy layout" do
        get edit_agent_session_path(agent_session)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('legacyLayout: false')
      end
    end

    context "with an uncurated draft" do
      let(:agent_session) do
        AgentSession.create!(
          user: user, title: "Layout Session", tool_name: "gemini_cli",
          curated_data: {}, s3_key: valid_s3_key
        )
      end

      it "does not force legacy layout" do
        get edit_agent_session_path(agent_session)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('legacyLayout: false')
      end
    end
  end
end
