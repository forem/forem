module Admin
  class UsersController < Admin::ApplicationController
    layout "admin"
    using StringToBoolean

    USER_ALLOWED_PARAMS = %i[
      new_note note_for_current_role user_status
      merge_user_id add_credits remove_credits
      add_org_credits remove_org_credits
      organization_id identity_id
      credit_action credit_amount
      reputation_modifier
      max_score
      tag_name
      email
      password
      password_confirmation
    ].freeze

    ADMIN_PROFILE_USER_PARAMS = %i[name username].freeze
    ADMIN_PROFILE_PROFILE_PARAMS = %i[summary location website_url].freeze

    EMAIL_ALLOWED_PARAMS = %i[
      email_subject
      email_body
    ].freeze

    ATTRIBUTES_FOR_CSV = %i[
      id name username email registered_at
    ].freeze

    ATTRIBUTES_FOR_LAST_ACTIVITY = %i[
      registered last_comment_at last_article_at latest_article_updated_at last_reacted_at profile_updated_at
      last_moderation_notification last_notification_activity
    ].freeze

    INDEX_ATTRIBUTES = (
      ATTRIBUTES_FOR_CSV + ATTRIBUTES_FOR_LAST_ACTIVITY + %i[profile_image unspent_credits_count created_at]
    ).freeze
    USERS_PER_PAGE = 50
    ORGANIZATIONS_FILTER_LIMIT = 100
    EARLIEST_JOIN_DATE_CACHE_KEY = "admin/users/earliest_join_date".freeze
    EARLIEST_JOIN_DATE_TTL = 1.day
    FILTER_ORGANIZATIONS_CACHE_KEY_PREFIX = "admin/users/filter_organizations".freeze
    FILTER_ORGANIZATIONS_TTL = 5.minutes
    FilterOrganization = Data.define(:id, :name)
    MAX_PAGINATED_USERS = 10_000
    TAB_PER_PAGE = 25
    TAB_RECORDS_LIMIT = 100
    RELATED_VOMIT_REACTIONS_LIMIT = 15
    EMAIL_MESSAGES_LIMIT = 50
    MAX_TAB_PAGINATED_RECORDS = 1_000
    MAX_TAB_PAGE = 1_000
    FOLLOW_TAB_COLUMNS = %i[id follower_id follower_type followable_id followable_type created_at].freeze
    BLOCK_TAB_COLUMNS = %i[id blocker_id blocked_id created_at].freeze
    TAB_USER_COLUMNS = %i[id name username].freeze

    MODROLE_ACTIONS_TO_POLICIES = {
      user_status: :toggle_suspension_status?,
      unpublish_all_articles: :unpublish_all_articles?
    }.freeze

    after_action only: %i[update user_status banish full_delete merge] do
      Audit::Logger.log(:moderator, current_user, params.dup)
    end

    # Having this method here (which also exists in admin/application_controller)
    # allows us to authorize the actions of the moderator role specifically,
    # while preserving the implementation for all other admin actions
    def authorize_admin
      if MODROLE_ACTIONS_TO_POLICIES.key?(action_name.to_sym)
        authorize(User, MODROLE_ACTIONS_TO_POLICIES[action_name.to_sym])
      else
        super
      end
    end

    def index
      respond_to do |format|
        format.html { index_for_html }
        format.json { index_for_json }
      end
    end

    def show
      @user = User.includes(:roles, :identities, :profile).find(params[:id])
      set_current_tab(params[:tab])
      set_unpublish_all_log
      set_banishable_user
      set_feedback_messages
      set_related_reactions
      set_audit_logs
      set_identities
      set_badges
      set_reactions
      set_agent_sessions
      set_collections
      set_follows
      set_blocks
      set_articles
      set_comments
      set_email_messages
      set_user_details
    end

    def edit
      @user = User.find(params[:id])
      @notes = @user.notes.order(created_at: :desc).limit(10).load
      set_feedback_messages
      set_related_reactions
    end

    def update
      @user = User.find(params[:id])

      Credits::Manage.call(@user, credit_params)
      add_note if user_params[:new_note]

      redirect_to admin_user_path(params[:id])
    end

    def reputation_modifier
      @user = User.find(params[:id])
      reputation_modifier_value = user_params[:reputation_modifier]
      note_content = if user_params[:new_note].present?
                       "Changed user's reputation modifier to #{reputation_modifier_value}. " \
                         "Reason: #{user_params[:new_note]}"
                     else
                       "Changed user's reputation modifier to #{reputation_modifier_value}."
                     end
      if @user.update(reputation_modifier: reputation_modifier_value)
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "reputation_modifier_change",
          content: note_content,
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "reputation_modifier" => @user.reputation_modifier
                          })
        flash[:success] = I18n.t("views.admin.users.reputation.success", reputation_modifier: reputation_modifier_value)
      else
        flash[:error] = I18n.t("views.admin.users.reputation.error")
      end
      redirect_to admin_user_path(@user)
    end

    def update_email
      @user = User.find(params[:id])
      old_email = @user.email
