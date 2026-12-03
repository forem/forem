# app/workers/emails/drip_email_worker.rb
module Emails
  class DripEmailWorker
    include Sidekiq::Job

    sidekiq_options queue: :medium_priority, retry: 15

    # Treat nil or zero as default grouping

    def perform
      # After full cutover, drip runs as a CIO Journeys campaign triggered by the user_created CDP event.
      return if ForemInstance.customerio_email_cutover?
      return unless FeatureFlag.enabled?("onboarding_drip_emails")

      last_drip_day = Email.where(type_of: "onboarding_drip").maximum(:drip_day)
      return unless last_drip_day


      default_onboarding_ids = [nil, Subforem.cached_default_id]

      (1..last_drip_day).each do |drip_day|
        start_time = ((drip_day * 24) + 1).hours.ago
        end_time   = (drip_day * 24).hours.ago

        users = User.where(registered_at: start_time..end_time)

        users.each do |user|
          # skip if unsubscribed or recently emailed
          next unless user.notification_setting.email_newsletter
          next if EmailMessage.where(user: user)
                              .where("sent_at >= ?", 12.hours.ago)
                              .exists?

          # pick template based on user's onboarding_subforem_id
          email_template = if Subforem.disabled_by_env? || default_onboarding_ids.include?(user.onboarding_subforem_id)
                             Email.where(
                               type_of: "onboarding_drip",
                               drip_day: drip_day,
                               status: "active"
                             )
                             .where(onboarding_subforem_id: default_onboarding_ids)
                             .order(:id)
                             .first
                           else
                             Email.find_by(
                               type_of: "onboarding_drip",
                               drip_day: drip_day,
                               status: "active",
                               onboarding_subforem_id: user.onboarding_subforem_id
                             )
                           end

          next unless email_template&.reviewed_audience_allows?(user)

          CustomMailer.with(
            user:                 user,
            subject:              email_template.subject,
            content:              email_template.body,
            type_of:              email_template.type_of,
            email_id:             email_template.id,
            from_name:            email_template.default_from_name_based_on_type,
            override_footer_html: email_template.override_footer_html?,
            custom_email_footer:  email_template.custom_footer_html,
          )
          .custom_email
          .deliver_now
        rescue StandardError => e
          Rails.logger.error("Error sending drip email to user \#{user.id}: \#{e.message}")
        end
      end
    end
  end
end
