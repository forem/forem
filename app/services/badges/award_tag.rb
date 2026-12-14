module Badges
  class AwardTag
    MESSAGE_TEMPLATE =
      "Congratulations on posting the most beloved [#%<tag_name>s](%<tag_url>s) post " \
      "from the past seven days! " \
      "Your winning post was [%<article_title>s](%<article_url>s). " \
      "(You can only win once per badge-eligible tag)".freeze

    RECENT_AWARD_WINDOW = 8.hours
    RECENT_AWARD_BATCH_SIZE = 500

    def self.call(...)
      new(...).call
    end

    def initialize(enqueued_at: Time.current)
      @enqueued_at = enqueued_at.utc
      # The first Thursday tick at 11:00 UTC opens a new award cycle.
      @cycle = (@enqueued_at - 11.hours).to_date.beginning_of_week(:thursday)
      @minimum_score = Settings::UserExperience.award_tag_minimum_score
      @published_since = @enqueued_at - 7.5.days
    end

    def call
      Tag.where.not(badge_id: nil).find_each do |tag|
        award_tag(tag)
      end
    end

    private

    def award_tag(tag)
      Badge.transaction do
        # Several tags can share a badge. Read its cycle only after acquiring the row lock.
        badge = Badge.lock.find_by(id: tag.badge_id)
        next unless badge
        next if badge.last_weekly_tag_award_on && badge.last_weekly_tag_award_on >= @cycle

        # Adopt an award from a pre-deploy worker so later retries also see its cycle.
        legacy_award = badge.last_weekly_tag_award_on.nil? && recently_awarded_badge_ids.include?(badge.id)
        next unless legacy_award || award_winner(tag, badge)

        badge.update_column(:last_weekly_tag_award_on, @cycle)
      end
    end

    def award_winner(tag, badge)
      winning_article = find_winning_article(tag)
      return false unless winning_article

      user = winning_article.user
      achievement = user.badge_achievements.create(
        badge: badge,
        rewarding_context_message_markdown: generate_message(tag, winning_article),
      )
      return false unless achievement.persisted?

      user.touch
      true
    end

    def find_winning_article(tag)
      Article.where("articles.score > ?", @minimum_score)
        .published
        .where.not(user_id: nil)
        .where("articles.published_at > ? AND articles.published_at <= ?", @published_since, @enqueued_at)
        .where(
          "NOT EXISTS (SELECT 1 FROM badge_achievements " \
          "WHERE badge_achievements.user_id = articles.user_id AND badge_achievements.badge_id = ?)",
          tag.badge_id,
        )
        .cached_tagged_with(tag)
        .order(score: :desc)
        .first
    end

    # Scan recent primary keys once, since (badge_id, created_at) is not indexed.
    def recently_awarded_badge_ids
      @recently_awarded_badge_ids ||= scan_recent_awards
    end

    def scan_recent_awards
      since = @enqueued_at - RECENT_AWARD_WINDOW
      awarded_ids = Set.new
      last_id = nil

      loop do
        scope = BadgeAchievement.order(id: :desc).limit(RECENT_AWARD_BATCH_SIZE)
        scope = scope.where("id < ?", last_id) if last_id
        rows = scope.pluck(:id, :badge_id, :created_at)
        break if rows.empty?

        any_within_window = false
        rows.each do |_id, badge_id, created_at|
          next unless created_at >= since

          any_within_window = true
          awarded_ids.add(badge_id)
        end

        break if rows.size < RECENT_AWARD_BATCH_SIZE || !any_within_window

        last_id = rows.last.first
      end

      awarded_ids
    end

    def generate_message(tag, winning_article)
      format(
        MESSAGE_TEMPLATE,
        tag_name: tag.name,
        tag_url: URL.tag(tag),
        article_title: winning_article.title,
        article_url: URL.article(winning_article),
      )
    end
  end
end
