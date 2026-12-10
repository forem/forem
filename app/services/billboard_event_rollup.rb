class BillboardEventRollup
  ATTRIBUTES_PRESERVED = %i[user_id display_ad_id category context_type created_at].freeze
  ATTRIBUTES_DESTROYED = %i[id counts_for updated_at article_id geolocation seconds_visible user_agent].freeze
  STATEMENT_TIMEOUT = ENV.fetch("STATEMENT_TIMEOUT_BULK_DELETE", 10_000).to_i.seconds / 1_000.to_f

  # Merges each billboard's same-day events that share user, category and context into one row,
  # entirely in Postgres: loading a busy billboard's day into Ruby exhausted worker memory.
  # Events with no match keep their row. No model validations run: this compacts existing rows.
  GROUP_COLUMNS = %i[user_id display_ad_id category context_type].freeze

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
        # SET LOCAL ends with the transaction, so no RESET (which would fail in an aborted one).
        relation.connection.execute("SET LOCAL statement_timeout = '#{STATEMENT_TIMEOUT}s'")
        relation.connection.exec_update(rollup_sql(display_ad_id, day), "#{self.class.name} Rollup")
      end
    end
  end

  private

  # Groups only rows the relation selects, and deletes only the rows it grouped.
  def rollup_sql(display_ad_id, day)
    grouped = relation.unscope(:order).where(display_ad_id: display_ad_id, created_at: day)
      .group(*GROUP_COLUMNS).having("count(*) > 1")
      .select(*GROUP_COLUMNS, "array_agg(id) AS ids", "sum(counts_for) AS counts_for",
              "sum(seconds_visible) AS seconds_visible", "min(created_at) AS created_at")
    table = relation.quoted_table_name
    columns = [*GROUP_COLUMNS, :counts_for, :seconds_visible, :created_at].join(", ")

    <<~SQL.squish
      WITH grouped AS (#{grouped.to_sql}),
      deleted AS (DELETE FROM #{table} WHERE id IN (SELECT unnest(ids) FROM grouped))
      INSERT INTO #{table} (#{columns}, updated_at)
      SELECT #{columns}, #{relation.connection.quote(Time.current)} FROM grouped
    SQL
  end
end
