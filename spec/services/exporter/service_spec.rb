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

    it "writes a valid zip central directory readable via Zip::File", :aggregate_failures do
      service = valid_instance(article.user)
      zipped_exports = service.export(article.user.email)

      Zip::File.open(zipped_exports.path) do |zip_file|
        expect(zip_file.map(&:name)).to eq(["articles.json", "comments.json"])
        exported_articles = JSON.parse(zip_file.read("articles.json"))
        expect(exported_articles.pluck("slug")).to include(article.slug)
      end
    ensure
      zipped_exports&.close!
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

      it "uploads to S3, schedules cleanup, and enqueues DeliverExportEmailWorker when S3 is enabled",
         :aggregate_failures do
        allow(Settings::General).to receive(:app_domain).and_return("community.example.org")
        expected_filename = "communityexampleorg-export-#{Date.current.iso8601}.zip"
        s3_key = Exporter::S3Storage.generate_key(user.id, expected_filename)
        allow(Exporter::S3Storage).to receive_messages(
          enabled?: true,
          generate_key: s3_key,
          upload: s3_key,
          default_ttl: 7.days.to_i,
        )
        allow(Exporter::DeleteExportFileWorker).to receive(:perform_in)
        allow(Exporter::DeliverExportEmailWorker).to receive(:perform_async)

        service = valid_instance(user)
        zipped_exports = service.export(user.email, include_images: true)

        expect(Exporter::S3Storage).to have_received(:generate_key).with(user.id, expected_filename)
        expect(Exporter::S3Storage).to have_received(:upload).with(
          zipped_exports,
          s3_key: s3_key,
          filename: expected_filename,
        )
        expect(Exporter::DeleteExportFileWorker).to have_received(:perform_in)
          .with(7.days.to_i + Exporter::S3Storage::CLEANUP_GRACE_PERIOD, s3_key)
        expect(Exporter::DeliverExportEmailWorker).to have_received(:perform_async).with(
          user.email,
          s3_key,
          7.days.to_i,
          a_hash_including("downloaded_count" => 1, "limit_reached" => false),
        )
        expect(ActionMailer::Base.deliveries).to be_empty
      ensure
        zipped_exports&.close!
      end

      it "deletes the uploaded S3 object if scheduling cleanup or delivery fails", :aggregate_failures do
        s3_key = Exporter::S3Storage.generate_key(user.id, described_class.export_filename)
        allow(Exporter::S3Storage).to receive_messages(
          enabled?: true,
          generate_key: s3_key,
          upload: s3_key,
          default_ttl: 7.days.to_i,
        )
        allow(Exporter::S3Storage).to receive(:delete)
        allow(Exporter::DeleteExportFileWorker).to receive(:perform_in).and_raise(Redis::CannotConnectError)

        service = valid_instance(user)
        expect { service.export(user.email, include_images: true) }.to raise_error(Redis::CannotConnectError)
        expect(Exporter::S3Storage).to have_received(:delete).with(s3_key)
      end

      it "caps image downloads to email_attachment_max_bytes when S3 is disabled", :aggregate_failures do
        allow(Exporter::S3Storage).to receive_messages(
          enabled?: false,
          email_attachment_max_bytes: described_class::EMAIL_ATTACHMENT_OVERHEAD_BYTES + 10.kilobytes,
        )
        large_image_bytes = "X" * 20.kilobytes
        stub_request(:get, image_url)
          .to_return(status: 200, body: large_image_bytes, headers: { "Content-Type" => "image/png" })

        service = valid_instance(user)
        zipped_exports = service.export(user.email, include_images: true)
        exports = extract_zipped_exports(zipped_exports)

        manifest = JSON.parse(exports["images/manifest.json"])
        expect(manifest["limit_reached"]).to be(true)
        expect(manifest["downloaded_count"]).to eq(0)
        expect(manifest["skipped_size_limit_count"]).to eq(1)
        expect(zipped_exports.size).to be <= Exporter::S3Storage.email_attachment_max_bytes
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
        expect(mail.text_part.body.to_s).to include("No post images were included in your export")
        expect(mail.text_part.body.to_s).to include("1 additional image was skipped")
      ensure
        zipped_exports&.close!
      end
    end

    context "when include_images is false and the archive exceeds the email attachment threshold" do
      it "uploads to S3 and enqueues DeliverExportEmailWorker when S3 is enabled", :aggregate_failures do
        s3_key = Exporter::S3Storage.generate_key(article.user.id, described_class.export_filename)
        allow(Exporter::S3Storage).to receive_messages(
          enabled?: true,
          email_attachment_max_bytes: 1,
          generate_key: s3_key,
          upload: s3_key,
          default_ttl: 7.days.to_i,
        )
        allow(Exporter::DeleteExportFileWorker).to receive(:perform_in)
        allow(Exporter::DeliverExportEmailWorker).to receive(:perform_async)

        service = valid_instance(article.user)
        zipped_exports = service.export(article.user.email)

        expect(Exporter::DeliverExportEmailWorker).to have_received(:perform_async)
          .with(article.user.email, s3_key, 7.days.to_i, nil)
      ensure
        zipped_exports&.close!
      end

      it "raises ArchiveTooLargeError instead of attaching when S3 is disabled" do
        allow(Exporter::S3Storage).to receive_messages(enabled?: false, email_attachment_max_bytes: 1)

        service = valid_instance(article.user)
        expect { service.export(article.user.email) }.to raise_error(described_class::ArchiveTooLargeError)
        expect(ActionMailer::Base.deliveries).to be_empty
      end
    end
  end

  describe ".export_filename" do
    let(:export_date) { Date.new(2026, 12, 9) }

    it "keeps dev.to condensed as devto and condenses other Forem domains consistently", :aggregate_failures do
      {
        "dev.to" => "devto-export-2026-12-09.zip",
        "DEV.TO" => "devto-export-2026-12-09.zip",
        "forem.dev" => "foremdev-export-2026-12-09.zip",
        "community.codenewbie.org" => "communitycodenewbieorg-export-2026-12-09.zip",
        "my-forem.co.uk" => "myforemcouk-export-2026-12-09.zip",
        "www.example.com" => "examplecom-export-2026-12-09.zip",
        "www.to" => "wwwto-export-2026-12-09.zip",
        "localhost:3000" => "localhost-export-2026-12-09.zip",
        "https://community.example.com:8443/feed" => "communityexamplecom-export-2026-12-09.zip",
        "http://dev.to:invalid" => "devto-export-2026-12-09.zip"
      }.each do |domain, expected|
        allow(Settings::General).to receive(:app_domain).and_return(domain)
        expect(described_class.export_filename(export_date)).to eq(expected)
      end
    end

    it "uses the default test APP_DOMAIN when app_domain is not overridden" do
      expect(described_class.export_filename(export_date)).to eq("foremtest-export-2026-12-09.zip")
    end

    it "falls back to ApplicationConfig APP_DOMAIN when Settings::General.app_domain is blank" do
      allow(Settings::General).to receive(:app_domain).and_return("")
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("APP_DOMAIN").and_return("code.example.org")

      expect(described_class.export_filename(export_date)).to eq("codeexampleorg-export-2026-12-09.zip")
    end

    it "falls back to forem when no usable domain is present", :aggregate_failures do
      allow(Settings::General).to receive(:app_domain).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("APP_DOMAIN").and_return(nil)

      expect(described_class.export_filename(export_date)).to eq("forem-export-2026-12-09.zip")
      expect(described_class.export_filename(export_date, domain: "...")).to eq("forem-export-2026-12-09.zip")
    end
  end

  describe ".effective_image_limit_mb" do
    it "returns Settings::General.export_images_max_size_mb when S3 is enabled and attachment cap otherwise",
       :aggregate_failures do
      allow(Exporter::S3Storage).to receive(:enabled?).and_return(true)
      expect(described_class.effective_image_limit_mb).to eq(500)

      allow(Exporter::S3Storage).to receive_messages(enabled?: false, email_attachment_max_bytes: 5.megabytes)
      expect(described_class.effective_image_limit_mb).to eq(5)
    end
  end
end
