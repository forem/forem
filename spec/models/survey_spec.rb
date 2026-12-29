require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/NestedGroups
RSpec.describe Survey do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:survey, refind: true) { create(:survey, allow_resubmission: true) }
  let_it_be(:poll1, refind: true) { create(:poll, survey: survey, type_of: :single_choice) }
  let_it_be(:poll2, refind: true) { create(:poll, survey: survey, type_of: :text_input) }
  let_it_be(:option1, refind: true) { create(:poll_option, poll: poll1, markdown: "Option 1") }

  describe "private drafts" do
    include ActiveSupport::Testing::TimeHelpers

    before { FeatureFlag.enable(:survey_drafts) }

    it "deletes draft polls instead of detaching them as standalone polls" do
      draft = create(:survey, draft: true)
      poll = create(:poll, survey: draft)

      expect { draft.destroy! }.to change { Poll.exists?(poll.id) }.from(true).to(false)
    end

    it "keeps a draft private when its configured completion date has passed" do
      draft = create(:survey, draft: true, target_completion_date: 1.day.from_now)

      travel 2.days do
        expect(draft.update(active: true)).to be(false)
        expect(draft).to be_draft
        expect(draft.reload).to have_attributes(draft: true, active: false)
      end
    end

    it "calculates the default email rate at launch instead of draft creation" do
      freeze_time do
        draft = create(:survey, draft: true, target_response_count: 100, target_completion_date: 5.days.from_now)
        expect(draft.daily_email_distributions).to eq(0)

        travel 4.days
        draft.update!(active: true)
        expect(draft.reload.daily_email_distributions).to eq(20_000)
      end
    end

    it "queues generation of email context after launch, not while drafting" do
      stub_const("Ai::Base::DEFAULT_KEY", "test")
      allow(Surveys::GenerateEmailContextWorker).to receive(:perform_async)
      draft = create(:survey, draft: true)
      create(:poll, survey: draft)
      draft.update!(title: "Updated draft")
      expect(Surveys::GenerateEmailContextWorker).not_to have_received(:perform_async)

      draft.update!(active: true)
      expect(Surveys::GenerateEmailContextWorker).to have_received(:perform_async).with(draft.id).once
    end

    it "does not allow reverting a launched survey back to draft" do
      launched = create(:survey, draft: false, active: false)

      expect(launched.update(draft: true)).to be(false)
      expect(launched.errors[:draft]).to be_present
      expect(launched.reload).not_to be_draft
    end
  end

  describe "#slug" do
    it "is generated from title on create" do
      survey = create(:survey, title: "My Great Survey")
      expect(survey.slug).to be_present
      expect(survey.slug).to start_with("my-great-survey-")
    end

    it "is not regenerated on update" do
      survey = create(:survey, title: "My Great Survey")
      original_slug = survey.slug
      survey.update(title: "New Title")
      expect(survey.slug).to eq(original_slug)
    end

    it "can be updated manually" do
      survey = create(:survey, title: "My Great Survey")
      survey.update(slug: "custom-slug")
      expect(survey.slug).to eq("custom-slug")
    end

    it "rotates old slugs on update" do
      survey = create(:survey, title: "Original Title")
      slug1 = survey.slug

      survey.update(slug: "slug-2")
      expect(survey.slug).to eq("slug-2")
      expect(survey.old_slug).to eq(slug1)
      expect(survey.old_old_slug).to be_nil

      survey.update(slug: "slug-3")
      expect(survey.slug).to eq("slug-3")
      expect(survey.old_slug).to eq("slug-2")
      expect(survey.old_old_slug).to eq(slug1)
    end

    it "validates uniqueness" do
      create(:survey, slug: "taken-slug")
      survey = build(:survey, slug: "taken-slug")
      expect(survey).not_to be_valid
      expect(survey.errors[:slug]).to include("has already been taken")
    end

    it "allows nil slug" do
      survey = build(:survey, slug: nil)
      expect(survey).to be_valid
    end
  end

  describe "#to_param" do
    it "returns id" do
      expect(survey.to_param).to eq(survey.id.to_s)
    end
  end

  describe "#completed_by_user?" do
    context "when user has not responded to any polls" do
      it "returns false" do
        # Ensure polls are created
        expect(poll1).to be_persisted
        expect(poll2).to be_persisted

        expect(survey.completed_by_user?(user)).to be false
      end
    end

    context "when user has responded to some polls but not all" do
      before do
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
      end

      it "returns false" do
        expect(survey.completed_by_user?(user)).to be false
      end

      it "returns false when multiple options on a single multiple-choice poll equal total poll count" do
        mc_poll = create(:poll, :multiple_choice, survey: survey)
        mc_opt1 = mc_poll.poll_options.first
        mc_opt2 = mc_poll.poll_options.second
        mc_opt3 = create(:poll_option, poll: mc_poll, markdown: "Option 3")

        # Survey has 3 polls (poll1, poll2, mc_poll). User selects 3 options on mc_poll alone.
        expect(survey.polls.count).to eq(3)
        create(:poll_vote, user: user, poll: mc_poll, poll_option: mc_opt1, session_start: 1)
        create(:poll_vote, user: user, poll: mc_poll, poll_option: mc_opt2, session_start: 1)
        create(:poll_vote, user: user, poll: mc_poll, poll_option: mc_opt3, session_start: 1)

        expect(survey.completed_by_user?(user)).to be false
      end
    end

    context "when user has responded to all polls" do
      before do
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
        create(:poll_text_response, user: user, poll: poll2, text_content: "Test response", session_start: 1)
      end

      it "returns true" do
        expect(survey.completed_by_user?(user)).to be true
      end
    end

    context "when user has responded to all polls but in different sessions" do
      before do
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
        create(:poll_text_response, user: user, poll: poll2, text_content: "Test response", session_start: 2)
      end

      it "returns false (only counts responses in the same session)" do
        expect(survey.completed_by_user?(user)).to be false
      end
    end

    context "when survey has no polls" do
      let(:survey) { create(:survey, allow_resubmission: true) }

      it "returns true" do
        expect(survey.completed_by_user?(user)).to be true
      end
    end
  end

  describe "#can_user_submit?" do
    context "when allow_resubmission is true" do
      it "always returns true" do
        expect(survey.can_user_submit?(user)).to be true
      end

      it "returns true even when user has completed the survey" do
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
        create(:poll_text_response, user: user, poll: poll2, text_content: "Test response", session_start: 1)

        expect(survey.can_user_submit?(user)).to be true
      end
    end

    context "when allow_resubmission is false" do
      before { survey.update!(allow_resubmission: false) }

      context "when user has not completed the survey" do
        it "returns true" do
          # Ensure polls are created
          expect(poll1).to be_persisted
          expect(poll2).to be_persisted
          expect(survey.can_user_submit?(user)).to be true
        end
      end

      context "when user has completed the survey" do
        before do
          create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
          create(:poll_text_response, user: user, poll: poll2, text_content: "Test response", session_start: 1)
        end

        it "returns false" do
          expect(survey.can_user_submit?(user)).to be false
        end
      end
    end

    context "when user is nil" do
      it "returns true" do
        expect(survey.can_user_submit?(nil)).to be true
      end
    end
  end

  describe "#get_latest_session" do
    context "when user has no responses" do
      it "returns 0" do
        expect(survey.get_latest_session(user)).to eq(0)
      end
    end

    context "when user has responses in multiple sessions" do
      before do
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 5)
        create(:poll_text_response, user: user, poll: poll2, text_content: "Test", session_start: 3)
      end

      it "returns the highest session number" do
        expect(survey.get_latest_session(user)).to eq(5)
      end
    end

    context "when survey has no polls" do
      let(:survey) { create(:survey, allow_resubmission: true) }

      it "returns 0" do
        expect(survey.get_latest_session(user)).to eq(0)
      end
    end
  end

  describe "#generate_new_session" do
    context "when user has no previous sessions" do
      it "returns 1" do
        expect(survey.generate_new_session(user)).to eq(1)
      end
    end

    context "when user has previous sessions" do
      before do
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 3)
      end

      it "returns the next session number" do
        expect(survey.generate_new_session(user)).to eq(4)
      end
    end
  end

  describe "target features" do
    describe "#target_based?" do
      it "returns true if both target response count and completion date are present" do
        survey = build(:survey, target_response_count: 100, target_completion_date: 5.days.from_now)
        expect(survey.target_based?).to be true
      end

      it "returns false if target response count is zero/nil or completion date is nil" do
        survey1 = build(:survey, target_response_count: 0, target_completion_date: 5.days.from_now)
        survey2 = build(:survey, target_response_count: 100, target_completion_date: nil)
        expect(survey1.target_based?).to be false
        expect(survey2.target_based?).to be false
      end
    end

    describe "validations" do
      it "validates target_response_count is a non-negative integer" do
        survey = build(:survey, target_response_count: -5)
        expect(survey).not_to be_valid
        expect(survey.errors[:target_response_count]).to include("must be greater than or equal to 0")

        survey.target_response_count = 5.5
        expect(survey).not_to be_valid

        survey.target_response_count = 5
        expect(survey).to be_valid
      end

      it "validates target_completion_date is in the future on create/update if changed" do
        survey = build(:survey, target_completion_date: 1.day.ago)
        expect(survey).not_to be_valid
        expect(survey.errors[:target_completion_date]).to include("must be in the future")

        survey = create(:survey, target_completion_date: 2.days.from_now)
        # updating without changing date is valid
        survey.title = "Updated Title"
        expect(survey).to be_valid
      end
    end

    describe "default send rate calculation" do
      it "sets default daily_email_distributions based on target and time remaining" do
        # 100 completions needed over 5 days (120 hours) = 20 completions/day.
        # At 1 completion per 200 sends, rate should be 20 * 200 = 4000.
        now = Time.zone.now
        allow(Time).to receive(:current).and_return(now)

        survey = create(
          :survey,
          target_response_count: 100,
          target_completion_date: now + 120.hours,
          daily_email_distributions: 0,
        )
        expect(survey.daily_email_distributions).to eq(4000)
      end

      it "does not overwrite non-zero daily_email_distributions" do
        survey = create(
          :survey,
          target_response_count: 100,
          target_completion_date: 120.hours.from_now,
          daily_email_distributions: 15,
        )
        expect(survey.daily_email_distributions).to eq(15)
      end
    end

    describe "AI context generation callback" do
      before do
        allow(Surveys::GenerateEmailContextWorker).to receive(:perform_async)
      end

      context "when extra_email_context_paragraph is blank" do
        let(:survey) { build(:survey, extra_email_context_paragraph: nil) }

        context "when Ai::Base::DEFAULT_KEY is present and polls are present" do
          before do
            stub_const("Ai::Base::DEFAULT_KEY", "dummy-key")
            survey.polls.build(prompt_markdown: "Question 1", type_of: :text_input)
          end

          it "enqueues the background context generator worker" do
            survey.save!
            expect(Surveys::GenerateEmailContextWorker).to have_received(:perform_async).with(survey.id)
          end
        end

        context "when Ai::Base::DEFAULT_KEY is nil" do
          before do
            stub_const("Ai::Base::DEFAULT_KEY", nil)
            survey.polls.build(prompt_markdown: "Question 1", type_of: :text_input)
          end

          it "does not enqueue the context generator worker" do
            survey.save!
            expect(Surveys::GenerateEmailContextWorker).not_to have_received(:perform_async)
          end
        end

        context "when polls are empty" do
          before do
            stub_const("Ai::Base::DEFAULT_KEY", "dummy-key")
          end

          it "does not enqueue the context generator worker" do
            survey.save!
            expect(Surveys::GenerateEmailContextWorker).not_to have_received(:perform_async)
          end
        end
      end

      context "when extra_email_context_paragraph is not blank" do
        let(:survey) { build(:survey, extra_email_context_paragraph: "Existing context") }

        before do
          stub_const("Ai::Base::DEFAULT_KEY", "dummy-key")
          survey.polls.build(prompt_markdown: "Question 1", type_of: :text_input)
        end

        it "does not enqueue the context generator worker" do
          survey.save!
          expect(Surveys::GenerateEmailContextWorker).not_to have_received(:perform_async)
        end
      end
    end
  end

  describe "#extra_email_context_html" do
    it "returns nil when extra_email_context_paragraph is nil or blank" do
      expect(build(:survey, extra_email_context_paragraph: nil).extra_email_context_html).to be_nil
      expect(build(:survey, extra_email_context_paragraph: "").extra_email_context_html).to be_nil
      expect(build(:survey, extra_email_context_paragraph: "   ").extra_email_context_html).to be_nil
    end

    it "formats plain text wrapped in a paragraph" do
      survey = build(:survey, extra_email_context_paragraph: "This is a quick survey.")
      expect(survey.extra_email_context_html).to eq("<p>This is a quick survey.</p>")
    end

    it "renders markdown formatting as HTML" do
      survey = build(:survey, extra_email_context_paragraph: "This is *quick* with a [link](https://dev.to).")
      expect(survey.extra_email_context_html).to eq('<p>This is <em>quick</em> with a <a href="https://dev.to">link</a>.</p>')
    end

    it "preserves safe HTML tags and attributes" do
      context = '<p><a href="https://dev.to" target="_blank" rel="noopener noreferrer"><strong>post</strong></a></p>'
      survey = build(:survey, extra_email_context_paragraph: context)
      expect(survey.extra_email_context_html).to eq(context)
    end

    it "strips unsafe tags and event handlers" do
      context = '<p>Hello <script>alert("xss")</script><a href="https://dev.to" onclick="steal()">link</a></p>'
      survey = build(:survey, extra_email_context_paragraph: context)
      expect(survey.extra_email_context_html).not_to include("<script>")
      expect(survey.extra_email_context_html).not_to include("onclick")
      expect(survey.extra_email_context_html).to include('<a href="https://dev.to">link</a>')
    end
  end
end
# rubocop:enable RSpec/NestedGroups
