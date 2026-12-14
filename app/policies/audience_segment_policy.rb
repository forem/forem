class AudienceSegmentPolicy < ApplicationPolicy
  def full_access?
    return @full_access if defined?(@full_access)

    @full_access = user.any_admin? || SubPermissions.unrestricted_grant?(user: user, resource: AudienceSegment)
  end

  def access?
    return @access if defined?(@access)

    @access = full_access? || user.sub_permission?(resource: AudienceSegment, clause: "manage_own_drafts")
  end

  def create?
    full_access? || (access? && FeatureFlag.enabled?(:audience_segment_drafts))
  end

  def visible_segments
    return AudienceSegment.all if user.any_admin?
    return AudienceSegment.manual if full_access?
    return AudienceSegment.none unless access?

    AudienceSegment.manual.draft.where(draft_author_id: user.id)
  end

  def edit_draft?(segment)
    access? && segment.manual? && segment.draft? && segment.draft_author_id == user.id
  end
end
