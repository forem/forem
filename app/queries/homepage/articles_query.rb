module Homepage
  class ArticlesQuery
    ATTRIBUTES = %i[
      ai_disclosure_level
      cached_tag_list
      comments_count
      crossposted_at
      displayed_comments_count
      favorited_by_user_id
      id
      organization_id
      path
      public_reactions_count
      published_at
      reading_time
      title
      type_of
      user_id
      video_duration_in_seconds
      video_thumbnail_url
    ].freeze
    DEFAULT_PER_PAGE = 60
    MAX_PER_PAGE = 100
    MAX_PAGE = 100
    MAX_OFFSET = 10_000

    SORT_PARAMS = %i[hotness_score public_reactions_count published_at].freeze
    TOP_FEED_SORT_PARAMS = %i[score].freeze
    DEFAULT_SORT_DIRECTION = :desc

    # Joining on `roles.id = (users_roles.role_id + 0)` prevents PostgreSQL from
    # driving the anti-join through `index_users_roles_on_role_id` and forces
    # per-author lookups on `index_users_roles_on_user_id_and_role_id` + `roles_pkey`.
    NON_SPAM_AUTHOR_SQL = <<~SQL.squish.freeze
      NOT EXISTS (SELECT 1
        FROM users_roles
        INNER JOIN roles ON roles.id = (users_roles.role_id + 0)
        WHERE users_roles.user_id = articles.user_id
          AND roles.name = 'spam'
          AND roles.resource_type IS NULL
          AND roles.resource_id IS NULL)
    SQL

    def self.call(...)
      new(...).call
    end

    # TODO: [@rhymes] change frontend to start from page 1
    def initialize(
      approved: nil,
      published_at: nil,
      user_id: nil,
      organization_id: nil,
      tags: [],
      tagged: false,
      hidden_tags: [],
      sort_by: nil,
      sort_direction: nil,
      page: 0,
      per_page: DEFAULT_PER_PAGE
    )
      @relation = Article.published.from_subforem.select(*ATTRIBUTES)

      @approved = approved
      @published_at = published_at
      @user_id = user_id
      @organization_id = organization_id
      @tags = tags.presence || []
      @tagged = tagged
      @hidden_tags = hidden_tags.presence || []

      @sort_by = sort_by
      @sort_direction = sort_direction || DEFAULT_SORT_DIRECTION

      @page = page.to_i + 1
      @per_page = [(per_page || DEFAULT_PER_PAGE).to_i, MAX_PER_PAGE].min
    end

    def call
      return Article.none if beyond_max_offset?

      filter.merge(sort).merge(paginate)
    end

    private

    attr_reader :relation, :approved, :published_at, :user_id, :organization_id, :tags, :tagged, :hidden_tags,
                :sort_by, :sort_direction, :page, :per_page

    def filter
      @relation = @relation.full_posts
      @relation = @relation.where(approved: approved) unless approved.nil?
      @relation = @relation.where(published_at: published_at) if published_at.present?
      @relation = @relation.where(user_id: user_id) if user_id.present?
      @relation = @relation.where(organization_id: organization_id) if organization_id.present?
      @relation = @relation.cached_tagged_with_any(tags) if tags.any?
      @relation = @relation.not_cached_tagged_with_any(hidden_tags) if hidden_tags.any?
      @relation = apply_visibility_filter(@relation)

      relation
    end

    def apply_visibility_filter(scope)
      if profile_scoped?
        scope.where(NON_SPAM_AUTHOR_SQL)
      else
        scope.where("score >= 0") # Never return negative score articles
      end
    end

    def profile_scoped?
      (user_id.present? || organization_id.present?) && tags.empty? && !tagged
    end

    def sort
      return relation unless allowed_sort_param?

      # Articles often share the same value (score, public_reactions_count, or
      # published_at for bulk imports), so add id as a tiebreaker. Without it
      # offset pagination can repeat or skip rows between pages.
      relation.order(sort_by => sort_direction).order(id: sort_direction)
    end

    def allowed_sort_param?
      sort_param = sort_by&.to_sym
      return true if SORT_PARAMS.include?(sort_param)

      TOP_FEED_SORT_PARAMS.include?(sort_param) && top_feed_sort_allowed?
    end

    def top_feed_sort_allowed?
      user_id.blank? && organization_id.blank?
    end

    def paginate
      relation.page(page).per(per_page)
    end

    def beyond_max_offset?
      page > MAX_PAGE || ((page - 1) * per_page) >= MAX_OFFSET
    end
  end
end
