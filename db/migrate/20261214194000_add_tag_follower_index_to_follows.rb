# Lets tag-follow lookups by follower skip the user/org follows that fk_follows makes them read.
class AddTagFollowerIndexToFollows < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  INDEX_NAME = "index_follows_on_follower_id_for_tags".freeze
  INDEX_DEFINITION_SUFFIX =
    "USING btree (follower_id) WHERE ((followable_type)::text = 'ActsAsTaggableOn::Tag'::text)".freeze
  LOOKUP_SQL = <<~SQL.squish.freeze
    SELECT format('%I.%I', n.nspname, c.relname) AS qualified_name,
           (i.indisvalid AND right(pg_get_indexdef(i.indexrelid), length($2) + 1) = (' ' || $2)) AS usable
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE i.indrelid = to_regclass('follows') AND c.relname = $1
  SQL

  def up
    safety_assured do
      with_zero_timeout_connection do |conn|
        existing = find_index(conn)
        next if existing&.fetch("usable") == "t"

        conn.exec("DROP INDEX CONCURRENTLY IF EXISTS #{existing['qualified_name']};") if existing
        conn.exec("CREATE INDEX CONCURRENTLY #{INDEX_NAME} ON follows (follower_id) " \
                  "WHERE (followable_type = 'ActsAsTaggableOn::Tag');")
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
      end
    end
    params[:options] = [params[:options], "-c statement_timeout=0"].compact_blank.join(" ")
    PG::Connection.connect(params)
  rescue PG::Error => e
    raise ActiveRecord::MigrationError, "Could not open a direct zero-timeout session for #{INDEX_NAME}: #{e.message}"
  end
end
