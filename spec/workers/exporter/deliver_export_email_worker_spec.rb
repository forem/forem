require "rails_helper"

RSpec.describe Exporter::DeliverExportEmailWorker, type: :worker do
  let(:worker) { described_class.new }
  let(:valid_key) { Exporter::S3Storage.generate_key(12, "devto-export-2026-12-08.zip") }

  include_examples "#enqueues_on_correct_queue",
                   "medium_priority",
                   ["user@example.com", "data_exports/1/test.zip", 3600]

  describe "#perform" do
    before do
      allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
      allow(Exporter::S3Storage).to receive(:presigned_get_url)
        .with(valid_key, expires_in: 3600)
        .and_return("https://s3.example.com/fresh-signed-url")
    end

    after do
      ActionMailer::Base.deliveries.clear
    end

    it "signs the download link at delivery time and delivers the export email", :aggregate_failures do
      summary = {
        "downloaded_count" => 2,
        "skipped_size_limit_count" => 0,
        "failed_count" => 0,
        "limit_mb" => 500,
        "limit_reached" => false
      }

      worker.perform("user@example.com", valid_key, 3600, summary)

      expect(Exporter::S3Storage).to have_received(:presigned_get_url).with(valid_key, expires_in: 3600)
      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq(["user@example.com"])
      expect(mail.attachments).to be_empty
      expect(mail.html_part.body.to_s).to include("https://s3.example.com/fresh-signed-url")
      expect(mail.html_part.body.to_s).to include("expire in 1 hour")
      expect(mail.html_part.body.to_s).to include("2 post images were included")
    end

    it "does not deliver when the S3 key is invalid" do
      worker.perform("user@example.com", "uploads/not-an-export.zip", 3600)

      expect(ActionMailer::Base.deliveries).to be_empty
    end
  end
end
