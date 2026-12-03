module Organizations
  class DeleteWorker
    include Sidekiq::Job

    sidekiq_options queue: :high_priority, retry: 10

    # operator_id - the user who deletes the organization
    # deleted_by_org_admin - the organization can be deleted by either
    # the admin of an organization or by the Forem Admin.
    def perform(organization_id, operator_id, deleted_by_org_admin)
      org = Organization.find_by(id: organization_id)
      return unless org

      user = User.find_by(id: operator_id)
      return unless user

      Organizations::Delete.call(org)

      if deleted_by_org_admin
        user.touch(:organization_info_updated_at)
        EdgeCache::BustUser.call(user)

        NotifyMailer.with(name: user.name, org_name: org.name, email: user.email).organization_deleted_email.deliver_now
      end

      audit_log(org, user)
    rescue ActiveRecord::RecordNotDestroyed => e
      org_id = org&.id || organization_id
      user_id = user&.id || operator_id
      record_failure(e, org_id, user_id)
      Rails.error.report(e, context: { organization_id: org_id, user_id: user_id })
    rescue StandardError => e
      org_id = org&.id || organization_id
      user_id = user&.id || operator_id
      record_failure(e, org_id, user_id)
      Rails.error.set_context(organization_id: org_id, user_id: user_id)
      if defined?(Honeybadger::Agent) && ApplicationConfig["HONEYBADGER_API_KEY"].present?
        Honeybadger.context({ organization_id: org_id, user_id: user_id })
      end
      raise
    end

    def audit_log(org, user)
      AuditLog.create(
        user: user,
        category: "user.organization.delete",
        roles: user.roles_name,
        slug: "organization_delete",
        data: {
          organization_id: org.id,
          organization_slug: org.slug
        },
      )
    end

    private

    def record_failure(error, organization_id, user_id)
      ForemStatsClient.count("organizations.delete", 1,
                             tags: ["action:failed", "organization_id:#{organization_id}", "user_id:#{user_id}"])
      Rails.logger.error(
        "Organizations::DeleteWorker failed for organization_id=#{organization_id} " \
        "user_id=#{user_id}: #{error.class}: #{error.message}",
      )
    end
  end
end
