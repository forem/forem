module Organizations
  class BulkAddUsers
    ALLOWED_ROLES = %w[member admin].freeze
    DEFAULT_ROLE = "member".freeze
    ROLE_RANKS = { "pending" => 0, "guest" => 0, "member" => 1, "admin" => 2 }.freeze

    Result = Struct.new(
      :role,
      :added_users,
      :updated_users,
      :already_members,
      :not_found,
      :failed_users,
      :empty_input,
      keyword_init: true,
    ) do
      def empty_input?
        !empty_input.nil? && empty_input != false
      end
    end

    def self.call(...)
      new(...).call
    end

    def self.parse_usernames(raw_usernames)
      return [] if raw_usernames.blank?

      raw_usernames.to_s
        .split(/[,\n]/)
        .map { |u| u.strip.sub(/\A@+/, "").downcase }
        .compact_blank
        .uniq
    end

    def initialize(organization:, usernames:, role: DEFAULT_ROLE)
      @organization = organization
      @raw_usernames = usernames
      @role = ALLOWED_ROLES.include?(role.to_s) ? role.to_s : DEFAULT_ROLE
    end

    def call
      parsed_usernames = self.class.parse_usernames(raw_usernames)

      if parsed_usernames.empty?
        return Result.new(
          role: role,
          added_users: [],
          updated_users: [],
          already_members: [],
          not_found: [],
          failed_users: [],
          empty_input: true,
        )
      end

      users_by_username = User.where(username: parsed_usernames).index_by { |u| u.username.downcase }
      existing_memberships = organization.organization_memberships
        .where(user_id: users_by_username.values.map(&:id))
        .index_by(&:user_id)

      added_users = []
      updated_users = []
      already_members = []
      not_found = []
      failed_users = []

      parsed_usernames.each do |username|
        user = users_by_username[username]

        if user.nil?
          not_found << username
        elsif (membership = existing_memberships[user.id])
          if ROLE_RANKS.fetch(role) > ROLE_RANKS.fetch(membership.type_of_user, 0)
            if membership.update(type_of_user: role)
              updated_users << user.username
            else
              failed_users << "#{user.username} (#{membership.errors_as_sentence})"
            end
          else
            already_members << user.username
          end
        else
          membership = organization.organization_memberships.build(user: user, type_of_user: role)
          begin
            if membership.save
              added_users << user.username
            else
              failed_users << "#{user.username} (#{membership.errors_as_sentence})"
            end
          rescue ActiveRecord::RecordNotUnique
            already_members << user.username
          end
        end
      end

      Result.new(
        role: role,
        added_users: added_users,
        updated_users: updated_users,
        already_members: already_members,
        not_found: not_found,
        failed_users: failed_users,
        empty_input: false,
      )
    end

    private

    attr_reader :organization, :raw_usernames, :role
  end
end
