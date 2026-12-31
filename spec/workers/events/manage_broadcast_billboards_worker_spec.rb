require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Events::ManageBroadcastBillboardsWorker, type: :worker do
  describe "#perform" do
    context "with active, expired, and upcoming broadcast events" do
      let_it_be(:past_event) do
        RequestStore.clear!
        create(:event, start_time: 2.hours.ago, end_time: 1.hour.ago,
                       broadcast_config: "global_broadcast", published: true)
      end
      let_it_be(:active_event) do
        create(:event, start_time: 5.minutes.ago, end_time: 1.hour.from_now,
                       broadcast_config: "tagged_broadcast", published: true)
      end
      let_it_be(:future_event) do
        create(:event, start_time: 1.hour.from_now, end_time: 2.hours.from_now,
                       broadcast_config: "global_broadcast", published: true)
      end
      let_it_be(:no_broadcast_event) do
        create(:event, start_time: 5.minutes.ago, end_time: 1.hour.from_now,
                       broadcast_config: "no_broadcast", published: true)
      end

      let_it_be(:past_billboard, refind: true) do
        create(:billboard, event: past_event, approved: true, published: true)
      end
      let_it_be(:active_billboard, refind: true) do
        create(:billboard, event: active_event, approved: false, published: true)
      end
      let_it_be(:future_billboard, refind: true) do
        create(:billboard, event: future_event, approved: false, published: true)
      end
      let_it_be(:no_broadcast_billboard, refind: true) do
        create(:billboard, event: no_broadcast_event, approved: true, published: true)
      end
      let_it_be(:standard_billboard, refind: true) { create(:billboard, event: nil, approved: true) }
      let_it_be(:future_billboard_approved, refind: true) do
        create(:billboard, event: future_event, approved: true, published: true)
      end

      it "approves billboards for active broadcast events and unapproves for expired ones, leaving upcoming ones alone",
         :aggregate_failures do
        described_class.new.perform

        expect(active_billboard.reload.approved).to be(true)
        expect(past_billboard.reload.approved).to be(false)
        expect(past_billboard.reload.published).to be(false)

        # Future/upcoming events should be untouched
        expect(future_billboard.reload.approved).to be(false)
        expect(future_billboard.reload.published).to be(true)
        expect(future_billboard_approved.reload.approved).to be(true)
        expect(future_billboard_approved.reload.published).to be(true)

        # Standard billboards remain untouched
        expect(standard_billboard.reload.approved).to be(true)
      end

      it "purges edge caches when toggling statuses", :aggregate_failures do
        allow(EdgeCache::PurgeByKey).to receive(:call)

        described_class.new.perform

        expect(EdgeCache::PurgeByKey)
          .to have_received(:call).with("main_app_home_page", fallback_paths: "/").at_least(:once)
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(active_billboard.record_key).once
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(past_billboard.record_key).once
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(no_broadcast_billboard.record_key).once
      end
    end

    context "when right at the border constraints" do
      let(:border_start_event) do
        create(:event, start_time: 14.minutes.from_now, end_time: 2.hours.from_now,
                       broadcast_config: "global_broadcast", published: true)
      end
      let(:border_end_event) do
        create(:event, start_time: 2.hours.ago, end_time: 4.minutes.from_now,
                       broadcast_config: "global_broadcast", published: true)
      end
      let!(:border_start_bb) { create(:billboard, event: border_start_event, approved: false, published: true) }
      let!(:border_end_bb) { create(:billboard, event: border_end_event, approved: true, published: true) }

      it "approves exactly within 15 bounds, and disables exactly after 5 boundary limits", :aggregate_failures do
        described_class.new.perform
        expect(border_start_bb.reload.approved).to be(true) # <= 15.minutes
        expect(border_end_bb.reload.approved).to be(false) # <= 5.minutes before end time
        expect(border_end_bb.reload.published).to be(false)
      end
    end

    context "with manual broadcast termination" do
      let_it_be(:holding_event) do
        RequestStore.clear!
        create(:event, start_time: 2.hours.ago, end_time: 1.hour.ago, broadcast_config: "global_broadcast",
                       published: true, manual_broadcast_end: true, broadcast_ended_at: nil)
      end
      let_it_be(:holding_billboard, refind: true) do
        create(:billboard, event: holding_event, approved: true, published: true)
      end
      let_it_be(:terminated_event) do
        create(:event, start_time: 2.hours.ago, end_time: 1.hour.ago, broadcast_config: "global_broadcast",
                       published: true, manual_broadcast_end: true, broadcast_ended_at: 30.minutes.ago)
      end
      let_it_be(:terminated_billboard, refind: true) do
        create(:billboard, event: terminated_event, approved: true, published: true)
      end

      it "keeps billboards approved past end_time if manual_broadcast_end is true and broadcast_ended_at is nil" do
        described_class.new.perform
        expect(holding_billboard.reload.approved).to be(true)
      end

      it "unapproves and unpublishes billboards if broadcast_ended_at is present", :aggregate_failures do
        described_class.new.perform
        expect(terminated_billboard.reload.approved).to be(false)
        expect(terminated_billboard.reload.published).to be(false)
      end
    end
  end
end
