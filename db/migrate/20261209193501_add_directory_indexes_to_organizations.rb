class AddDirectoryIndexesToOrganizations < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  INDEXES = [
    {
      name: "index_organizations_on_directory_categories",
      definition_suffix: "USING gin (directory_categories)",
      create_sql: "CREATE INDEX CONCURRENTLY index_organizations_on_directory_categories " \
                  "ON organizations USING gin (directory_categories);",
    },
    {
      name: "index_organizations_on_directory_order",
      definition_suffix: "USING btree (directory_priority DESC, lower((name)::text), id)",
      create_sql: "CREATE INDEX CONCURRENTLY index_organizations_on_directory_order " \
                  "ON organizations (directory_priority DESC, LOWER(name), id);",
    },
  ].freeze

  LOOKUP_SQL = <<~SQL.squish.freeze
    SELECT format('%I.%I', n.nspname, c.relname) AS qualified_name,
           (i.indisvalid AND right(pg_get_indexdef(i.indexrelid), length($2) + 1) = (' ' || $2)) AS usable
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE i.indrelid = to_regclass('organizations') AND c.relname = $1
  SQL

  def up
    safety_assured do
      with_zero_timeout_connection do |conn|
        INDEXES.each do |idx|
          existing = find_index(conn, idx)
          next if existing&.fetch("usable") == "t"

          conn.exec("DROP INDEX CONCURRENTLY IF EXISTS #{existing['qualified_name']};") if existing
          conn.exec(idx[:create_sql])
        end
      end
    end
  end

  def down
    safety_assured do
      with_zero_timeout_connection do |conn|
        INDEXES.reverse_each do |idx|
          existing = find_index(conn, idx)
          conn.exec("DROP INDEX CONCURRENTLY IF EXISTS #{existing['qualified_name']};") if existing
        end
      end
    end
  end

  private

  def find_index(conn, idx)
    conn.exec_params(LOOKUP_SQL, [idx[:name], idx[:definition_suffix]]).first
  end

  def with_zero_timeout_connection
    conn = open_zero_timeout_connection
    search_path = connection.schema_search_path
    conn.exec("SET search_path TO #{search_path}") if search_path.present?
    yield conn
  ensure
    conn&.close
  end

  # The timeout is a startup option of this dedicated session, so the DDL always runs with it and
  # it can never leak into a pooled backend (SET is unreliable under PgBouncer transaction pooling).
  def open_zero_timeout_connection
    params = connection.raw_connection.conninfo_hash.compact
    if params[:host].present?
      direct_host = params[:host].sub("-pooler", "")
      if direct_host != params[:host]
        params[:host] = direct_host
        params.delete(:hostaddr)
      end
    end
    params[:options] = [params[:options], "-c statement_timeout=0"].compact_blank.join(" ")
    PG::Connection.connect(params)
  rescue PG::Error => e
    raise ActiveRecord::MigrationError,
          "Could not open a direct zero-timeout session for organization directory indexes: #{e.message}"
  end
end
