module Users
  class SuspendedUsername < ApplicationRecord
    self.table_name_prefix = "users_"

    SYNTHETIC_APPLE_USERNAME_REGEX = /_[0-9a-f]{8,}\z/

    validates :username_hash, presence: true, uniqueness: true

    def self.hash_username(username)
      Digest::SHA256.hexdigest(username)
    end

    # suspended or assigned spam role
    def self.previously_suspended?(username)
      where(username_hash: hash_username(username)).any?
    end

    def self.usernames_for(user)
      usernames = [user.username, user.google_oauth2_username]
      usernames << user.apple_username if user.apple_username&.match?(SYNTHETIC_APPLE_USERNAME_REGEX)
      usernames.compact_blank.uniq
    end

    def self.create_from_user(user)
      records = usernames_for(user).map do |username|
        find_or_create_by!(username_hash: hash_username(username))
      end

      records.first
    end
  end
end
