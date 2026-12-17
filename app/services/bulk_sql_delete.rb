class BulkSqlDelete
  STATEMENT_TIMEOUT = ENV.fetch("STATEMENT_TIMEOUT_BULK_DELETE", 10_000).to_i.seconds / 1_000.to_f

  def self.delete_in_batches(sql)
    timeout_ms = (STATEMENT_TIMEOUT.to_f * 1000).to_i

    ActiveRecord::Base.connection_pool.with_connection do |connection|
      perform_and_log(sql) do
        connection.transaction(requires_new: true) do
          connection.execute("SET LOCAL statement_timeout = #{timeout_ms}")
          connection.exec_delete(sql)
        end
      end
    end
  end

  def self.perform_and_log(delete_sql)
    deleted = 0

    loop do
      result = 0

      duration = Benchmark.realtime do
        result = yield
      end

      log_deletion_batch(delete_sql, result, duration)

      deleted += result

      break if result.zero?
    end

    deleted
  rescue StandardError => e
    log_deletion_error(delete_sql, e)
    raise e
  end
  private_class_method :perform_and_log

  def self.log_deletion_batch(statement, count, duration)
    Rails.logger.info(
      tag: "notification_delete",
      statement: statement,
      rows_deleted: count,
      duration: duration,
    )
  end
  private_class_method :log_deletion_batch

  def self.log_deletion_error(statement, exception)
    Rails.logger.error(
      tag: "notification_delete",
      statement: statement,
      exception_message: exception.message,
      backtrace: exception.backtrace.join("\n"),
    )
  end
  private_class_method :log_deletion_error
end
