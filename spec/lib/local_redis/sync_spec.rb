require "spec_helper"
require "active_support/cache"
require "zlib"
require_relative "../../../lib/active_support/cache/local_redis_cache_store"
require_relative "../../../lib/local_redis/sync"
require_relative "../../support/local_redis_servers"

RSpec.describe LocalRedis::Sync do
  include_context "with isolated Redis databases"

  let(:store) { ActiveSupport::Cache::LocalRedisCacheStore.new(url: remote_url, local_url: local_url) }
  let(:old_store) { ActiveSupport::Cache::RedisCacheStore.new(url: remote_url) }
  let(:l1) { LocalRedis::Cache.new(url: local_url, source_url: remote_url) }
  let(:daemon) { described_class.new(local_url: local_url, remote_url: remote_url, logger: Logger.new(File::NULL)) }
  let(:thread) { Thread.new { daemon.run } }

  before do
    thread.report_on_exception = false
    wait_until { local.get(l1.lease_key) }
  end

  after do
    thread.kill
    thread.join
  end

  def wait_until
    deadline = LocalRedis::Cache.monotonic_time + 5
    until yield
      raise "Timed out waiting for invalidation" if LocalRedis::Cache.monotonic_time >= deadline

      sleep 0.01
    end
  end

  def local_value(key)
    local.get("#{l1.data_prefix}#{key}")
  end

  def tracking_client_id
    remote.client(:list).detect { |client| client.fetch("flags").include?("t") }.fetch("id")
  end

  it "handles a large coalesced write burst without losing invalidations or restarting tracking" do
    keys = Array.new(2000) { |index| "burst-#{index}" }
    local.pipelined do |pipeline|
      keys.each { |key| pipeline.set("#{l1.data_prefix}#{key}", "cached", px: 30_000) }
    end
    tracker = tracking_client_id
    remote.pipelined { |pipeline| keys.each { |key| pipeline.incr(key) } }
    wait_until { local.mget(*keys.map { |key| "#{l1.data_prefix}#{key}" }).all?(&:nil?) }
    expect(local.get(l1.lease_key)).not_to be_nil
    expect(tracking_client_id).to eq(tracker)
  end

  it "keeps filling and serving a stable key while other keys are written continuously" do
    bucket = ->(key) { Zlib.crc32(key) % LocalRedis::Cache::GUARD_BUCKETS }
    old_store.write("stable", "value")
    noise = (1..).lazy.map { |i| "noise-#{i}" }.reject { |key| bucket.call(key) == bucket.call("stable") }.first(500)
    writes = 0
    writer = Thread.new do
      writer_client = Redis.new(url: remote_url)
      loop do
        writer_client.incr(noise[writes % noise.size])
        writes += 1
      end
    ensure
      writer_client&.close
    end
    wait_until { local.hlen(l1.guards_key) > 100 } # Invalidations are flowing.
    writes_before_reads = writes

    remote_reads = 0
    allow(store.redis).to receive(:then).and_wrap_original do |original, &block|
      remote_reads += 1
      # Keep the hosted read in flight across real writes, even on a busy CI host.
      writes_at_start = writes
      wait_until { writes - writes_at_start > 10 }
      original.call(&block)
    end
    100.times { expect(store.read("stable")).to eq("value") }

    expect(writes - writes_before_reads).to be > 10
    expect(remote_reads).to be <= 2
  ensure
    writer&.kill
    writer&.join
  end

  it "invalidates writes and deletes from an unmodified Rails store on another host" do
    old_store.write("article", "old")
    wait_until do
      store.read("article")
      local_value("article")
    end
    old_store.write("article", "new")
    wait_until { local_value("article").nil? }
    expect(store.read("article")).to eq("new")
    old_store.delete("article")
    wait_until { local_value("article").nil? }
    expect(store.read("article")).to be_nil
  end

  it "invalidates raw Redis changes, expiration, and a hosted FLUSHDB" do
    old_store.write("article", "old")
    wait_until do
      store.read("article")
      local_value("article")
    end
    expect(remote.pexpire("article", 30)).to be(true)
    wait_until { local_value("article").nil? }
    wait_until { !remote.exists?("article") }
    expect(store.read("article")).to be_nil
    old_store.write("other", "value")
    wait_until do
      store.read("other")
      local_value("other")
    end
    remote.flushdb
    wait_until { local_value("other").nil? }
    expect(store.read("other")).to be_nil
  end

  it "drops stale data across a lost tracking connection and resubscribes before warming" do
    # Hold the daemon in its retry backoff until the read during the gap has finished.
    backoff = Queue.new
    resume = Queue.new
    allow(daemon).to receive(:sleep) do |seconds|
      backoff << seconds
      resume.pop
    end

    old_store.write("article", "old")
    wait_until do
      store.read("article")
      local_value("article")
    end
    tracker_id = tracking_client_id
    remote.client(:kill, "ID", tracker_id)
    expect(backoff.pop(timeout: 5)).to eq(1)
    expect(local.get(l1.lease_key)).to be_nil
    old_store.write("article", "during gap")
    expect(store.read("article")).to eq("during gap")
    resume << true
    wait_until { local.get(l1.lease_key) }
    expect(tracking_client_id).not_to eq(tracker_id)
    expect(local_value("article")).to be_nil
    expect(store.read("article")).to eq("during gap")
  end

  it "keeps L1 disabled if the provider rejects tracking" do
    thread.kill
    thread.join
    servers = LocalRedisServers.new
    unsupported_url = servers.start("unsupported", "--rename-command", "CLIENT", "")
    daemon = described_class.new(local_url: local_url, remote_url: unsupported_url)
    unsupported_l1 = LocalRedis::Cache.new(url: local_url, source_url: unsupported_url)
    # Start eligible so this assertion detects failure to revoke an existing lease.
    unsupported_l1.heartbeat(LocalRedis::Cache.monotonic_time)
    expect(local.get(unsupported_l1.lease_key)).not_to be_nil
    expect { daemon.run_once }.to raise_error(RedisClient::ConnectionError, /not acknowledged/)
    expect(local.get(unsupported_l1.lease_key)).to be_nil
  ensure
    unsupported_l1&.close
    servers&.close
  end
end
