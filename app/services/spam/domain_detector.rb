module Spam
  class DomainDetector
    # Popular shared email domains that should be skipped from automatic blocking
    # These are legitimate services that many users might use
    POPULAR_SHARED_DOMAINS = %w[
      gmail.com
      yahoo.com
      hotmail.com
      outlook.com
      aol.com
      icloud.com
      protonmail.com
      mail.com
      yandex.com
      zoho.com
      fastmail.com
      tutanota.com
      gmx.com
      live.com
      msn.com
      yahoo.co.uk
      yahoo.ca
      yahoo.fr
      yahoo.de
      yahoo.jp
      googlemail.com
      me.com
      mac.com
      rocketmail.com
      ymail.com
      att.net
      verizon.net
      comcast.net
      sbcglobal.net
      bellsouth.net
      earthlink.net
      cox.net
      charter.net
      optonline.net
      roadrunner.com
      adelphia.net
      juno.com
      netzero.net
      excite.com
      lycos.com
      rediffmail.com
      mail.ru
      rambler.ru
      bk.ru
      inbox.ru
      list.ru
      bigmir.net
      ukr.net
      i.ua
      meta.ua
      email.ua
      ukr.net
      i.ua
      meta.ua
      email.ua
    ].freeze

    def initialize(user)
      @user = user
      @email_domain = extract_domain(user.email)
    end

    # Check if this user's email domain should be automatically blocked
    # based on spam patterns from other users with the same email address
    def check_and_block_domain!
      return false if should_skip_domain?
      return false unless spam_pattern_detected?

      Rails.logger.info("Spam domain detected: #{@email_domain} for user #{@user.id}")
      
      # Move heavy work to background
      Spam::BlockDomainAndSuspendUsersWorker.perform_async(@email_domain)
      true
    end

    private

    # Already-blocked domains are skipped so the bulk suspension in
    # BlockDomainAndSuspendUsersWorker doesn't re-scan the domain per user.
    def should_skip_domain?
      POPULAR_SHARED_DOMAINS.include?(@email_domain) || BlockedEmailDomain.exists?(domain: @email_domain)
    end

    CONFIRMED_SPAM_NOTE_REASONS = %w[Spam Suspended Spammer automatic_spam automatic_suspend].freeze
    private_constant :CONFIRMED_SPAM_NOTE_REASONS

    def spam_pattern_detected?
      # Users with this email domain
      same_domain_users = User.where("email LIKE ?", "%@#{@email_domain}")
      two_weeks_ago = 2.weeks.ago

      # Requirement 2 is checked first: it is driven by the spam/suspended
      # roles, while Requirement 1's leading-wildcard LIKE can only be answered
      # by a sequential scan of the whole users table.
      # Requirement 2: at least 3 users registered in the last 2 weeks are spam or suspended
      recent_users = same_domain_users.where("registered_at >= ?", two_weeks_ago)
      recent_flagged_ids = recent_users
        .joins(:roles)
        .where(roles: { name: %w[spam suspended] })
        .distinct
        .ids
      return false if recent_flagged_ids.size < 3

      confirmed_ids = recent_flagged_ids - delegated_only_spam_user_ids(recent_flagged_ids)
      return false if confirmed_ids.size < 3

      # Requirement 1: we've never seen this domain before 2 weeks ago
      !same_domain_users.where("registered_at < ?", two_weeks_ago).exists?
    end

    # Delegated UserModeration marks do not independently authorize domain-wide
    # suspensions unless an elevated reviewer or automatic spam pipeline also confirmed them.
    def delegated_only_spam_user_ids(user_ids)
      latest_delegated = Note.where(noteable_type: "User", noteable_id: user_ids, reason: "delegated_spam")
        .group(:noteable_id)
        .maximum(:created_at)
      return [] if latest_delegated.empty?

      delegated_ids = latest_delegated.keys
      latest_confirmed_notes = Note.where(
        noteable_type: "User",
        noteable_id: delegated_ids,
        reason: CONFIRMED_SPAM_NOTE_REASONS,
      ).group(:noteable_id).maximum(:created_at)

      delegated_ids.reject do |uid|
        delegated_at = latest_delegated[uid]
        confirmed_note_at = latest_confirmed_notes[uid]
        (confirmed_note_at && confirmed_note_at >= delegated_at) ||
          automatic_block_since?(uid, delegated_at)
      end
    end

    def automatic_block_since?(user_id, since)
      AuditLog.where(category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY)
        .where("data @> ?", { target_user_id: user_id }.to_json)
        .exists?(["created_at >= ?", since])
    end

    # NOTE: Heavy work moved to Spam::BlockDomainAndSuspendUsersWorker

    def extract_domain(email)
      return nil if email.blank?
      
      email.split("@").last&.downcase
    end
  end
end
