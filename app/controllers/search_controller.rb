class SearchController < ApplicationController
  before_action :authenticate_user!, only: %i[tags reactions usernames]
  before_action :format_integer_params
  before_action :sanitize_params, only: %i[listings reactions feed_content]

  LISTINGS_PARAMS = [
    :category,
    :listing_search,
    :page,
    :per_page,
    :tag_boolean_mode,
    {
      tags: []
    },
  ].freeze

  REACTION_PARAMS = [
    :page,
    :per_page,
    :category,
    :search_fields,
    :tag_boolean_mode,
    {
      tag_names: [],
      status: []
    },
  ].freeze

  USER_PARAMS = %i[
    search_fields
    page
    per_page
  ].freeze

  FEED_PARAMS = [
    :approved,
    :class_name,
    :id,
    :organization_id,
    :page,
    :per_page,
    :search_fields,
    :sort_by,
    :sort_direction,
    :tag,
    :user_id,
    {
      tag_names: [],
      hidden_tags: [],
      published_at: [:gte]
    },
  ].freeze

  VALID_SORT_DIRECTIONS = %i[asc desc].freeze

  def tags
    result = Search::Tag.search_documents(term: params[:name], format: :json)
    render_search_result(result)
  end

  def listings
    render json: { result: [] }
  end

  def usernames
    context = commentable_context(params[:context_type])&.find(params[:context_id])
    priority_ids = params[:priority_user_ids] || []

    result = Search::Username.search_documents(
      params[:username],
      context: context,
      priority_user_ids: priority_ids,
      recent_user_ids: current_user&.cached_recent_user_ids,
      requesting_user_id: current_user&.id,
      format: :json,
    )

    render_search_result(result)
  end

  # rubocop:disable Metrics/PerceivedComplexity, Metrics/CyclomaticComplexity
  def feed_content
    requested_page = (feed_params[:page] || params[:page]).to_i
    if requested_page >= Homepage::ArticlesQuery::MAX_PAGE
      render json: { result: [] }
      return
    end

    class_name = feed_params[:class_name].to_s.inquiry

    is_homepage_search =
      class_name.Article? &&
      feed_params[:search_fields].blank? &&
      feed_params[:sort_by].present?

    # If Algolia is configured and it's not a homepage search, return blank response
    algolia_configured = (ApplicationConfig["ALGOLIA_APPLICATION_ID"].present? &&
                          ApplicationConfig["ALGOLIA_API_KEY"].present?) ||
      (Settings::General.algolia_application_id.present? &&
       Settings::General.algolia_api_key.present?)

    if algolia_configured && !is_homepage_search
      render json: { result: [] }
      return
    end

    # Add surrogate/edge caching headers for homepage searches (10 minutes)
    set_cache_control_headers(600) if is_homepage_search

    result =
      if class_name.blank?
        search_postgres_article(format: :json)
      elsif is_homepage_search
        # NOTE: published_at is sent from the frontend in the following ES-friendly format:
        # => {"published_at"=>{"gte"=>"2021-04-06T14:53:23Z"}}
        published_at_gte = feed_params.dig(:published_at, :gte)
        published_at_gte = Time.zone.parse(published_at_gte) if published_at_gte
        published_at = published_at_gte ? published_at_gte.. : nil

        # Despite the name "Homepage", this is used by the following index pages:
        # => homepage (default, top week/month/year/infinity, latest)
        # => profile page
        # => organization page
        # => tag index page
        Homepage::FetchArticles.call(
          approved: feed_params[:approved],
          published_at: published_at,
          user_id: feed_params[:user_id],
          organization_id: feed_params[:organization_id],
          tags: feed_params[:tag_names],
          hidden_tags: feed_params[:hidden_tags],
          sort_by: params[:sort_by],
          sort_direction: params[:sort_direction],
          page: params[:page],
          per_page: params[:per_page],
          format: :json,
        )
      elsif class_name.Comment?
        Search::Comment.search_documents(
          page: feed_params[:page],
          per_page: feed_params[:per_page],
          sort_by: feed_params[:sort_by],
          sort_direction: feed_params[:sort_direction],
          term: feed_params[:search_fields],
          format: :json,
        )
      elsif class_name.Organization?
        Search::Organization.search_documents(
          page: feed_params[:page],
          per_page: feed_params[:per_page],
          sort_by: feed_params[:sort_by],
          sort_direction: feed_params[:sort_direction],
          term: feed_params[:search_fields],
          format: :json,
        )
      elsif class_name.PodcastEpisode?
        Search::PodcastEpisode.search_documents(
          page: feed_params[:page],
          per_page: feed_params[:per_page],
          sort_by: feed_params[:sort_by],
          sort_direction: feed_params[:sort_direction],
          term: feed_params[:search_fields],
          format: :json,
        )
      elsif class_name.User?
        Search::User.search_documents(
          term: feed_params[:search_fields],
          page: feed_params[:page],
          per_page: feed_params[:per_page],
          sort_by: feed_params[:sort_by] == "published_at" ? :created_at : nil,
          sort_direction: feed_params[:sort_direction],
          format: :json,
        )
      elsif class_name.Article?
        search_postgres_article(format: :json)
      elsif class_name.Tag?
        Search::Tag.search_documents(
          term: feed_params[:search_fields],
          page: feed_params[:page],
          per_page: feed_params[:per_page],
          format: :json,
        )
      end

    render_search_result(result)
  end
  # rubocop:enable Metrics/PerceivedComplexity, Metrics/CyclomaticComplexity

  def reactions
    # [@rhymes] we're recycling the existing params as we want to change the frontend as
    # little as possible, we might simplify in the future
    result = Search::ReadingList.search_documents(
      current_user,
      page: reaction_params[:page],
      per_page: reaction_params[:per_page],
      statuses: reaction_params[:status],
      tags: reaction_params[:tag_names],
      term: reaction_params[:search_fields],
      subforem_id: RequestStore.store[:subforem_id],
      format: :json,
    )

    if result.is_a?(Homepage::ArticleSerializer::EncodedJson)
      render json: result.to_str
    else
      render json: { result: result[:items], total: result[:total] }
    end
  end

  private

  def render_search_result(result)
    if result.is_a?(Homepage::ArticleSerializer::EncodedJson)
      render json: result.to_str
    else
      render json: { result: result }
    end
  end

  def commentable_context(context_type)
    context_type.constantize if Comment::COMMENTABLE_TYPES.include?(context_type)
  end

  def search_postgres_article(format: :hash)
    Search::Article.search_documents(
      term: feed_params[:search_fields],
      user_id: feed_params[:user_id],
      tagged: feed_params[:tag_names].present?,
      sort_by: feed_params[:sort_by],
      sort_direction: feed_params[:sort_direction],
      page: feed_params[:page],
      per_page: feed_params[:per_page],
      format: format,
    )
  end

  def listing_params
    params.permit(LISTINGS_PARAMS)
  end

  def user_params
    params.permit(USER_PARAMS)
  end

  def feed_params
    params.permit(FEED_PARAMS)
  end

  def reaction_params
    params.permit(REACTION_PARAMS)
  end

  def format_integer_params
    %i[page per_page].each do |key|
      next unless params.key?(key)

      value = params[key]
      if value.is_a?(String) || value.is_a?(Integer)
        params[key] = value.to_i if value.present?
      else
        params.delete(key)
      end
    end
  end

  # Some Elasticsearches/QueryBuilders treat values such as empty Strings and
  # nil differently. This is a helper method to remove any params that are
  # blank before passing it to Elasticsearch.
  def sanitize_params
    params.compact_blank!
    remove_invalid_sort_directions
  end

  def remove_invalid_sort_directions
    return unless params.key?(:sort_direction)

    value = params[:sort_direction]
    if value.is_a?(String) || value.is_a?(Symbol)
      direction = value.downcase.to_sym
      params.delete(:sort_direction) unless direction.in?(VALID_SORT_DIRECTIONS)
    else
      params.delete(:sort_direction)
    end
  end
end
