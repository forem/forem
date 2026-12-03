require "rails_helper"

RSpec.describe "Restricted survey draft access" do
  let(:editor) { create(:user) }

  before do
    FeatureFlag.enable(:survey_drafts)
    editor.add_role(:single_resource_admin, Survey)
    SubPermissions.update_grant(user: editor, resource_type: "Survey",
                                sub_permissions: SubPermissions.build(allow: ["manage_own_drafts"]))
  end

  context "when signed in to survey admin" do
    before { sign_in editor }

    it "creates, edits, and previews drafts without launch or distribution controls", :aggregate_failures do
      post admin_surveys_path, params: { survey: { title: "Draft from admin" } }
      expect(response).to redirect_to(admin_surveys_path)
      survey = Survey.find_by!(title: "Draft from admin")
      expect(survey).to have_attributes(draft_author: editor, draft: true, active: false)

      get edit_admin_survey_path(survey)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("survey_active", "survey_daily_email_distributions")

      patch admin_survey_path(survey), params: { survey: { title: "Updated from admin" } }
      expect(response).to redirect_to(admin_surveys_path)
      expect(survey.reload.title).to eq("Updated from admin")

      get admin_survey_path(survey)
      expect(response).to redirect_to(preview_admin_survey_path(survey))
      follow_redirect!
      expect(response.body).to include("Updated from admin")
    end

    it "limits the list to owned drafts and denies launch, distribution, and deletion", :aggregate_failures do
      draft = create(:survey, draft: true, draft_author: editor, title: "Owned draft")
      create(:survey, draft: true, title: "Another author's draft")
      create(:survey, active: false, draft_author: editor, title: "Previously launched")

      get admin_surveys_path
      expect(response.body).to include("Owned draft")
      expect(response.body).not_to include("Another author's draft", "Previously launched")

      patch admin_survey_path(draft), params: { survey: { active: true } }
      expect(response).to have_http_status(:forbidden)
      patch admin_survey_path(draft), params: { survey: { daily_email_distributions: 10 } }
      expect(response).to have_http_status(:forbidden)
      delete admin_survey_path(draft)
      expect(response).to have_http_status(:forbidden)
      expect(draft.reload).to have_attributes(draft: true, active: false, daily_email_distributions: 0)
    end
  end

  %w[v0 v1].each do |version|
    context "when using the #{version} API" do
      let(:key) { create(:api_secret, user: editor) }
      let(:headers) do
        { "api-key" => key.secret, "Accept" => "application/vnd.forem.api-v#{version.last}+json" }
      end

      before { Audit::Subscribe.listen(:admin_api) }
      after { Audit::Subscribe.forget(:admin_api) }

      it "creates a private draft and can update and preview its questions", :aggregate_failures do
        post api_surveys_path, params: { survey: { title: "Draft through API" } }, headers: headers
        expect(response).to have_http_status(:created)
        expect(response.parsed_body).to include("draft" => true, "active" => false)
        draft = Survey.find(response.parsed_body.fetch("id"))
        expect(draft.draft_author).to eq(editor)

        path = api_survey_path(draft.slug)
        questions = [{ prompt_markdown: "How can we improve?", type_of: "text_input" }]
        patch path, params: { survey: { polls: questions } }, headers: headers
        expect(response).to have_http_status(:ok)

        get path, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.fetch("polls").pluck("prompt_markdown")).to eq(["How can we improve?"])
        logged_actions = AuditLog.where(user_id: editor.id).pluck(:slug)
        expect(logged_actions).to contain_exactly("api_survey_create", "api_survey_update")
      end

      it "denies overbroad writes and response reads without recording a write", :aggregate_failures do
        draft = create(:survey, draft: true, draft_author: editor)
        path = api_survey_path(draft)

        post api_surveys_path, params: { survey: { title: "Launch", draft: false } }, headers: headers
        expect(response).to have_http_status(:forbidden)
        patch path, params: { survey: { active: true, title: "Launch" } }, headers: headers
        expect(response).to have_http_status(:forbidden)
        patch path, params: { survey: { target_response_count: 100 } }, headers: headers
        expect(response).to have_http_status(:forbidden)
        delete path, headers: headers
        expect(response).to have_http_status(:forbidden)
        get poll_votes_api_survey_path(draft), headers: headers
        expect(response).to have_http_status(:forbidden)
        get poll_text_responses_api_survey_path(draft), headers: headers
        expect(response).to have_http_status(:forbidden)
        expect(draft.reload).to have_attributes(draft: true, active: false, target_response_count: 0)
        expect(AuditLog.where(user_id: editor.id)).not_to exist
      end

      it "hides other drafts and loses access to its own draft when staff launches it", :aggregate_failures do
        draft = create(:survey, draft: true, draft_author: editor)
        other = create(:survey, draft: true)
        get api_surveys_path, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([draft.id])
        get api_survey_path(other), headers: headers
        expect(response).to have_http_status(:not_found)

        staff = create(:user, :admin)
        staff_headers = headers.merge("api-key" => create(:api_secret, user: staff).secret)
        path = api_survey_path(draft)
        patch path, params: { survey: { active: true } }, headers: staff_headers
        expect(response).to have_http_status(:ok)
        patch path, params: { survey: { active: false } }, headers: staff_headers
        expect(response).to have_http_status(:ok)
        patch path, params: { survey: { title: "Edit after launch" } }, headers: headers
        expect(response).to have_http_status(:not_found)
      end

      it "denies access with the same key after the draft permission is removed", :aggregate_failures do
        draft = create(:survey, draft: true, draft_author: editor)
        get api_surveys_path, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([draft.id])

        SubPermissions.update_grant(user: editor, resource_type: "Survey",
                                    sub_permissions: SubPermissions.build(allow: []))

        get api_surveys_path, headers: headers
        expect(response.parsed_body).to be_empty
        post api_surveys_path, params: { survey: { title: "No longer authorized" } }, headers: headers
        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  it "preserves full access for an unrestricted Survey Resource Admin" do
    SubPermissions.update_grant(user: editor, resource_type: "Survey", sub_permissions: nil)
    sign_in editor
    survey = create(:survey, draft: true)

    patch admin_survey_path(survey), params: { survey: { active: true } }

    expect(survey.reload).to have_attributes(draft: false, active: true)
  end

  it "does not let a restricted admin create surveys when the rollout is off" do
    FeatureFlag.disable(:survey_drafts)
    sign_in editor

    get new_admin_survey_path
    expect(response).to have_http_status(:forbidden)
    post admin_surveys_path, params: { survey: { title: "Not yet available" } }
    expect(response).to have_http_status(:forbidden)
  end
end
