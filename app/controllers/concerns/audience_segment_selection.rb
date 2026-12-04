module AudienceSegmentSelection
  private

  def check_requested_audience(id)
    return unless id.to_s.strip.match?(/\A\d+\z/)
    return if AudienceSegment.targetable.exists?(id)

    render plain: I18n.t("models.audience_segment.unavailable_for_targeting"), status: :unprocessable_entity
  end
end
