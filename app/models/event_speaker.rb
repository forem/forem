class EventSpeaker < ApplicationRecord
  MAX_PER_EVENT = 25
  ROSTER_LIMIT = 25
  MAX_DISPLAY_NAME_LENGTH = 150
  MAX_ROLE_LENGTH = 64
  MAX_SOURCE_KEY_LENGTH = 128
  MAX_POSITION = 2_147_483_647

  belongs_to :event
  belongs_to :user, optional: true

  enum :status, { unclaimed: 0, suggested: 1, claimed: 2 }

  scope :ordered, -> { order(:position, :id) }
  scope :with_previews, -> { preload(user: %i[profile setting roles]) }

  before_validation :normalize_fields

  validates :display_name, presence: true, length: { maximum: MAX_DISPLAY_NAME_LENGTH }
  validates :role, length: { maximum: MAX_ROLE_LENGTH }, allow_blank: true
  validates :source_speaker_key, length: { maximum: MAX_SOURCE_KEY_LENGTH }, allow_blank: true
  validates :position,
            numericality: {
              only_integer: true,
              greater_than_or_equal_to: 0,
              less_than_or_equal_to: MAX_POSITION
            }
  validates :match_confidence,
            numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 },
            allow_nil: true
  validates :user_id, uniqueness: { scope: :event_id }, allow_nil: true
  validate :status_requires_user

  def self.roster_for(event, limit: ROSTER_LIMIT)
    where(event_id: event.sub_events.published.select(:id))
      .joins(:user).where(users: { registered: true })
      .where(
        "NOT EXISTS (SELECT 1 FROM users_roles " \
        "INNER JOIN roles ON roles.id = users_roles.role_id " \
        "WHERE users_roles.user_id = event_speakers.user_id " \
        "AND roles.name IN ('spam', 'suspended') " \
        "AND roles.resource_type IS NULL AND roles.resource_id IS NULL)",
      )
      .select(:user_id, "COUNT(*) AS talk_count")
      .group(:user_id).order(talk_count: :desc, user_id: :asc)
      .limit(limit)
      .with_previews
      .select { |speaker| speaker.public_user.present? }
  end

  def self.published_talks_for(user)
    Event.published.where(id: where(user: user).select(:event_id))
      .order(start_time: :desc, id: :desc).limit(10).preload(:parent_events)
  end

  def public_user
    return unless user&.registered? && !user.spam_or_suspended?

    user
  end

  private

  def normalize_fields
    self.display_name = display_name.to_s.squish
    self.role = role.to_s.squish.presence
    self.source_speaker_key = source_speaker_key.to_s.strip.presence
  end

  def status_requires_user
    return if unclaimed? || user_id.present?

    errors.add(:status, "cannot be #{status} without a linked user")
  end
end
