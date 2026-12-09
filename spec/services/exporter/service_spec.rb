require "rails_helper"
require "zip"

RSpec.describe Exporter::Service, type: :service do
  let(:user) { create(:user) }
  let(:article) { create(:article, user: user) }
  let(:other_user) { create(:user) }
  let(:other_user_article) { create(:article, user: other_user) }

  before do
    allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
  end

  after do
    ApplicationMailer.deliveries.clear
  end

  def valid_instance(user)
    described_class.new(user)
  end

  def extract_zipped_exports(buffer)
    exports = {}

    buffer.rewind
    Zip::InputStream.open(buffer) do |stream|
      loop do
        entry = stream.get_next_entry
        break if entry.blank?

        exports[entry.name] = stream.read
      end
    end

    exports
  end

  describe "EXPORTERS" do
    it "is a list of supported exporters" do
      expect(described_class::EXPORTERS).to eq([Exporter::Articles, Exporter::Comments])
    end
  end

  describe "#initialize" do
    it "accepts a user" do
      service = valid_instance(user)
      expect(service.user).to be(user)
    end
  end

  describe "#export" do
    it "exports a zip file with files" do
      service = valid_instance(article.user)
      zipped_exports = service.export(article.user.email)
      exports = extract_zipped_exports(zipped_exports)
      expect(exports.keys).to eq(["articles.json", "comments.json"])
    end

    it "passes configuration to an exporter" do
      service = valid_instance(article.user)
      zipped_exports = service.export(article.user.email, config: { articles: { slug: article.slug } })
      exports = extract_zipped_exports(zipped_exports)
      expect(exports.length).to eq(described_class::EXPORTERS.size)
    end

    it "fetches the passed config" do
      service = valid_instance(article.user)
      config = double
      allow(config).to receive(:fetch).with(:articles, {}).and_return(slug: article.slug)
      allow(config).to receive(:fetch).with(:comments, {}).and_return({})
      service.export(article.user.email, config: config)
      expect(config).to have_received(:fetch).with(:articles, {})
    end

    context "when emailing the user" do
      it "delivers one email" do
        service = valid_instance(article.user)
        ApplicationMailer.deliveries.clear
        service.export(article.user.email)
        expect(ActionMailer::Base.deliveries.count).to eq(1)
      end

      it "delivers one email to the user's email" do
        service = valid_instance(article.user)
        service.export(article.user.email)
        expect(ActionMailer::Base.deliveries.last.to.first).to eq article.user.email
      end

      it "delivers an email with the export" do
        service = valid_instance(article.user)
        zipped_export = service.export(article.user.email)
        attachment = ActionMailer::Base.deliveries.last.attachments[0].decoded

        exports = extract_zipped_exports(zipped_export)
        expect(exports).to eq(extract_zipped_exports(StringIO.new(attachment)))
      end
    end

    context "when emailing an admin" do
      it "delivers one email to the contact admin email" do
        admin_email = "admin@example.com"
        allow(ForemInstance).to receive(:email).and_return(admin_email)
        service = valid_instance(article.user)
        service.export(admin_email)
        expect(ActionMailer::Base.deliveries.last.to.first).to eq admin_email
      end
    end

    it "sets the requested flag as false" do
      service = valid_instance(article.user)
      service.export(article.user.email)
      expect(user.export_requested).to be(false)
    end

    it "sets the exported at datetime as the current one" do
      Timecop.freeze(Time.current) do
        service = valid_instance(article.user)
        service.export(article.user.email)
        expect(user.exported_at).to eq(Time.current)
      end
    end

    context "when include_images is true" do
      let(:png_bytes) { "\x89PNG\r\n\x1a\nPNGDATA".b }
      let(:image_url) { "https://img.example/post-pic.png" }
      let!(:article_with_image) do
        art = create(:article, user: user, main_image: nil)
        art.update_column(:processed_html, "<p><img src='#{image_url}'></p>")
        art
      end

      before do
        allow(Addrinfo).to receive(:getaddrinfo).and_call_original
        allow(Addrinfo).to receive(:getaddrinfo)
          .with("img.example", nil, nil, :STREAM)
          .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])
        stub_request(:get, image_url)
          .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })
      end

      it "bundles downloaded images and manifest without mutating articles.json when S3 is disabled",
         :aggregate_failures do
        allow(Exporter::S3Storage).to receive(:enabled?).and_return(false)

        service = valid_instance(user)
        zipped_exports = service.export(user.email, include_images: true)
        exports = extract_zipped_exports(zipped_exports)

        expect(exports.keys).to contain_exactly(
          "articles.json",
          "comments.json",
          "images/0001-post-pic.png",
          "images/manifest.json",
        )
        expect(exports["images/0001-post-pic.png"]).to eq(png_bytes)

        exported_article = JSON.parse(exports["articles.json"]).detect { |a| a["slug"] == article_with_image.slug }
        expect(exported_article["processed_html"]).to include(image_url)

        mail = ActionMailer::Base.deliveries.last
        expect(mail.attachments.size).to eq(1)
        expect(mail.text_part.body.to_s).to include("1 post image was included")
      ensure
        zipped_exports&.close!
      end

      it "uploads to S3, emails an expiring download link, and schedules cleanup when S3 is enabled",
         :aggregate_failures do
        s3_key = Exporter::S3Storage.generate_key(user.id, "devto-export-#{Date.current.iso8601}.zip")
        allow(Exporter::S3Storage).to receive_messages(
          enabled?: true,
          generate_key: s3_key,
          upload: s3_key,
          presigned_get_url: "https://s3.example.com/presigned-export",
          default_ttl: 7.days.to_i,
        )
        allow(Exporter::DeleteExportFileWorker).to receive(:perform_in)

        service = valid_instance(user)
        zipped_exports = service.export(user.email, include_images: true)

        expect(Exporter::S3Storage).to have_received(:upload).with(
          zipped_exports,
          s3_key: s3_key,
          filename: "devto-export-#{Date.current.iso8601}.zip",
        )
        expect(Exporter::DeleteExportFileWorker).to have_received(:perform_in).with(7.days.to_i + 1.hour, s3_key)

        mail = ActionMailer::Base.deliveries.last
        expect(mail.attachments).to be_empty
        expect(mail.html_part.body.to_s).to include("https://s3.example.com/presigned-export")
        expect(mail.html_part.body.to_s).to include("expire in 7 days")
        expect(mail.html_part.body.to_s).to include("1 post image was included")
      ensure
        zipped_exports&.close!
      end

      it "reports limit-reached details in the email when images exceed the configured cap", :aggregate_failures do
        allow(Exporter::S3Storage).to receive(:enabled?).and_return(false)

        service = valid_instance(user)
        zipped_exports = service.export(user.email, include_images: true, config: { images: { max_bytes: 4 } })
        exports = extract_zipped_exports(zipped_exports)

        manifest = JSON.parse(exports["images/manifest.json"])
        expect(manifest["limit_reached"]).to be(true)
        expect(manifest["skipped_size_limit_count"]).to eq(1)

        mail = ActionMailer::Base.deliveries.last
        expect(mail.text_part.body.to_s).to include("1 additional image was skipped")
      ensure
        zipped_exports&.close!
      end
    end

    context "when include_images is false and the archive exceeds the email attachment threshold" do
      it "uploads to S3 and emails a presigned download link when S3 is enabled", :aggregate_failures do
        s3_key = Exporter::S3Storage.generate_key(article.user.id, "devto-export-#{Date.current.iso8601}.zip")
        allow(Exporter::S3Storage).to receive_messages(
          enabled?: true,
          email_attachment_max_bytes: 1,
          generate_key: s3_key,
          upload: s3_key,
          presigned_get_url: "https://s3.example.com/large-json-export",
          default_ttl: 7.days.to_i,
        )
        allow(Exporter::DeleteExportFileWorker).to receive(:perform_in)

        service = valid_instance(article.user)
        zipped_exports = service.export(article.user.email)

        mail = ActionMailer::Base.deliveries.last
        expect(mail.attachments).to be_empty
        expect(mail.html_part.body.to_s).to include("https://s3.example.com/large-json-export")
      ensure
        zipped_exports&.close!
      end
    end
  end
end
