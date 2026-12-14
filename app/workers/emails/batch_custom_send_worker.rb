module Emails
  class BatchCustomSendWorker
    include Sidekiq::Job
    include Sidekiq::Throttled::Job

    sidekiq_options queue: :low_priority, lock: :until_and_while_executing
    sidekiq_throttle(concurrency: { limit: ENV.fetch("EMAIL_BATCH_CONCURRENCY_LIMIT", 5).to_i })

    def perform(user_ids, subject, content, type_of, email_id, from_name = nil)
      return if ForemInstance.customerio_email_cutover?

      email = Email.find_by(id: email_id) if email_id.present?
      return if email && !email.targetable_audience?

      user_ids = user_ids.map(&:to_i)

      # Optimized: Load all users in one query instead of N queries (avoids N+1)
      # Only select the columns the mailer actually uses (id, email, name, username)
      # to reduce memory and transfer overhead for large batches.
      users_by_id = User.where(id: user_ids)
                        .select(:id, :email, :name, :username)
                        .index_by(&:id)

      test_send = subject.start_with?(Email::TEST_SUBJECT_PREFIX)

      # Skip recipients Customer.io is already sending this broadcast to.
      customerio_user_ids = test_send ? Set.new : customerio_managed_user_ids(users_by_id.values)

      # Bulk check: skip users who already received a non-test email for this email_id.
      # Uses a subquery with DISTINCT ON to get the most recent message per user,
      # then filters out [TEST] subjects — all in a single SQL round-trip.
      already_sent_user_ids = if test_send
                                Set.new
                              else
                                sql = Ahoy::Message.sanitize_sql_array([<<~SQL.squish, user_ids, email_id])
                                  SELECT user_id FROM (
                                    SELECT DISTINCT ON (user_id) user_id, subject
                                    FROM ahoy_messages
                                    WHERE user_id IN (?) AND email_id = ?
                                    ORDER BY user_id, id DESC
                                  ) recent_messages
                                  WHERE subject NOT LIKE '[TEST] %'
                                SQL
                                Ahoy::Message.connection.select_values(sql).map(&:to_i).to_set
                              end

      user_ids.each do |id|
        user = users_by_id[id]
        next unless user
        next if already_sent_user_ids.include?(id)
        next if customerio_user_ids.include?(id)

        CustomMailer
          .with(
            user: user,
            subject: subject,
            content: content,
            type_of: type_of,
            email_id: email_id,
            from_name: from_name,
            override_footer_html: email&.override_footer_html?,
            custom_email_footer: email&.custom_footer_html,
          )
          .custom_email
          .deliver_now
      rescue StandardError => e
        Rails.logger.error("Error sending email to user with id: #{id}. Error: #{e.message}")
      end
    end

    private

    # The cutover guards in Email, this worker and Admin::EmailsController all
    # key off the *global* flag state, but :customerio_email_delivery rolls out
    # per actor. While it is partially on, the enabled cohort already receives
    # broadcasts and newsletters from the Customer.io side, so sending from here
    # too would deliver the same message twice to exactly those people.
    #
    # Test sends are exempt (see #perform): nothing on the Customer.io side
    # duplicates them, and admins still need the preview during the rollout.
    #
    # Until Customer.io actually owns the campaign there is nothing to duplicate
    # either, and skipping would just drop the broadcast. CUSTOMERIO_BROADCAST_
    # PASSTHROUGH_FLAG turns the skip off for that window.
    def customerio_managed_user_ids(users)
      return Set.new unless ForemInstance.customerio_enabled?
      return Set.new if ForemInstance.customerio_broadcast_passthrough?

      users.each_with_object(Set.new) do |user, ids|
        ids << user.id if FeatureFlag.enabled_for_user?(Deliverable::CUSTOMERIO_FLAG, user)
      end
    end
  end
end
