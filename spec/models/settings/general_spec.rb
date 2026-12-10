require "rails_helper"

RSpec.describe Settings::General do
  describe "validations" do
    describe "validating URLs" do
      let(:url_fields) do
        %w[
          main_social_image logo_png mascot_image_url
        ]
      end

      it "accepts valid URLs" do
        url_fields.each do |attribute|
          expect do
            described_class.public_send(:"#{attribute}=", "https://example.com")
          end.not_to raise_error
        end
      end

      it "rejects invalid URLs and accepts valid ones", :aggregate_failures do
        url_fields.each do |attribute|
          expect do
            described_class.public_send(:"#{attribute}=", "example.com")
          end.to raise_error(/is not a valid URL/)
        end
      end
    end

    describe "validating :feed_pinned_article_id" do
      it "does not accept non numeric values" do
        expect { described_class.feed_pinned_article_id = "string" }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "does not accept ids of non existing articles" do
        expect { described_class.feed_pinned_article_id = 9999 }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "accepts nil" do
        expect { described_class.feed_pinned_article_id = nil }.not_to raise_error
      end

      it "does not accept the id of an existing draft article" do
        article = create(:article, published: false)
        expect { described_class.feed_pinned_article_id = article.id }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "accepts the id of an existing published article" do
        article = create(:article, published: true)
        expect { described_class.feed_pinned_article_id = article.id }.not_to raise_error
      end
    end

    describe "validating :default_content_language" do
      it "does not accept languages that are not included" do
        expect { described_class.default_content_language = "hahaha" }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "accepts languages that are included" do
        expect { described_class.default_content_language = "ru" }.not_to raise_error
      end
    end

    describe "validating :billboard_enabled_countries" do
      it "does not accept non-hash or empty values" do
        expect { described_class.billboard_enabled_countries = "string" }.to raise_error(ActiveRecord::RecordInvalid)
        expect { described_class.billboard_enabled_countries = [] }.to raise_error(ActiveRecord::RecordInvalid)
        expect { described_class.billboard_enabled_countries = {} }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "accepts any valid ISO 3166-2 codes as keys" do
        countries = ISO3166::Country.codes.sample(5).index_with { :with_regions }

        expect { described_class.billboard_enabled_countries = countries }.not_to raise_error
      end

      it "does not accept invalid ISO 3166-2 codes as keys" do
        countries = { "XX" => :with_regions, "ZZ" => :with_regions }

        expect { described_class.billboard_enabled_countries = countries }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "allows 'with_regions' and 'without_regions' marker as values to enable/disable region targeting" do
        countries = { "CA" => :with_regions, "ZA" => :with_regions, "GB" => :without_regions }

        expect { described_class.billboard_enabled_countries = countries }.not_to raise_error
      end

      it "does not allow arbitrary strings or symbols as values" do
        countries = { "CA" => :with_regions, "US" => "string" }
        other_countries = { "CA" => :with_regions, "US" => :string }

        expect { described_class.billboard_enabled_countries = countries }.to raise_error(ActiveRecord::RecordInvalid)
        expect do
          described_class.billboard_enabled_countries = other_countries
        end.to raise_error(ActiveRecord::RecordInvalid)
      end
    end

    describe ".customerio_cdp_enabled" do
      it "defaults to false" do
        expect(described_class.customerio_cdp_enabled).to be(false)
      end

      it "can be enabled" do
        described_class.customerio_cdp_enabled = true
        expect(described_class.customerio_cdp_enabled?).to be(true)
      end
    end

    describe ".limit_post_creation_to_admins" do
      before do
        allow(Spaces::BustCachesForSpaceChangeWorker).to receive(:perform_async)
      end

      it "defaults to the limit_post_creation_to_admins FeatureFlag state" do
        FeatureFlag.enable(:limit_post_creation_to_admins)
        expect(described_class.limit_post_creation_to_admins).to be(true)

        FeatureFlag.disable(:limit_post_creation_to_admins)
        expect(described_class.limit_post_creation_to_admins).to be(false)
      end

      it "syncs the FeatureFlag and busts caches when enabled or disabled", :aggregate_failures do
        described_class.limit_post_creation_to_admins = true
        expect(described_class.limit_post_creation_to_admins).to be(true)
        expect(FeatureFlag.enabled?(:limit_post_creation_to_admins)).to be(true)
        expect(Spaces::BustCachesForSpaceChangeWorker).to have_received(:perform_async).once

        described_class.limit_post_creation_to_admins = false
        expect(described_class.limit_post_creation_to_admins).to be(false)
        expect(FeatureFlag.enabled?(:limit_post_creation_to_admins)).to be(false)
        expect(Spaces::BustCachesForSpaceChangeWorker).to have_received(:perform_async).twice
      end

      it "keeps subforem settings independent without mutating the global FeatureFlag", :aggregate_failures do
        FeatureFlag.enable(:limit_post_creation_to_admins)
        described_class.set_limit_post_creation_to_admins(false, subforem_id: 101)

        expect(described_class.limit_post_creation_to_admins(subforem_id: 101)).to be(false)
        expect(described_class.limit_post_creation_to_admins(subforem_id: 202)).to be(true)
        expect(FeatureFlag.enabled?(:limit_post_creation_to_admins)).to be(true)
      ensure
        FeatureFlag.disable(:limit_post_creation_to_admins)
      end
    end

    describe ".limit_comment_creation_to_admins" do
      it "defaults to false and toggles cleanly", :aggregate_failures do
        expect(described_class.limit_comment_creation_to_admins).to be(false)

        described_class.limit_comment_creation_to_admins = true
        expect(described_class.limit_comment_creation_to_admins).to be(true)
        expect(described_class.limit_comment_creation_to_admins?).to be(true)

        described_class.limit_comment_creation_to_admins = false
        expect(described_class.limit_comment_creation_to_admins).to be(false)
      end

      it "keeps subforem settings independent", :aggregate_failures do
        described_class.set_limit_comment_creation_to_admins(true, subforem_id: 101)

        expect(described_class.limit_comment_creation_to_admins(subforem_id: 101)).to be(true)
        expect(described_class.limit_comment_creation_to_admins(subforem_id: 202)).to be(false)
      end
    end

    describe "validating :appeal_auto_unflag_threshold" do
      it "defaults to 1.01" do
        expect(described_class.appeal_auto_unflag_threshold).to eq(1.01)
      end

      it "accepts values between 0 and 1.01" do
        expect { described_class.appeal_auto_unflag_threshold = 0.84 }.not_to raise_error
        expect(described_class.appeal_auto_unflag_threshold).to eq(0.84)
      end

      it "rejects values outside 0..1.01" do
        expect { described_class.appeal_auto_unflag_threshold = -0.1 }.to raise_error(ActiveRecord::RecordInvalid)
        expect { described_class.appeal_auto_unflag_threshold = 1.5 }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "persists globally with subforem_id nil even when RequestStore[:subforem_id] is set" do
        RequestStore.store[:subforem_id] = 99
        described_class.appeal_auto_unflag_threshold = 0.75

        RequestStore.store[:subforem_id] = nil
        expect(described_class.appeal_auto_unflag_threshold).to eq(0.75)
        expect(described_class.where(var: "appeal_auto_unflag_threshold").where.not(subforem_id: nil)).to be_empty
      ensure
        RequestStore.store[:subforem_id] = nil
      end
    end

    describe "validating algolia settings" do
      it "only accepts strings" do
        expect(described_class.get_setting(:algolia_application_id)[:type]).to eq(:string)
        expect(described_class.get_setting(:algolia_api_key)[:type]).to eq(:string)
        expect(described_class.get_setting(:algolia_search_only_api_key)[:type]).to eq(:string)
      end
    end

    describe "::algolia_search_enabled?" do
      it "returns true if all algolia settings are present", :algolia do
        described_class.algolia_application_id = "app_id"
        described_class.algolia_api_key = "api_key"
        described_class.algolia_search_only_api_key = "search_only_api_key"
        expect(described_class.algolia_search_enabled?).to be(true)
      end

      it "returns false if any or all of the algolia settings are missing" do
        described_class.algolia_application_id = "app_id"
        expect(described_class.algolia_search_enabled?).to be(false)
      end
    end

    describe "::set_resized_logo" do
      let(:url) { "https://example.com/logo.png" }

      before do
        # clear any previous settings
        described_class.set_resized_logo(nil)
        described_class.set_resized_logo_aspect_ratio(nil)
      end

      context "when FastImage.size returns dimensions" do
        before do
          allow(FastImage).to receive(:size).with(url).and_return([10, 8])
          described_class.set_resized_logo(url)
        end

        it "persists the resized_logo value" do
          expect(described_class.resized_logo).to eq(url)
        end

        it "computes and persists the aspect ratio as a string" do
          expect(described_class.resized_logo_aspect_ratio).to eq("10 / 8")
        end
      end

      context "when FastImage.size returns nil" do
        before do
          allow(FastImage).to receive(:size).with(url).and_return(nil)
        end

        it "does not raise, and leaves aspect_ratio unchanged" do
          expect do
            described_class.set_resized_logo(url)
          end.not_to raise_error

          # since we never set it, it should still be nil
          expect(described_class.resized_logo_aspect_ratio).to be_nil
        end
      end

      context "when FastImage.size raises an error" do
        before do
          allow(FastImage).to receive(:size).with(url).and_raise(FastImage::ImageFetchFailure)
        end

        it "rescues and does not raise, and leaves aspect_ratio unchanged" do
          expect do
            described_class.set_resized_logo(url)
          end.not_to raise_error

          expect(described_class.resized_logo_aspect_ratio).to be_nil
        end
      end

      context "with subforem_id" do
        let(:sub_id) { 42 }

        before do
          allow(FastImage).to receive(:size).with(url).and_return([20, 5])
          described_class.set_resized_logo(url, subforem_id: sub_id)
        end

        it "writes both values scoped to that subforem" do
          expect(described_class.resized_logo(subforem_id: sub_id)).to eq(url)
          expect(described_class.resized_logo_aspect_ratio(subforem_id: sub_id)).to eq("20 / 5")
        end

        it "does not affect the global (nil) subforem values" do
          expect(described_class.resized_logo(subforem_id: nil)).to be_nil
          expect(described_class.resized_logo_aspect_ratio(subforem_id: nil)).to be_nil
        end
      end
    end

    describe ".export_images_max_size_mb" do
      it "defaults to 500 MB and exposes the byte limit", :aggregate_failures do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("EXPORT_IMAGES_MAX_SIZE_MB").and_return(nil)

        expect(described_class.export_images_max_size_mb).to eq(500)
        expect(described_class.export_images_max_size_bytes).to eq(500.megabytes)
      end

      it "uses EXPORT_IMAGES_MAX_SIZE_MB when configured as a positive integer and clamps to max",
         :aggregate_failures do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("EXPORT_IMAGES_MAX_SIZE_MB").and_return("250")
        expect(described_class.export_images_max_size_mb).to eq(250)

        allow(ApplicationConfig).to receive(:[]).with("EXPORT_IMAGES_MAX_SIZE_MB").and_return("999999")
        expect(described_class.export_images_max_size_mb).to eq(described_class::MAX_EXPORT_IMAGES_MAX_SIZE_MB)
      end

      it "persists globally across subforem contexts", :aggregate_failures do
        described_class.set_export_images_max_size_mb(750, subforem_id: 99)

        expect(described_class.export_images_max_size_mb(subforem_id: nil)).to eq(750)
        expect(described_class.export_images_max_size_mb(subforem_id: 99)).to eq(750)
      end

      it "rejects non-positive, oversized, and non-integer values", :aggregate_failures do
        [0, -10, described_class::MAX_EXPORT_IMAGES_MAX_SIZE_MB + 1, "abc", "1.5", ""].each do |invalid|
          expect { described_class.export_images_max_size_mb = invalid }.to raise_error(ActiveRecord::RecordInvalid)
        end
      end
    end
  end
end
