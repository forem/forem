class PodcastEpisodesController < ApplicationController
  DEFAULT_EPISODES_LIMIT = 6
  FILTERED_EPISODES_LIMIT = 10
  MAX_QUERY_LENGTH = 100

  # No authorization required for entirely public controller
  before_action :configure_cache_headers, only: [:index]

  def index
    @podcast_index = true
    @following_only = following_filter_requested?
    @query = params[:q].strip.first(MAX_QUERY_LENGTH).strip.presence if params[:q].is_a?(String)
    @locale_param = valid_locale_param

    @more_podcasts = filtered_podcasts_scope.to_a
    @featured_podcasts = @following_only || @query ? [] : Podcast.available.featured.order(title: :asc).limit(4)
    @podcast_episodes = PodcastEpisodeDecorator.decorate_collection(load_episodes)

    set_surrogate_key_header(["podcast_episodes_all"] + @podcast_episodes.map(&:record_key)) unless @following_only
    render template: "podcast_episodes/index"
  end

  private

  def configure_cache_headers
    if following_filter_requested?
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Surrogate-Control"] = "no-store"
    else
      set_cache_control_headers
    end
  end

  def following_filter_requested?
    params[:filter] == "following" && user_signed_in?
  end

  def valid_locale_param
    locale = request.path_parameters[:locale]
    locale if Constants::Settings::UserExperience::SUPPORTED_LOCALES.key?(locale)
  end

  def filtered_podcasts_scope
    scope = Podcast.available.order(title: :asc)
    if @following_only
      followed_ids = current_user.follows_by_type("Podcast").except(:includes).select(:followable_id)
      scope = scope.where(id: followed_ids)
    end
    return scope unless @query

    pattern = "%#{Podcast.sanitize_sql_like(@query)}%"
    scope.where("podcasts.title ILIKE :q OR podcasts.description ILIKE :q OR podcasts.slug ILIKE :q", q: pattern)
  end

  def load_episodes
    return PodcastEpisode.none if @more_podcasts.empty?

    unless @following_only || @query
      return PodcastEpisode.available.includes(:podcast).order(published_at: :desc).limit(DEFAULT_EPISODES_LIMIT)
    end

    podcasts_by_id = @more_podcasts.index_by(&:id)
    episodes = PodcastEpisode.reachable
      .where(podcast_id: podcasts_by_id.keys)
      .order(published_at: :desc)
      .limit(FILTERED_EPISODES_LIMIT)
      .to_a
    episodes.each { |episode| episode.association(:podcast).target = podcasts_by_id[episode.podcast_id] }
  end
end
