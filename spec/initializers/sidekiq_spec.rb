require "rails_helper"

RSpec.describe "Sidekiq Initializer" do
  let(:initializer_path) { Rails.root.join("config/initializers/sidekiq.rb") }

  it "loads the Sidekiq configuration without errors in client context" do
    expect { load initializer_path }.not_to raise_error
  end

  it "defines sidekiq-throttled server middleware constant" do
    require "sidekiq/throttled"
    expect(defined?(Sidekiq::Throttled::Middlewares::Server)).to eq("constant")
  end

  it "loads without errors when Sidekiq is running as a server (production boot scenario)" do
    # In real production Sidekiq boot, `Sidekiq.server?` is true because Sidekiq defines
    # `Sidekiq::CLI` before loading Rails (and therefore before running initializers).
    # This simulates that scenario to ensure the initializer won't crash on production boot.
    stub_const("Sidekiq::CLI", Class.new)

    # The initializer should load without errors even when Sidekiq is in server mode.
    # The gem's configure_server block will run when the gem is required (which happens
    # in the initializer via `require "sidekiq/throttled"`), and our initializer's
    # configure_server block will also run.
    expect { load initializer_path }.not_to raise_error

    # Verify sidekiq-throttled is properly loaded and configured
    expect(defined?(Sidekiq::Throttled::Middlewares::Server)).to eq("constant")
  end

  it "registers a throttle strategy for BatchCustomSendWorker" do
    expect(Emails::BatchCustomSendWorker.included_modules).to include(Sidekiq::Throttled::Job)

    strategy = Sidekiq::Throttled::Registry.get(Emails::BatchCustomSendWorker)
    expect(strategy).to be_a(Sidekiq::Throttled::Strategy)
  end

  describe "Database Pool Decoupling" do
    it "reconnects to the database with SIDEKIQ_CONCURRENCY upon Sidekiq startup" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("SIDEKIQ_CONCURRENCY", 16).and_return("25")

      startup_blocks = []
      
      # Since Sidekiq.configure_server blocks only yield when Sidekiq is running as a server,
      # we bypass the internal state check and manually yield a mock to capture the `.on(:startup)` hook.
      allow(Sidekiq).to receive(:configure_server).and_wrap_original do |original_method, &block|
        config_mock = double("SidekiqConfig").as_null_object
        allow(config_mock).to receive(:on) # allow other hooks like :shutdown
        allow(config_mock).to receive(:on).with(:startup) { |&startup| startup_blocks << startup }
        block.call(config_mock)
      end

      load initializer_path

      our_block = startup_blocks.find { |b| b.source_location[0].include?("config/initializers/sidekiq.rb") }
      expect(our_block).not_to be_nil, "Expected config.on(:startup) loop to be defined"

      expect(ActiveRecord::Base.connection_pool).to receive(:disconnect!).and_call_original
      
      expected_db_config = Rails.application.config.database_configuration[Rails.env].merge('pool' => 30)
      expect(ActiveRecord::Base).to receive(:establish_connection).with(expected_db_config)
      
      # Simulate Sidekiq boot completing and triggering our specific startup hook
      our_block.call
    end
  end

  describe "Sidekiq::Cron Configuration" do
    it "sets cron_poll_interval to 10 seconds in server mode" do
      captured_options = {}
      fake_config_class = Class.new do
        define_method(:[]=) { |key, value| captured_options[key] = value }
        define_method(:method_missing) { |_name, *_args, &_blk| self }
        define_method(:respond_to_missing?) { |_name, _include_private = false| true }
      end

      allow(Sidekiq).to receive(:configure_server).and_wrap_original do |_original_method, &block|
        block.call(fake_config_class.new)
      end

      load initializer_path

      expect(captured_options[:cron_poll_interval]).to eq(10)
    end

    describe "the weekly tag badge schedule" do
      let(:entry) { YAML.load_file(Rails.root.join("config/schedule.yml")).fetch("award_weekly_tag_badges") }
      let(:job) { Sidekiq::Cron::Job.new(entry.merge(name: "award_weekly_tag_badges", fetch_missing_args: false)) }
      let(:first_tick) { Time.utc(2026, 12, 10, 11) }

      it "enqueues each Thursday tick with its timestamp in UTC" do
        expect(job).to be_valid
        expect(job.cron).to eq("0 11-17 * * 4 UTC")
        expect(job.klass).to eq(BadgeAchievements::WeeklyTagBadgeWorker.name)
        Timecop.freeze(first_tick) do
          expect(job.enqueue_args).to eq([first_tick.to_f])
        end
      end

      it "allows multi-minute restarts through the default 300-second lookback" do
        Dotenv.modify("CRON_LOOKBACK_TIME" => nil) do
          expect(job.not_past_scheduled_time?(first_tick + 130.seconds)).to be(true)
          expect(job.not_past_scheduled_time?(first_tick + 300.seconds)).to be(true)
          expect(job.not_past_scheduled_time?(first_tick + 301.seconds)).to be(false)
        end
      end

      it "honors a custom CRON_LOOKBACK_TIME override" do
        Dotenv.modify("CRON_LOOKBACK_TIME" => "90") do
          expect(job.not_past_scheduled_time?(first_tick + 90.seconds)).to be(true)
          expect(job.not_past_scheduled_time?(first_tick + 91.seconds)).to be(false)
        end
      end
    end
  end
end
