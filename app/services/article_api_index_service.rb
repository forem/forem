class ArticleApiIndexService
  DEFAULT_PER_PAGE = 30
  MAX_TOP_DAYS = 730

  def initialize(params)
    @page = params[:page].to_i
    @tag = params[:tag]
    @tags = params[:tags]
    @tags_exclude = params[:tags_exclude]
    @username = params[:username]
    @state = params[:state]
    @sort = params[:sort]
    @top = params[:top]
    @collection_id = params[:collection_id]
    @per_page = [(params[:per_page] || DEFAULT_PER_PAGE).to_i, per_page_max].min
    @per_page_requested = params[:per_page].present?
  end

  def get
    if tag.present?
      tag_articles
    elsif tags.present? || tags_exclude.present?
      tagged_articles
    elsif username.present?
      username_articles
    elsif state.present?
      state_articles(state)
    elsif top.present?
      top_articles
    elsif collection_id.present?
      collection_articles(collection_id)
    elsif sort.present?
      sorted_articles(sort)
    else
      base_articles
    end
  end

  private

  attr_reader :tag, :tags, :tags_exclude, :username, :page, :state, :sort, :top, :collection_id, :per_page

  def per_page_max
    (ApplicationConfig["API_PER_PAGE_MAX"] || 1000).to_i
  end

  def username_articles
    # state=all lifts the default page size, but never overrides an explicit per_page
    articles_per_page = @state == "all" && !@per_page_requested ? per_page_max : per_page

    if (user_id = User.where(username: username).pick(:id))
      published_articles_with_users_and_organizations
        .where(user_id: user_id)
        .order(published_at: :desc)
        .page(page)
        .per(articles_per_page)
    elsif (organization_id = Organization.where(slug: username).pick(:id))
      published_articles_with_users_and_organizations
        .where(organization_id: organization_id)
        .order(published_at: :desc)
        .page(page)
        .per(articles_per_page)
    else
      Article.none
    end
  end

  def tag_articles
    articles = if Tag.where(name: tag).pick(:requires_approval)
                 published_articles_with_users_and_organizations
                   .cached_tagged_with(tag)
                   .approved
                   .order(published_at: :desc)
               elsif top.present?
                 published_articles_with_users_and_organizations
                   .cached_tagged_with(tag)
                   .where("published_at > ?", top_days.days.ago)
                   .order(score: :desc)
               else
                 # Evaluating the published check as a single boolean expression keeps
                 # PostgreSQL from intersecting the selective `index_articles_on_tags_array`
                 # GIN bitmap with multi-million-row full-history B-tree bitmaps on
                 # `index_articles_on_published` and `index_articles_on_published_at`.
                 Article.from_subforem
                   .includes([{ user: :profile }, :organization])
                   .where("COALESCE(articles.published AND articles.published_at <= ?, false)", Time.current)
                   .cached_tagged_with(tag)
                   .order(hotness_score: :desc)
               end

    articles.page(page).per(per_page || DEFAULT_PER_PAGE)
  end

  def tagged_articles
    articles = published_articles_with_users_and_organizations

    if tags.present?
      tag_array = tags.split(",").map(&:strip).reject(&:blank?)
      articles = articles.cached_tagged_with_any(tag_array).unscope(:select) if tag_array.any?
    end

    if tags_exclude.present?
      exclude_array = tags_exclude.split(",").map(&:strip).reject(&:blank?)
      articles = articles.not_cached_tagged_with_any(exclude_array) if exclude_array.any?
    end

    articles
      .order(score: :desc)
      .page(page).per(per_page || DEFAULT_PER_PAGE)
  end

  def top_articles
    published_articles_with_users_and_organizations
      .where("published_at > ?", top_days.days.ago)
      .order(score: :desc)
      .page(page).per(per_page || DEFAULT_PER_PAGE)
  end

  def top_days
    top.to_i.clamp(0, MAX_TOP_DAYS)
  end

  def state_articles(state)
    articles = published_articles_with_users_and_organizations

    articles = case state
               when "fresh"
                 articles.where(
                   "public_reactions_count < ? AND published_at > ? AND score > ?", 2, 7.hours.ago, -2
                 )
               when "rising"
                 articles.where(
                   "public_reactions_count > ? AND public_reactions_count < ? AND published_at > ?",
                   19, 33, 3.days.ago
                 )
               when "recent"
                 articles.order(published_at: :desc)
               else
                 Article.none
               end

    articles.page(page).per(per_page || DEFAULT_PER_PAGE)
  end

  def collection_articles(collection_id)
    published_articles_with_users_and_organizations
      .where(collection_id: collection_id)
      .order(:published_at)
      .page(page)
      .per(per_page || DEFAULT_PER_PAGE)
  end

  def sorted_articles(sort)
    # This could be expanded to allow additional sorting options
    if sort == "desc"
      published_articles_with_users_and_organizations
        .order(published_at: :desc)
        .page(page)
        .per(per_page || DEFAULT_PER_PAGE)
    else
      Article.none
    end
  end

  def base_articles
    published_articles_with_users_and_organizations
      .featured
      .order(hotness_score: :desc)
      .page(page)
      .per(per_page || DEFAULT_PER_PAGE)
  end

  def published_articles_with_users_and_organizations
    Article.published.from_subforem.includes([{ user: :profile }, :organization])
  end
end
