require "rails_helper"

RSpec.describe Exporter::S3Storage, type: :service do
  after do
    described_class.reset_storage!
  end

  def stub_aws_config
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("AWS_ID").and_return("test-id")
    allow(ApplicationConfig).to receive(:[]).with("AWS_SECRET").and_return("test-secret")
    allow(ApplicationConfig).to receive(:[]).with("AWS_UPLOAD_REGION").and_return("us-east-1")
    allow(ApplicationConfig).to receive(:[]).with("AWS_DEFAULT_REGION").and_return(nil)
    allow(ApplicationConfig).to receive(:[]).with("AWS_EXPORTS_BUCKET_NAME").and_return("exports-bucket")
    allow(ApplicationConfig).to receive(:[]).with("AWS_BUCKET_NAME").and_return("public-media-bucket")
    allow(ApplicationConfig).to receive(:[]).with("AWS_ENDPOINT").and_return(nil)
    allow(ApplicationConfig).to receive(:[]).with("AWS_PATH_STYLE").and_return(nil)
  end

  describe ".enabled?" do
    it "returns true when AWS_ID and dedicated AWS_EXPORTS_BUCKET_NAME are configured" do
      stub_aws_config
      expect(described_class.enabled?).to be(true)
    end

    it "returns false when AWS_EXPORTS_BUCKET_NAME is unset even if public AWS_BUCKET_NAME is configured" do
      stub_aws_config
      allow(ApplicationConfig).to receive(:[]).with("AWS_EXPORTS_BUCKET_NAME").and_return(nil)

      expect(described_class.enabled?).to be(false)
    end

    it "returns false when AWS_ID is missing" do
      stub_aws_config
      allow(ApplicationConfig).to receive(:[]).with("AWS_ID").and_return(nil)

      expect(described_class.enabled?).to be(false)
    end
  end

  describe ".email_attachment_max_bytes" do
    it "defaults to 5 MB" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("EXPORT_EMAIL_ATTACHMENT_MAX_BYTES").and_return(nil)

      expect(described_class.email_attachment_max_bytes).to eq(5.megabytes)
    end

    it "respects a valid EXPORT_EMAIL_ATTACHMENT_MAX_BYTES override" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("EXPORT_EMAIL_ATTACHMENT_MAX_BYTES").and_return("10485760")

      expect(described_class.email_attachment_max_bytes).to eq(10.megabytes)
    end

    it "keeps the Base64-encoded attachment under Customer.io's 2,548 KB request limit", :aggregate_failures do
      allow(ForemInstance).to receive(:customerio_enabled?).and_return(true)
      allow(ApplicationConfig).to receive(:[]).and_call_original

      [nil, "10485760"].each do |configured|
        allow(ApplicationConfig).to receive(:[]).with("EXPORT_EMAIL_ATTACHMENT_MAX_BYTES").and_return(configured)
        encoded_bytes = Base64.strict_encode64("x" * described_class.email_attachment_max_bytes).bytesize

        expect(encoded_bytes).to be < (2_548_000 - 100_000)
      end
    end
  end

  describe ".default_ttl" do
    it "defaults to 7 days and clamps values above 7 days" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("EXPORT_DOWNLOAD_LINK_TTL_SECONDS").and_return(nil)
      expect(described_class.default_ttl).to eq(7.days.to_i)

      allow(ApplicationConfig).to receive(:[]).with("EXPORT_DOWNLOAD_LINK_TTL_SECONDS").and_return(30.days.to_i.to_s)
      expect(described_class.default_ttl).to eq(7.days.to_i)

      allow(ApplicationConfig).to receive(:[]).with("EXPORT_DOWNLOAD_LINK_TTL_SECONDS").and_return("3600")
      expect(described_class.default_ttl).to eq(3600)
    end
  end

  describe ".generate_key and .valid_key?" do
    it "generates a sanitized private key and validates it", :aggregate_failures do
      key = described_class.generate_key(42, "devto-export-2026-12-08.zip")
      expect(key).to match(%r{\Adata_exports/42/[0-9a-f-]{36}/devto-export-2026-12-08\.zip\z})
      expect(described_class.valid_key?(key)).to be(true)
    end

    it "sanitizes path traversal filenames and rejects invalid keys", :aggregate_failures do
      key = described_class.generate_key(42, "../../secret.exe")
      expect(key).to match(%r{\Adata_exports/42/[0-9a-f-]{36}/secret\.exe\.zip\z})
      expect(described_class.valid_key?("other_prefix/42/abc.zip")).to be(false)
      expect(described_class.valid_key?("data_exports/42/../../evil.zip")).to be(false)
      expect(described_class.valid_key?("")).to be(false)
    end
  end

  describe ".upload" do
    it "streams the archive to private AWS_EXPORTS_BUCKET_NAME with multipart_chunk_size" do
      stub_aws_config
      files_collection = Class.new do
        attr_reader :created_args

        def create(args)
          @created_args = args
        end
      end.new
      directory = Class.new do
        define_method(:files) { files_collection }
      end.new
      directories = Class.new do
        attr_reader :requested_key

        define_method(:new) do |key:|
          @requested_key = key
          directory
        end
      end.new
      fog_storage = Class.new do
        define_method(:directories) { directories }
      end.new

      allow(Fog::Storage).to receive(:new).and_return(fog_storage)

      io = StringIO.new("zip-binary")
      s3_key = described_class.generate_key(7, "devto-export-2026-12-08.zip")
      result = described_class.upload(io, s3_key: s3_key, filename: "devto-export-2026-12-08.zip")

      expect(result).to eq(s3_key)
      expect(directories.requested_key).to eq("exports-bucket")
      expect(files_collection.created_args).to include(
        key: s3_key,
        body: io,
        content_type: "application/zip",
        content_disposition: 'attachment; filename="devto-export-2026-12-08.zip"',
        public: false,
        multipart_chunk_size: 10.megabytes,
      )
    end

    it "raises ArgumentError for an invalid S3 key" do
      expect { described_class.upload(StringIO.new("x"), s3_key: "bad/key", filename: "a.zip") }
        .to raise_error(ArgumentError, /Invalid export S3 key/)
    end
  end

  describe ".presigned_get_url" do
    it "returns a presigned GET URL with the configured expiration" do
      stub_aws_config
      fog_storage = Class.new do
        attr_reader :last_call

        def get_object_url(bucket, key, expires)
          @last_call = [bucket, key, expires]
          "https://s3.example.com/signed-export"
        end
      end.new
      allow(Fog::Storage).to receive(:new).and_return(fog_storage)

      s3_key = described_class.generate_key(7, "devto-export-2026-12-08.zip")
      url = described_class.presigned_get_url(s3_key, expires_in: 3600)

      expect(url).to eq("https://s3.example.com/signed-export")
      expect(fog_storage.last_call[0]).to eq("exports-bucket")
      expect(fog_storage.last_call[1]).to eq(s3_key)
      expect(fog_storage.last_call[2]).to be_between(Time.now.to_i + 3595, Time.now.to_i + 3605)
    end
  end

  describe ".delete" do
    it "deletes a valid object, ignores NotFound, and re-raises transient Excon errors", :aggregate_failures do
      stub_aws_config
      fog_storage = Class.new do
        attr_reader :deleted

        def delete_object(bucket, key)
          @deleted = [bucket, key]
        end
      end.new
      allow(Fog::Storage).to receive(:new).and_return(fog_storage)

      s3_key = described_class.generate_key(7, "devto-export-2026-12-08.zip")
      described_class.delete(s3_key)
      expect(fog_storage.deleted).to eq(["exports-bucket", s3_key])

      described_class.reset_storage!
      not_found_storage = Class.new do
        def delete_object(_bucket, _key)
          raise Excon::Error::NotFound, "missing"
        end
      end.new
      allow(Fog::Storage).to receive(:new).and_return(not_found_storage)
      expect { described_class.delete(s3_key) }.not_to raise_error

      described_class.reset_storage!
      failing_storage = Class.new do
        def delete_object(_bucket, _key)
          raise Excon::Error::InternalServerError, "boom"
        end
      end.new
      allow(Fog::Storage).to receive(:new).and_return(failing_storage)
      expect { described_class.delete(s3_key) }.to raise_error(Excon::Error::InternalServerError)
    end

    it "skips deleting invalid keys" do
      stub_aws_config
      allow(Fog::Storage).to receive(:new)

      described_class.delete("uploads/not-an-export.png")
      expect(Fog::Storage).not_to have_received(:new)
    end
  end
end
