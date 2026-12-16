require "tmpdir"
require "fileutils"
require "redis"

RSpec.shared_context "with real Redis" do
  around { |example| with_real_redis { example.run } }

  def with_real_redis
    fake_enabled = defined?(FakeRedis) && FakeRedis.enabled?
    FakeRedis.disable if fake_enabled
    yield
  ensure
    FakeRedis.enable if fake_enabled
  end
end

RSpec.shared_context "with isolated Redis databases" do
  include_context "with real Redis"

  attr_reader :redis_pair, :remote_url, :local_url

  # Only the two private server processes live across examples. Context hooks
  # run outside the per-example FakeRedis guard, including in mixed Rails runs.
  before(:context) do
    @redis_pair = LocalRedisServers.new
    with_real_redis do
      @remote_url = redis_pair.start("remote")
      @local_url = redis_pair.start("local")
    end
  end

  after(:context) { with_real_redis { redis_pair&.close } }

  let(:remote) { Redis.new(url: remote_url) }
  let(:local) { Redis.new(url: local_url) }

  before do
    remote.flushdb
    local.flushdb
  end

  after do
    remote.close
    local.close
  end
end

# Actual Redis is intentional: mocks/fakeredis cannot exercise RESP3 tracking,
# script atomicity, PTTL, or invalidation delivery across connections.
class LocalRedisServers
  attr_reader :directory

  def initialize
    @directory = Dir.mktmpdir("forem-l1-", "/tmp")
    @servers = {}
  end

  def start(name, *options)
    launch(name) do |socket|
      [ENV.fetch("REDIS_SERVER", "redis-server"), "--port", "0", "--unixsocket", socket,
       "--save", "", "--appendonly", "no", *options]
    end
  end

  def launch(name)
    socket = File.join(directory, "#{name}.sock")
    url = "unix://#{socket}"
    command = yield socket
    pid = Process.spawn(*command, out: File::NULL, err: File::NULL)
    @servers[pid] = url
    client = Redis.new(url: url, timeout: 0.1, reconnect_attempts: 0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    loop do
      client.ping
      break
    rescue Redis::BaseError
      raise "Test Redis did not start" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.01
    end
    client.close
    url
  end

  def close
    @servers.each do |pid, url|
      shutdown(url)
      begin
        Process.kill("TERM", pid)
      rescue Errno::ESRCH
        nil
      end
      Process.waitpid(pid)
    rescue Errno::ECHILD
      nil
    end
    FileUtils.remove_entry(directory)
  end

  private

  def shutdown(url)
    # SHUTDOWN exits immediately; TERM waits for Redis's next server cron tick.
    client = Redis.new(url: url, timeout: 0.1, reconnect_attempts: 0)
    client.shutdown
  rescue Redis::BaseError, SystemCallError
    # Keep signal cleanup for unavailable servers or a disabled SHUTDOWN command.
    nil
  ensure
    client&.close
  end
end
