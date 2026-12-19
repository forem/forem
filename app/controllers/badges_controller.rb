class BadgesController < ApplicationController
  before_action :set_cache_control_headers, only: [:show]
  # No authorization required for entirely public controller

  def index
    @badges = Badge.order(:created_at).to_a
    return unless user_signed_in? && @badges.any?

    @award_counts = current_user.badge_achievements.pluck(:badge_id).tally
    earned, unearned = @badges.partition { |badge| @award_counts.key?(badge.id) }
    groups = { "all" => @badges, "earned" => earned, "unearned" => unearned }

    @badge_counts = groups.transform_values(&:size)
    @filter = params[:filter].presence_in(groups.keys) || "all"
    @badges = groups.fetch(@filter)
  end

  def show
    @badge = Badge.find_by(slug: params[:slug]) || not_found
    set_surrogate_key_header "badges-show-action"
  end
end
