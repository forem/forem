module AudienceSegmentSelection
  VALID_SEGMENT_ID_RANGE = (1...(2**63))

  private

  def check_requested_audience(id)
    return if id.blank?

    stripped = id.is_a?(String) || id.is_a?(Integer) ? id.to_s.strip : nil
    if stripped&.match?(/\A[1-9]\d*\z/) &&
        VALID_SEGMENT_ID_RANGE.cover?(stripped.to_i) &&
        AudienceSegment.targetable.exists?(stripped.to_i)
      return
    end

    render plain: I18n.t("models.audience_segment.unavailable_for_targeting"), status: :unprocessable_entity
  end
end
