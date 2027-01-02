require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

describe BulkSqlDelete, type: :service do
  let_it_be(:user) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end

  let(:sql) do
    <<-SQL.squish
      DELETE FROM notifications
      WHERE notifications.id IN (
        SELECT notifications.id
        FROM notifications
        WHERE created_at < '#{Time.current}'
        LIMIT 1
      )
    SQL
  end
  let(:logger) { Rails.logger }

  before { allow(Rails).to receive(:logger).and_return(logger) }

  def insert_notifications(count, created_at: 1.month.ago)
    now = Time.current
    rows = Array.new(count) do |i|
      {
        user_id: user.id,
        notifiable_id: i + 1,
        notifiable_type: "Article",
        created_at: created_at,
        updated_at: now
      }
    end
    Notification.insert_all!(rows)
  end

  describe "#delete_in_batches" do
    it "logs batch deletion" do
      insert_notifications(3)
      allow(logger).to receive(:info)
      described_class.delete_in_batches(sql)
      expect(logger).to have_received(:info).exactly(4).times.with(
        hash_including(:tag, :statement, :duration, :rows_deleted),
      )
    end

    it "logs errors that occur" do
      allow(logger).to receive(:error)
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
        .to(receive(:exec_delete)).and_raise("broken")
      # rubocop:enable RSpec/AnyInstance

      expect { described_class.delete_in_batches(sql) }.to raise_error("broken")
      expect(logger).to have_received(:error).with(
        hash_including(:tag, :statement, :exception_message, :backtrace),
      )
    end

    it "deletes all records in batches" do
      insert_notifications(5)
      result = described_class.delete_in_batches(sql)
      expect(result).to eq(5)
    end

    it "rolls back cleanly on PostgreSQL errors without leaving the connection in a failed transaction" do
      allow(logger).to receive(:error)
      invalid_sql = "DELETE FROM notifications WHERE id = 'not-a-bigint'"

      expect { described_class.delete_in_batches(invalid_sql) }.to raise_error(ActiveRecord::StatementInvalid)
      expect(ActiveRecord::Base.connection.select_value("SELECT 1")).to eq(1)
    end
  end
end
