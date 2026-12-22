class LeaderboardsController < ApplicationController
  # No authorization required for entirely public controller

  def index
    @following_filter = params[:filter] == "following" && user_signed_in?
    if @following_filter
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Surrogate-Control"] = "no-store"
      @users = following_leaderboard_users
      @current_user_id = current_user.id
      @current_user_badge_count = current_user.badge_achievements_count
    else
      set_cache_control_headers(60)
      @users = base_leaderboard_scope
        .order(badge_achievements_count: :desc)
        .limit(100)
        .includes(badge_achievements: :badge)
        .to_a
    end
  end

  private

  def base_leaderboard_scope
    exclude_ids = excluded_leaderboard_user_ids
    query = User.registered
      .where("score >= 0")
      .where("badge_achievements_count > 0")
    exclude_ids.any? ? query.where.not(id: exclude_ids) : query
  end

  def excluded_leaderboard_user_ids
    @excluded_leaderboard_user_ids ||= [
      Settings::General.mascot_user_id,
      Settings::Community.staff_user_id,
    ].compact
  end

  def following_leaderboard_users
    followed_ids = current_user.follows.unblocked.for_followable_type("User").select(:followable_id)
    if current_user.blocking_others_count.positive?
      blocked_ids = UserBlock.where(blocker_id: current_user.id).select(:blocked_id)
      followed_ids = followed_ids.where.not(followable_id: blocked_ids)
    end

    users = base_leaderboard_scope
      .where(id: followed_ids)
      .order(badge_achievements_count: :desc, id: :asc)
      .limit(100)
      .to_a

    if current_user_eligible_for_leaderboard? && users.none? { |u| u.id == current_user.id }
      users << current_user
      users.sort_by! { |u| [-u.badge_achievements_count, u.id] }
      users = users.first(100)
    end

    return users if users.empty?

    ActiveRecord::Associations::Preloader.new(
      records: users,
      associations: { badge_achievements: :badge },
    ).call
    users
  end

  def current_user_eligible_for_leaderboard?
    current_user.registered? &&
      !current_user.score.nil? &&
      current_user.score >= 0 &&
      current_user.badge_achievements_count.positive? &&
      excluded_leaderboard_user_ids.exclude?(current_user.id)
  end
end
