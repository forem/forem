module Admin
  class OverviewController < Admin::ApplicationController
    layout "admin"

    STATS_CACHE_EXPIRY = 15.minutes
    STATS_CACHE_RACE_CONDITION_TTL = 30.seconds
    VALID_STATS_PERIODS = [7, 30, 90].freeze

    def index; end

    def stats
      period = (params[:period] || 7).to_i
      period = 7 unless VALID_STATS_PERIODS.include?(period)

      stats = Rails.cache.fetch(
        "admin/overview/stats/#{period}",
        expires_in: STATS_CACHE_EXPIRY,
        race_condition_ttl: STATS_CACHE_RACE_CONDITION_TTL,
      ) do
        Admin::StatsData.new(period).call
      end

      render json: stats
    end
  end
end
