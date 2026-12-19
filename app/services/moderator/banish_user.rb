module Moderator
  class BanishUser < ManageActivityAndRoles
    DEFAULT_PROFILE_IMAGE =
      "https://thepracticaldev.s3.amazonaws.com/i/99mvlsfu5tfj9m7ku25d.png".freeze

    attr_reader :user, :admin

    def self.call(admin:, user:)
      new(user: user, admin: admin).banish
    end

    def initialize(admin:, user:)
      super(user: user, admin: admin, user_params: {})
    end

    def banish
      record_banished_usernames
      user.remove_from_mailchimp_newsletters if user.email?
      remove_profile_info
      # The role grant inside handle_user_status would emit user_suspended;
      # suppress it so banish reaches Core as a single user_banished event
      # (the two would race through the CDP and could downgrade Core's
      # moderation marker after the banish was already applied).
      User.skip_trackable_events do
        handle_user_status("Suspended", I18n.t("services.moderator.banish_user.spam_account"))
      end
      delete_organization
      delete_user_activity
      delete_comments
      delete_articles
      delete_user_podcasts
      reassign_and_bust_username
      delete_vomit_reactions
      # Banish destroys the account's content and identity, so Core treats it
      # like spam (prunes the Customer.io profile). The pre-banish username
      # rides along because trackable_payload now carries the spam_ rename.
      user.track!("user_banished", { "old_username" => user.old_username })
    end

    private

    def record_banished_usernames
      Users::SuspendedUsername.usernames_for(user).map(&:downcase).uniq.each do |username|
        BanishedUser.create(username: username, banished_by: admin)
      end
    end

    def reassign_and_bust_username
      new_name = "spam_#{rand(1_000_000)}"
      new_username = "spam_#{rand(1_000_000)}"
      if User.find_by(name: new_name) || User.find_by(username: new_username)
        new_name = "spam_#{rand(1_000_000)}"
        new_username = "spam_#{rand(1_000_000)}"
      end
      user.update_columns(name: new_name, username: new_username, old_username: user.username,
                          profile_updated_at: Time.current)
      EdgeCache::BustUser.call(user)
    end

    def remove_profile_info
      user.profile.clear!
      user.update_columns(profile_image: DEFAULT_PROFILE_IMAGE)
    end

    def delete_vomit_reactions
      Reaction.where(reactable: user, category: "vomit").delete_all
    end

    def delete_organization
      user.organizations.each do |organization|
        organization.destroy! if organization.users.count == 1
      end
    end
  end
end
