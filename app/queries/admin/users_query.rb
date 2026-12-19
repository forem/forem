module Admin
  class UsersQuery
    SEARCH_CLAUSE = "users.name ILIKE :search OR " \
                    "users.email ILIKE :search OR " \
                    "users.username ILIKE :search".freeze

    # @api public
    # @param relation [ActiveRecord::Relation<User>]
    # @param identifier [String, nil]
    def self.find(identifier, relation: User)
      return if identifier.blank?

      relation.where(id: identifier)
        .or(relation.where(username: identifier))
        .or(relation.where(email: identifier)).first
    end

    # @api public
    # @param relation [ActiveRecord::Relation<User>]
    # @param role [String, nil]
    # @param search [String, nil]
    # @param roles [Array<String>, nil]
    # @param statuses [Array<String>, nil]
    # @param ids [Array<Integer>, nil]
    # @param organizations [Array<String>, nil]
    # @param joining_start [String, nil]
    # @param joining_end [String, nil]
    # @param date_format [String]
    # @param limit [Integer, nil]
    def self.call(relation: User.registered,
                  role: nil,
                  search: nil,
                  roles: [],
                  organizations: [],
                  statuses: [],
                  ids: [],
                  joining_start: nil,
                  joining_end: nil,
                  date_format: "DD/MM/YYYY",
                  limit: nil)
      drive_from_roles = !other_filters_present?(
        organizations: organizations,
        joining_start: joining_start,
        joining_end: joining_end,
        search: search,
        ids: ids,
      ) && role_driven_relation?(relation)
      ordered_by_role_ids = false

      # We are at an interstitial moment where we are exposing both the role and roles param.  We
      # need to favor one or the other.
      if role_filters_present?(role: role, roles: roles, statuses: statuses)
        role_ids = resolve_role_ids(role: role, roles: roles, statuses: statuses)
        return relation.none if role_ids.empty?

        relation = apply_role_ids(relation: relation, role_ids: role_ids, drive_from_roles: drive_from_roles)
        ordered_by_role_ids = drive_from_roles
      end

      relation = apply_non_role_filters(
        relation: relation,
        organizations: organizations,
        joining_start: joining_start,
        joining_end: joining_end,
        date_format: date_format,
        search: search,
        ids: ids,
      )
      relation = relation.limit(limit.to_i) if limit.to_i.positive?

      ordered_by_role_ids ? relation.order(id: :desc) : relation.order(created_at: :desc)
    end

    def self.search_relation(relation, search)
      relation.where(SEARCH_CLAUSE, search: "%#{search.strip}%")
    end

    def self.filter_ids(relation, ids)
      relation.where(id: ids)
    end

    def self.filter_joining_date(relation:, joining_start:, joining_end:, date_format:)
      ui_formats_to_parse_format = {
        "DD/MM/YYYY" => "%d/%m/%Y",
        "MM/DD/YYYY" => "%m/%d/%Y"
      }
      parse_format = ui_formats_to_parse_format.fetch(date_format)
      if joining_start.presence
        relation = relation.where("registered_at >= ?", DateTime.strptime(joining_start, parse_format).beginning_of_day)
      end

      return relation unless joining_end.presence

      relation.where("registered_at <= ?", DateTime.strptime(joining_end, parse_format).end_of_day)
    end

    def self.filter_organization_memberships(relation:, organizations:)
      sub_query = OrganizationMembership.select(:user_id).where(organization_id: organizations)
      relation.where(id: sub_query)
    end

    # Resolves matching Role IDs from the small `roles` table so the outer query can filter
    # `users_roles.role_id` directly with accurate PostgreSQL MCV statistics and covering indexes.
    #
    # @note Why not use `relation.with_roles`; As implemented in Rolify's `.with_any_role` performs
    #       one User query per role passed.  Given that we intend to use pagination, the one User
    #       query per role is inadequate.
    #
    # @see https://github.com/RolifyCommunity/rolify/blob/0c883f4173f409766338b9c6dfc64b0fc8ec8a52/lib/rolify/finders.rb#L26-L32
    def self.resolve_role_ids(role:, roles:, statuses:, role_map: Constants::Role::ALL_ROLES_LABELS_TO_WHERE_CLAUSE)
      if role.presence
        role_names = role.is_a?(Array) ? role.map(&:to_s) : role.to_s
        return Role.where(name: role_names).ids
      end

      conditions = []
      values = []

      # "statuses" are a subset of roles, so we can handle these filters together
      [roles, statuses].compact.reduce([], :|).each do |role_label|
        where_clause = role_map.fetch(role_label)

        resource_type = where_clause.fetch(:resource_type, nil)
        name = where_clause.fetch(:name)

        condition = "(#{Role.table_name}.name = ? AND #{Role.table_name}.resource_id IS NULL"
        values << name

        # We need to use `IS NULL` instead of `= NULL` as those are different meanings.
        if resource_type.nil?
          condition += " AND #{Role.table_name}.resource_type IS NULL"
        else
          condition += " AND #{Role.table_name}.resource_type = ?"
          values << resource_type
        end
        condition += ")"
        conditions << condition
      end

      return [] if conditions.empty?

      Role.where(%((#{conditions.join(') OR (')})), *values).ids
    end
    private_class_method :resolve_role_ids

    def self.other_filters_present?(organizations:, joining_start:, joining_end:, search:, ids:)
      [organizations, joining_start, joining_end, search, ids].any?(&:present?)
    end
    private_class_method :other_filters_present?

    def self.role_filters_present?(role:, roles:, statuses:)
      [role, roles, statuses].any?(&:present?)
    end
    private_class_method :role_filters_present?

    def self.apply_non_role_filters(relation:, organizations:, joining_start:, joining_end:, date_format:, search:,
                                    ids:)
      if organizations.presence
        relation = filter_organization_memberships(relation: relation, organizations: organizations)
      end

      if joining_start.presence || joining_end.presence
        relation = filter_joining_date(relation: relation, joining_start: joining_start, joining_end: joining_end,
                                       date_format: date_format)
      end

      relation = search_relation(relation, search) if search.presence
      relation = filter_ids(relation, ids) if ids.presence
      relation
    end
    private_class_method :apply_non_role_filters

    # For role-only queries on registered/unscoped users, drive directly from `users_roles`
    # ordered by `user_id DESC` so large roles (spam/suspended) use a backward index-only scan on
    # `index_users_roles_on_user_id_and_role_id` while small/medium roles (trusted/admin) scan
    # `index_users_roles_on_role_id` without scanning `users` or sorting 450k+ joined rows.
    def self.apply_role_ids(relation:, role_ids:, drive_from_roles:)
      normalized_role_ids = role_ids.map(&:to_i)
      if drive_from_roles
        matched_roles_sql = UserRole.where(role_id: normalized_role_ids)
          .select(:user_id)
          .distinct
          .order(user_id: :desc)
          .to_sql
        relation.joins(
          "INNER JOIN (#{matched_roles_sql}) matched_roles ON matched_roles.user_id = #{User.table_name}.id",
        )
      else
        relation.where(id: UserRole.where(role_id: normalized_role_ids).select(:user_id))
      end
    end
    private_class_method :apply_role_ids

    def self.role_driven_relation?(relation)
      return true if relation == User
      return false unless relation.is_a?(ActiveRecord::Relation)
      return false if relation.joins_values.any? || relation.left_outer_joins_values.any?

      relation.where_clause.empty? || relation.where_clause == User.registered.where_clause
    end
    private_class_method :role_driven_relation?
  end
end
