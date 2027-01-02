# @note When we destroy the related article (via pinnable), it's using
#       dependent: :delete for the relationship.  That means no
#       before/after destroy callbacks will be called on this object.
class ProfilePin < ApplicationRecord
  belongs_to :pinnable, polymorphic: true
  belongs_to :profile, polymorphic: true

  validates :profile_type, inclusion: { in: %w[User Organization] } # Future could be tag, etc.
  validates :pinnable_id, uniqueness: { scope: %i[profile_id profile_type pinnable_type] }
  validates :pinnable_type, inclusion: { in: %w[Article] } # Future could be comments, etc.
  validate :only_five_pins_per_profile, on: :create
  validate :pinnable_belongs_to_profile

  before_create :enforce_pin_limit_with_lock, if: -> { profile.present? }

  private

  def only_five_pins_per_profile
    return unless profile && pin_limit_reached?

    errors.add(:base, I18n.t("models.profile_pin.only_five"))
  end

  def enforce_pin_limit_with_lock
    profile.class.where(id: profile_id).lock.pick(:id)
    return unless pin_limit_reached?

    errors.add(:base, I18n.t("models.profile_pin.only_five"))
    throw(:abort)
  end

  def pin_limit_reached?
    self.class.uncached { self.class.where(profile: profile).count >= 5 }
  end

  def pinnable_belongs_to_profile
    return if pinnable.present? && pinnable_owner_id == profile_id

    errors.add(:pinnable_id, I18n.t("models.profile_pin.pin_unpermitted"))
  end

  def pinnable_owner_id
    profile_type == "Organization" ? pinnable.organization_id : pinnable.user_id
  end
end
