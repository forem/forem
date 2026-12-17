require "spec_helper"
require "tmpdir"
require "fileutils"
require "rbconfig"
require "socket"
require "timeout"
require_relative "../../../lib/local_redis/web"

RSpec.describe LocalRedis::Web do
  let(:process_state) { {} }
  let(:directory) { Dir.mktmpdir("forem-web-", "/tmp") }
  let(:web) { listen("web") }
  let(:cache) { listen("cache") }
  let(:sockets) { [] }
  let(:log) { IO.pipe }

  after do
    if process_state[:pid]
      Process.kill("KILL", -process_state[:pid])
      Process.waitpid(process_state[:pid])
    end
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    sockets.each(&:close)
    log.each(&:close)
    FileUtils.remove_entry(directory)
  end

  def listen(name)
    UNIXServer.new(File.join(directory, "#{name}.sock")).tap { |server| sockets << server }
  end

  def launch(web_command, cache_command, inherited_env: {}, **options)
    # Scale the supervisor's tick and backoff together, keeping real retries and reaping.
    supervisor = described_class.new(command: web_command, cache_commands: { redis: cache_command },
                                     restart_delay: 0.02, **options)
    allow(supervisor).to receive(:sleep).and_wrap_original { |pause, seconds| pause.call(seconds / 10) }
    reader, writer = log
    process_state[:pid] = fork do
      Process.setpgrp
      reader.close
      $stderr.reopen(writer)
      ENV.update(inherited_env)
      exit! supervisor.run
    end
    writer.close
  end

  # Each probe has a private socket so web and cache can start in either order.
  def probe(server, code = "socket.puts Process.pid; socket.gets", *arguments)
    [RbConfig.ruby, "--disable=gems,rubyopt", "-rsocket", "-e",
     "socket = UNIXSocket.new(ARGV.shift); #{code}", server.path, *arguments]
  end

  def probe_environment(variable, **options)
    code = 'socket.puts ENV.fetch(ARGV.fetch(0), "absent"); socket.gets'
    launch(probe(web, code, variable), probe(cache, code, variable), **options)
  end

  def connect(server)
    Timeout.timeout(6) { server.accept }.tap { |socket| sockets << socket }
  end

  def report(server)
    socket = connect(server)
    Timeout.timeout(6) { socket.readline.chomp }
  end

  def exit_status
    _, status = Timeout.timeout(6) { Process.waitpid2(process_state.fetch(:pid)) }
    process_state.delete(:pid)
    status.exitstatus
  end

  def terminate_supervisor
    Process.kill("TERM", process_state.fetch(:pid))
    exit_status
  end

  it "restarts a failed cache process while keeping the same web process alive, then forwards TERM" do
    launch(probe(web), probe(cache, "socket.puts Process.pid"))
    web_pid = Integer(report(web))
    first_pid = Integer(report(cache))
    expect(Integer(report(cache))).not_to eq(first_pid)
    expect(Process.kill(0, web_pid)).to eq(1)
    expect(terminate_supervisor).to eq(0)
    expect { Process.kill(0, web_pid) }.to raise_error(Errno::ESRCH)
  end

  it "keeps the web process running when a cache auxiliary cannot be spawned" do
    launch(probe(web), [File.join(directory, "missing-redis-server")])
    web_pid = Integer(report(web))
    failures = Timeout.timeout(6) { log.first.each_line.lazy.grep(/redis could not start/).take(2).to_a }
    expect(failures.size).to eq(2)
    expect(Process.waitpid2(process_state[:pid], Process::WNOHANG)).to be_nil
    expect(Process.kill(0, web_pid)).to eq(1)
    expect(terminate_supervisor).to eq(0)
  end

  it "returns the web exit status and terminates the auxiliary process" do
    launch(probe(web, "socket.gets; exit 7"), probe(cache))
    cache_pid = Integer(report(cache))
    expect(Process.kill(0, cache_pid)).to eq(1)
    connect(web).puts("exit")
    expect(exit_status).to eq(7)
    expect { Process.kill(0, cache_pid) }.to raise_error(Errno::ESRCH)
  end

  it "marks only the web child active, clearing an inherited marker for auxiliaries" do
    probe_environment("LOCAL_REDIS_ACTIVE", inherited_env: { "LOCAL_REDIS_ACTIVE" => "1" })
    expect(report(web)).to eq("1")
    expect(report(cache)).to eq("absent")
    expect(terminate_supervisor).to eq(0)
  end

  it "passes web_environment overrides only to the web child and not to cache auxiliaries" do
    variable = "RUBY_GC_MALLOC_LIMIT"
    probe_environment(variable, inherited_env: { variable => nil }, web_environment: { variable => "67108864" })
    expect(report(web)).to eq("67108864")
    expect(report(cache)).to eq("absent")
    expect(terminate_supervisor).to eq(0)
  end
end
