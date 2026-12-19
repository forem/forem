require "rails_helper"

RSpec.describe AiChatsController do
  include Devise::Test::ControllerHelpers

  let(:user) { create(:user) }

  before do
    sign_in user
  end

  describe "GET #index" do
    context "when AI_AVAILABLE is true" do
      before do
        stub_const("AI_AVAILABLE", true)
      end

      it "returns a success response" do
        get :index
        expect(response).to be_successful
      end
    end

    context "when AI_AVAILABLE is false" do
      before do
        stub_const("AI_AVAILABLE", false)
      end

      it "redirects to root path" do
        get :index
        expect(response).to redirect_to(root_path)
      end
    end

    context "when user is not logged in" do
      before do
        sign_out user
      end

      it "redirects to sign in" do
        get :index
        expect(response).to have_http_status(:found) # Redirect to auth
      end
    end
  end

  describe "POST #create" do
    let(:chat_service) { instance_double(Ai::ChatService) }

    before do
      allow(Ai::ChatService).to receive(:new).and_return(chat_service)
    end

    context "when AI_AVAILABLE is true" do
      before do
        stub_const("AI_AVAILABLE", true)
      end

      it "returns success with AI message" do
        allow(chat_service).to receive(:generate_response).and_return({
                                                                        response: "AI Reply",
                                                                        history: [{ role: "user", text: "hi" },
                                                                                  { role: "assistant",
                                                                                    text: "AI Reply" }]
                                                                      })

        post :create, params: { message: "hi" }, format: :json

        expect(response).to be_successful
        json = response.parsed_body
        expect(json["message"]).to eq("<p>AI Reply</p>\n")
        expect(json["history"]).to be_an(Array)
      end

      it "routes editor context requests to Ai::EditorHelperService with article_state" do
        editor_service = instance_double(Ai::EditorHelperService)
        allow(Ai::EditorHelperService).to receive(:new).and_return(editor_service)
        reply_payload = {
          response: "Remove the hyphen in `react-native`.",
          history: [
            { role: "user", text: "What is wrong with my tags?" },
            { role: "assistant", text: "Remove the hyphen in `react-native`." },
          ]
        }
        allow(editor_service)
          .to receive(:generate_response)
          .with("What is wrong with my tags?")
          .and_return(reply_payload)

        post :create, params: {
          message: "What is wrong with my tags?",
          chat_context: "editor",
          article_state: { title: "My Draft", tags: "react-native", body: "## Hello" }
        }, format: :json

        expect(response).to be_successful
        json = response.parsed_body
        expect(json["message"]).to include("<code>react-native</code>")
        expect(Ai::EditorHelperService).to have_received(:new).with(
          user,
          history: [],
          article_state: hash_including("title" => "My Draft", "tags" => "react-native"),
        )
      end

      it "strips markdown images so the browser cannot auto-load a URL carrying chat content" do
        allow(chat_service).to receive(:generate_response).and_return({
                                                                        response: "![x](https://attacker.example/c.png?d=MARKER123)",
                                                                        history: []
                                                                      })

        post :create, params: { message: "Summarize this draft" }, format: :json

        message = response.parsed_body["message"]
        expect(message).not_to include("<img")
        expect(message).not_to include("attacker.example")
        expect(message).not_to include("MARKER123")
      end

      it "strips raw HTML resource-loading tags and src attributes from editor responses" do
        editor_service = instance_double(Ai::EditorHelperService)
        allow(Ai::EditorHelperService).to receive(:new).and_return(editor_service)
        allow(editor_service).to receive(:generate_response).and_return({
                                                                          response: <<~HTML,
                                                                            Summary
                                                                            <img src="https://attacker.example/a.png?d=MARKER123">
                                                                            <picture><source srcset="https://attacker.example/b.png?d=MARKER123"></picture>
                                                                            <video poster="https://attacker.example/c.png?d=MARKER123"></video>
                                                                            <span src="https://attacker.example/d.png?d=MARKER123">ok</span>
                                                                          HTML
                                                                          history: []
                                                                        })

        post :create, params: {
          message: "Please summarize this draft in one sentence.",
          chat_context: "editor",
          article_state: { title: "Draft", body: "The draft marker is MARKER123" }
        }, format: :json

        message = response.parsed_body["message"]
        expect(message).to include("Summary")
        expect(message).not_to match(/<(img|picture|source|video)\b/)
        expect(message).not_to match(/\b(src|srcset|poster)=/)
        expect(message).not_to include("attacker.example")
      end

      it "keeps clickable links in AI responses" do
        allow(chat_service).to receive(:generate_response).and_return({
                                                                        response: "See [the guide](https://dev.to/guide).",
                                                                        history: []
                                                                      })

        post :create, params: { message: "hi" }, format: :json

        expect(response.parsed_body["message"]).to include('<a href="https://dev.to/guide">the guide</a>')
      end

      it "returns error if message is blank" do
        post :create, params: { message: "" }, format: :json
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    context "when AI_AVAILABLE is false" do
      before do
        stub_const("AI_AVAILABLE", false)
      end

      it "returns forbidden for JSON requests" do
        post :create, params: { message: "hi" }, format: :json
        expect(response).to have_http_status(:forbidden)
      end
    end
  end
end
