class ProfileDraft < ApplicationRecord
  THEMES = %w[scrapbook journal terminal].freeze
  COVERS = %w[city coast hills].freeze
  SECTIONS = %w[article lid first projects writing about invite].freeze
  STARTER_STICKERS = %w[flower planet code lightning cherry ghost].freeze
  DECORATIONS = (STARTER_STICKERS + %w[duck disk sprout mug]).freeze
  MAX_STICKERS = 6
  MAX_MILESTONE_LENGTH = 80

  belongs_to :user
  belongs_to :article, optional: true

  normalizes :intro, :invitation, :story, with: ->(value) { value.gsub(/\r\n?/, "\n") }

  validates :theme, inclusion: { in: THEMES }
  validates :cover, inclusion: { in: COVERS }
  validates :intro, length: { maximum: 200 }
  validates :invitation, length: { maximum: 160 }
  validates :milestone, length: { maximum: MAX_MILESTONE_LENGTH }
  validates :story, length: { maximum: 280 }
  validates :stickers, length: { maximum: MAX_STICKERS }
  validate :available_selections

  def eligible_posts
    user.articles.published.full_posts.where(archived: false)
  end

  def revision
    updated_at&.iso8601(6) || "new"
  end

  private

  def available_selections
    errors.add(:sections, :invalid) unless sections == (sections & SECTIONS)
    errors.add(:article, :invalid) if article_id && !eligible_posts.exists?(article_id)
    return if stickers.empty?

    available = DECORATIONS + user.badge_achievements.distinct.pluck(:badge_id).map { |id| "badge-#{id}" }
    errors.add(:stickers, :invalid) unless stickers == (stickers & available)
  end
end
