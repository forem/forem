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
    AUDIT_LOOKUP_BATCH_SIZE = 50
    private_constant :CONFIRMED_SPAM_NOTE_REASONS, :AUDIT_LOOKUP_BATCH_SIZE

    def spam_pattern_detected?
      # Users with this email domain
      same_domain_users = User.where("email LIKE ?", "%@#{@email_domain}")
      two_weeks_ago = 2.weeks.ago

      # Requirement 2 is checked first: it is driven by the spam/suspended
      # roles, while Requirement 1's leading-wildcard LIKE can only be answered
      # by a sequential scan of the whole users table.
      # Requirement 2: at least 3 users registered in the last 2 weeks are spam or suspended
      recent_users = same_domain_users.where("registered_at >= ?", two_weeks_ago)
      recent_suspended_ids = recent_users.joins(:roles).where(roles: { name: "suspended" }).distinct.ids
      recent_spam_ids = recent_users.joins(:roles).where(roles: { name: "spam" }).distinct.ids
      return false if (recent_suspended_ids | recent_spam_ids).size < 3

      spam_only_ids = recent_spam_ids - recent_suspended_ids
      confirmed_ids = recent_suspended_ids | (spam_only_ids - delegated_only_spam_user_ids(spam_only_ids))
      return false if confirmed_ids.size < 3

      # Requirement 1: we've never seen this domain before 2 weeks ago
      !same_domain_users.where("registered_at < ?", two_weeks_ago).exists?
    end

    # Delegated UserModeration marks do not independently authorize domain-wide
    # suspensions unless an elevated reviewer or automatic spam pipeline also confirmed them.
    def delegated_only_spam_user_ids(user_ids)
      return [] if user_ids.empty?

      latest_delegated = latest_delegated_timestamps(user_ids)
      return [] if latest_delegated.empty?

      delegated_ids = latest_delegated.keys
      latest_confirmed_notes = Note.where(
        noteable_type: "User",
        noteable_id: delegated_ids,
        reason: CONFIRMED_SPAM_NOTE_REASONS,
      ).group(:noteable_id).maximum(:created_at)

      unconfirmed_by_note_ids = delegated_ids.reject do |uid|
        confirmed_note_at = latest_confirmed_notes[uid]
        confirmed_note_at && confirmed_note_at >= latest_delegated[uid]
      end
      return [] if unconfirmed_by_note_ids.empty?

      earliest_delegated = unconfirmed_by_note_ids.map { |uid| latest_delegated[uid] }.min
      latest_auto_blocks = latest_automatic_block_timestamps(unconfirmed_by_note_ids, earliest_delegated)

      unconfirmed_by_note_ids.reject do |uid|
        auto_block_at = latest_auto_blocks[uid]
        auto_block_at && auto_block_at >= latest_delegated[uid]
      end
    end

    def latest_delegated_timestamps(user_ids)
      timestamps = Note.where(
        noteable_type: "User",
        noteable_id: user_ids,
        reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON,
      ).group(:noteable_id).maximum(:created_at)

      # Audit logs survive actor account deletion even if authored Notes are removed.
      user_ids.each_slice(AUDIT_LOOKUP_BATCH_SIZE) do |slice|
        audit_times = audit_logs_for_target_users(slice, delegated: true)
          .group(Arel.sql("(data->>'target_user_id')::bigint"))
          .maximum(:created_at)
        audit_times.each do |uid, created_at|
          timestamps[uid] = [timestamps[uid], created_at].compact.max
        end
      end

      timestamps
    end

    def latest_automatic_block_timestamps(user_ids, since)
      timestamps = {}
      user_ids.each_slice(AUDIT_LOOKUP_BATCH_SIZE) do |slice|
        audit_times = audit_logs_for_target_users(slice)
          .where(category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY)
          .where("created_at >= ?", since)
          .group(Arel.sql("(data->>'target_user_id')::bigint"))
          .maximum(:created_at)
        audit_times.each do |uid, created_at|
          timestamps[uid] = [timestamps[uid], created_at].compact.max
        end
      end
      timestamps
    end

    def audit_logs_for_target_users(user_ids, extra_data = {})
      clauses = []
      binds = []
      user_ids.each do |uid|
        clauses << "data @> ? OR data @> ?"
        binds << extra_data.merge(target_user_id: uid).to_json
        binds << extra_data.merge(target_user_id: uid.to_s).to_json
      end
      AuditLog.where(clauses.join(" OR "), *binds)
    end

    # NOTE: Heavy work moved to Spam::BlockDomainAndSuspendUsersWorker

    def extract_domain(email)
      return nil if email.blank?
      
      email.split("@").last&.downcase
    end
  end
end
