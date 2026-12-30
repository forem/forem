require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe EventSignup do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:event, refind: true) { create(:event) }

  describe "associations" do
    it { is_expected.to belong_to(:user) }
    it { is_expected.to belong_to(:event) }
  end

  describe "validations" do
    subject { build(:event_signup, user: user, event: event) }

    it { is_expected.to validate_presence_of(:user_id) }
    it { is_expected.to validate_presence_of(:event_id) }

    it "requires uniqueness of user_id scoped to event_id" do
      create(:event_signup, user: user, event: event)
      duplicate = build(:event_signup, user: user, event: event)
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:user_id]).to include("has already signed up for this event")
    end
  end

  describe "callbacks" do
    describe "initialize_notification_flags" do
      it "sets flags to false if event starts in more than 24 hours" do
        event.update_columns(start_time: 30.hours.from_now, end_time: 32.hours.from_now)
        signup = create(:event_signup, user: user, event: event)
        expect(signup.notified_1_day_before).to be(false)
        expect(signup.notified_1_hour_before).to be(false)
      end

      it "sets notified_1_day_before to true if event starts in less than 23 hours but more than 1 hour" do
        event.update_columns(start_time: 12.hours.from_now, end_time: 14.hours.from_now)
        signup = create(:event_signup, user: user, event: event)
        expect(signup.notified_1_day_before).to be(true)
        expect(signup.notified_1_hour_before).to be(false)
      end

      it "sets notified_1_day_before to true and notified_1_hour_before to false if event starts in less than 1 hour" do
        event.update_columns(start_time: 30.minutes.from_now, end_time: 2.hours.from_now)
        signup = create(:event_signup, user: user, event: event)
        expect(signup.notified_1_day_before).to be(true)
        expect(signup.notified_1_hour_before).to be(false)
      end

      it "sets both flags to true if event has already started" do
        event.update_columns(start_time: 5.minutes.ago, end_time: 1.hour.from_now)
        signup = create(:event_signup, user: user, event: event)
        expect(signup.notified_1_day_before).to be(true)
        expect(signup.notified_1_hour_before).to be(true)
      end
    end

    describe "Callbacks" do
      it "registers #auto_follow_challenge_tags as an after_commit callback" do
        callback_names = described_class._commit_callbacks.filter_map { |cb| cb.filter if cb.kind == :after }
        expect(callback_names).to include(:auto_follow_challenge_tags)
      end
    end
  end

  describe "#auto_follow_challenge_tags" do
    let_it_be(:tag1) { create(:tag, name: "devchallenge") }
    let_it_be(:tag2) { create(:tag, name: "writeathon") }

    def run_auto_follow(target_event)
      build(:event_signup, user: user, event: target_event).__send__(:auto_follow_challenge_tags)
    end

    context "when the event is a challenge" do
      it "auto-follows configured tags and deduplicates or ignores missing and empty entries", :aggregate_failures do
        challenge = build(:event, type_of: :challenge, data: { "auto_follow_tag_names" => "nonexistent_tag" })
        expect { run_auto_follow(challenge) }.not_to change { user.reload.following_tags_count }

        both = build(:event, type_of: :challenge, data: { "auto_follow_tag_names" => "#{tag1.name}, #{tag2.name}" })
        expect { run_auto_follow(both) }.to change { user.reload.following_tags_count }.by(2)
        expect(user.following?(tag1)).to be(true)
        expect(user.following?(tag2)).to be(true)

        user.stop_following(tag1)
        dedup = build(:event, type_of: :challenge,
                              data: { "auto_follow_tag_names" => "  , #{tag1.name}, , #{tag1.name} " })
        expect { run_auto_follow(dedup) }.to change { user.reload.following_tags_count }.by(1)
        expect(user.following?(tag1)).to be(true)
      end

      it "falls back to following the event's first tag if auto_follow_tag_names is empty" do
        event.update_columns(type_of: Event.type_ofs[:challenge])
        event.tags << tag1
        expect { run_auto_follow(event) }.to change { user.reload.following_tags_count }.by(1)
        expect(user.following?(tag1)).to be(true)
      end
    end

    context "when the event is not a challenge" do
      it "does not auto-follow any tags even if configured", :aggregate_failures do
        event.update_columns(type_of: Event.type_ofs[:live_stream], data: { "auto_follow_tag_names" => tag1.name })
        event.tags << tag2
        expect { run_auto_follow(event) }.not_to change { user.reload.following_tags_count }
        expect(user.following?(tag1)).to be(false)
        expect(user.following?(tag2)).to be(false)
      end
    end
  end
end
