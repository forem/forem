module SegmentedUsers
  # Service for parsing and resolving user identifiers into valid User records.
  # Handles usernames (with or without @), emails, and user IDs.
  # Also supports populating users from an active UserQuery.
  class UserIdentifierParser
    VALID_USER_ID_RANGE = (1...(2**63))

    Result = Struct.new(
      :valid_users,
      :unresolved_identifiers,
      :ineligible_users,
      :duplicate_count,
      :query_error,
      keyword_init: true,
    ) do
      def valid_user_ids
        valid_users.map(&:id)
      end

      def eligible_user_ids
        (valid_users - ineligible_users).map(&:id)
      end

      def success?
        valid_users.any?
      end
    end

    def self.call(raw_input: nil, user_query: nil, allow_email: true, registered_only: false)
      new(
        raw_input: raw_input,
        user_query: user_query,
        allow_email: allow_email,
        registered_only: registered_only,
      ).call
    end

    def initialize(raw_input: nil, user_query: nil, allow_email: true, registered_only: false)
      @raw_input = raw_input
      @user_query = user_query
      @allow_email = allow_email
      @registered_only = registered_only
    end

    def call
      resolved_users = []
      unresolved = []
      duplicates = 0
      query_error = nil

      if user_query.present?
        query_users, query_error = resolve_from_user_query(user_query)
        resolved_users.concat(query_users)
      end

      if raw_input.present?
        tokens = tokenize_input(raw_input)
        duplicates += (tokens.size - tokens.uniq.size)
        unique_tokens = tokens.uniq

        text_users, text_unresolved = resolve_tokens(unique_tokens)
        resolved_users.concat(text_users)
        unresolved.concat(text_unresolved)
      end

      deduped_users = resolved_users.uniq(&:id)
      ineligible = deduped_users.reject { |u| user_email_eligible?(u) }

      Result.new(
        valid_users: deduped_users,
        unresolved_identifiers: unresolved.uniq,
        ineligible_users: ineligible,
        duplicate_count: duplicates,
        query_error: query_error,
      )
    end

    private

    attr_reader :raw_input, :user_query, :allow_email, :registered_only

    def user_scope
      registered_only ? User.registered : User
    end

    def tokenize_input(input)
      if input.is_a?(Array)
        input.map { |item| item.to_s.strip }.compact_blank
      else
        input.to_s
          .split(/[\r\n,;\t\s]+/)
          .map(&:strip)
          .compact_blank
      end
    end

    def resolve_tokens(tokens)
      categorized = categorize_tokens(tokens)
      users_by_token = build_user_lookup(categorized)

      found_users = []
      unresolved = []

      tokens.each do |token|
        matched_user = match_token_user(token, users_by_token)
        if matched_user
          found_users << matched_user
        else
          unresolved << token
        end
      end

      [found_users, unresolved]
    end

    def categorize_tokens(tokens)
      categorized = { ids: [], emails: [], usernames: [] }
      tokens.each do |token|
        if token.match?(/\A\d+\z/)
          id = token.to_i
          categorized[:ids] << id if VALID_USER_ID_RANGE.cover?(id)
        elsif token.include?("@") && token.include?(".")
          categorized[:emails] << token.downcase if allow_email
        else
          clean_username = token.sub(/\A@+/, "").downcase
          categorized[:usernames] << clean_username if clean_username.present?
        end
      end
      categorized
    end

    def build_user_lookup(categorized)
      {
        ids: categorized[:ids].any? ? user_scope.where(id: categorized[:ids]).index_by(&:id) : {},
        emails: allow_email && categorized[:emails].any? ? query_users_by_email(categorized[:emails]) : {},
        usernames: categorized[:usernames].any? ? query_users_by_username(categorized[:usernames]) : {}
      }
    end

    def query_users_by_email(emails)
      user_scope.where("LOWER(email) IN (?)", emails).index_by { |u| u.email.to_s.downcase }
    end

    def query_users_by_username(usernames)
      user_scope.where(username: usernames).index_by { |u| u.username.to_s.downcase }
    end

    def match_token_user(token, lookup)
      if token.match?(/\A\d+\z/)
        id = token.to_i
        lookup[:ids][id] if VALID_USER_ID_RANGE.cover?(id)
      elsif token.include?("@") && token.include?(".")
        lookup[:emails][token.downcase] if allow_email
      else
        lookup[:usernames][token.sub(/\A@+/, "").downcase]
      end
    end

    def resolve_from_user_query(query)
      query = UserQuery.find_by(id: query) unless query.is_a?(UserQuery)
      return [[], nil] unless query&.active?

      executor = UserQueryExecutor.new(query)
      user_ids = []
      executor.each_id_batch(batch_size: 1000) do |batch|
        user_ids.concat(batch)
      end

      users = user_ids.any? ? User.where(id: user_ids).to_a : []
      [users, nil]
    rescue StandardError => e
      error_message = "Failed to execute user query: #{e.message}"
      Rails.logger.error("Failed to execute UserQuery #{query&.id} for segment: #{e.message}")
      [[], error_message]
    end

    def user_email_eligible?(user)
      if user.respond_to?(:base_email_eligible)
        user.base_email_eligible?
      else
        !user.has_role?(:suspended) && !user.has_role?(:spam)
      end
    end
  end
end
