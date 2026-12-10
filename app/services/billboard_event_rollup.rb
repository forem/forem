class BillboardEventRollup
  ATTRIBUTES_PRESERVED = %i[user_id display_ad_id category context_type created_at].freeze
  ATTRIBUTES_DESTROYED = %i[id counts_for updated_at article_id geolocation seconds_visible user_agent].freeze
  STATEMENT_TIMEOUT = ENV.fetch("STATEMENT_TIMEOUT_BULK_DELETE", 10_000).to_i.seconds / 1_000.to_f

  # Merges each billboard's same-day events that share user, category and context into one row,
  # entirely in Postgres: loading a busy billboard's day into Ruby exhausted worker memory.
  # Events with no match keep their row. No model validations run: this compacts existing rows.
  ROLLUP_SQL = <<~SQL.squish.freeze
    WITH grouped AS (
      SELECT user_id, display_ad_id, category, context_type,
             array_agg(id) AS ids,
             sum(counts_for) AS counts_for,
             sum(seconds_visible) AS seconds_visible,
             min(created_at) AS created_at
      FROM %<table>s
      WHERE display_ad_id = :display_ad_id AND created_at BETWEEN :from AND :to
      GROUP BY user_id, display_ad_id, category, context_type
      HAVING count(*) > 1
    ), deleted AS (
      DELETE FROM %<table>s WHERE id IN (SELECT unnest(ids) FROM grouped)
    )
    INSERT INTO %<table>s
      (user_id, display_ad_id, category, context_type, counts_for, seconds_visible, created_at, updated_at)
    SELECT user_id, display_ad_id, category, context_type, counts_for, seconds_visible, created_at, :now
    FROM grouped
  SQL

  def self.rollup(date, relation: BillboardEvent)
    new(relation: relation).rollup(date)
  end

  def initialize(relation:)
    @relation = relation
  end

  attr_reader :relation

  # @return [Integer] the number of compacted rows created
  def rollup(date)
    day = date.all_day
    # Set statement_timeout for the initial query and then reset it
    relation.connection.execute("SET statement_timeout = '#{STATEMENT_TIMEOUT}s'")
    display_ad_ids = relation.where(created_at: day).distinct.pluck(:display_ad_id)
    relation.connection.execute("RESET statement_timeout")

    display_ad_ids.sum do |display_ad_id|
      # Each billboard is processed in its own transaction
      relation.transaction(requires_new: true) do
        relation.connection.execute("SET LOCAL statement_timeout = '#{STATEMENT_TIMEOUT}s'")
        relation.connection.exec_update(rollup_sql(display_ad_id, day), "#{self.class.name} Rollup")
      ensure
        relation.connection.execute("RESET statement_timeout")
      end
    end
  end

  private

  def rollup_sql(display_ad_id, day)
    relation.sanitize_sql_array([
                                  format(ROLLUP_SQL, table: relation.quoted_table_name),
                                  { display_ad_id: display_ad_id, from: day.begin, to: day.end, now: Time.current },
                                ])
  end
end
