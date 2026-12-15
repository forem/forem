require "rails_helper"

RSpec.describe "Survey billboard attribution" do
  let(:user) { create(:user) }
  let(:survey) { create(:survey, allow_resubmission: true) }
  let(:promo) { billboard("[Take the survey](/survey/#{survey.slug})") }
  let(:inline) { billboard("{% survey #{survey.id} %}") }

  before { sign_in user }

  def billboard(markdown)
    create(:billboard, body_markdown: markdown, approved: true, published: true)
  end

  def vote(poll, source, session: 1)
    post "/poll_votes", params: { poll_vote: { poll_option_id: poll.poll_options.first.id,
                                               billboard_id: source, session_start: session } }
  end

  it "credits the first session to finish even if a newer session has started" do
    first = create(:poll, survey: survey)
    last = create(:poll, survey: survey)
    vote(first, promo.id)
    vote(first, inline.id, session: 2)
    vote(last, promo.id)
    expect(survey.survey_completions.sole.billboard_id).to eq(promo.id)

    vote(last, inline.id, session: 2)
    expect(survey.survey_completions.reload.sole.billboard_id).to eq(promo.id)
  end

  shared_examples "a retryable survey write" do
    it "rolls back the answer on completion failure and accepts a retry", :aggregate_failures do
      allow(SurveyCompletion).to receive(:mark_completed!).and_raise(ActiveRecord::QueryCanceled)
      submit.call
      expect(response).to have_http_status(:service_unavailable)
      expect(answers.reload).to be_empty
      expect(survey.survey_completions).to be_empty

      allow(SurveyCompletion).to receive(:mark_completed!).and_call_original
      submit.call
      expect(response).to have_http_status(:ok)
      expect(answers.reload.size).to eq(1)
      expect(survey.survey_completions.reload.sole.billboard_id).to eq(promo.id)
    end
  end

  context "with a vote" do
    let(:poll) { create(:poll, survey: survey) }
    let(:answers) { poll.poll_votes }
    let(:submit) { -> { vote(poll, promo.id) } }

    include_examples "a retryable survey write"
  end

  context "with a skip" do
    let(:poll) { create(:poll, survey: survey) }
    let(:answers) { poll.poll_skips }
    let(:submit) { -> { post "/poll_skips", params: { poll_skip: { poll_id: poll.id, billboard_id: promo.id } } } }

    include_examples "a retryable survey write"
  end

  context "with a text response" do
    let(:poll) { create(:poll, :text_input, survey: survey) }
    let(:answers) { poll.poll_text_responses }
    let(:submit) do
      lambda do
        post "/polls/#{poll.id}/poll_text_responses", params: {
          poll_text_response: { text_content: "Example", session_start: 1, billboard_id: promo.id }
        }
      end
    end

    include_examples "a retryable survey write"
  end

  it "credits the first completed session once, even if the user later returns elsewhere" do
    poll = create(:poll, survey: survey)
    vote(poll, promo.id)
    vote(poll, inline.id, session: 2)
    expect(survey.survey_completions.sole.billboard_id).to eq(promo.id)
  end

  it "credits the inline survey that completes a session with a text response", :aggregate_failures do
    choice = create(:poll, survey: survey)
    text = create(:poll, :text_input, survey: survey)
    vote(choice, promo.id)
    expect(survey.survey_completions).to be_empty

    post "/polls/#{text.id}/poll_text_responses", params: {
      poll_text_response: { text_content: "Example", session_start: 1, billboard_id: inline.id }
    }
    expect(survey.survey_completions.sole.billboard_id).to eq(inline.id)
  end

  it "keeps a completion after the source billboard is deleted", :aggregate_failures do
    poll = create(:poll, survey: survey)
    post "/poll_skips", params: { poll_skip: { poll_id: poll.id, billboard_id: promo.id } }
    completion = survey.survey_completions.sole
    expect(completion.billboard_id).to eq(promo.id)
    promo.destroy!
    expect(completion.reload.billboard_id).to be_nil
  end

  it "credits a survey link with a trailing slash" do
    source = billboard("[Survey](/survey/#{survey.slug}/)")
    vote(create(:poll, survey: survey), source.id)
    expect(survey.survey_completions.sole.billboard_id).to eq(source.id)
  end

  it "matches internal hostnames regardless of case" do
    allow(Subforem).to receive(:cached_domains).and_return(["Community.example.org"])
    source = billboard("[Survey](https://COMMUNITY.example.org/survey/#{survey.slug})")
    vote(create(:poll, survey: survey), source.id)
    expect(survey.survey_completions.sole.billboard_id).to eq(source.id)
  end

  context "with a www alias" do
    before do
      host! "example.com"
      allow(Subforem).to receive(:cached_domains).and_return(["community.example.org"])
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("REDIRECT_WWW_TO_ROOT").and_return(redirect)
    end

    let(:redirect) { "true" }
    let(:source) { billboard("[Survey](https://WWW.community.example.org/survey/#{survey.slug})") }

    it "credits a link that redirects to a configured host" do
      vote(create(:poll, survey: survey), source.id)
      expect(survey.survey_completions.sole.billboard_id).to eq(source.id)
    end

    it "rejects a link that redirects to an unrelated host" do
      unrelated = billboard("[Survey](https://www.community.example.org.invalid/survey/#{survey.slug})")
      vote(create(:poll, survey: survey), unrelated.id)
      expect(survey.survey_completions.sole.billboard_id).to be_nil
    end

    context "when redirects are disabled" do
      let(:redirect) { "false" }

      it "requires the exact configured hostname" do
        vote(create(:poll, survey: survey), source.id)
        expect(survey.survey_completions.sole.billboard_id).to be_nil
      end
    end
  end

  it "credits a scheme-relative link to a configured domain" do
    allow(Subforem).to receive(:cached_domains).and_return(["community.example.org"])
    html = %(<a href="//community.example.org/survey/#{survey.slug}">Survey</a>)
    source = create(:billboard, render_mode: :raw, body_markdown: html, approved: true, published: true)
    vote(create(:poll, survey: survey), source.id)
    expect(survey.survey_completions.sole.billboard_id).to eq(source.id)
  end

  it "ignores a scheme-relative link to another domain" do
    html = %(<a href="//example.invalid/survey/#{survey.slug}">Survey</a>)
    source = create(:billboard, render_mode: :raw, body_markdown: html, approved: true, published: true)
    vote(create(:poll, survey: survey), source.id)
    expect(survey.survey_completions.sole.billboard_id).to be_nil
  end

  it "ignores a link to the same path on an unrelated site" do
    unrelated = billboard("[Take the survey](https://example.invalid/survey/#{survey.slug})")
    vote(create(:poll, survey: survey), unrelated.id)
    expect(survey.survey_completions.sole.billboard_id).to be_nil
  end

  it "ignores malformed IDs without losing the response" do
    vote(create(:poll, survey: survey), "#{promo.id}invalid")
    expect(survey.survey_completions.sole.billboard_id).to be_nil
  end

  it "counts a multiple choice submission once for an absolute survey link" do
    poll = create(:poll, :multiple_choice, survey: survey)
    source = billboard("[Take the survey](#{URL.url("/survey/#{survey.slug}")})")
    post "/poll_votes", params: { poll_vote: { poll_option_ids: poll.poll_options.ids, billboard_id: source.id } }
    expect(survey.survey_completions.sole.billboard_id).to eq(source.id)
  end

  it "preserves an unattributed first completion when a later submission comes from a billboard" do
    poll = create(:poll, survey: survey)
    vote(poll, nil)
    vote(poll, promo.id, session: 2)
    expect(survey.survey_completions.sole.billboard_id).to be_nil
  end

  it "ignores an unpublished billboard" do
    source = create(:billboard, body_markdown: "[Take the survey](/survey/#{survey.slug})", published: false)
    vote(create(:poll, survey: survey), source.id)
    expect(survey.survey_completions.sole.billboard_id).to be_nil
  end

  it "preserves the completion when the lookup fails" do
    poll = create(:poll, survey: survey)
    allow(Billboard).to receive(:approved_and_published).and_raise(Timeout::Error)
    vote(poll, 42)
    expect(survey.survey_completions.sole.billboard_id).to be_nil
  end

  it "shows the breakdown even when all completions are unattributed" do
    user.add_role(:super_admin)
    create(:survey_completion, survey: survey)
    get admin_survey_path(survey)
    expect(Nokogiri::HTML(response.body).css("dl").text.squish).to include("Unattributed 1")
    expect(response.body).to include("Shared links")
  end

  it "keeps the breakdown out of draft previews for restricted editors" do
    FeatureFlag.enable(:survey_drafts)
    user.add_role(:single_resource_admin, Survey)
    SubPermissions.update_grant(user: user, resource_type: "Survey",
                                sub_permissions: SubPermissions.build(allow: ["manage_own_drafts"]))
    draft = create(:survey, draft: true, draft_author: user)
    create(:survey_completion, survey: draft, billboard_id: promo.id)
    get admin_survey_path(draft)
    expect(response).to redirect_to(preview_admin_survey_path(draft))
    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Completions by billboard", "Billboard ##{promo.id}")
  end

  it "counts attributed and unattributed completions within the admin date range", :aggregate_failures do
    user.add_role(:super_admin)
    create(:survey_completion, survey: survey, billboard_id: promo.id)
    create(:survey_completion, survey: survey)
    create(:survey_completion, survey: survey, billboard_id: inline.id, completed_at: 2.weeks.ago)
    get admin_survey_path(survey), params: { start_date: 1.week.ago.to_date }
    report = Nokogiri::HTML(response.body).css("dl").text.squish
    expect(report).to include("Billboard ##{promo.id} 1", "Unattributed 1")
    expect(report).not_to include("Billboard ##{inline.id} ")
  end
end
