module Api
  module AnalyticsController
    extend ActiveSupport::Concern

    def totals
      analytics = AnalyticsService.new(@owner, article_id: analytics_params[:article_id])
      render_json_payload(analytics.totals)
    end

    def historical
      analytics = AnalyticsService.new(
        @owner,
        start_date: params[:start], end_date: params[:end], article_id: params[:article_id],
      )
      render json: analytics.grouped_by_day_json
    end

    def past_day
      analytics = AnalyticsService.new(
        @owner, start_date: 1.day.ago, article_id: params[:article_id]
      )
      render json: analytics.grouped_by_day_json
    end

    def referrers
      analytics = AnalyticsService.new(
        @owner,
        start_date: params[:start], end_date: params[:end], article_id: params[:article_id],
      )
      render_json_payload(analytics.referrers)
    end

    def top_contributors
      analytics = AnalyticsService.new(
        @owner,
        start_date: params[:start], end_date: params[:end], article_id: params[:article_id],
      )
      render_json_payload(analytics.top_contributors)
    end

    def follower_engagement
      analytics = AnalyticsService.new(
        @owner,
        start_date: params[:start], end_date: params[:end],
      )
      render_json_payload(analytics.follower_engagement)
    end

    # Bundled endpoint: returns every payload the analytics dashboard UI needs
    # in a single response. Consolidating into one request avoids tripping the
    # per-IP Rack::Attack api_throttle (3 GETs/sec), halves middleware overhead,
    # and gives the client a consistent point-in-time snapshot across panels.
    def dashboard
      # No HTTP or server-side cache (see #disable_caching): the dashboard is a
      # personal/owner-scoped view that must reflect new activity (page views,
      # reactions, comments) immediately. Reads now hit the ArticleActivity
      # fast-path (single indexed row lookup), so removing the cache is cheap
      # and keeps the numbers honest. The endpoint is rate-limited at the
      # Rack::Attack layer, so naive reload mashing is already bounded.
      dated = AnalyticsService.new(
        @owner,
        start_date: params[:start],
        end_date: params[:end],
        article_id: params[:article_id],
        default_start_to_floor: true,
      )

      render json: dated.dashboard_json
    end

    # Rolling 365-day per-user activity counts for the GitHub-style heatmap
    # rendered at the top of /dashboard/analytics. Always personal-scoped:
    # ignores @org and @owner and uses the authenticated user so org tabs
    # don't display the heatmap (out of scope for MVP).
    #
    # Accepts an optional `end` param (YYYY-MM-DD) to shift the 365-day
    # window back in time so users can browse historical years. Future dates
    # are clamped to today in the service. Like every analytics action it is
    # never HTTP cached (see #disable_caching) so newly-recorded activity
    # surfaces immediately; the underlying data fetch for historical windows
    # is cached for 24h server-side.
    def heatmap
      end_date = parse_heatmap_end_date(params[:end])
      data = UserActivityHeatmapService.new(@user, end_date: end_date).call
      render_json_payload(data)
    end

    private

    # Analytics responses are private to the authenticated owner. Fastly ignores
    # a bare `Cache-Control: no-store` and applies the service default TTL, and
    # its cache key does not include the api-key header, so the response must be
    # marked `private` and `Surrogate-Control: no-store` to keep it out of the
    # shared edge cache (otherwise anonymous callers get the cached payload).
    def disable_caching
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Surrogate-Control"] = "no-store"
    end

    def render_json_payload(data)
      render json: ForemNative.encode_json(data) || data.to_json
    end

    def authorize_user_organization
      return unless analytics_params[:organization_id]

      @org = Organization.find(analytics_params[:organization_id])
      authorize(@org, :analytics?)
    end

    def load_owner
      @owner = @org || super_admin_article_owner || @user
    end

    def super_admin_article_owner
      return unless analytics_params[:article_id].present? && @user.super_admin?

      article = Article.from_subforem.find_by(id: analytics_params[:article_id])
      article&.organization || article&.user
    end

    def validate_date_params
      # The bundled `dashboard` endpoint allows an omitted `start` and falls
      # back to the owner's registration date so Infinity range works without
      # the client knowing the account creation date. All other actions still
      # require an explicit `start`. `end` is always validated when supplied
      # so a malformed value can't silently fall back to Time.current and
      # poison the cache key.
      if analytics_params[:start].blank?
        raise ArgumentError, I18n.t("api.v0.analytics_controller.start_missing") unless action_name == "dashboard"

        if analytics_params[:end].present? && !valid_end_param?
          raise ArgumentError, I18n.t("api.v0.analytics_controller.invalid_date_format")
        end

        return
      end

      raise ArgumentError, I18n.t("api.v0.analytics_controller.invalid_date_format") unless valid_date_params?
    end

    def analytics_params
      params.permit(:organization_id, :article_id, :start, :end)
    end

    def valid_date_params?
      date_regex = /\A\d{4}-\d{1,2}-\d{1,2}\Z/ # for example, 2019-03-22 or 2019-2-1
      if analytics_params[:end]
        (analytics_params[:start] =~ date_regex)&.zero? && (analytics_params[:end] =~ date_regex)&.zero?
      else
        (analytics_params[:start] =~ date_regex)&.zero?
      end
    end

    def valid_end_param?
      (analytics_params[:end] =~ /\A\d{4}-\d{1,2}-\d{1,2}\Z/)&.zero?
    end

    # Parses the optional `end` param for the heatmap endpoint. Blank → today.
    # Invalid format raises ArgumentError so error_unprocessable_entity returns
    # a 422 instead of silently falling back (which would poison the cache).
    def parse_heatmap_end_date(raw)
      return Date.current if raw.blank?
      unless raw.match?(/\A\d{4}-\d{1,2}-\d{1,2}\Z/)
        raise ArgumentError, I18n.t("api.v0.analytics_controller.invalid_date_format")
      end

      Date.parse(raw)
    end
  end
end
