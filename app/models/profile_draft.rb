class ProfileDraft < ApplicationRecord
  THEMES = %w[scrapbook journal terminal].freeze
  SECTIONS = %w[lid first article].freeze
  DECORATIONS = %w[flower planet code lightning].freeze
  MAX_STICKERS = 6

  belongs_to :user
  belongs_to :article, optional: true

  validates :theme, inclusion: { in: THEMES }
  validates :milestone, length: { maximum: 80 }
  validates :story, length: { maximum: 280 }
  validates :stickers, length: { maximum: MAX_STICKERS }
  validate :available_selections

  def article_choices
    posts = user.articles.published.full_posts
    pinned = user.profile_pins.where(pinnable_type: "Article").select(:pinnable_id)
    recent = posts.order(published_at: :desc).limit(30).select(:id)
    posts.where(id: pinned).or(posts.where(id: recent)).or(posts.where(id: article_id))
      .order(published_at: :desc).pluck(:id, :title)
  end

  def earned_badges
    user.badges.distinct.order(:title)
  end

  private

  def available_selections
    errors.add(:sections, :invalid) unless sections == (sections & SECTIONS)
    errors.add(:article, :invalid) if article_id && !user.articles.published.full_posts.exists?(article_id)
    return if stickers.empty?

    available = DECORATIONS + user.badge_achievements.distinct.pluck(:badge_id).map { |id| "badge-#{id}" }
    errors.add(:stickers, :invalid) unless stickers == (stickers & available)
  end
end
