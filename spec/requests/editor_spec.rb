require "rails_helper"

RSpec.describe "Editor" do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

  describe "composer navigation" do
    before { sign_in user }

    it "does not store editor HTML at the edge or in the browser", :aggregate_failures do
      [new_path, "/locale/fr/new/css", "/#{user.username}/#{article.slug}/edit"].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["X-Accel-Expires"]).to be_nil
        editor = Nokogiri::HTML(response.body).at_css("main.article-editor[data-no-instant]")
        expect(editor["data-editor-viewer-id"]).to eq(user.id.to_s)
      end
    end

    it "tells an old InstantClick shell to navigate on click without prefetching a draft", :aggregate_failures do
      ["/new?i=i", "/new/css?prefill=body&i=abc12345", "/#{user.username}/#{article.slug}/edit?i=i"].each do |path|
        get path, headers: { "Sec-Fetch-Dest" => "empty" }
        expect(response).to have_http_status(:no_content)
        expect(response.body).to be_empty
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
      end
    end

    it "still serves an ordinary request without the InstantClick parameter" do
      get new_path, headers: { "Sec-Fetch-Dest" => "empty" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("data-editor-labels")
    end

    it "does not need fetch metadata to recognize an old internal request" do
      get "/new?i=abcd1234", headers: { "Accept" => "*/*" }
      expect(response).to have_http_status(:no_content)
      expect(response.body).to be_empty
    end

    it "handles an older browser opening an internal link as a document" do
      get "/new?i=i&prefill=hello", headers: { "Accept" => "text/html,application/xhtml+xml" }
      expect(response).to redirect_to("/new?prefill=hello")
    end
  end

  describe "GET /new" do
    subject(:request_call) { get new_path }

    context "when not authenticated" do
      it { is_expected.to eq(200) }

      it "defers the sign-in prompt to the regular visit" do
        get "/new?prefill=hello&i=i", headers: { "Sec-Fetch-Mode" => "cors" }
        expect(response).to have_http_status(:no_content)
        get "/new?prefill=hello"
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("data-editor-viewer-id")
      end

      it "keeps composer assets and data off the registration page" do
        request_call
        expect(response.body).not_to include("data-editor-labels")
        expect(response.body).not_to include("article_editor")
      end
    end

    context "when authenticated and authorized" do
      before { login_as user }

      it "reloads a bookmarked internal URL while preserving the original prefill query" do
        get "/new?prefill=hello%20there&i=abcd1234&tag=css", headers: { "Sec-Fetch-Mode" => "navigate" }
        expect(response).to redirect_to("/new?prefill=hello%20there&tag=css")
        follow_redirect!

        editor = Nokogiri::HTML(response.body)
        expect(editor.at_css("[data-editor-reload]")["href"]).to eq("/new?prefill=hello%20there&tag=css")
      end

      it "prevents edits to the placeholder form while the live editor loads", :aggregate_failures do
        create(:organization_membership, user: user, organization: create(:organization))
        user.setting.update!(editor_version: "v2")
        request_call

        shell = Nokogiri::HTML(response.body).at_css("main form[aria-busy='true']")
        expect(shell.at_css("#article-form-title[disabled]")).to be_present
        expect(shell.at_css("#article_publish_under_org[disabled]")).to be_present
        expect(shell.at_css("#cover-image-input[disabled]")).to be_present
        expect(shell.css("button:not([disabled])")).to be_empty
        expect(shell.at_css("a[data-editor-reload][data-no-instant]:not(.hidden)")).to be_present
      end

      %i[en fr pt].each do |locale|
        it "renders matching #{locale} labels before and after the editor loads", :aggregate_failures do
          stub_const("AI_AVAILABLE", true)
          get "/locale/#{locale}/new"

          html = Nokogiri::HTML(response.body)
          editor = html.at_css("main.article-editor")
          labels = JSON.parse(editor["data-editor-labels"])
          expect(html.at_css("link[rel='stylesheet'][href*='article_editor']")).to be_present
          expect(html.css("main").size).to eq(1)
          expect(html.at_css("#editor-guide-sidecar div#editor-help-guide")).to be_present
          expect(html.at_css("#editor-help-guide summary").text).to include(labels.dig("title_tips", "heading"))
          expect(html.at_css(".editor-panel__links a")["href"]).to eq("/locale/#{locale}/p/editor_guide")
          expect(html.at_css("#editor-ai-toggle-btn[disabled]")).to be_present
          expect(html.at_css("#editor-ai-title").text.strip).to eq(labels["assistant"])
          expect(html.at_css(".editor-chat__welcome p").text).to include(Settings::Community.community_name)
          expect(html.css(".editor-chat__prompt").size).to eq(3)
          expect(labels["heading"]).to eq(I18n.t("views.editor.create", locale: locale))
          expect(editor.at_css("h1").text).to eq(labels["heading"])
          expect(labels.dig("title_tips", "points")).not_to be_empty
          expect(labels["save_draft"]).to eq(I18n.t("views.editor.composer.save_draft", locale: locale))
        end
      end

      it "offers front matter help without chat when AI is disabled", :aggregate_failures do
        stub_const("AI_AVAILABLE", false)
        user.setting.update!(editor_version: "v1")
        request_call
        html = Nokogiri::HTML(response.body)
        expect(html.at_css("#editor-help-guide summary").text).to include("Front matter")
        expect(html.css("#editor-sidecar, #editor-ai-toggle-btn, .editor-panel__switch")).to be_empty
      end

      it "is a successful response" do
        # We have lots of Cypress tests of the behavior of the `/new` page.  Let's make sure we're
        # verifying AuthN/AuthZ things.
        get new_path
        expect(response).to have_http_status(:ok)
      end
    end
  end

  it "keeps the guide as the main landmark on its standalone page" do
    get "/p/editor_guide"

    expect(Nokogiri::HTML(response.body).at_css("main#editor-help-guide.crayons-layout")).to be_present
  end

  describe "GET /:article/edit" do
    context "when not logged-in" do
      it "redirects to /enter" do
        get "/#{user.username}/#{article.slug}/edit"
        expect(response).to redirect_to(new_magic_link_path)
      end
    end

    context "when logged-in" do
      it "renders the editor with the persisted post and edit heading", :aggregate_failures do
        sign_in user
        get "/#{user.username}/#{article.slug}/edit"
        expect(response).to have_http_status(:ok)
        editor = Nokogiri::HTML(response.body).at_css("main.article-editor")
        expect(editor.at_css("h1").text).to eq(I18n.t("views.editor.meta.title"))
        expect(JSON.parse(editor["data-editor-labels"])["heading"]).to eq(editor.at_css("h1").text)
        expect(JSON.parse(editor["data-article"])["id"]).to eq(article.id)
      end
    end
  end

  describe "co-author invitations in the editor" do
    let(:edit_path) { "/#{user.username}/#{article.slug}/edit" }

    before { sign_in user }

    it "leaves the picker out while the feature is disabled" do
      get edit_path

      expect(response.body).not_to include("data-co-author-invitations-enabled")
    end

    context "when the feature is enabled" do
      before { FeatureFlag.enable(:co_author_invitations) }

      it "passes the article's invitations to the editor", :aggregate_failures do
        invitation = create(:co_author_invitation, article: article)

        get edit_path

        html = Nokogiri::HTML(response.body)
        main = html.at_css("main#main-content")
        expect(main["data-co-author-invitations-enabled"]).to eq("true")
        expect(main["data-co-author-invitations-max"]).to eq(CoAuthorInvitation::MAX_PER_ARTICLE.to_s)
        expect(JSON.parse(main["data-co-author-invitations"])).to contain_exactly(
          hash_including("id" => invitation.id, "status" => "pending",
                         "user" => hash_including("username" => invitation.user.username)),
        )
      end

      it "shows an empty picker on a new post" do
        get new_path

        main = Nokogiri::HTML(response.body).at_css("main#main-content")
        expect(main["data-co-author-invitations"]).to eq("[]")
      end

      it "leaves the picker out for someone editing another user's post" do
        admin = create(:user, :super_admin, :without_profile, profile_image: nil)
        sign_in admin

        get edit_path

        expect(response.body).not_to include("data-co-author-invitations-enabled")
      end
    end
  end

  describe "POST /articles/preview" do
    let(:headers) { { "Content-Type": "application/json", Accept: "application/json" } }

    context "when not logged-in" do
      it "redirects to /enter" do
        post "/articles/preview", headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when logged-in" do
      before do
        sign_in user
      end

      it "returns json successfully with frontmatter", :aggregate_failures do
        article_body = <<~MARKDOWN
          ---
          ---

          Hello
        MARKDOWN

        post "/articles/preview",
             headers: headers,
             params: { article_body: article_body },
             as: :json

        expect(response).to be_successful
        expect(response.media_type).to eq("application/json")
      end

      it "ignores a cover_image given as a list instead of raising" do
        article_body = <<~MARKDOWN
          ---
          title: Hello
          cover_image:
            - https://example.com/image.png
          ---

          Hello
        MARKDOWN

        post "/articles/preview",
             headers: headers,
             params: { article_body: article_body },
             as: :json

        expect(response).to be_successful
        expect(response.parsed_body["cover_image"]).to be_nil
        expect(response.parsed_body["title"]).to eq("Hello")
      end
    end
  end
end
