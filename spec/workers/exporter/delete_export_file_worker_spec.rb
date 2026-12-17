require "rails_helper"

RSpec.describe Exporter::DeleteExportFileWorker, type: :worker do
  let(:worker) { described_class.new }
  let(:valid_key) { Exporter::S3Storage.generate_key(12, "devto-export-2026-12-08.zip") }

  include_examples "#enqueues_on_correct_queue", "low_priority", ["data_exports/1/test.zip"]

  describe "#perform" do
    before do
      allow(Exporter::S3Storage).to receive(:delete)
    end

    it "deletes the S3 object when S3 storage is enabled and the key is valid" do
      allow(Exporter::S3Storage).to receive(:enabled?).and_return(true)

      worker.perform(valid_key)

      expect(Exporter::S3Storage).to have_received(:delete).with(valid_key)
    end

    it "skips deletion when S3 storage is disabled" do
      allow(Exporter::S3Storage).to receive(:enabled?).and_return(false)

      worker.perform(valid_key)

      expect(Exporter::S3Storage).not_to have_received(:delete)
    end

    it "skips deletion when the S3 key is invalid" do
      allow(Exporter::S3Storage).to receive(:enabled?).and_return(true)

      worker.perform("uploads/articles/some-image.png")

      expect(Exporter::S3Storage).not_to have_received(:delete)
    end
  end
end
