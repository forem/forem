# Keep billboard deletion efficient without indexing historical unattributed completions.
class IndexSurveyCompletionsOnBillboardId < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  INDEX_NAME = "index_survey_completions_on_billboard_id".freeze
  INDEX_DEFINITION_SUFFIX =
    "USING btree (billboard_id) WHERE (billboard_id IS NOT NULL)".freeze
  LOOKUP_SQL = <<~SQL.squish.freeze
    SELECT format('%I.%I', n.nspname, c.relname) AS qualified_name,
           (i.indisvalid AND right(pg_get_indexdef(i.indexrelid), length($2) + 1) = (' ' || $2)) AS usable
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE i.indrelid = to_regclass('survey_completions') AND c.relname = $1
  SQL

  def up
    safety_assured do
      with_zero_timeout_connection do |conn|
        existing = find_index(conn)
        next if existing&.fetch("usable") == "t"

        conn.exec("DROP INDEX CONCURRENTLY IF EXISTS #{existing['qualified_name']};") if existing
        conn.exec("CREATE INDEX CONCURRENTLY #{INDEX_NAME} ON survey_completions (billboard_id) " \
                  "WHERE billboard_id IS NOT NULL;")
      end
    end
  end

  def down
    safety_assured do
      with_zero_timeout_connection do |conn|
        existing = find_index(conn)
        conn.exec("DROP INDEX CONCURRENTLY IF EXISTS #{existing['qualified_name']};") if existing
      end
    end
  end

  private

  def find_index(conn)
    conn.exec_params(LOOKUP_SQL, [INDEX_NAME, INDEX_DEFINITION_SUFFIX]).first
  end

  def with_zero_timeout_connection
    search_path = connection.schema_search_path
    conn = open_zero_timeout_connection
    conn.exec_params("SELECT set_config('search_path', $1, false)", [search_path]) if search_path.present?
    yield conn
  ensure
    conn&.close
  end

  def open_zero_timeout_connection
    params = connection.raw_connection.conninfo_hash.compact
    if params[:host].present?
      direct_host = params[:host].sub("-pooler", "")
      if direct_host != params[:host]
        params[:host] = direct_host
        params.delete(:hostaddr)
        params[:sslmode] = "require" unless %w[verify-ca verify-full].include?(params[:sslmode])
      end
    end
    params[:options] = [params[:options], "-c statement_timeout=0"].compact_blank.join(" ")
    PG::Connection.connect(params)
  rescue PG::Error => e
    raise ActiveRecord::MigrationError, "Could not open a direct zero-timeout session for #{INDEX_NAME}: #{e.message}"
  end
end
