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

      buckets = {
        added: [],
        updated: [],
        already_members: [],
        not_found: [],
        failed: []
      }

      parsed_usernames.each do |username|
        user = users_by_username[username]

        if user.nil?
          buckets[:not_found] << username
        elsif (membership = existing_memberships[user.id])
          upgrade_membership(membership, user, buckets)
        else
          create_membership(user, buckets)
        end
      end

      Result.new(
        role: role,
        added_users: buckets[:added],
        updated_users: buckets[:updated],
        already_members: buckets[:already_members],
        not_found: buckets[:not_found],
        failed_users: buckets[:failed],
        empty_input: false,
      )
    end

    private

    attr_reader :organization, :raw_usernames, :role

    def upgradable?(membership)
      ROLE_RANKS.fetch(role) > ROLE_RANKS.fetch(membership.type_of_user, Float::INFINITY)
    end

    def upgrade_membership(membership, user, buckets)
      unless upgradable?(membership)
        buckets[:already_members] << user.username
        return
      end

      membership.with_lock do
        if upgradable?(membership)
          if membership.update(type_of_user: role)
            buckets[:updated] << user.username
          else
            buckets[:failed] << "#{user.username} (#{membership.errors_as_sentence})"
          end
        else
          buckets[:already_members] << user.username
        end
      end
    rescue ActiveRecord::RecordNotFound
      create_membership(user, buckets)
    end

    def create_membership(user, buckets)
      membership = organization.organization_memberships.build(user: user, type_of_user: role)
      if membership.save
        buckets[:added] << user.username
      else
        buckets[:failed] << "#{user.username} (#{membership.errors_as_sentence})"
      end
    rescue ActiveRecord::RecordNotUnique
      buckets[:already_members] << user.username
    end
  end
end
