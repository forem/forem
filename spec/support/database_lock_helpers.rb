module DatabaseLockHelpers
  # Return the thread only once PostgreSQL confirms the expected connection is blocking it.
  # The caller can then release the lock and check the thread's result with #value.
  def start_blocked_query(blocker_pid: ActiveRecord::Base.connection.raw_connection.backend_pid)
    connection_pid = Queue.new
    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        connection_pid << connection.raw_connection.backend_pid
        yield
      end
    ensure
      connection_pid.close
    end

    Timeout.timeout(10, Timeout::Error, "Query did not block on the expected connection") do
      pid = connection_pid.pop
      worker.value unless pid # Surface a failed connection checkout.
      wait_for_database_lock(worker, pid, blocker_pid)
    end
    worker
  rescue StandardError
    worker&.kill&.join
    raise
  end

  private

  def wait_for_database_lock(worker, pid, blocker_pid)
    sql = "SELECT #{Integer(blocker_pid)} = ANY(pg_blocking_pids(#{Integer(pid)}))"
    ActiveRecord::Base.uncached do
      # Check immediately, then back off between probes while still surfacing worker failures.
      interval = 0.001
      until ActiveRecord::Base.connection.select_value(sql)
        raise "Query finished before the lock was released" if worker.join(interval)

        interval = [interval * 2, 0.05].min
      end
    end
  end
end
