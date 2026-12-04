module AudienceSegmentTargeting
  extend ActiveSupport::Concern

  included do
    belongs_to :audience_segment, optional: true

    validate :validate_targetable_audience
  end

  def targetable_audience?
    audience_segment ? !audience_segment.draft? : audience_segment_id.nil?
  end

  def reviewed_audience_allows?(user)
    targetable_audience? && (!audience_segment&.approved? || audience_segment.includes?(user))
  end

  private

  def validate_targetable_audience
    errors.add(:base, I18n.t("models.audience_segment.unavailable_for_targeting")) unless targetable_audience?
  end
end
