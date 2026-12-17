require "rails_helper"

RSpec.describe "Admin::Surveys" do
  let(:admin) { create(:user, :super_admin) }
  let(:current_user) { admin }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  before do
    login_as current_user
  end

  describe "draft preview" do
    let(:survey) { create(:survey, draft: true) }

    before { FeatureFlag.enable(:survey_drafts) }

    it "creates a draft regardless of the submitted draft or active value" do
      post admin_surveys_path, params: { survey: { title: "New draft", draft: false, active: true } }

      expect(response).to redirect_to(admin_surveys_path)
      expect(Survey.find_by!(title: "New draft")).to have_attributes(draft: true, active: false)
    end

    it "renders draft preview, launch links, and ghost badge, then blocks preview after launch",
       :aggregate_failures do
      create(:poll, survey: survey, prompt_markdown: "How is this draft?")
      get preview_admin_survey_path(survey)

      expect(response).to have_http_status(:ok)
      expect(response.headers.fetch("Cache-Control")).to include("no-store")
      expect(response.headers.fetch("Surrogate-Control")).to eq("no-store")
      expect(response.body).to include("How is this draft?", "<fieldset disabled", "Edit to Launch")

      get admin_survey_path(survey)
      expect(response.body).to include("Edit to Launch")

      get admin_surveys_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("crayons-badge--ghost")

      survey.update!(active: true)
      survey.update!(active: false)
      expect { get preview_admin_survey_path(survey) }.to raise_error(ActiveRecord::RecordNotFound)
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

    it "renders the automatic email summary before JavaScript loads and clears target_response_count on launch",
       :aggregate_failures do
      survey.update!(daily_email_distributions: 0, target_response_count: 100, target_completion_date: 30.days.from_now)
      get edit_admin_survey_path(survey)

      summary = Nokogiri::HTML(response.body).at_css('[data-admin-surveys-target="emailSummary"]')
      expect(summary.text.strip).to eq(I18n.t("admin.surveys.draft.email_auto"))

      patch admin_survey_path(survey), params: {
        survey: { daily_email_distributions: "0", target_response_count: "", active: "1" }
      }

      expect(response).to redirect_to(admin_surveys_path)
      expect(survey.reload).to have_attributes(
        draft: false, active: true, target_response_count: 0, daily_email_distributions: 0,
      )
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

    context "when logged in as an admin of a different resource" do
      let(:current_user) { create(:user, :single_resource_admin, resource: Article) }

      it "does not let an admin of a different resource preview survey drafts" do
        expect { get preview_admin_survey_path(survey) }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "GET /admin/content_manager/surveys" do
    context "when logged in as a super admin" do
      it "renders the index page and batch-preloads poll counts without per-survey N+1 COUNT queries",
         :aggregate_failures do
        get admin_surveys_path
        expect(response).to have_http_status(:success)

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
      let(:current_user) { create(:user, :single_resource_admin, resource: Survey) }

      it "renders the index page" do
        get admin_surveys_path
        expect(response).to have_http_status(:success)
      end
    end

    context "when logged in as an admin for a different resource" do
      let(:current_user) { create(:user, :single_resource_admin, resource: Article) }

      it "denies access" do
        expect { get admin_surveys_path }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when logged in as a normal user" do
      let(:current_user) { create(:user) }

      it "denies access" do
        expect { get admin_surveys_path }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "GET /admin/content_manager/surveys/:id" do
    let(:survey) { create(:survey) }
    let(:poll) { create(:poll, survey: survey, type_of: :single_choice) }
    let(:text_poll) { create(:poll, survey: survey, type_of: :text_input) }
    let(:option1) { create(:poll_option, poll: poll, markdown: "Option 1") }
    let(:option2) { create(:poll_option, poll: poll, markdown: "Option 2") }
    let(:respondent1) { create(:user) }
    let(:respondent2) { create(:user) }

    before do
      # Create votes outside the date range
      create(:poll_vote, user: admin, poll: poll, poll_option: option1, created_at: 2.weeks.ago)
      create(:survey_completion, survey: survey, user: respondent1, completed_at: 2.weeks.ago)

      # Create votes inside the date range
      create(:poll_vote, user: respondent1, poll: poll, poll_option: option1, created_at: Time.current)
      create(:poll_vote, user: respondent2, poll: poll, poll_option: option2, created_at: Time.current)
      create(:poll_text_response, poll: text_poll, user: respondent1, text_content: "Great survey!",
                                  created_at: Time.current)
      create(:survey_completion, survey: survey, user: respondent2, completed_at: Time.current)
    end

    it "renders visualizations, applies date filters, and coalesces poll and completion count queries",
       :aggregate_failures do
      get admin_survey_path(survey)
      expect(response).to have_http_status(:success)
      expect(response.body).to include(survey.title)
      # Visualizer uses a Stimulus controller
      expect(response.body).to include("admin-survey-chart")

      start_date = 1.week.ago.to_date.to_s
      end_date = Time.current.to_date.to_s
      get admin_survey_path(survey), params: { start_date: start_date, end_date: end_date }
      expect(response).to have_http_status(:success)
      expect(response.body).to include("Total completions")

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
                  { markdown: "Blue", position: 1 },
                ]
              },
            ]
          }
        }
      end

      it "creates a new survey and generates options automatically for scale polls", :aggregate_failures do
        expect do
          post admin_surveys_path, params: survey_params
        end.to change(Survey, :count).by(1).and change(Poll, :count).by(1).and change(PollOption, :count).by(2)

        survey = Survey.last
        expect(survey.daily_email_distributions).to eq(50)
        expect(survey.extra_email_context_paragraph).to eq("Please tell us what you think!")

        expect(response).to redirect_to(admin_surveys_path)
        follow_redirect!
        expect(response.body).to include("Survey has been created!")

        scale_params = {
          survey: {
            title: "Scale Survey",
            polls_attributes: [
              {
                prompt_markdown: "Rate this",
                type_of: "scale",
                scale_min: 1,
                scale_max: 3
              },
            ]
          }
        }
        expect do
          post admin_surveys_path, params: scale_params
        end.to change(PollOption, :count).by(3)

        poll = Poll.last
        expect(poll.poll_options.pluck(:markdown)).to eq(%w[1 2 3])
      end
    end

    context "with invalid parameters" do
      it "does not create a survey" do
        expect do
          post admin_surveys_path, params: { survey: { title: "" } }
        end.not_to change(Survey, :count)
        expect(response.body).to include("can&#39;t be blank")
      end
    end
  end

  describe "PATCH /admin/content_manager/surveys/:id" do
    let(:survey) { create(:survey) }
    let(:poll) { create(:poll, survey: survey) }

    it "updates the survey and deletes a poll via nested attributes", :aggregate_failures do
      poll
      patch admin_survey_path(survey), params: { survey: { title: "Updated Title" } }
      expect(survey.reload.title).to eq("Updated Title")
      expect(response).to redirect_to(admin_surveys_path)

      expect do
        patch admin_survey_path(survey), params: {
          survey: {
            polls_attributes: [{ id: poll.id, _destroy: "1" }]
          }
        }
      end.to change(Poll, :count).by(-1)
    end
  end

  describe "DELETE /admin/content_manager/surveys/:id" do
    let!(:survey) { create(:survey) }

    it "deletes the survey" do
      expect do
        delete admin_survey_path(survey)
      end.to change(Survey, :count).by(-1)
      expect(response).to redirect_to(admin_surveys_path)
    end
  end
end
