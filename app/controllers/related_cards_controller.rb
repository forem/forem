# Serves the article sidebar's related slot (see Billboards::RelatedCardSelector). The answer
# depends only on the article, never on the viewer, so it is edge-cached for everyone and sets
# no cookies. The response also carries the shown organization's surrogate key, so saving the
# organization (an admin hiding its related cards, say) evicts it.
class RelatedCardsController < ApplicationController
  skip_before_action :remember_cookie_sync,
                     :forward_to_app_config_domain,
                     :redirect_custom_domain_non_profile_pages,
                     :set_request_signed_in_context
  after_action :never_share_responses_setting_cookies, only: %i[show]

  CACHE_SECONDS = 10.minutes.to_i
  ARTICLE_COLUMNS = %i[id user_id co_author_ids organization_id cached_tag_list hidden_billboard_locations].freeze

  def show
    skip_authorization
    set_cache_control_headers(CACHE_SECONDS)

    article_id = parsed_article_id
    card = select_card(article_id)
    set_surrogate_key_header(*surrogate_keys_for(article_id, card))
    render_card(card)
  end

  private

  def select_card(article_id)
    return if article_id.nil? || ApplicationConfig["DISABLE_BILLBOARDS"] == "yes"
    return unless Billboards::RelatedCardSelector.enabled?

    article = Article.published.select(*ARTICLE_COLUMNS, BillboardsController::ADJACENT_SPONSORS_PERMITTED)
      .find_by(id: article_id)
    Billboards::RelatedCardSelector.call(article: article.decorate) if article
  end

  def parsed_article_id
    raw = params[:article_id].to_s
    raw.to_i if raw.match?(/\A[1-9]\d{0,17}\z/)
  end

  def surrogate_keys_for(article_id, card)
    [
      ("related-card-#{article_id}" if article_id),
      ("articles/#{article_id}" if article_id),
      card.try(:record_key),
      card.try(:organization)&.record_key,
      card.try(:event)&.record_key,
    ].compact
  end

  # Avoid Devise/Warden loading `SELECT "users".*` or refreshing remember-me cookies on public
  # edge-cached requests. Matches Fastly's `X-Loggedin` split while keeping full auth checks on
  # private Forems (`verify_private_forem`).
  def user_signed_in?
    return super unless Settings::UserExperience.public

    request.cookies.key?("remember_user_token")
  end

  # This endpoint renders only a card fragment without layout or flash, so it never needs to load
  # the session store to check for pending flash messages.
  def flash_pending?
    false
  end

  # Defensive guard: never mark a shared edge-cached response cacheable if any cookie is queued.
  def never_share_responses_setting_cookies
    return unless RequestStore.store[:edge_caching_in_place]

    pending_cookies = Rack::Response.new
    cookies.write(pending_cookies)
    unset_cache_control_headers if pending_cookies.headers["Set-Cookie"].present?
  end

  def render_card(card)
    case card
    when Billboard
      @billboard = card
      render "billboards/show", layout: false
    when Organizations::RelatedCard
      render partial: "related_cards/organization", locals: { card: card }
    when Events::RelatedCard
      render partial: "related_cards/event", locals: { card: card }
    else
      render plain: ""
    end
  end
end
