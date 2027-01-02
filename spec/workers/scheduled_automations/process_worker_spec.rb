require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ScheduledAutomations::ProcessWorker, type: :worker do
  before_all { RequestStore.clear! }

  describe "#perform" do
    context "when warm welcome badge and community bot exist" do
      let_it_be(:badge) { create(:badge, slug: "warm-welcome", title: "Warm Welcome") }
      let_it_be(:bot) { create(:user, :without_profile, profile_image: nil, type_of: :community_bot) }

      it "creates the automation automatically", :aggregate_failures do
        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(0)

        described_class.new.perform

        automation = ScheduledAutomation.find_by(action: "award_warm_welcome_badge")
        expect(automation).to be_present
        expect(automation.frequency).to eq("weekly")
        expect(automation.frequency_config["day_of_week"]).to eq(5) # Friday
        expect(automation.frequency_config["hour"]).to eq(9)
        expect(automation.frequency_config["minute"]).to eq(0)
        expect(automation.action).to eq("award_warm_welcome_badge")
        expect(automation.service_name).to eq("warm_welcome_badge")
        expect(automation.enabled).to be(true)
        expect(automation.state).to eq("active")
        expect(automation.user).to eq(bot)
      end

      it "schedules next run for Friday at 9 AM" do
        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(0)

        described_class.new.perform

        automation = ScheduledAutomation.find_by(action: "award_warm_welcome_badge")
        expect(automation).to be_present
        expect(automation.next_run_at).to be_present
        expect(automation.next_run_at.wday).to eq(5) # Friday
        expect(automation.next_run_at.hour).to eq(9)
      end

      it "does not create a duplicate automation when one already exists" do
        create(:scheduled_automation,
               user: bot,
               action: "award_warm_welcome_badge",
               service_name: "warm_welcome_badge")
        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(1)

        described_class.new.perform

        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(1)
      end
    end

    context "when warm welcome badge exists without a community bot" do
      let_it_be(:badge) { create(:badge, slug: "warm-welcome", title: "Warm Welcome") }

      it "does not create automation and logs warning" do
        allow(Rails.logger).to receive(:warn)
        expect(User.where(type_of: :community_bot)).to be_empty
        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(0)

        described_class.new.perform

        expect(Rails.logger).to have_received(:warn).with(/No community bot found/)
        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(0)
      end
    end

    context "when warm welcome badge does not exist" do
      it "does not create automation" do
        expect(Badge.id_for_slug("warm-welcome")).to be_nil
        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(0)

        described_class.new.perform

        expect(ScheduledAutomation.where(action: "award_warm_welcome_badge").count).to eq(0)
      end
    end

    context "when executing due automations" do
      let_it_be(:bot) { create(:user, :without_profile, profile_image: nil, type_of: :community_bot) }
      let(:automation) do
        create(:scheduled_automation,
               user: bot,
               service_name: "test_service",
               action: "create_draft",
               frequency: "daily",
               frequency_config: { "hour" => 9, "minute" => 0 },
               next_run_at: 1.hour.ago, # Any time in the past is due
               enabled: true,
               state: "active")
      end

      before do
        allow(ScheduledAutomations::Executor).to receive(:call).and_return(
          ScheduledAutomations::Executor::Result.new(success?: true, article: nil, error_message: nil),
        )
      end

      it "executes automations that are due" do
        automation

        described_class.new.perform

        expect(ScheduledAutomations::Executor).to have_received(:call).with(automation)
      end

      it "does not execute automations that are scheduled for the future" do
        automation # due automation
        future_automation = create(:scheduled_automation,
                                   user: bot,
                                   service_name: "future_service",
                                   action: "create_draft",
                                   frequency: "daily",
                                   frequency_config: { "hour" => 9, "minute" => 0 },
                                   next_run_at: 1.hour.from_now,
                                   enabled: true,
                                   state: "active")

        described_class.new.perform

        # Due automation should be called
        expect(ScheduledAutomations::Executor).to have_received(:call).with(automation)
        # Future automation should NOT be called
        expect(ScheduledAutomations::Executor).not_to have_received(:call).with(future_automation)
      end

      it "executes automations even if they are very past due" do
        very_past_due_automation = create(:scheduled_automation,
                                          user: bot,
                                          service_name: "past_due_service",
                                          action: "create_draft",
                                          frequency: "daily",
                                          frequency_config: { "hour" => 9, "minute" => 0 },
                                          next_run_at: 1.month.ago,
                                          enabled: true,
                                          state: "active")

        described_class.new.perform

        expect(ScheduledAutomations::Executor).to have_received(:call).with(very_past_due_automation)
      end
    end
  end
end
