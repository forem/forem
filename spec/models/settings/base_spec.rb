# frozen_string_literal: true

require "rails_helper"

RSpec.describe Settings::Base do
  with_model :TestSetting, superclass: described_class do
    table do |t|
      t.string :var, null: false
      t.text   :value, null: true
      t.string :subforem_id, null: true  # Added for subforem-scoped settings
      t.timestamps
    end

    model do
      setting :host, default: "http://example.com", validates: { presence: true }
      setting :mailer_provider,
              default: "smtp",
              validates: { presence: true, inclusion: { in: %w[smtp sendmail sendgrid] } }
      setting :user_limits,
              type: :integer,
              default: 1,
              validates: { presence: true, format: { with: /\d+/, message: "must be numbers" } }
      setting :admin_emails, type: :array, default: %w[admin@example.com]
      setting :default_tags, type: :array, separator: /:/, default: []
      setting :captcha_enable, type: :boolean, default: false
      setting :smtp_settings,
              type: :hash,
              default: {
                host: "example.com",
                username: "test@example.com",
                password: "123456"
              }
      setting :float_item, type: :float, default: 7
      setting :big_decimal_item, type: :big_decimal, default: 9
      setting :default_value_with_block, type: :integer, default: -> { 1 + 1 }
      setting :some_markdown, type: :markdown
      setting :some_markdown_processed_html
    end
  end

  after do
    RequestStore.clear!
  end

  context "when using protected setting names" do
    it "does not allow 'var' as setting name" do
      expect do
        Class.new(Settings::Base) { setting :var }
      end.to raise_error(Settings::ProtectedKeyError, "Can't use 'var' as setting name")
    end

    it "does not allow 'value' as setting name" do
      expect do
        Class.new(Settings::Base) { setting :value }
      end.to raise_error(Settings::ProtectedKeyError, "Can't use 'value' as setting name")
    end
  end

  describe ".keys" do
    it "returns all the defined settings", :aggregate_failures do
      expect(TestSetting.keys.size).to eq 12
      expect(TestSetting.keys).to include("host")
      expect(TestSetting.keys).to include("default_value_with_block")
    end
  end

  describe ".get_setting" do
    it "returns an empty hash for invalid keys" do
      expect(TestSetting.get_setting("invalid")).to eq({})
    end

    it "returns the configuration for valid keys", :aggregate_failures do
      expect(TestSetting.get_setting("host"))
        .to eq({ key: "host", default: "http://example.com", type: :string })

      expect(TestSetting.get_setting("admin_emails"))
        .to eq({ key: "admin_emails", default: ["admin@example.com"], type: :array })
    end
  end

  describe "setters" do
    it "updates the setting's value" do
      expect { TestSetting.user_limits = 3 }
        .to change(TestSetting, :user_limits).from(1).to(3)
    end
  end

  describe "defaults" do
    it "returns static defaults" do
      expected = {
        host: "example.com",
        username: "test@example.com",
        password: "123456"
      }

      expect(TestSetting.smtp_settings).to eq(expected)
    end

    it "returns defaults calculated in a block" do
      expect(TestSetting.default_value_with_block).to eq 2
    end
  end

  describe "coercions" do
    context "when coercing booleans" do
      ["true", "1", 1].each do |value|
        it "coerces #{value.inspect} to true", :aggregate_failures do
          TestSetting.captcha_enable = false

          expect { TestSetting.captcha_enable = value }
            .to change(TestSetting, :captcha_enable).from(false).to(true)
        end
      end
    end

    context "when coercing arrays" do
      it "splits strings into arrays based on the specified separator" do
        expect { TestSetting.default_tags = "test1:test2" }
          .to change(TestSetting, :default_tags)
          .from([]).to %w[test1 test2]
      end

      it "splits strings into arrays based on the default separator if no separator is specified" do
        expect { TestSetting.admin_emails = "test1@example.com,test2@example.com" }
          .to change(TestSetting, :admin_emails)
          .from(["admin@example.com"]).to %w[test1@example.com test2@example.com]
      end
    end

    it "coerces values to integer" do
      TestSetting.user_limits = 3.0
      expect(TestSetting.user_limits).to eq 3
    end

    it "coerces values to floats" do
      TestSetting.float_item = 5
      expect(TestSetting.float_item).to eq 5.0
    end

    it "coerces values to big decimals" do
      TestSetting.big_decimal_item = 5
      expect(TestSetting.big_decimal_item).to be_an_instance_of(BigDecimal)
    end

    it "can be coerced from markdown to parsed_html" do
      some_markdown = <<~HEREDOC
        Hi, Hello!

        This is **markdown**.
      HEREDOC
      TestSetting.some_markdown = some_markdown

      processed_html = "<p>Hi, Hello!</p>\n\n<p>This is <strong>markdown</strong>.</p>\n\n"
      expect(TestSetting.some_markdown_processed_html).to eq(processed_html)
      expect(TestSetting.some_markdown).to eq(some_markdown)
    end
  end

  describe "validations" do
    it "validates a value's presence", :aggregate_failures do
      setting = TestSetting.find_or_initialize_by(var: "host")

      expect(setting).not_to be_valid
      expect(setting.errors.size).to eq 1
      expect(setting.errors_as_sentence).to eq "Host can't be blank"
    end

    it "validates a value's format", :aggregate_failures do
      setting = TestSetting.find_or_initialize_by(var: "user_limits")

      expect(setting).not_to be_valid
      expect(setting.errors.size).to eq 2
      expect(setting.errors_as_sentence)
        .to eq "User limits can't be blank and User limits must be numbers"
    end

    it "validates a value's inclusion in a list of options", :aggregate_failures do
      setting = TestSetting.find_or_initialize_by(var: "mailer_provider")

      expect(setting).not_to be_valid
      expect(setting.errors.size).to eq 2
      expect(setting.errors_as_sentence)
        .to eq "Mailer provider can't be blank and Mailer provider is not included in the list"
    end

    it "raises validation errors on assignment" do
      expect { TestSetting.host = nil }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Host can't be blank")
    end
  end

  describe "conversions" do
    it "can be converted to a hash", :aggregate_failures do
      result = TestSetting.to_h
      expect(result).to be_an_instance_of(Hash)
      # rubocop:disable Style/HashEachMethods
      TestSetting.keys.each { |key| expect(result).to have_key(key.to_sym) }
      # rubocop:enable Style/HashEachMethods
    end
  end

  #
  # NEW TESTS FOR SUBFOREM-SCOPED SETTINGS
  #
  describe "subforem-scoped settings" do
    context "when subforem_id is set in RequestStore" do
      before do
        RequestStore.store[:subforem_id] = "some_subforem"
      end

      after do
        RequestStore.store[:subforem_id] = nil  # Unset after the test
      end

      it "can store and retrieve a subforem-specific setting" do
        expect(TestSetting.host).to eq("http://example.com")
        RequestStore.store[:subforem_id] = create(:subforem).id
        TestSetting.host = "http://subforem.example.com"

        expect(TestSetting.host).to eq("http://subforem.example.com")
        RequestStore.store[:subforem_id] = nil
        expect(TestSetting.host).to eq("http://example.com")
      end

      it "overrides global setting with a subforem-specific one" do
        # First, set a global setting (subforem_id = nil)
        RequestStore.store[:subforem_id] = nil
        TestSetting.host = "http://global.example.com"

        # Now enable subforem-scoped setting
        RequestStore.store[:subforem_id] = "some_subforem"
        TestSetting.host = "http://subforem.example.com"

        expect(TestSetting.host).to eq("http://subforem.example.com")
      end
    end

    context "when accessing a subforem_id-specific setting from a different subforem" do
      before do
        # Set up a subforem-specific setting
        RequestStore.store[:subforem_id] = "subforem_one"
        TestSetting.host = "http://subforem-one.example.com"

        # Set up a different subforem-specific setting
        RequestStore.store[:subforem_id] = "subforem_two"
        TestSetting.host = "http://subforem-two.example.com"
      end

      after do
        RequestStore.store[:subforem_id] = nil
      end

      it "does not leak subforem_one settings into subforem_two" do
        RequestStore.store[:subforem_id] = "subforem_one"
        expect(TestSetting.host).to eq("http://subforem-one.example.com")

        RequestStore.store[:subforem_id] = "subforem_two"
        expect(TestSetting.host).to eq("http://subforem-two.example.com")
      end

      it "falls back to global setting if none is found for the specified subforem" do
        # Set a global setting
        RequestStore.store[:subforem_id] = nil
        TestSetting.host = "http://global.example.com"

        # Query with a new subforem_id that has no record
        RequestStore.store[:subforem_id] = "fresh_subforem"
        expect(TestSetting.host).to eq("http://global.example.com")
      end

      it "falls back to default_subforem_id before global setting when specified subforem has no record" do
        RequestStore.store[:subforem_id] = nil
        TestSetting.host = "http://global.example.com"

        TestSetting.set_host("http://default-subforem.example.com", subforem_id: "default_subforem")
        RequestStore.store[:default_subforem_id] = "default_subforem"
        RequestStore.store[:subforem_id] = "other_subforem"

        expect(TestSetting.host).to eq("http://default-subforem.example.com")
      end
    end

    context "when testing cache invalidation for subforem-specific settings" do
      it "clears RequestStore cache for subforem-specific keys on update" do
        subforem = create(:subforem)
        
        # Set a subforem-specific setting
        TestSetting.set_host("http://subforem-initial.example.com", subforem_id: subforem.id)
        
        # Read it to populate the cache (simulating first request)
        expect(TestSetting.host(subforem_id: subforem.id)).to eq("http://subforem-initial.example.com")
        
        # Update the setting (simulating an admin change)
        TestSetting.set_host("http://subforem-updated.example.com", subforem_id: subforem.id)
        
        # Verify that reading it again returns the updated value (not cached old value)
        expect(TestSetting.host(subforem_id: subforem.id)).to eq("http://subforem-updated.example.com")
      end

      it "clears RequestStore for subforem-specific keys when clear_cache is called" do
        subforem = create(:subforem)
        cache_key = "test_setting-#{subforem.id}"
        
        # Set initial value and populate cache
        TestSetting.set_host("http://initial.example.com", subforem_id: subforem.id)
        TestSetting.host(subforem_id: subforem.id) # This populates RequestStore cache
        
        # Verify cache is populated
        expect(RequestStore[cache_key]).to be_present
        
        # Update the value - this should clear the cache
        TestSetting.set_host("http://updated.example.com", subforem_id: subforem.id)
        
        # Verify cache was cleared
        expect(RequestStore[cache_key]).to be_nil
      end

      it "skips querying Subforem when Rails.cache is NullStore" do
        RequestStore["test_setting-123"] = { "host" => "http://cached.example.com" }
        allow(Subforem).to receive(:ids)

        TestSetting.clear_cache

        expect(Subforem).not_to have_received(:ids)
        expect(RequestStore["test_setting-123"]).to be_nil
      end

      it "clears subforem-specific keys from Rails.cache when using a backing cache store" do
        subforem = create(:subforem)
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)

        cache_key = "test_setting-#{subforem.id}"
        memory_cache.write(cache_key, { "host" => "http://cached.example.com" })

        TestSetting.clear_cache

        expect(memory_cache.read(cache_key)).to be_nil
      end

      it "coalesces reads onto the default subforem cache key and still clears all subforem keys when disabled by env",
         :aggregate_failures do
        default_subforem = create(:subforem, domain: "dev.to")
        other_subforem = create(:subforem, domain: "other.dev.to")
        MemoryFirstCache.delete("subforem_default_id")
        expect(Subforem.cached_default_id).to eq(default_subforem.id)

        TestSetting.set_host("http://default.example.com", subforem_id: default_subforem.id)
        TestSetting.set_host("http://other.example.com", subforem_id: other_subforem.id)

        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)
        allow(Subforem).to receive(:disabled_by_env?).and_return(true)

        expect(TestSetting.host).to eq("http://default.example.com")
        expect(TestSetting.host(subforem_id: other_subforem.id)).to eq("http://default.example.com")
        expect(memory_cache.read("test_setting-#{default_subforem.id}")).to include("host" => "http://default.example.com")
        expect(memory_cache.read("test_setting-#{other_subforem.id}")).to be_nil

        memory_cache.write("test_setting-#{other_subforem.id}", { "host" => "http://stale.example.com" })
        TestSetting.clear_cache

        expect(memory_cache.read("test_setting-#{default_subforem.id}")).to be_nil
        expect(memory_cache.read("test_setting-#{other_subforem.id}")).to be_nil
      end

      it "serves settings from L1 MemoryFirstCache across requests without hitting Rails.cache or DB",
         :aggregate_failures do
        subforem = create(:subforem)
        TestSetting.set_host("http://cached.example.com", subforem_id: subforem.id)

        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)
        allow(MemoryFirstCache).to receive(:fetch).and_call_original

        expect(TestSetting.host(subforem_id: subforem.id)).to eq("http://cached.example.com")
        expect(MemoryFirstCache).to have_received(:fetch).with(
          "test_setting-#{subforem.id}",
          memory_expires_in: Settings::Base::MEMORY_CACHE_EXPIRY,
          redis_expires_in: Settings::Base::REDIS_CACHE_EXPIRY,
        )

        RequestStore.clear!
        allow(memory_cache).to receive(:read)
        allow(TestSetting).to receive(:settings_records_for)

        expect(TestSetting.host(subforem_id: subforem.id)).to eq("http://cached.example.com")
        expect(memory_cache).not_to have_received(:read)
        expect(TestSetting).not_to have_received(:settings_records_for)
      end

      it "clears both L1 MemoryFirstCache and L2 Rails.cache when clear_cache is called", :aggregate_failures do
        subforem = create(:subforem)
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)

        TestSetting.set_host("http://before.example.com", subforem_id: subforem.id)
        expect(TestSetting.host(subforem_id: subforem.id)).to eq("http://before.example.com")

        TestSetting.set_host("http://after.example.com", subforem_id: subforem.id)
        RequestStore.clear!

        expect(TestSetting.host(subforem_id: subforem.id)).to eq("http://after.example.com")
      end

      it "bypasses L1 MemoryFirstCache for Settings::Authentication", :aggregate_failures do
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)
        allow(MemoryFirstCache).to receive(:fetch)

        Settings::Authentication.allowed_registration_email_domains = "example.com"
        RequestStore.clear!

        expect(Settings::Authentication.allowed_registration_email_domains).to eq(["example.com"])
        expect(MemoryFirstCache).not_to have_received(:fetch)
      end

      it "bypasses stale L1 MemoryFirstCache when bypass_memory_cache_for_request! is called", :aggregate_failures do
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)

        Settings::General.enable_ai_disclosure = false
        expect(Settings::General.enable_ai_disclosure).to be(false)

        # Simulate another process updating L2 without clearing this process's L1
        memory_cache.write("settings/general", { "enable_ai_disclosure" => true })

        described_class.bypass_memory_cache_for_request!
        expect(Settings::General.enable_ai_disclosure).to be(true)
      end

      it "isolates L1 cached nested values from in-request mutations", :aggregate_failures do
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)

        Settings::General.sidebar_tags = %w[ruby rails]
        RequestStore.clear!

        tags = Settings::General.sidebar_tags
        tags << "mutated"
        RequestStore.clear!

        expect(Settings::General.sidebar_tags).to eq(%w[ruby rails])
      end
    end
  end
end
