class PageViewRollup
  ATTRIBUTES_PRESERVED = %i[article_id viewable_id viewable_type created_at user_id].freeze
  ATTRIBUTES_DESTROYED = %i[id domain path referrer updated_at user_agent counts_for_number_of_views
                            time_tracked_in_seconds region].freeze

  class ViewAggregator
    Compact = Struct.new(:views, :article_id, :viewable_id, :viewable_type, :user_id) do
      def to_h
        super.except(:views).merge({
                                     counts_for_number_of_views: views.sum(&:counts_for_number_of_views),
                                     time_tracked_in_seconds: views.sum(&:time_tracked_in_seconds)
                                   })
      end
    end

    def initialize
      @aggregator = Hash.new do |level1, group_key|
        level1[group_key] = Hash.new do |level2, user_id|
          level2[user_id] = []
        end
      end
    end

    def <<(view)
      group_key = [view.article_id, view.viewable_id, view.viewable_type]
      @aggregator[group_key][view.user_id] << view
    end

    def each
      @aggregator.each_pair do |group_key, grouped_by_user|
        grouped_by_user.each_pair do |user_id, views|
          next unless views.size > 1

          yield Compact.new(views, group_key[0], group_key[1], group_key[2], user_id)
        end
      end
    end

    private

    attr_reader :aggregator
  end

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
    inserted_ids = nil
    affected_article_ids = []

    relation.transaction do
      # Serialize concurrent rollups for the same hour so two runs cannot
      # aggregate the same source rows and double-count anonymous views.
      lock_key = Zlib.crc32("page_view_rollup:#{start_hour.to_i}")
      relation.connection.execute("SELECT pg_advisory_xact_lock(#{lock_key})")

      groups = relation.where(user_id: nil, created_at: start_hour...end_hour)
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
      return [] if groups.empty?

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
          updated_at: now,
        }
      end

      inserted_ids = relation.insert_all!(rows, returning: :id).rows.flatten
      relation.where(id: ids_to_delete).delete_all
      affected_article_ids = groups.map(&:first).compact.uniq
    end

    affected_article_ids.each { |article_id| Articles::UpdateArticleActivityWorker.perform_async(article_id) }

    relation.where(id: inserted_ids).to_a
  end
end
