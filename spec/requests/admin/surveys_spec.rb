require "rails_helper"

RSpec.describe "Admin::Surveys", type: :request do
  let(:admin) { create(:user) }

  before do
    admin.add_role(:super_admin)
    login_as admin
  end

  describe "draft preview" do
    let(:survey) { create(:survey, draft: true) }

    before { FeatureFlag.enable(:survey_drafts) }

    it "creates a draft regardless of the submitted draft or active value" do
      post admin_surveys_path, params: { survey: { title: "New draft", draft: false, active: true } }

      expect(response).to redirect_to(admin_surveys_path)
      expect(Survey.find_by!(title: "New draft")).to have_attributes(draft: true, active: false)
    end

    it "renders draft questions without an interactive form or cacheable response" do
      create(:poll, survey: survey, prompt_markdown: "How is this draft?")
      get preview_admin_survey_path(survey)

      expect(response).to have_http_status(:ok)
      expect(response.headers.fetch("Cache-Control")).to include("no-store")
      expect(response.headers.fetch("Surrogate-Control")).to eq("no-store")
      expect(response.body).to include("How is this draft?", "<fieldset disabled")
    end

    it "defaults to saving a draft and offers an explicit launch", :aggregate_failures do
      get edit_admin_survey_path(survey)
      page = Nokogiri::HTML(response.body)
      form = page.at_css("#edit_survey_#{survey.id}")
      expect(form.at_css("#survey_daily_email_distributions")["max"]).to eq("2147483647")
      expect(form.at_css("#survey_target_response_count")["max"]).to eq("2147483647")
      expect(form.at_css('[type="submit"]')["value"]).to eq("Save Draft")
      expect(form.css('[name="survey[active]"]').map(&:text)).to eq(["Launch Survey"])
      expect(form.at_css('button[name="survey[active]"]')["value"]).to eq("1")

      patch admin_survey_path(survey), params: { survey: { title: "Saved draft" } }
      expect(survey.reload).to have_attributes(draft: true, active: false)

      patch admin_survey_path(survey), params: { survey: { title: "Final title", active: "1" } }
      expect(survey.reload).to have_attributes(draft: false, active: true, title: "Final title")
      get edit_admin_survey_path(survey)
      expect(response.body).to include("survey_active")
      expect(response.body).not_to include("Launch Survey")
    end

    it "renders the automatic email summary before JavaScript loads" do
      survey.update!(daily_email_distributions: 0, target_response_count: 100, target_completion_date: 30.days.from_now)
      get edit_admin_survey_path(survey)

      summary = Nokogiri::HTML(response.body).at_css('[data-admin-surveys-target="emailSummary"]')
      expect(summary.text.strip).to eq(I18n.t("admin.surveys.draft.email_auto"))
    end

    it "rejects a draft save after another tab launches the survey" do
      get edit_admin_survey_path(survey)
      marker = Nokogiri::HTML(response.body).at_css('input[name="editing_draft"]')["value"]
      survey.update!(active: true, title: "Live", daily_email_distributions: 0)

      patch admin_survey_path(survey), params: {
        editing_draft: marker, survey: { title: "Private", daily_email_distributions: 500 }
      }

      expect(response).to have_http_status(:conflict)
      page = Nokogiri::HTML(response.body)
      edits = JSON.parse(page.at_css("textarea#unsaved_edits[readonly]").text)
      expect(edits).to include("title" => "Private", "daily_email_distributions" => "500")
      expect(page.at_css("a[href='#{edit_admin_survey_path(survey)}'][target='_blank']")).to be_present
      expect(response.headers.fetch("Cache-Control")).to include("no-store")
      expect(survey.reload).to have_attributes(active: true, title: "Live", daily_email_distributions: 0)
    end

    it "rejects a new draft submission if survey_drafts is disabled before POST", :aggregate_failures do
      get new_admin_survey_path
      marker = Nokogiri::HTML(response.body).at_css('input[name="editing_draft"]')["value"]
      FeatureFlag.disable(:survey_drafts)

      expect do
        post admin_surveys_path, params: {
          editing_draft: marker, survey: { title: "Draft Only", daily_email_distributions: 250 }
        }
      end.not_to change(Survey, :count)

      expect(response).to have_http_status(:conflict)
      page = Nokogiri::HTML(response.body)
      edits = JSON.parse(page.at_css("textarea#unsaved_edits[readonly]").text)
      expect(edits).to include("title" => "Draft Only", "daily_email_distributions" => "250")
      expect(page.at_css("a[href='#{new_admin_survey_path}'][target='_blank']")).to be_present
      expect(response.headers.fetch("Cache-Control")).to include("no-store")
    end

    it "maps a cleared target_response_count to zero so launch succeeds with email off" do
      survey.update!(daily_email_distributions: 0, target_response_count: 100, target_completion_date: 30.days.from_now)

      patch admin_survey_path(survey), params: {
        survey: { daily_email_distributions: "0", target_response_count: "", active: "1" }
      }

      expect(response).to redirect_to(admin_surveys_path)
      expect(survey.reload).to have_attributes(
        draft: false, active: true, target_response_count: 0, daily_email_distributions: 0,
      )
    end

    it "links to launch from preview and results" do
      [preview_admin_survey_path(survey), admin_survey_path(survey)].each do |path|
        get path
        expect(response.body).to include("Edit to Launch")
      end
    end

    it "renders drafts with the ghost badge on the index page" do
      survey
      get admin_surveys_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("crayons-badge--ghost")
    end

    it "does not preview a previously launched survey" do
      survey.update!(active: true)
      survey.update!(active: false)

      expect { get preview_admin_survey_path(survey) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "does not let an admin of a different resource preview survey drafts" do
      other_admin = create(:user, :single_resource_admin, resource: Article)
      login_as(other_admin)

      expect { get preview_admin_survey_path(survey) }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "GET /admin/content_manager/surveys" do
    context "when logged in as a super admin" do
      it "renders the index page" do
        get admin_surveys_path
        expect(response).to have_http_status(:success)
      end

      it "batch-preloads poll counts without per-survey N+1 COUNT queries" do
        create_list(:survey, 3).each { |s| create(:poll, survey: s) }
        poll_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA" || payload[:cached]

          poll_queries << payload[:sql] if payload[:sql].include?('FROM "polls"')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get admin_surveys_path }

        expect(response).to have_http_status(:success)
        expect(poll_queries.size).to eq(1)
      end
    end

    context "when logged in as a survey admin" do
      let(:survey_admin) { create(:user) }
      before do
        survey_admin.add_role(:single_resource_admin, Survey)
        login_as(survey_admin)
      end

      it "renders the index page" do
        get admin_surveys_path
        expect(response).to have_http_status(:success)
      end
    end

    context "when logged in as an admin for a different resource" do
      let(:other_admin) { create(:user) }
      before do
        other_admin.add_role(:single_resource_admin, Article)
        login_as(other_admin)
      end

      it "denies access" do
        expect {
          get admin_surveys_path
        }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when logged in as a normal user" do
      let(:normal_user) { create(:user) }
      before do
        login_as(normal_user)
      end

      it "denies access" do
        expect {
          get admin_surveys_path
        }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "GET /admin/content_manager/surveys/:id" do
    let(:survey) { create(:survey) }
    let(:poll) { create(:poll, survey: survey, type_of: :single_choice) }
    let(:text_poll) { create(:poll, survey: survey, type_of: :text_input) }
    let(:option1) { create(:poll_option, poll: poll, markdown: "Option 1") }
    let(:option2) { create(:poll_option, poll: poll, markdown: "Option 2") }

    before do
      # Create votes outside the date range
      create(:poll_vote, poll: poll, poll_option: option1, created_at: 2.weeks.ago)
      create(:survey_completion, survey: survey, user: create(:user), completed_at: 2.weeks.ago)

      # Create votes inside the date range
      create(:poll_vote, poll: poll, poll_option: option1, created_at: Time.current)
      create(:poll_vote, poll: poll, poll_option: option2, created_at: Time.current)
      create(:poll_text_response, poll: text_poll, user: create(:user), text_content: "Great survey!", created_at: Time.current)
      create(:survey_completion, survey: survey, user: create(:user), completed_at: Time.current)
    end

    it "renders the show page with visualizations" do
      get admin_survey_path(survey)
      expect(response).to have_http_status(:success)
      expect(response.body).to include(survey.title)
      # Visualizer uses a Stimulus controller
      expect(response.body).to include("admin-survey-chart")
    end

    it "applies date filters to the visualization data" do
      start_date = 1.week.ago.to_date.to_s
      end_date = Time.current.to_date.to_s

      get admin_survey_path(survey), params: { start_date: start_date, end_date: end_date }
      
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Total completions')
    end

    it "coalesces completion stats and avoids duplicate poll vote/skip/text-response count queries" do
      create(:poll, survey: survey, type_of: :text_input)
      queries = []
      callback = lambda do |*, payload|
        queries << payload[:sql] if payload[:name] != "SCHEMA" && !payload[:cached]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get admin_survey_path(survey) }

      expect(response).to have_http_status(:success)
      expect(response.body).to include("Poll Results (3)")
      expect(queries.grep(/FROM "survey_completions"/).size).to eq(1)
      expect(queries.grep(/FROM "poll_votes"/).size).to eq(1)
      expect(queries.grep(/FROM "poll_skips"/).size).to eq(1)
      expect(queries.grep(/COUNT\(\*\).*FROM "polls"/).size).to eq(0)
      expect(queries.grep(/FROM "poll_text_responses"/).size).to eq(2)
    end
  end

  describe "GET /admin/content_manager/surveys/:id/edit" do
    let(:survey) { create(:survey) }

    before { 3.times { create(:poll, survey: survey, type_of: :single_choice) } }

    it "preloads polls and poll_options without per-poll N+1 queries" do
      poll_option_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        poll_option_queries << payload[:sql] if payload[:sql].include?('FROM "poll_options"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get edit_admin_survey_path(survey) }

      expect(response).to have_http_status(:success)
      expect(poll_option_queries.size).to eq(1)
    end
  end

  describe "POST /admin/content_manager/surveys" do
    context "with valid parameters" do
      let(:survey_params) do
        {
          survey: {
            title: "Test Survey",
            active: true,
            daily_email_distributions: 50,
            extra_email_context_paragraph: "Please tell us what you think!",
            polls_attributes: [
              {
                prompt_markdown: "What is your favorite color?",
                type_of: "single_choice",
                position: 0,
                poll_options_attributes: [
                  { markdown: "Red", position: 0 },
                  { markdown: "Blue", position: 1 }
                ]
              }
            ]
          }
        }
      end

      it "creates a new survey" do
        expect {
          post admin_surveys_path, params: survey_params
        }.to change(Survey, :count).by(1).and change(Poll, :count).by(1).and change(PollOption, :count).by(2)
        
        survey = Survey.last
        expect(survey.daily_email_distributions).to eq(50)
        expect(survey.extra_email_context_paragraph).to eq("Please tell us what you think!")

        expect(response).to redirect_to(admin_surveys_path)
        follow_redirect!
        expect(response.body).to include("Survey has been created!")
      end

      it "creates a scale poll and generates options automatically" do
        scale_params = {
          survey: {
            title: "Scale Survey",
            polls_attributes: [
              {
                prompt_markdown: "Rate this",
                type_of: "scale",
                scale_min: 1,
                scale_max: 3
              }
            ]
          }
        }
        expect {
          post admin_surveys_path, params: scale_params
        }.to change(PollOption, :count).by(3)
        
        poll = Poll.last
        expect(poll.poll_options.pluck(:markdown)).to eq(%w[1 2 3])
      end
    end

    context "with invalid parameters" do
      it "does not create a survey" do
        expect {
          post admin_surveys_path, params: { survey: { title: "" } }
        }.not_to change(Survey, :count)
        expect(response.body).to include("can&#39;t be blank")
      end
    end
  end

  describe "PATCH /admin/content_manager/surveys/:id" do
    let(:survey) { create(:survey) }
    let!(:poll) { create(:poll, survey: survey) }

    it "updates the survey" do
      patch admin_survey_path(survey), params: { survey: { title: "Updated Title" } }
      expect(survey.reload.title).to eq("Updated Title")
      expect(response).to redirect_to(admin_surveys_path)
    end

    it "can delete a poll via nested attributes" do
      expect {
        patch admin_survey_path(survey), params: {
          survey: {
            polls_attributes: [{ id: poll.id, _destroy: "1" }]
          }
        }
      }.to change(Poll, :count).by(-1)
    end
  end

  describe "DELETE /admin/content_manager/surveys/:id" do
    let!(:survey) { create(:survey) }

    it "deletes the survey" do
      expect {
        delete admin_survey_path(survey)
      }.to change(Survey, :count).by(-1)
      expect(response).to redirect_to(admin_surveys_path)
    end
  end
end
