# Bespoke, server-checked sub-permissions for single_resource_admin grants.
#
# A grant is one users_roles row. When its sub_permissions column is NULL the grant keeps full
# access to its resource type, exactly as before sub-permissions existed. When it holds a
# configuration, the grant may use only the clauses that configuration allows: every other
# registered clause, including clauses added later, is denied. A configuration this code cannot
# read (an unknown version, unknown keys, the wrong shape) allows nothing.
#
# Grants add up: a user is allowed a clause when any grant covering the resource allows it, and
# global admin overrides depend on the resource type.
module SubPermissions
  VERSION = 1
  ROLE_NAME = "single_resource_admin".freeze

  DIRECTORY_FIELDS = {
    "directory_categories" => "update_categories",
    "directory_priority" => "update_priority",
    "directory_intro" => "update_intro",
    "directory_featured" => "update_featured"
  }.freeze

  PAGE_MANAGEMENT_FIELDS = {
    "org_readme" => "enable_readme",
    "bg_color_hex" => "update_branding",
    "text_color_hex" => "update_branding",
    "cover_image" => "update_branding",
    "header_cta" => "update_branding",
    "summary" => "update_branding",
    "tag_line" => "update_branding",
    "url" => "update_branding"
  }.freeze

  CLAUSES = {
    "AudienceSegment" => %w[manage_own_drafts].freeze,
    "OrganizationPageManagement" => PAGE_MANAGEMENT_FIELDS.values.uniq.freeze,
    "OrganizationDirectory" => DIRECTORY_FIELDS.values.freeze,
    "BadgeAchievement" => %w[award revoke].freeze,
    "Billboard" => %w[approve publish modify_approved].freeze,
    "Event" => %w[publish delete elevate broadcast manage_embed_pages view_signups].freeze,
    "FeedbackMessage" => %w[resolve].freeze,
    "FlagAppeal" => %w[reject approve].freeze,
    "Survey" => %w[manage_own_drafts].freeze,
    "SpamReport" => %w[submit].freeze,
    "UserModeration" => %w[mark_spam].freeze
  }.freeze

  Result = Struct.new(:success?, :errors, keyword_init: true)

  def self.clauses_for(resource_type)
    CLAUSES.fetch(resource_type.to_s, [])
  end

  def self.configurable?(resource_type)
    clauses_for(resource_type).any?
  end

  def self.resource_type_for(resource)
    resource.is_a?(Class) ? resource.name : resource.class.name
  end

  def self.clause_label(resource_type, clause)
    I18n.t("lib.sub_permissions.clauses.#{resource_type.to_s.underscore}.#{clause}")
  end

  def self.clause_description(resource_type, clause)
    I18n.t("lib.sub_permissions.clause_descriptions.#{resource_type.to_s.underscore}.#{clause}", default: "")
  end

  def self.baseline_hint(resource_type)
    I18n.t("lib.sub_permissions.baseline_hints.#{resource_type.to_s.underscore}", default: "")
  end

  def self.missing_message(resource, clauses)
    resource_type = resource_type_for(resource)
    I18n.t("lib.sub_permissions.errors.missing",
           resource: resource_type,
           clauses: clauses.map { |clause| clause_label(resource_type, clause) }.to_sentence)
  end

  def self.build(allow:)
    { "version" => VERSION, "allow" => Array(allow).map(&:to_s).uniq.sort }
  end

  # The NULL test runs in SQL so a stored JSON null reads as a malformed configuration, never as
  # unrestricted.
  def self.grants_for(user:, resource:)
    resource_type = resource_type_for(resource)
    roles = Role.where(name: ROLE_NAME, resource_type: nil, resource_id: nil)
      .or(Role.where(name: ROLE_NAME, resource_type: resource_type, resource_id: nil))
    unless resource.is_a?(Class)
      roles = roles.or(Role.where(name: ROLE_NAME, resource_type: resource_type, resource_id: resource.id))
    end

    UserRole.where(user_id: user.id, role_id: roles.select(:id))
      .pluck(Arel.sql("users_roles.sub_permissions IS NULL"), :sub_permissions)
  end

  def self.unrestricted_grant?(user:, resource:)
    grants_for(user: user, resource: resource).any?(&:first)
  end

  def self.grants_allow?(user:, resource:, clauses:)
    return false if clauses.empty?

    grants = grants_for(user: user, resource: resource)
    return false if grants.empty?
    return true if grants.any?(&:first)

    configs = grants.map { |_unrestricted, raw| Config.new(raw, resource_type: resource_type_for(resource)) }
    clauses.all? { |clause| configs.any? { |config| config.allows?(clause) } }
  end

  def self.update_grant(user:, resource_type:, sub_permissions:)
    unless configurable?(resource_type)
      return Result.new(success?: false, errors: [I18n.t("lib.sub_permissions.errors.not_configurable",
                                                         resource: resource_type)])
    end

    unless sub_permissions.nil?
      config = Config.new(sub_permissions, resource_type: resource_type)
      return Result.new(success?: false, errors: config.errors) unless config.valid?
    end

    role_ids = Role.where(name: ROLE_NAME, resource_type: resource_type, resource_id: nil).select(:id)
    grants = UserRole.where(user_id: user.id, role_id: role_ids)
    if grants.update_all(sub_permissions: sub_permissions, updated_at: Time.current).zero?
      return Result.new(success?: false, errors: [I18n.t("lib.sub_permissions.errors.no_grant",
                                                         resource: resource_type)])
    end

    Rack::Attack.clear_single_resource_admin_api_cache!
    Result.new(success?: true, errors: [])
  end
end
