require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ExportContentWorker, type: :worker do
  let(:worker) { subject }

  include_examples "#enqueues_on_correct_queue", "medium_priority", [9999]

  describe "#perform_now" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let(:exporter_service) { instance_double(Exporter::Service) }

    before do
      allow(Exporter::Service).to receive(:new).and_return(exporter_service)
      allow(exporter_service).to receive(:export)
    end

    it "calls the service with include_images false by default" do
      worker.perform(user.id, user.email)
      expect(exporter_service).to have_received(:export).with(user.email, include_images: false).once
    end

    it "forwards include_images true when requested" do
      worker.perform(user.id, user.email, true)
      expect(exporter_service).to have_received(:export).with(user.email, include_images: true).once
    end

    it "closes and unlinks the returned tempfile" do
      tempfile = Tempfile.new(["export-worker-spec", ".zip"], binmode: true)
      allow(exporter_service).to receive(:export).and_return(tempfile)

      worker.perform(user.id, user.email, true)

      expect(tempfile.closed?).to be(true)
    end

    it "doesn't call the service if non existent user ID is given" do
      worker.perform(9999, user.email)
      expect(exporter_service).not_to have_received(:export)
    end

    it "rescues ArchiveTooLargeError without retrying and clears export_requested", :aggregate_failures do
      user.update!(export_requested: true)
      allow(exporter_service).to receive(:export).and_raise(Exporter::Service::ArchiveTooLargeError, "too big")

      expect { worker.perform(user.id, user.email, true) }.not_to raise_error
      expect(user.reload.export_requested).to be(false)
    end

    it "clears export_requested once retries are exhausted so the user can request again" do
      user.update!(export_requested: true)

      described_class.sidekiq_retries_exhausted_block.call({ "args" => [user.id, user.email, true] }, StandardError.new)

      expect(user.reload.export_requested).to be(false)
    end
  end
end