new_email = user_params[:email].to_s.strip.presence

      # Validate email using a temp User object to avoid rate limit checks and other model side-effects
      temp_user = User.new(email: new_email)
      temp_user.valid?

      email_errors = temp_user.errors.where(:email)
      if new_email.present? && old_email.present? && new_email.casecmp?(old_email)
        email_errors = email_errors.reject { |e| e.type == :taken }
      end

      if email_errors.any?
        flash[:error] = email_errors.map(&:full_message).to_sentence
        redirect_to admin_user_path(@user)
        return
      end

      begin
        downcased_email = new_email&.downcase
        # Bypassing validations/callbacks is intentional here to match the behavior of updating
        # user emails via the admin UI directly and immediately without sending confirmation emails.
        if @user.update_columns(email: downcased_email, unconfirmed_email: nil)
          # update_columns bypasses the Trackable after_commit, so tell the
          # DEV -> Core sync about the new address explicitly.
          @user.track!("user_updated")
          Note.create(
            author_id: current_user.id,
            noteable_id: @user.id,
            noteable_type: "User",
            reason: "Update Email",
            content: "Updated email from #{old_email} to #{downcased_email}",
          )
          Audit::Logger.log(:moderator, current_user, {
                              "action" => params[:action],
                              "controller" => params[:controller],
                              "target_user_id" => @user.id,
                              "old_email" => old_email,
                              "new_email" => downcased_email
                            })
          Users::BustCacheWorker.perform_async(@user.id)
          flash[:success] = I18n.t("views.admin.users.update_email.success")
        else
          flash[:error] = I18n.t("views.admin.users.update_email.error")
        end
      rescue ActiveRecord::RecordNotUnique
        flash[:error] = I18n.t("errors.messages.taken")
      end
      redirect_to admin_user_path(@user)
    end

    def update_profile
      @user = User.find(params[:id])
      attributes = admin_profile_user_params
      previous_user_values = @user.slice(*ADMIN_PROFILE_USER_PARAMS).merge("profile_image" => @user[:profile_image])
      previous_profile_values = (@user.profile || @user.build_profile).slice(*ADMIN_PROFILE_PROFILE_PARAMS)

      update_result = Users::Update.call(@user,
                                         user: attributes,
                                         profile: admin_profile_params)

      if update_result.success?
        note_content = profile_update_note(previous_user_values, previous_profile_values)
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "admin_profile_update",
          content: note_content,
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "changes" => note_content
                          })
        flash[:success] = I18n.t("views.admin.users.edit_profile.success")
      else
        flash[:error] = update_result.errors_as_sentence
      end

      redirect_to admin_user_path(@user)
    end

    def max_score
      @user = User.find(params[:id])
      max_score_value = user_params[:max_score]
      note_content = if user_params[:new_note].present?
                       "Changed user's maximum score to #{max_score_value}. " \
                         "Reason: #{user_params[:new_note]}"
                     else
                       "Changed user's maximum score to #{max_score_value}."
                     end
      if @user.update(max_score: max_score_value)
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "max_score_change",
          content: note_content,
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "max_score" => @user.max_score
                          })
        flash[:success] = I18n.t("views.admin.users.max_score.success", max_score: max_score_value)
      else
        flash[:error] = I18n.t("views.admin.users.max_score.error")
      end
      redirect_to admin_user_path(@user)
    end

    def destroy
      role = Role.find(params[:role_id])
      authorize(role, :remove_role?)

      @user = User.find(params[:user_id])

      response = ::Users::RemoveRole.call(
        user: @user,
        role: role.name,
        resource_type: role.resource_type,
        resource_id: role.resource_id,
      )

      if response.success
        Audit::Logger.log(:moderator, current_user, {
                            "action" => "remove_role",
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "role" => role.name,
                            "resource_type" => role.resource_type,
                            "resource_id" => role.resource_id
                          })
        flash[:success] =
          I18n.t("admin.users_controller.role_removed",
                 role: I18n.t("views.admin.users.overview.roles.name.#{
                   role.name_labelize.underscore.parameterize(separator: '_')
                 }", default: role.name.to_s.humanize.titlecase)) # TODO: [@yheuhtozr] need better role i18n
      else
        flash[:danger] = response.error_message
      end
      redirect_to admin_user_path(params[:id])
    end

    def export
      @users = User.registered.select(ATTRIBUTES_FOR_CSV + ATTRIBUTES_FOR_LAST_ACTIVITY)
        .preload(:organizations, :roles)

      respond_to do |format|
        format.csv do
          response.headers["Content-Type"] = "text/csv"
          response.headers["Content-Disposition"] = "attachment; filename=users.csv"
          render template: "admin/users/export"
        end
      end
    end

    def user_status
      @user = User.find(params[:id])
      begin
        Moderator::ManageActivityAndRoles.handle_user_roles(admin: current_user, user: @user, user_params: user_params)
        flash[:success] = I18n.t("admin.users_controller.updated")
        respond_to do |format|
          format.html do
            redirect_back_or_to admin_users_path
          end
          format.json do
            render json: {
              success: true,
              message: I18n.t("admin.users_controller.updated_json", username: @user.username)
            }, status: :ok
          end
        end
      rescue StandardError => e
        flash[:danger] = e.message
        respond_to do |format|
          format.html do
            redirect_back_or_to admin_users_path
          end
          format.json do
            render json: {
              success: false,
              message: @user.errors_as_sentence
            }, status: :unprocessable_entity
          end
        end
      end
      Credits::Manage.call(@user, credit_params)
    end

    def add_tag_mod_role
      user = User.find(params[:id])
      tag = Tag.find_by(name: user_params[:tag_name])

      unless tag
        flash[:error] = I18n.t("errors.messages.general",
                               errors: I18n.t("admin.users_controller.tag_not_found",
                                              tag_name: user_params[:tag_name]))
        return redirect_to admin_user_path(user.id)
      end

      result = TagModerators::Add.call(user.id, tag.id)
      if result.success?
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => user.id,
                            "tag_id" => tag.id,
                            "tag_name" => tag.name
                          })
        flash[:success] = I18n.t("admin.tags.moderators_controller.added", username: user.username)
      else
        flash[:error] = I18n.t("errors.messages.general", errors:
          I18n.t("admin.tags.moderators_controller.not_found_or",
                 user_id: user.id,
                 errors: result.errors))
      end
      redirect_to admin_user_path(user.id)
    end

    def export_data
      user = User.find(params[:id])
      send_to_admin = params[:send_to_admin].to_s.to_boolean
      include_images = ActiveModel::Type::Boolean.new.cast(params[:include_images]) || false
      if send_to_admin
        email = ::ForemInstance.contact_email
        receiver = "admin"
      else
        email = user.email
        receiver = "user"
      end
      if include_images
        ExportContentWorker.perform_async(user.id, email, true)
      else
        ExportContentWorker.perform_async(user.id, email)
      end
      flash[:success] = I18n.t("admin.users_controller.exported", receiver: receiver)
      redirect_to admin_user_path(params[:id])
    end

    def banish
      Moderator::BanishUserWorker.perform_async(current_user.id, params[:id].to_i)
      flash[:success] = I18n.t("admin.users_controller.banished")
      redirect_to admin_user_path(params[:id])
    end

    def full_delete
      @user = User.find(params[:id])
      current_user.roles.reload
      authorize(@user, :admin_delete?)

      begin
        Moderator::DeleteUser.call(user: @user)
        link = helpers.tag.a(I18n.t("admin.users_controller.the_page"), href: admin_gdpr_delete_requests_path,
                                                                        data: { "no-instant" => true })
        flash[:success] = I18n.t("admin.users_controller.full_delete_html",
                                 user: @user.username,
                                 email: @user.email.presence || I18n.t("admin.users_controller.no_email"),
                                 id: @user.id,
                                 the_page: link).html_safe
      rescue StandardError => e
        flash[:danger] = e.message
      end
      redirect_to admin_users_path
    end

    def unpublish_all_articles
      target_user = User.find(params[:id].to_i)
      Moderator::UnpublishAllArticlesWorker.perform_async(target_user.id, current_user.id, "moderator")

      note_content = params.dig(:note, :content).presence
      note_content ||= "#{current_user.username} unpublished all articles"
      Note.create(noteable: target_user, reason: "unpublish_all_articles",
                  content: note_content, author: current_user)

      message = I18n.t("admin.users_controller.unpublished")
      respond_to do |format|
        format.html do
          flash[:success] = message
          redirect_to admin_user_path(params[:id])
        end

        format.json do
          render json: { message: message }
        end
      end
    end

    def merge
      @user = User.find(params[:id])
      begin
        Moderator::MergeUser.call(admin: current_user, keep_user: @user, delete_user_id: user_params["merge_user_id"])
      rescue StandardError => e
        flash[:danger] = e.message
      end

      redirect_to admin_user_path(params[:id])
    end

    def remove_identity
      @user = User.find(params[:id])
      identity = @user.identities.find(user_params[:identity_id])

      begin
        identity.destroy!

        username_field = "#{identity.provider}_username"
        if @user.respond_to?(:"#{username_field}=") && @user.public_send(username_field).present?
          @user.update(username_field => nil)
        end

        # GitHub repositories are tied with the existence of the GitHub identity
        # as we use the user's GitHub token to fetch them from the API.
        # We should delete them when a user unlinks their GitHub account.
        @user.github_repos.destroy_all if identity.provider.to_sym == :github

        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "provider" => identity.provider
                          })
        flash[:success] =
          I18n.t("admin.users_controller.identity_removed",
                 provider: Authentication::Providers.official_name(identity.provider))
      rescue StandardError => e
        flash[:danger] = e.message
      end
      redirect_to admin_user_path(params[:id])
    end

    def send_email
      email_params = {
        email_body: send_email_params[:email_body],
        email_subject: send_email_params[:email_subject],
        user_id: params[:id]
      }

      if NotifyMailer.with(email_params).user_contact_email.deliver_now
        respond_to do |format|
          message = I18n.t("admin.users_controller.email_sent")

          format.html do
            flash[:success] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { result: message }, content_type: "application/json" }
        end
      else
        respond_to do |format|
          message = I18n.t("admin.users_controller.email_fail")

          format.html do
            flash[:danger] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js do
            render json: { error: message },
                   content_type: "application/json",
                   status: :service_unavailable
          end
        end
      end
    rescue ActionController::ParameterMissing
      respond_to do |format|
        format.json do
          render json: { error: I18n.t("admin.users_controller.parameter_missing") },
                 content_type: "application/json",
                 status: :unprocessable_entity
        end
      end
    end

    def update_password
      @user = User.find(params[:id])

      if @user.update(password_params)
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "admin_password_update",
          content: "Password manually updated by #{current_user.username}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id
                          })
        flash[:success] = I18n.t("views.admin.users.password.success")
      else
        flash[:error] = @user.errors.full_messages.to_sentence
      end

      redirect_to admin_user_path(@user, tab: :security)
    end

    def send_password_reset
      @user = User.find(params[:id])
      opts = { admin_triggered_by: current_user.name.presence || current_user.username }

      if @user.send_reset_password_instructions(opts)
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "admin_password_reset",
          content: "Password reset email sent by #{current_user.username}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id
                          })
        flash[:success] = I18n.t("views.admin.users.password.reset_sent")
      else
        flash[:error] = I18n.t("views.admin.users.password.reset_error")
      end

      redirect_to admin_user_path(@user, tab: :security)
    end

    def send_email_confirmation
      @user = User.find(params[:id])
      if @user.send_confirmation_instructions
        respond_to do |format|
          message = I18n.t("admin.users_controller.confirm_sent")

          format.html do
            flash[:success] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { result: message }, content_type: "application/json" }
        end
      else
        message = I18n.t("admin.users_controller.email_fail")

        respond_to do |format|
          format.html do
            flash[:danger] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { error: message }, content_type: "application/json", status: :service_unavailable }
        end
      end
    end

    def verify_email_ownership
      if VerificationMailer.with(user_id: params[:id]).account_ownership_verification_email.deliver_now
        respond_to do |format|
          message = I18n.t("admin.users_controller.verify_sent")

          format.html do
            flash[:success] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { result: message }, content_type: "application/json" }
        end
      else
        message = I18n.t("admin.users_controller.email_fail")

        respond_to do |format|
          format.html do
            flash[:danger] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { error: message }, content_type: "application/json", status: :service_unavailable }
        end
      end
    end

    def confirm_email
      @user = User.find(params[:id])
      if @user.confirm
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "email_confirmed",
          content: "Email manually confirmed by #{current_user.username}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id
                          })

        respond_to do |format|
          message = I18n.t("admin.users_controller.email_confirmed")

          format.html do
            flash[:success] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { result: message }, content_type: "application/json" }
        end
      else
        message = I18n.t("admin.users_controller.email_confirm_fail")

        respond_to do |format|
          format.html do
            flash[:danger] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { error: message }, content_type: "application/json", status: :service_unavailable }
        end
      end
    end

    def confirm_pending_email
      @user = User.find(params[:id])
      old_email = nil
      new_email = nil
      # Same row lock as cancel, re-read inside it, so a cancel that won the
      # race cannot have its address applied afterwards.
      confirmed = @user.with_lock do
        old_email = @user.email
        new_email = @user.unconfirmed_email
        next false if new_email.blank?

        @user.update_columns(email: new_email, unconfirmed_email: nil, confirmed_at: Time.current)
      end

      if confirmed
        # update_columns bypasses the Trackable after_commit, so tell the
        # DEV -> Core sync about the swapped address explicitly.
        @user.track!("user_updated")
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "pending_email_confirmed",
          content: "Pending email change confirmed by #{current_user.username}. Email changed from #{old_email} to #{new_email}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "old_email" => old_email,
                            "new_email" => new_email
                          })

        respond_to do |format|
          message = I18n.t("admin.users_controller.pending_email_confirmed")

          format.html do
            flash[:success] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { result: message }, content_type: "application/json" }
        end
      else
        message = I18n.t("admin.users_controller.pending_email_confirm_fail")

        respond_to do |format|
          format.html do
            flash[:danger] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { error: message }, content_type: "application/json", status: :service_unavailable }
        end
      end
    end

    def cancel_pending_email
      @user = User.find(params[:id])
      cancelled_email = @user.cancel_pending_email_change!

      if cancelled_email
        Note.create(
          author_id: current_user.id,
          noteable_id: @user.id,
          noteable_type: "User",
          reason: "pending_email_cancelled",
          content: "Pending email change to #{cancelled_email} cancelled by #{current_user.username}. " \
                   "Current email remains #{@user.email}",
        )
        Audit::Logger.log(:moderator, current_user, {
                            "action" => params[:action],
                            "controller" => params[:controller],
                            "target_user_id" => @user.id,
                            "cancelled_email" => cancelled_email
                          })

        respond_to do |format|
          message = I18n.t("admin.users_controller.pending_email_cancelled")

          format.html do
            flash[:success] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { result: message }, content_type: "application/json" }
        end
      else
        message = I18n.t("admin.users_controller.pending_email_cancel_fail")

        respond_to do |format|
          format.html do
            flash[:danger] = message
            redirect_back(fallback_location: admin_user_path(params[:id]))
          end

          format.js { render json: { error: message }, content_type: "application/json", status: :service_unavailable }
        end
      end
    end

    def unlock_access
      @user = User.find(params[:id])
      @user.unlock_access!
      flash[:success] = I18n.t("admin.users_controller.unlocked")
      redirect_to admin_user_path(@user)
    end

    private

    # Prepares bounded user records, pagination counts, and filter organizations for the HTML index.
    def index_for_html
      users_scope = Admin::UsersQuery.call(
        relation: User.registered,
        role: params[:role],
        search: params[:search],
        roles: params[:role].present? ? nil : params[:roles],
        statuses: params[:role].present? ? nil : params[:statuses],
        joining_start: params[:joining_start],
        joining_end: params[:joining_end],
        date_format: params[:date_format],
        organizations: params[:organizations],
      )

      @users = users_scope.select(INDEX_ATTRIBUTES).preload(:roles, :organizations)
        .page(params[:page]).per(USERS_PER_PAGE)
      @users.load
      unless (@users.current_page == 1 && @users.empty?) || (@users.any? && @users.length < @users.limit_value)
        bounded_count = users_scope.except(:select, :order).limit(MAX_PAGINATED_USERS).count
        @users.instance_variable_set(:@total_count, bounded_count)
      end

      @organization_limit = 3
      @organizations = load_filter_organizations
      @organizations_by_id = @organizations.index_by { |org| org.id.to_s }
      @earliest_join_date = Rails.cache.fetch(EARLIEST_JOIN_DATE_CACHE_KEY, expires_in: EARLIEST_JOIN_DATE_TTL) do
        User.order(:id).pick(:registered_at).to_s
      end
    end

    # Returns up to ORGANIZATIONS_FILTER_LIMIT organizations plus any active organization filter selections.
    def load_filter_organizations
      cached_rows = Rails.cache.fetch(
        "#{FILTER_ORGANIZATIONS_CACHE_KEY_PREFIX}/#{ORGANIZATIONS_FILTER_LIMIT}",
        expires_in: FILTER_ORGANIZATIONS_TTL,
      ) do
        Organization.order(name: :desc).limit(ORGANIZATIONS_FILTER_LIMIT).pluck(:id, :name)
      end
      orgs = cached_rows.map { |id, name| FilterOrganization.new(id: id, name: name) }
      selected_ids = Array(params[:organizations]).map(&:to_s).compact_blank
      return orgs if selected_ids.empty?

      missing_ids = selected_ids - orgs.map { |org| org.id.to_s }
      return orgs if missing_ids.empty?

      missing_rows = Organization.where(id: missing_ids).order(name: :desc).pluck(:id, :name)
      orgs.concat(missing_rows.map { |id, name| FilterOrganization.new(id: id, name: name) })
    end

    def index_for_json
      @users = Admin::UsersQuery.call(
        relation: User.registered,
        search: params[:search],
        ids: params[:ids],
        limit: params[:limit],
      )

      render json: @users.to_json(only: %i[id name username])
    end

    def set_user_details
      if @current_tab == "overview"
        preload_role_resources(@user.roles)
        @organization_memberships = @user.organization_memberships
          .joins(:organization)
          .order("organizations.name" => :asc)
          .includes(:organization)
          .load
        @organization_memberships.each { |membership| membership.association(:user).target = @user }
      elsif @current_tab == "notes"
        @notes = @user.notes.includes(:author).order(created_at: :desc).limit(10)
      end

      render :show
    end

    def preload_role_resources(roles)
      scoped_roles = roles.select { |role| role.resource_id.present? && role.resource_type.present? }
      return if scoped_roles.empty?

      ActiveRecord::Associations::Preloader.new(records: scoped_roles, associations: :resource).call
    end

    def add_note
      Note.create(
        author_id: current_user.id,
        noteable_id: @user.id,
        noteable_type: "User",
        reason: "misc_note",
        content: user_params[:new_note],
      )
    end

    def password_params
      user_params.slice(:password, :password_confirmation)
    end

    def set_feedback_messages
      return if action_name == "show" && @current_tab != "reports"

      @related_reports = FeedbackMessage.where(reporter_id: @user.id)
        .or(FeedbackMessage.where(affected_id: @user.id))
        .or(FeedbackMessage.where(offender_id: @user.id))
        .order(created_at: :desc)
        .limit(15)
        .load
    end

    def set_related_reactions
      return if action_name == "show" && @current_tab != "flags"

      @related_vomit_reactions = load_related_vomit_reactions

      user_flags = Reaction.where(reactable_type: "User", reactable_id: @user.id, category: "vomit")
      @user_vomit_reactions = user_flags
        .order(created_at: :desc)
        .limit(TAB_RECORDS_LIMIT)
        .to_a
      preload_reaction_users(@related_vomit_reactions + @user_vomit_reactions)
      # Count all non-invalid flags independently when the list hits the display cap.
      @countable_flags = if @user_vomit_reactions.size < TAB_RECORDS_LIMIT
                           @user_vomit_reactions.count { |reaction| reaction.status != "invalid" }
                         else
                           user_flags.where.not(status: "invalid").or(user_flags.where(status: nil)).count
                         end
    end

    def load_related_vomit_reactions
      article_reactions = Reaction
        .joins("INNER JOIN articles ON articles.id = reactions.reactable_id")
        .where(reactable_type: "Article", category: "vomit", articles: { user_id: @user.id })
        .order(Arel.sql("(reactions.created_at + interval '0 seconds') DESC"))
        .limit(RELATED_VOMIT_REACTIONS_LIMIT)
        .to_a

      comment_reactions = Reaction
        .joins("INNER JOIN comments ON comments.id = reactions.reactable_id")
        .where(reactable_type: "Comment", category: "vomit", comments: { user_id: @user.id })
        .order(Arel.sql("(reactions.created_at + interval '0 seconds') DESC"))
        .limit(RELATED_VOMIT_REACTIONS_LIMIT)
        .to_a

      reactions = (article_reactions + comment_reactions)
        .sort { |a, b| [b.created_at, b.id] <=> [a.created_at, a.id] }
        .first(RELATED_VOMIT_REACTIONS_LIMIT)
      return [] if reactions.empty?

      preload_related_reactables(reactions)
      reactions
    end

    def preload_reaction_users(reactions)
      return if reactions.empty?

      ActiveRecord::Associations::Preloader.new(
        records: reactions,
        associations: :user,
        scope: User.select(:id, :name),
      ).call
    end

    def preload_related_reactables(reactions)
      grouped = reactions.group_by(&:reactable_type)

      if grouped["Article"].present?
        ActiveRecord::Associations::Preloader.new(
          records: grouped["Article"],
          associations: :reactable,
          scope: Article.select(:id, :title, :path),
        ).call
      end

      return if grouped["Comment"].blank?

      ActiveRecord::Associations::Preloader.new(
        records: grouped["Comment"],
        associations: :reactable,
        scope: Comment.select(:id, :user_id, :commentable_id, :commentable_type),
      ).call

      comments = grouped["Comment"].filter_map(&:reactable)
      comments.each { |comment| comment.association(:user).target = @user }

      preload_comment_commentables(comments)
    end

    def preload_comment_commentables(comments)
      comments.group_by(&:commentable_type).each do |commentable_type, typed_comments|
        next if commentable_type.blank?

        scope = case commentable_type
                when "Article" then Article.select(:id, :title)
                when "PodcastEpisode" then PodcastEpisode.select(:id, :title)
                end
        ActiveRecord::Associations::Preloader.new(
          records: typed_comments,
          associations: :commentable,
          scope: scope,
        ).call
      end
    end

    def user_params
      params.require(:user).permit(USER_ALLOWED_PARAMS)
    end

    def send_email_params
      params.require(EMAIL_ALLOWED_PARAMS)
      params.permit(EMAIL_ALLOWED_PARAMS)
    end

    def credit_params
      credit_params = {}

      case user_params[:credit_action]
      when "Add"
        credit_params[:add_credits] = user_params[:credit_amount]
        flash[:success] = I18n.t("admin.users_controller.credits_added")
      when "Remove"
        credit_params[:remove_credits] = user_params[:credit_amount]
        flash[:success] = I18n.t("admin.users_controller.credits_removed")
      else
        return user_params
      end
      credit_params
    end

    def admin_profile_user_params
      attributes = params.require(:user).permit(*ADMIN_PROFILE_USER_PARAMS, :profile_image, :remove_profile_image)
      attributes.delete(:profile_image) if attributes[:profile_image].blank?
      if ActiveModel::Type::Boolean.new.cast(attributes[:remove_profile_image])
        attributes[:remove_profile_image] = true
      else
        attributes.delete(:remove_profile_image)
      end
      authorize @user, :admin_update_profile_image? if attributes.key?(:profile_image)
      authorize @user, :admin_remove_profile_image? if attributes.key?(:remove_profile_image)
      attributes
    end

    def admin_profile_params
      params.fetch(:profile, {}).permit(ADMIN_PROFILE_PROFILE_PARAMS)
    end

    def profile_update_note(previous_user_values, previous_profile_values)
      changes = []
      updated_user_values = @user.slice(*ADMIN_PROFILE_USER_PARAMS)
      updated_profile_values = (@user.profile || @user.build_profile).slice(*ADMIN_PROFILE_PROFILE_PARAMS)

      append_profile_change(changes, "name", previous_user_values["name"], updated_user_values["name"])
      append_profile_change(changes, "username", previous_user_values["username"], updated_user_values["username"])
      append_profile_change(changes, "profile_image", previous_user_values["profile_image"], @user[:profile_image])
      append_profile_change(changes, "summary", previous_profile_values["summary"], updated_profile_values["summary"])
      append_profile_change(changes, "location", previous_profile_values["location"], updated_profile_values["location"])
      append_profile_change(changes, "website_url", previous_profile_values["website_url"], updated_profile_values["website_url"])

      if changes.empty?
        "Admin #{current_user.username} submitted a profile update with no changes detected."
      else
        "Admin #{current_user.username} updated profile fields: #{changes.join('; ')}"
      end
    end

    def append_profile_change(changes, label, previous_value, updated_value)
      return if previous_value == updated_value

      changes << "#{label}: #{format_profile_value(previous_value)} -> #{format_profile_value(updated_value)}"
    end

    def format_profile_value(value)
      value.present? ? "'#{value}'" : "(blank)"
    end

    def set_current_tab(current_tab = "overview")
      @current_tab = if current_tab.in? Constants::UserDetails::TAB_LIST.map(&:underscore)
                       current_tab
                     else
                       "overview"
                     end
    end

    def set_banishable_user
      @banishable_user = current_user.super_admin? || current_user.support_admin? ||
        (@user.created_at < 100.days.ago && !@user.comments.exists?(["created_at < ?", 100.days.ago]))
    end

    def set_articles
      return unless @current_tab == "articles"

      @articles = @user.articles
        .published
        .select(:id, :title, :path, :published_at, :created_at)
        .order(published_at: :desc)
        .limit(TAB_RECORDS_LIMIT)
        .load
    end

    def set_comments
      return unless @current_tab == "comments"

      # Adding `interval '0 seconds'` prevents PostgreSQL from scanning
      # `index_comments_on_created_at` backward across 1.6M rows and forces
      # `index_comments_on_user_id` instead.
      @comments = @user.comments
        .select(:id, :user_id, :body_markdown, :created_at)
        .order(Arel.sql("(comments.created_at + interval '0 seconds') DESC"))
        .limit(TAB_RECORDS_LIMIT)
        .load
      @comments.each { |comment| comment.association(:user).target = @user }
    end

    def set_email_messages
      return unless @current_tab == "emails"

      @email_messages = @user.email_messages
        .select(:id, :subject, :sent_at)
        .order(sent_at: :desc)
        .limit(EMAIL_MESSAGES_LIMIT)
        .load
    end

    def set_audit_logs
      return unless @current_tab == "audit_log"

      @audit_log_filter = %w[by_user on_user].include?(params[:filter]) ? params[:filter] : "by_user"
      scope = case @audit_log_filter
              when "on_user"
                AuditLog.on_user(@user)
              else
                AuditLog.where(user: @user)
              end
      @audit_logs = paginate_with_bounded_count(scope.includes(:user).order(created_at: :desc))
    end

    def set_identities
      return unless @current_tab == "identities"

      @identities = @user.identities.sort_by { |id| [id.created_at || Time.zone.at(0), id.id.to_i] }.reverse
    end

    def set_badges
      return unless @current_tab == "badges"

      @badge_achievements = @user.badge_achievements
        .includes(:badge, :rewarder)
        .order(created_at: :desc)
        .limit(TAB_RECORDS_LIMIT)
        .load
    end

    def set_reactions
      return unless @current_tab == "reactions"

      # Adding `interval '0 seconds'` prevents PostgreSQL from scanning
      # `index_reactions_on_created_at` backward across 18.8M rows and timing
      # out for users without recent reactions, forcing the `user_id` index.
      @reactions = paginate_with_bounded_count(
        @user.reactions
          .select(:id, :category, :reactable_type, :reactable_id, :status, :created_at)
          .order(Arel.sql("(reactions.created_at + interval '0 seconds') DESC")),
      )
      preload_reaction_tab_reactables(@reactions.to_a)
    end

    def preload_reaction_tab_reactables(reactions)
      reactions.group_by(&:reactable_type).each do |reactable_type, typed_reactions|
        next if reactable_type.blank?

        scope = reaction_tab_reactable_scope(reactable_type)
        ActiveRecord::Associations::Preloader.new(records: typed_reactions, associations: :reactable, scope: scope).call
        next unless reactable_type == "Comment"

        comments = typed_reactions.filter_map(&:reactable)
        next if comments.empty?

        ActiveRecord::Associations::Preloader.new(
          records: comments, associations: :user, scope: User.select(:id, :username),
        ).call
      end
    end

    def reaction_tab_reactable_scope(reactable_type)
      case reactable_type
      when "Article" then Article.select(:id, :title, :path)
      when "Comment" then Comment.select(:id, :user_id, :body_markdown)
      when "User" then User.select(:id, :name, :username)
      end
    end

    def set_agent_sessions
      return unless @current_tab == "agent_sessions"

      @agent_sessions = paginate_with_bounded_count(@user.agent_sessions.order(created_at: :desc))
    end

    def set_collections
      return unless @current_tab == "collections"

      @collections = paginate_with_bounded_count(@user.collections.order(created_at: :desc))
      @collections.each { |collection| collection.association(:user).target = @user }
      ids = @collections.map(&:id)
      @collection_articles_counts = ids.empty? ? {} : Article.where(collection_id: ids).group(:collection_id).count
    end

    def set_follows
      return unless @current_tab == "follows"

      @follows_filter = %w[followers following].include?(params[:filter]) ? params[:filter] : "followers"
      if @follows_filter == "following"
        # Adding `interval '0 seconds'` prevents PostgreSQL from scanning
        # `index_follows_on_created_at` across 81.8M rows, forcing `fk_follows`.
        scope = Follow.where(follower: @user, followable_type: "User")
          .select(*FOLLOW_TAB_COLUMNS)
          .order(Arel.sql("(follows.created_at + interval '0 seconds') DESC"))
        @follows = paginate_with_bounded_count(scope)
        preload_follow_tab_users(@follows.to_a, :followable)
      else
        base_scope = Follow.where(followable: @user)
        page_scope = followers_page_relation(base_scope, page: current_tab_page, per: TAB_PER_PAGE)
        @follows = paginate_with_bounded_count(page_scope, count_scope: base_scope)
        preload_follow_tab_users(@follows.to_a, :follower)
      end
    end

    def current_tab_page
      raw_page = params[:page]
      parsed_page = raw_page.is_a?(String) || raw_page.is_a?(Integer) ? raw_page.to_i : 1
      parsed_page.clamp(1, MAX_TAB_PAGE)
    end

    # Combines `blocked = FALSE` and `blocked = TRUE` subqueries so each branch uses
    # `index_follows_on_followable_blocked_and_created_at` in reverse `created_at`
    # order instead of scanning `index_follows_on_created_at` across 81.8M rows.
    def followers_page_relation(base_scope, page:, per:)
      branch_limit = page * per
      unblocked = base_scope.where(blocked: false).select(*FOLLOW_TAB_COLUMNS)
        .order(created_at: :desc).limit(branch_limit)
      blocked = base_scope.where(blocked: true).select(*FOLLOW_TAB_COLUMNS)
        .order(created_at: :desc).limit(branch_limit)

      Follow.from("((#{unblocked.to_sql}) UNION ALL (#{blocked.to_sql})) AS follows")
        .order(created_at: :desc)
    end

    def preload_follow_tab_users(follows, association)
      return if follows.empty?

      follows.group_by(&:"#{association}_type").each do |record_type, typed_follows|
        next if record_type.blank?

        scope = record_type == "User" ? User.select(*TAB_USER_COLUMNS) : nil
        ActiveRecord::Associations::Preloader.new(records: typed_follows, associations: association, scope: scope).call
      end
    end

    def set_blocks
      return unless @current_tab == "blocks"

      @blocks_filter = %w[blocked_by blocking].include?(params[:filter]) ? params[:filter] : "blocking"
      scope, association = case @blocks_filter
                           when "blocked_by"
                             [@user.blocked_blocks, :blocker]
                           else
                             [@user.blocker_blocks, :blocked]
                           end
      @blocks = paginate_with_bounded_count(scope.select(*BLOCK_TAB_COLUMNS).order(created_at: :desc))
      return if @blocks.empty?

      ActiveRecord::Associations::Preloader.new(
        records: @blocks.to_a,
        associations: association,
        scope: User.select(*TAB_USER_COLUMNS),
      ).call
    end

    def paginate_with_bounded_count(scope, per: TAB_PER_PAGE, max_count: MAX_TAB_PAGINATED_RECORDS, count_scope: scope)
      records = scope.page(current_tab_page).per(per).load
      records.instance_variable_set(:@total_count, bounded_total_count(count_scope, records, max_count))
      records
    end

    def bounded_total_count(scope, records, max_count)
      if (records.current_page == 1 && records.empty?) || (records.any? && records.length < records.limit_value)
        return ((records.current_page - 1) * records.limit_value) + records.length
      end

      count_scope = scope.except(:select, :order, :includes, :preload)
      current_end = records.current_page * records.limit_value
      max_records = MAX_TAB_PAGE * records.limit_value
      if records.any? && (current_end >= max_count || records.current_page >= MAX_TAB_PAGE)
        has_next_page = records.current_page < MAX_TAB_PAGE && count_scope.offset(current_end).exists?
        current_end + (has_next_page ? 1 : 0)
      else
        count_scope.limit([max_count + 1, max_records].min).count
      end
    end

    def set_unpublish_all_log
      # in theory, there could be multiple "unpublish all" actions
      # but let's query and display the last one for now, that should be enough for most cases
      @unpublish_all_data = if @current_tab == "unpublish_logs"
                              AuditLog::UnpublishAllsQuery.call(@user.id)
                            else
                              # only find if the data exists for most tabs
                              AuditLog::UnpublishAllsQuery.new(@user.id).exists?
                            end
    end
  end
end
