require "rails_helper"
require Rails.root.join("db/migrate/20261202160000_add_noteable_and_author_indexes_to_notes")

RSpec.describe AddNoteableAndAuthorIndexesToNotes do
  subject(:migration) { described_class.new }

  let(:noteable_spec) { described_class::INDEXES[0] }
  let(:author_spec) { described_class::INDEXES[1] }

  let(:fake_pg_connection_class) do
    Class.new do
      attr_reader :exec_calls, :exec_params_calls, :closed

      def initialize(exec_params_results: [], raise_on_exec: nil)
        @exec_params_results = exec_params_results.dup
        @raise_on_exec = raise_on_exec
        @exec_calls = []
        @exec_params_calls = []
        @closed = false
      end

      def exec(sql)
        @exec_calls << sql
        raise @raise_on_exec if @raise_on_exec && @exec_calls.length == 1

        []
      end

      def exec_params(sql, params)
        @exec_params_calls << [sql, params]
        return [] if sql.start_with?("SELECT set_config")

        @exec_params_results.shift || []
      end

      def close
        @closed = true
      end
    end
  end

  let(:pooler_conninfo) do
    {
      host: "db-primary-pooler.example.test",
      hostaddr: "198.51.100.10",
      port: "5432",
      dbname: "forem_test",
      user: "postgres",
      sslmode: "require",
      options: "application_name=forem"
    }
  end

  before do
    allow(ActiveRecord::Base.connection.raw_connection).to receive(:conninfo_hash).and_return(pooler_conninfo)
  end

  it "disables DDL transactions" do
    expect(described_class.disable_ddl_transaction).to be(true)
  end

  it "opens a direct unpooled zero-timeout connection and creates both indexes when absent" do
    fake_conn = fake_pg_connection_class.new(exec_params_results: [[], []])
    connect_params = nil
    allow(PG::Connection).to receive(:connect) do |params|
      connect_params = params
      fake_conn
    end

    migration.up

    expect(connect_params[:host]).to eq("db-primary.example.test")
    expect(connect_params).not_to have_key(:hostaddr)
    expect(connect_params[:options]).to eq("application_name=forem -c statement_timeout=0")
    expect(fake_conn.exec_calls).to eq([noteable_spec[:create_sql], author_spec[:create_sql]])
    expect(fake_conn.closed).to be(true)
  end

  it "skips valid indexes and drops/recreates invalid ones" do
    fake_conn = fake_pg_connection_class.new(
      exec_params_results: [
        [{ "qualified_name" => "public.#{noteable_spec[:name]}", "usable" => "t" }],
        [{ "qualified_name" => "public.#{author_spec[:name]}", "usable" => "f" }],
      ],
    )
    allow(PG::Connection).to receive(:connect).and_return(fake_conn)

    migration.up

    expect(fake_conn.exec_calls).to eq(
      ["DROP INDEX CONCURRENTLY IF EXISTS public.#{author_spec[:name]};", author_spec[:create_sql]],
    )
    expect(fake_conn.closed).to be(true)
  end

  it "drops both indexes concurrently on down in reverse order and closes the connection" do
    fake_conn = fake_pg_connection_class.new(
      exec_params_results: [
        [{ "qualified_name" => "public.#{author_spec[:name]}", "usable" => "t" }],
        [{ "qualified_name" => "public.#{noteable_spec[:name]}", "usable" => "t" }],
      ],
    )
    allow(PG::Connection).to receive(:connect).and_return(fake_conn)

    migration.down

    expect(fake_conn.exec_calls).to eq(
      [
        "DROP INDEX CONCURRENTLY IF EXISTS public.#{author_spec[:name]};",
        "DROP INDEX CONCURRENTLY IF EXISTS public.#{noteable_spec[:name]};",
      ],
    )
    expect(fake_conn.closed).to be(true)
  end

  it "closes the connection on DDL error and wraps connection failures" do
    fake_conn = fake_pg_connection_class.new(exec_params_results: [[], []], raise_on_exec: PG::Error.new("boom"))
    allow(PG::Connection).to receive(:connect).and_return(fake_conn)

    expect { migration.up }.to raise_error(PG::Error, "boom")
    expect(fake_conn.closed).to be(true)

    allow(PG::Connection).to receive(:connect).and_raise(PG::ConnectionBad, "cannot reach direct host")
    expect { migration.up }
      .to raise_error(ActiveRecord::MigrationError, /Could not open a direct zero-timeout session/)
  end
end
