module Admin
  class OrganizationsController < Admin::ApplicationController
    layout "admin"
    PER_PAGE_MAX = 50
    INDEX_COLUMNS = %i[id name twitter_username github_username url created_at].freeze
    ORG_FEATURES = %w[org_readme org_lead_forms org_dofollow_links org_verification
                      org_related_articles org_article_analytics].freeze

    RELATED_CARDS_HIDDEN_VALUES = { true => true, "true" => true, false => false, "false" => false }.freeze

    CREDIT_ACTIONS = {
      add: :add_to,
      remove: :remove_from
    }.with_indifferent_access.freeze

    def index
      @organizations = Organization.select(INDEX_COLUMNS).page(params[:page]).per(PER_PAGE_MAX)
      @organizations = if params[:search].present?
                         @organizations.simple_name_match(params[:search].presence)
                       else
                         @organizations.order(created_at: :desc)
                       end
      @organizations = @organizations.without_count
    end

    def show
      @organization = Organization.find(params[:id])
      @org_flags = Flipper.new(FeatureFlag.uncached.adapter).tap do |flipper|
        flipper.memoize = true
        flipper.preload(ORG_FEATURES.map(&:to_sym))
      end
    end

    def update_org_credits
      org = Organization.find(params[:id])
      amount = params[:credits].to_i
      update_action = CREDIT_ACTIONS.fetch(params[:credit_action])

      Credit.public_send(update_action, org, amount)
      add_note(org)
      Audit::Logger.log(:moderator, current_user, {
                          "action" => params[:action],
                          "controller" => params[:controller],
                          "target_organization_id" => org.id,
                          "credit_action" => params[:credit_action],
                          "credits" => amount
                        })

      flash[:notice] = I18n.t("admin.organizations_controller.credit_updated")
      redirect_to admin_organization_path(org)
    end

    def update_fully_trusted
      org = Organization.find(params[:id])
      old_status = org.fully_trusted?
      org.update!(fully_trusted: params[:fully_trusted] == "true")

      if old_status != org.fully_trusted?
        Note.create(
          author_id: current_user.id,
          noteable_id: org.id,
          noteable_type: "Organization",
          reason: "misc_note",
          content: "Fully trusted status #{org.fully_trusted? ? 'enabled' : 'disabled'}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_organization_id" => org.id,
                            "fully_trusted" => org.fully_trusted?
                          })
      end

      status = org.fully_trusted? ? "enabled" : "disabled"
      flash[:notice] = I18n.t("admin.organizations_controller.fully_trusted_#{status}")
      redirect_to admin_organization_path(org)
    end

    def update_baseline_score
      org = Organization.find(params[:id])
      old_score = org.baseline_score
      new_score = params[:baseline_score].to_i

      org.update!(baseline_score: new_score)

      if old_score != org.baseline_score
        Note.create(
          author_id: current_user.id,
          noteable_id: org.id,
          noteable_type: "Organization",
          reason: "misc_note",
          content: "Baseline score changed from #{old_score} to #{new_score}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_organization_id" => org.id,
                            "old_baseline_score" => old_score,
                            "new_baseline_score" => org.baseline_score
                          })
      end

      flash[:notice] = I18n.t("admin.organizations_controller.baseline_score_updated")
      redirect_to admin_organization_path(org)
    end

    def update_name
      org = Organization.find(params[:id])
      old_name = org.name

      if org.update(name: params[:name]&.strip)
        if old_name != org.name
          Note.create(
            author_id: current_user.id,
            noteable_id: org.id,
            noteable_type: "Organization",
            reason: "misc_note",
            content: "Organization name changed from #{old_name} to #{org.name}",
          )
          Audit::Logger.log(:moderator, current_user, {
                              "action" => params[:action],
                              "controller" => params[:controller],
                              "target_organization_id" => org.id,
                              "old_name" => old_name,
                              "new_name" => org.name
                            })
        end

        flash[:notice] = I18n.t("admin.organizations_controller.name_updated")
      else
        flash[:error] = org.errors.full_messages.to_sentence
      end
      redirect_to admin_organization_path(org)
    end

    def update_related_cards
      org = Organization.find(params[:id])
      attributes = related_cards_params
      if attributes.nil?
        flash[:danger] = I18n.t("admin.organizations_controller.related_cards_invalid")
      elsif save_related_cards(org, attributes)
        flash[:notice] = I18n.t("admin.organizations_controller.related_cards_updated")
      else
        flash[:danger] = org.errors_as_sentence
      end
      redirect_to admin_organization_path(org)
    end

    def update_verified
      org = Organization.find(params[:id])
      new_verified = params[:verified] == "true"
      old_verified = org.verified?

      if new_verified
        org.update_columns(verified: true, verified_at: Time.current,
                           verification_status: Organization::VERIFICATION_STATUS_ADMIN,
                           baseline_score: ::Settings::UserExperience.index_minimum_score.to_i)
      else
        org.update_columns(verified: false, verified_at: nil, verification_url: nil, baseline_score: 0)
      end

      if old_verified != org.verified?
        Note.create(
          author_id: current_user.id,
          noteable_id: org.id,
          noteable_type: "Organization",
          reason: "misc_note",
          content: "Verified status #{org.verified? ? 'enabled (manually)' : 'disabled'}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_organization_id" => org.id,
                            "verified" => org.verified?
                          })
      end

      status = org.verified? ? "enabled" : "disabled"
      flash[:notice] = I18n.t("admin.organizations_controller.verified_#{status}")
      redirect_to admin_organization_path(org)
    end

    def update_org_feature
      org = Organization.find(params[:id])
      feature = params[:feature]

      unless ORG_FEATURES.include?(feature)
        flash[:error] = I18n.t("admin.organizations_controller.org_feature_invalid")
        return redirect_to admin_organization_path(org)
      end

      actor = FeatureFlag::Actor[org]
      if params[:enabled] == "true"
        FeatureFlag.enable(feature.to_sym, actor)
      else
        FeatureFlag.disable(feature.to_sym, actor)
      end

      status = params[:enabled] == "true" ? "enabled" : "disabled"
      Note.create(
        author_id: current_user.id,
        noteable_id: org.id,
        noteable_type: "Organization",
        reason: "misc_note",
        content: "Org feature '#{feature}' #{status}",
      )
      Audit::Logger.log(:moderator, current_user, {
                          "action" => params[:action],
                          "controller" => params[:controller],
                          "target_organization_id" => org.id,
                          "feature" => feature,
                          "enabled" => params[:enabled] == "true"
                        })

      # Reprocess org pages when dofollow flag changes so link attributes are updated
      if feature == "org_dofollow_links"
        org.pages.find_each(&:save!)
      elsif feature == "org_readme"
        Rails.cache.delete(OrganizationDirectoryController::SHOWCASE_METADATA_CACHE_KEY)
        Organizations::BustCacheWorker.perform_async(org.id, org.slug)
        org.pages.embed_html.pluck(:slug).each do |page_slug|
          Pages::BustCacheWorker.perform_async(page_slug, org.id)
        end
      end

      flash[:notice] = I18n.t("admin.organizations_controller.org_feature_#{status}", feature: feature.humanize)
      redirect_to admin_organization_path(org)
    end

    def bulk_add_users
      org = Organization.find(params[:id])
      result = Organizations::BulkAddUsers.call(
        organization: org,
        usernames: params[:usernames],
        role: params[:role],
      )

      log_bulk_add_audit_and_notes(org, result)
      set_bulk_add_flash_message(result)

      redirect_to admin_organization_path(org)
    end

    def destroy
      organization = Organization.find(params[:id])
      authorize(organization, :admin_delete?)

      begin
        Organizations::DeleteWorker.perform_async(organization.id, current_user.id, false)

        flash[:success] =
          I18n.t("admin.organizations_controller.deletion_scheduled", organization_name: organization.name)
        redirect_to admin_organizations_path
      rescue StandardError => e
        flash[:error] = I18n.t("admin.organizations_controller.error", organization_name: organization.name, error: e)
        redirect_to admin_organization_path(organization)
      end
    end

    private

    # @return [Hash, nil] the attributes to assign, or nil when either value has an unexpected type
    def related_cards_params
      attributes = {}
      if params.key?(:related_tag_names)
        names = Organization.parse_related_tag_names(params[:related_tag_names])
        return unless names

        attributes[:related_tag_names] = names
      end
      if params.key?(:related_cards_hidden)
        hidden = RELATED_CARDS_HIDDEN_VALUES[params[:related_cards_hidden]]
        return if hidden.nil?

        attributes[:related_cards_hidden] = hidden
      end
      attributes
    end

    # Saves the change, its note and its audit entry together on the locked, reread row, so a failed
    # note or audit insert undoes the change and overlapping requests record a transition once. A
    # visibility-only change skips validation: a takedown must not fail on an unrelated invalid
    # field of the organization's profile.
    def save_related_cards(org, attributes)
      org.with_lock do
        org.assign_attributes(attributes)
        saved = attributes.key?(:related_tag_names) ? org.save : org.save(validate: false)
        raise ActiveRecord::Rollback unless saved

        changes = org.saved_changes.slice("related_tag_names", "related_cards_hidden")
        log_related_cards_change(org, changes) if changes.any?
        true
      end
    end

    def log_related_cards_change(org, changes)
      Note.create!(
        author_id: current_user.id,
        noteable_id: org.id,
        noteable_type: "Organization",
        reason: "misc_note",
        content: "Related cards changed: #{changes.transform_values(&:last).to_json}",
      )
      Audit::Logger.log(:moderator, current_user, {
                          "action" => params[:action],
                          "controller" => params[:controller],
                          "target_organization_id" => org.id,
                          "related_tag_names" => org.related_tag_names,
                          "related_cards_hidden" => org.related_cards_hidden
                        })
    end

    def add_note(org)
      Note.create(
        author_id: current_user.id,
        noteable_id: org.id,
        noteable_type: "Organization",
        reason: "misc_note",
        content: params[:note],
      )
    end

    def log_bulk_add_audit_and_notes(org, result)
      if result.added_users.any?
        Note.create(
          author_id: current_user.id,
          noteable_id: org.id,
          noteable_type: "Organization",
          reason: "misc_note",
          content: "Bulk added #{result.added_users.size} user(s) as #{result.role}: #{result.added_users.join(', ')}",
        )
      end

      if result.updated_users.any?
        Note.create(
          author_id: current_user.id,
          noteable_id: org.id,
          noteable_type: "Organization",
          reason: "misc_note",
          content: "Bulk changed #{result.updated_users.size} existing member(s) to #{result.role}: " \
                   "#{result.updated_users.join(', ')}",
        )
      end

      Audit::Logger.log(:moderator, current_user, {
                          "action" => params[:action],
                          "controller" => params[:controller],
                          "target_organization_id" => org.id,
                          "role" => result.role,
                          "added_users" => result.added_users,
                          "updated_users" => result.updated_users,
                          "already_members" => result.already_members,
                          "not_found" => result.not_found,
                          "failed_users" => result.failed_users
                        })
    end

    def set_bulk_add_flash_message(result)
      if result.empty_input?
        flash[:error] = I18n.t("admin.organizations_controller.bulk_add_users.empty_input")
        return
      end

      messages = bulk_add_result_messages(result)
      if result.added_users.any? || result.updated_users.any?
        flash[:notice] = messages.join(" ")
      else
        flash[:error] = messages.join(" ")
      end
    end

    def bulk_add_result_messages(result)
      messages = []
      if result.added_users.any?
        messages << I18n.t("admin.organizations_controller.bulk_add_users.added",
                           count: result.added_users.size, usernames: result.added_users.join(", "))
      end
      if result.updated_users.any?
        role_label = I18n.t("views.admin.organizations.bulk_add_users.roles.#{result.role}", default: result.role)
        messages << I18n.t("admin.organizations_controller.bulk_add_users.updated",
                           count: result.updated_users.size, role: role_label,
                           usernames: result.updated_users.join(", "))
      end
      if result.already_members.any?
        messages << I18n.t("admin.organizations_controller.bulk_add_users.already_members",
                           count: result.already_members.size, usernames: result.already_members.join(", "))
      end
      if result.not_found.any?
        messages << I18n.t("admin.organizations_controller.bulk_add_users.not_found",
                           count: result.not_found.size, usernames: result.not_found.join(", "))
      end
      if result.failed_users.any?
        messages << I18n.t("admin.organizations_controller.bulk_add_users.failed",
                           count: result.failed_users.size, errors: result.failed_users.join(", "))
      end
      messages
    end
  end
end
