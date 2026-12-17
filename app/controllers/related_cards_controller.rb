# Serves the article sidebar's related slot (see Billboards::RelatedCardSelector). The answer
# depends only on the article, never on the viewer, so it is edge-cached for everyone and sets
# no cookies.
class RelatedCardsController < ApplicationController
  skip_before_action :remember_cookie_sync,
                     :forward_to_app_config_domain,
                     :redirect_custom_domain_non_profile_pages,
                     :set_request_signed_in_context

  CACHE_SECONDS = 10.minutes.to_i
  ARTICLE_COLUMNS = %i[id user_id co_author_ids organization_id cached_tag_list hidden_billboard_locations].freeze

  def show
    skip_authorization
    set_cache_control_headers(CACHE_SECONDS)
    set_surrogate_key_header("related-card-#{params[:article_id].to_i}")

    article = Article.published.select(*ARTICLE_COLUMNS).find_by(id: params[:article_id])
    card = Billboards::RelatedCardSelector.call(article: article.decorate) if article
    render_card(card)
  end

  private

  def render_card(card)
    case card
    when Billboard
      @billboard = card
      render "billboards/show", layout: false
    else
      render plain: ""
    end
  end
end
