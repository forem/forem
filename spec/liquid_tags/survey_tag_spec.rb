require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SurveyTag, type: :liquid_tag do
  describe ".user_authorization_method_name" do
    subject(:result) { described_class.user_authorization_method_name }

    it { is_expected.to be_nil }
  end

  describe "#render" do
    before_all { RequestStore.clear! }

    let_it_be(:survey) { create(:survey) }
    let_it_be(:admin_user) { create(:user, :admin, :without_profile, profile_image: nil) }
    let(:source) { build_stubbed(:article, user: admin_user, with_tags: false, with_main_image: false) }
    let(:liquid_tag_options) { { source: source, user: admin_user } }

    it "does not accept a draft survey or draft poll reference" do
      FeatureFlag.enable(:survey_drafts)
      draft = create(:survey, draft: true)
      draft_poll = create(:poll, survey: draft, poll_options_input_array: %w[Yes No])

      expect do
        Liquid::Template.parse("{% survey #{draft.id} %}", liquid_tag_options)
      end.to raise_error(ActiveRecord::RecordNotFound)
      expect do
        Liquid::Template.parse("{% poll #{draft_poll.id} %}", liquid_tag_options)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "renders survey with polls" do
      result = Liquid::Template.parse("{% survey #{survey.id} %}", liquid_tag_options).render
      expect(result).to include("survey_#{survey.id}")
      expect(result).to include(survey.title)
    end

    it "renders polls with supplementary text" do
      create(:poll, :with_supplementary_text, survey: survey)
      result = Liquid::Template.parse("{% survey #{survey.id} %}", liquid_tag_options).render

      expect(result).to include("option-supplementary-text")
      expect(result).to include("Desc 1")
    end

    it "renders scale polls with horizontal and vertical supplementary text", :aggregate_failures do
      create(:poll, :scale_with_supplementary_text, survey: survey)
      result = Liquid::Template.parse("{% survey #{survey.id} %}", liquid_tag_options).render

      expect(result).to include("scale-supplementary-text-container")
      expect(result).to include("scale-supplementary-text-left")
      expect(result).to include("scale-supplementary-text-right")
      expect(result).to include("scale-supplementary-text-vertical")
      expect(result).to include("scale-supplementary-text-horizontal")
      expect(result).to include("Very dissatisfied")
      expect(result).to include("Very satisfied")
    end

    it "allows non-admin users in non-article contexts" do
      regular_user = build_stubbed(:user, profile_image: nil)
      result = Liquid::Template.parse("{% survey #{survey.id} %}", { source: nil, user: regular_user }).render
      expect(result).to include("survey_#{survey.id}")
    end
  end
end
