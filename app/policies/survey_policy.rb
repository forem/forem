class SurveyPolicy < ApplicationPolicy
  DRAFT_FIELDS = %w[title type_of display_title allow_resubmission polls_attributes active draft].freeze
  BOOLEAN = ActiveModel::Type::Boolean.new

  def full_access?
    return @full_access if defined?(@full_access)

    @full_access = user.any_admin? || SubPermissions.unrestricted_grant?(user: user, resource: Survey)
  end

  def create?
    full_access? || (manage_own_drafts? && FeatureFlag.enabled?(:survey_drafts))
  end

  def visible_surveys
    return Survey.all if full_access?
    return Survey.none unless manage_own_drafts?

    Survey.where(draft: true, draft_author_id: user.id)
  end

  def create_attributes(attributes)
    return attributes if full_access?

    attributes.merge(draft: true, active: false, draft_author_id: user.id)
  end

  def save?(survey, attributes)
    return true if full_access?
    return false unless manage_own_drafts? && draft_attributes?(attributes)
    return FeatureFlag.enabled?(:survey_drafts) if survey.new_record?

    survey.draft? && survey.draft_author_id == user.id
  end

  private

  def manage_own_drafts?
    return @manage_own_drafts if defined?(@manage_own_drafts)

    @manage_own_drafts = user.sub_permission?(resource: Survey, clause: "manage_own_drafts")
  end

  def draft_attributes?(attributes)
    attrs = attributes.to_h.stringify_keys
    (attrs.keys - DRAFT_FIELDS).empty? &&
      (!attrs.key?("active") || BOOLEAN.cast(attrs["active"]) == false) &&
      (!attrs.key?("draft") || BOOLEAN.cast(attrs["draft"]) == true)
  end
end
