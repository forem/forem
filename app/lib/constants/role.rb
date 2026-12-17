module Constants
  module Role
    BASE_ROLES_LABELS_TO_WHERE_CLAUSE = {
      "Warned" => { name: "warned", resource_type: nil },
      "Comment Suspended" => { name: "comment_suspended", resource_type: nil },
      "Limited" => { name: "limited", resource_type: nil },
      "Suspended" => { name: "suspended", resource_type: nil },
      "Spam" => { name: "spam", resource_type: nil },
      "Base Subscriber" => { name: "base_subscriber", resource_type: nil },
      # This "role" is a weird amalgamation of multiple roles.
      "Good standing" => :good_standing,
      "Trusted" => { name: "trusted", resource_type: nil }
    }.freeze

    BASE_ROLES = BASE_ROLES_LABELS_TO_WHERE_CLAUSE.keys.freeze

    SPECIAL_ROLES_LABELS_TO_WHERE_CLAUSE = {
      "Admin" => { name: "admin", resource_type: nil },
      "Tech Admin" => { name: "tech_admin", resource_type: nil },
      "Super Admin" => { name: "super_admin", resource_type: nil },
      "Community Leader Level 1" => { name: "community_leader_level_1", resource_type: nil },
      "Community Leader Level 2" => { name: "community_leader_level_2", resource_type: nil },
      "Resource Admin: Article" => { name: "single_resource_admin", resource_type: "Article" },
      "Resource Admin: AudienceSegment" => { name: "single_resource_admin", resource_type: "AudienceSegment" },
      "Resource Admin: Badge" => { name: "single_resource_admin", resource_type: "Badge" },
      "Resource Admin: BadgeAchievement" => { name: "single_resource_admin", resource_type: "BadgeAchievement" },
      "Resource Admin: Broadcast" => { name: "single_resource_admin", resource_type: "Broadcast" },
      "Resource Admin: Comment" => { name: "single_resource_admin", resource_type: "Comment" },
      "Resource Admin: Config" => { name: "single_resource_admin", resource_type: "Config" },
      "Resource Admin: Billboard" => { name: "single_resource_admin", resource_type: "Billboard" },
      "Resource Admin: DataUpdateScript" => { name: "single_resource_admin", resource_type: "DataUpdateScript" },
      "Resource Admin: FeedbackMessage" => { name: "single_resource_admin", resource_type: "FeedbackMessage" },
      "Resource Admin: SpamReport" => { name: "single_resource_admin", resource_type: "SpamReport" },
      "Resource Admin: FlagAppeal" => { name: "single_resource_admin", resource_type: "FlagAppeal" },
      "Resource Admin: HtmlVariant" => { name: "single_resource_admin", resource_type: "HtmlVariant" },
      "Resource Admin: ListingCategory" => { name: "single_resource_admin", resource_type: "ListingCategory" },
      "Resource Admin: Page" => { name: "single_resource_admin", resource_type: "Page" },
      "Resource Admin: Tag" => { name: "single_resource_admin", resource_type: "Tag" },
      "Resource Admin: Event" => { name: "single_resource_admin", resource_type: "Event" },
      "Resource Admin: Survey" => { name: "single_resource_admin", resource_type: "Survey" },
      "Resource Admin: Organization" => { name: "single_resource_admin", resource_type: "Organization" },
      "Resource Admin: OrganizationDirectory" => { name: "single_resource_admin",
                                                   resource_type: "OrganizationDirectory" },
      "Resource Admin: OrganizationPageManagement" => { name: "single_resource_admin",
                                                        resource_type: "OrganizationPageManagement" },
      "Resource Admin: Podcast" => { name: "single_resource_admin", resource_type: "Podcast" },
      "Resource Admin: NavigationLink" => { name: "single_resource_admin", resource_type: "NavigationLink" },
      "Resource Admin: RequestRedirect" => { name: "single_resource_admin", resource_type: "RequestRedirect" },
      "Resource Admin: ResponseTemplate" => { name: "single_resource_admin", resource_type: "ResponseTemplate" },
      "Resource Admin: Subforem" => { name: "single_resource_admin", resource_type: "Subforem" },
      "Resource Admin: UserModeration" => { name: "single_resource_admin", resource_type: "UserModeration" },
      "Resource Admin: ProfileField" => { name: "single_resource_admin", resource_type: "ProfileField" },
      "Resource Admin: ProfileFieldGroup" => { name: "single_resource_admin", resource_type: "ProfileFieldGroup" }
    }.freeze

    SPECIAL_ROLES = SPECIAL_ROLES_LABELS_TO_WHERE_CLAUSE.keys.freeze

    SUPER_ADMIN_ONLY_RESOURCE_TYPES = %w[OrganizationPageManagement OrganizationDirectory SpamReport].freeze

    # Resource Admin roles that only Super Admins can grant, revoke, or edit
    # sub-permissions for. Includes SUPER_ADMIN_ONLY_RESOURCE_TYPES plus
    # AudienceSegment and UserModeration (where regular Admins retain global
    # access to the underlying actions, but cannot mint or alter these grants).
    SUPER_ADMIN_ONLY_GRANT_RESOURCE_TYPES = (
      SUPER_ADMIN_ONLY_RESOURCE_TYPES + %w[AudienceSegment UserModeration]
    ).freeze

    ALL_ROLES_LABELS_TO_WHERE_CLAUSE =
      SPECIAL_ROLES_LABELS_TO_WHERE_CLAUSE.merge(BASE_ROLES_LABELS_TO_WHERE_CLAUSE).freeze
  end
end
