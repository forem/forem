class PageViewRollup
  ATTRIBUTES_PRESERVED = %i[article_id viewable_id viewable_type created_at user_id].freeze
  ATTRIBUTES_DESTROYED = %i[id domain path referrer updated_at user_agent counts_for_number_of_views
                            time_tracked_in_seconds region].freeze
  DELETE_BATCH_SIZE = 5_000

  def self.rollup(date, relation: PageView)
    new(relation: relation).rollup(date)
  end

  def initialize(relation:)
    @relation = relation
  end

  attr_reader :relation

  def rollup(date)
    created = []
    fixed_date = date.to_datetime.beginning_of_day

    (0..23).each do |hour|
      start_hour = fixed_date.change(hour: hour)
      end_hour = fixed_date.change(hour: hour + 1)
      created.concat(rollup_hour(start_hour, end_hour))
    end

    created
  end

  private

  def rollup_hour(start_hour, end_hour)
    inserted_ids = []

    relation.transaction do
      # Serialize concurrent rollups for the same hour so two runs cannot
      # aggregate the same source rows and double-count anonymous views.
      lock_key = Zlib.crc32("page_view_rollup:#{start_hour.to_i}")
      relation.connection.execute("SELECT pg_advisory_xact_lock(#{lock_key})")

      groups = grouped_anonymous_views(start_hour, end_hour)
      next if groups.empty?

      rows, ids_to_delete = build_compacted_rows(groups, start_hour)
      inserted_ids = relation.insert_all!(rows, returning: :id).rows.flatten
      ids_to_delete.each_slice(DELETE_BATCH_SIZE) do |batch|
        relation.where(id: batch).delete_all
      end
    end

    return [] if inserted_ids.empty?

    relation.where(id: inserted_ids).to_a
  end

  def grouped_anonymous_views(start_hour, end_hour)
    relation.where(user_id: nil, created_at: start_hour...end_hour)
      .group(:article_id, :viewable_id, :viewable_type)
      .having("COUNT(*) > 1")
      .pluck(
        :article_id,
        :viewable_id,
        :viewable_type,
        Arel.sql("SUM(counts_for_number_of_views)"),
        Arel.sql("SUM(time_tracked_in_seconds)"),
        Arel.sql("ARRAY_AGG(id)"),
      )
  end

  def build_compacted_rows(groups, start_hour)
    now = Time.current
    ids_to_delete = []
    rows = groups.map do |article_id, viewable_id, viewable_type, view_count, time_tracked, ids|
      ids_to_delete.concat(ids)
      {
        article_id: article_id,
        viewable_id: viewable_id,
        viewable_type: viewable_type,
        user_id: nil,
        counts_for_number_of_views: view_count,
        time_tracked_in_seconds: time_tracked,
        created_at: start_hour,
        updated_at: now
      }
    end
    [rows, ids_to_delete]
  end
end
