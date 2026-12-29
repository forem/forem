require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SurveyCompletionService do
  include DatabaseLockHelpers

  self.use_transactional_tests = false

  it "serializes writes to different polls for the same respondent until the completion check finishes" do
    user = build_stubbed(:user)
    survey = build_stubbed(:survey, allow_resubmission: true)
    first = build_stubbed(:poll, survey: survey, article: nil)
    last = build_stubbed(:poll, survey: survey, article: nil)
    writer = nil

    allow(survey).to receive(:completed_by_user?) do
      writer = start_blocked_query do
        described_class.record_response(user: user, poll: last, session_start: 1, billboard_id: 2) { false }
      end
      false
    end

    described_class.record_response(user: user, poll: first, session_start: 1, billboard_id: 1) { true }
    expect(writer.value).to be_nil
  ensure
    writer&.join(10) || writer&.kill
  end

  describe "billboard attribution" do
    self.use_transactional_tests = true
    before_all { RequestStore.clear! }

    let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:survey) { create(:survey, allow_resubmission: true) }
    let_it_be(:poll) { create(:poll, survey: survey, article: nil) }
    let_it_be(:promo) do
      create(:billboard, body_markdown: "[Take the survey](/survey/#{survey.slug})",
                         approved: true, published: true, organization: nil)
    end

    def billboard(markdown, **attrs)
      create(:billboard, body_markdown: markdown, approved: true, published: true, organization: nil, **attrs)
    end

    def attribute_completion(billboard_id, session_start: 1, reset: true)
      [survey.survey_completions, poll.poll_skips].each(&:delete_all) if reset
      described_class.record_response(user: user, poll: poll, session_start: session_start,
                                      billboard_id: billboard_id) do
        poll.poll_skips.find_or_initialize_by(user: user).update!(session_start: session_start)
      end
      survey.survey_completions.reload.sole.billboard_id
    end

    it "credits trailing-slash, case-insensitive, and scheme-relative internal links", :aggregate_failures do
      allow(Subforem).to receive(:cached_domains).and_return(["Community.example.org"])
      [
        billboard("[Survey](/survey/#{survey.slug}/)"),
        billboard("[Survey](https://COMMUNITY.example.org/survey/#{survey.slug})"),
        billboard(%(<a href="//community.example.org/survey/#{survey.slug}">Survey</a>), render_mode: :raw),
      ].each { |source| expect(attribute_completion(source.id)).to eq(source.id) }
    end

    it "credits www redirects only when enabled and rejects unrelated www hosts", :aggregate_failures do
      allow(Subforem).to receive(:cached_domains).and_return(["community.example.org"])
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("REDIRECT_WWW_TO_ROOT").and_return("true")
      source = billboard("[Survey](https://WWW.community.example.org/survey/#{survey.slug})")
      unrelated = billboard("[Survey](https://www.community.example.org.invalid/survey/#{survey.slug})")
      expect(attribute_completion(source.id)).to eq(source.id)
      expect(attribute_completion(unrelated.id)).to be_nil
      allow(ApplicationConfig).to receive(:[]).with("REDIRECT_WWW_TO_ROOT").and_return("false")
      expect(attribute_completion(source.id)).to be_nil
    end

    it "ignores external domains, unpublished billboards, and malformed IDs without losing completion",
       :aggregate_failures do
      expect(attribute_completion(promo.id)).to eq(promo.id)
      [
        billboard(%(<a href="//example.invalid/survey/#{survey.slug}">Survey</a>), render_mode: :raw).id,
        billboard("[Take the survey](https://example.invalid/survey/#{survey.slug})").id,
        billboard("[Take the survey](/survey/#{survey.slug})", published: false).id,
        "#{promo.id}invalid",
      ].each { |source_id| expect(attribute_completion(source_id)).to be_nil }
    end

    it "preserves an unattributed completion on later billboard submissions and lookup failures", :aggregate_failures do
      expect(attribute_completion(nil, session_start: 1)).to be_nil
      expect(attribute_completion(promo.id, session_start: 2, reset: false)).to be_nil
      allow(Billboard).to receive(:approved_and_published).and_raise(Timeout::Error)
      expect(attribute_completion(42, session_start: 3)).to be_nil
    end
  end
end
