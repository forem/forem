# Merges one day's similar AgentPageRead rows into one row each, entirely in Postgres, as
# BillboardEventRollup does. Rows with no match keep all their details.
#
# Agents reading for a person stay broken down by article and path. Everything else (crawlers, other
# bots and unidentified clients) touches most pages once, so merging it by article would save
# little: it is only kept per page type and agent.
class AgentPageReadRollup
  ATTRIBUTES_PRESERVED = %i[article_id path page_type content_format agent agent_type created_at].freeze
  ATTRIBUTES_DESTROYED = %i[id user_agent counts_for].freeze
  STATEMENT_TIMEOUT = BillboardEventRollup::STATEMENT_TIMEOUT
  DETAILED_AGENT_TYPES = %w[user-triggered dev-tool].freeze
  SHARED_COLUMNS = %i[page_type content_format agent agent_type].freeze

  def self.rollup(date)
    new(date).rollup
  end

  def initialize(date)
    @reads = AgentPageRead.where(created_at: date.all_day)
  end

  # @return [Integer] the number of compacted rows created
  def rollup
    @reads.distinct.pluck(:agent_type).sum do |agent_type|
      AgentPageRead.transaction do
        connection.execute("SET LOCAL statement_timeout = '#{STATEMENT_TIMEOUT}s'")
        connection.exec_update(rollup_sql(agent_type), "#{self.class.name} Rollup")
      end
    end
  end

  private

  def connection
    AgentPageRead.connection
  end

  def rollup_sql(agent_type)
    keys = SHARED_COLUMNS
    keys += %i[article_id path] if DETAILED_AGENT_TYPES.include?(agent_type)
    grouped = @reads.where(agent_type: agent_type).group(*keys).having("count(*) > 1")
      .select(*keys, "array_agg(id) AS ids", "sum(counts_for) AS counts_for", "min(created_at) AS created_at")
    columns = [*keys, :counts_for, :created_at].join(", ")

    <<~SQL.squish
      WITH grouped AS (#{grouped.to_sql}),
      deleted AS (DELETE FROM agent_page_reads WHERE id IN (SELECT unnest(ids) FROM grouped))
      INSERT INTO agent_page_reads (#{columns}) SELECT #{columns} FROM grouped
    SQL
  end
end
