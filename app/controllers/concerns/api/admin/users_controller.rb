module Api
  module Admin
    module UsersController
      extend ActiveSupport::Concern

      DEFAULT_PER_PAGE = 25
      MAX_PER_PAGE = 100
      USER_RENDER_COLUMNS = %i[
        id username name email registered_at articles_count comments_count reactions_count
      ].freeze
      IDENTITY_RENDER_COLUMNS = %i[id user_id provider uid created_at].freeze
      PROFILE_RENDER_COLUMNS = %i[id user_id summary location website_url].freeze
      TOTAL_USERS_COUNT_CACHE_KEY = "api/v1/admin/users/total_count".freeze
      TOTAL_USERS_COUNT_CACHE_EXPIRY = 5.minutes
      TOTAL_USERS_COUNT_RACE_CONDITION_TTL = 30.seconds
      USER_UPDATE_FIELDS = %i[name username].freeze
      PROFILE_UPDATE_FIELDS = %i[summary location website_url].freeze
      ALLOWED_STATUSES = [
        "Good standing", "Suspended", "Spam", "Warned",
        "Comment Suspended", "Trusted", "Limited"
      ].freeze
      # Email notification columns writable through this endpoint. These are
      # the user-consent settings an external system of record may push back
      # onto the account. Mobile and in-app columns are excluded, as are the
      # moderator newsletters (Users::NotificationSetting::ROLE_DRIVEN_NEWSLETTER_SETTINGS),
      # which are driven by role changes rather than by the user's own choice —
      # Core still receives their state via EMAIL_CONSENT_EVENTS, one-way.
      ALLOWED_NOTIFICATION_SETTINGS = Users::NotificationSetting::CORE_SYNCED_EMAIL_SETTINGS

      def index
        users = filtered_users
        page = positive_integer(params[:page], default: 1)
        per_page = [positive_integer(params[:per_page], default: DEFAULT_PER_PAGE), MAX_PER_PAGE].min
        offset = (page - 1) * per_page

        relation = users.select(*USER_RENDER_COLUMNS)
        relation = relation.order(created_at: :desc) unless unique_user_filter?
        @users = relation.offset(offset).limit(per_page).load
        preload_user_render_associations(@users)
        @page = page
        @per_page = per_page
        @total = compute_index_total(users, offset: offset, per_page: per_page)
      end

      def show
        @user_record = User.select(*USER_RENDER_COLUMNS).find(params[:id])
        preload_user_render_associations([@user_record])
      end

      def update
        @user_record = User.find(params[:id])
        before_user = @user_record.slice(*USER_UPDATE_FIELDS)
        before_profile = (@user_record.profile || @user_record.build_profile).slice(*PROFILE_UPDATE_FIELDS)

        user_attrs    = params.permit(*USER_UPDATE_FIELDS).to_h.symbolize_keys
        profile_attrs = params.permit(*PROFILE_UPDATE_FIELDS).to_h.symbolize_keys

        result = Users::Update.call(@user_record, user: user_attrs, profile: profile_attrs)
        unless result.success?
          apply_profile_errors!(@user_record)
          raise ActiveRecord::RecordInvalid, @user_record
        end

        after_user = @user_record.reload.slice(*USER_UPDATE_FIELDS)
        preload_user_render_associations([@user_record])
        after_profile = (@user_record.profile || Profile.new).slice(*PROFILE_UPDATE_FIELDS)
        changed = diff_changed(before_user.merge(before_profile), after_user.merge(after_profile))

        audit!(slug: "update_user", data: { "target_user_id" => @user_record.id, "changed" => changed })
      end

      def update_email
        @user_record = User.find(params[:id])
        new_email = params.require(:email).to_s.strip.downcase
        old_email = @user_record.email

        unless URI::MailTo::EMAIL_REGEXP.match?(new_email)
          raise Api::Admin::ApiError.new(:validation_failed, I18n.t("admin_api.errors.email_invalid"), status: 422)
        end
        if User.where.not(id: @user_record.id).exists?(email: new_email)
          raise Api::Admin::ApiError.new(:email_taken, I18n.t("admin_api.errors.email_taken"), status: 409)
        end

        # Mirrors the admin UI's `update_email`: bypasses Devise reconfirmation
        # but explicitly bust the user cache that the after_commit hook would
        # otherwise refresh.
        @user_record.update_columns(email: new_email, unconfirmed_email: nil)
        # ...and the Trackable after_commit, so tell the DEV -> Core sync
        # about the new address explicitly.
        @user_record.track!("user_updated")
        Users::BustCacheWorker.perform_async(@user_record.id)
        audit!(slug: "update_user_email",
               data: { "target_user_id" => @user_record.id, "old_email" => old_email, "new_email" => new_email })
        render json: { id: @user_record.id, email: new_email }
      end

      def update_status
        @user_record = User.preload(:roles).find(params[:id])
        status = params.require(:status)
        unless ALLOWED_STATUSES.include?(status)
          raise Api::Admin::ApiError.new(:invalid_status, I18n.t("admin_api.errors.invalid_status"), status: 422)
        end

        old_status = user_moderation_status(@user_record)
        Moderator::ManageActivityAndRoles.handle_user_roles(
          admin: current_user,
          user: @user_record,
          user_params: { user_status: status, note_for_current_role: params[:note].to_s },
        )

        audit!(slug: "update_user_status",
               data: {
                 "target_user_id" => @user_record.id,
                 "old_status" => old_status,
                 "new_status" => status,
                 "note" => params[:note].to_s
               })
        render json: { id: @user_record.id, status: status }
      end

      # Lets Core push all seven DEV email consents back onto the account's
      # local notification settings, which DEV's own senders key off. Writes
      # through the model so callbacks other than CDP event emission still run.
      def update_notification_settings
        @user_record = User.preload(:notification_setting).find(params[:id])
        # Handle the missing wrapper here rather than via params.require, so
        # the caller gets the admin API error_code instead of a generic
        # ParameterMissing 422.
        wrapper = params[:notification_setting]
        updates = wrapper.respond_to?(:permit) ? wrapper.permit(*ALLOWED_NOTIFICATION_SETTINGS) : {}
        if updates.blank?
          raise Api::Admin::ApiError.new(:invalid_notification_settings,
                                         I18n.t("admin_api.errors.invalid_notification_settings"),
                                         status: 422)
        end

        setting = @user_record.notification_setting
        # This endpoint carries Core's own consent state. Emitting the CDP
        # consent events here would make Core consume its own push as a user
        # change. Model callbacks that aren't CDP emission (Mailchimp sync,
        # base_email_eligible) still run.
        User.skip_trackable_events { setting.update!(updates) }

        audit!(slug: "update_notification_settings",
               data: {
                 "target_user_id" => @user_record.id,
                 "changes" => setting.saved_changes.slice(*ALLOWED_NOTIFICATION_SETTINGS.map(&:to_s))
               })
        render json: { id: @user_record.id,
                       notification_setting: setting.slice(*ALLOWED_NOTIFICATION_SETTINGS) }
      end

      def merge
        @user_record = User.find(params[:id])
        delete_id = params.require(:merge_user_id).to_i

        if delete_id == @user_record.id
          raise Api::Admin::ApiError.new(
            :cannot_merge_user_into_itself,
            I18n.t("admin_api.errors.cannot_merge_user_into_itself"),
            status: 409,
          )
        end

        # Surface a missing target as 404 before invoking the merge service
        # so the broad-StandardError rescue below only applies to mid-merge
        # identity conflicts (which Moderator::MergeUser raises as plain
        # StandardError with i18n messages).
        delete_user = User.find(delete_id)

        begin
          Moderator::MergeUser.call(
            admin: current_user, keep_user: @user_record, delete_user_id: delete_user.id,
          )
        rescue ActiveRecord::RecordNotFound
          raise
        rescue StandardError => e
          raise Api::Admin::ApiError.new(
            :merge_identity_conflict,
            I18n.t("admin_api.errors.merge_identity_conflict", reason: e.message),
            status: 409,
          )
        end

        audit!(slug: "merge_users",
               data: { "keep_user_id" => @user_record.id, "deleted_user_id" => delete_id })
        preload_user_render_associations([@user_record])
      end

      def create
        # NOTE: We can add an inviting user here, e.g. User.invite!(current_user, user_params).
        options = {
          custom_invite_subject: params[:custom_invite_subject],
          custom_invite_message: params[:custom_invite_message],
          custom_invite_footnote: params[:custom_invite_footnote]
        }

        User.invite!(invite_params.merge(registered: false), nil, options)

        head :ok
      end

      private

      def filtered_users
        scope = User.all
        scope = scope.where(email: params[:email]) if params[:email].present?
        scope = scope.where(username: params[:username]) if params[:username].present?
        if params[:identity_provider].present? && params[:identity_uid].present?
          scope = scope.where(
            id: Identity.where(
              provider: params[:identity_provider],
              uid: params[:identity_uid],
            ).select(:user_id),
          )
        end
        scope
      end

      def filtered_user_params?
        params[:email].present? ||
          params[:username].present? ||
          (params[:identity_provider].present? && params[:identity_uid].present?)
      end

      def unique_user_filter?
        scalar_filter_param?(:email) ||
          scalar_filter_param?(:username) ||
          (scalar_filter_param?(:identity_provider) && scalar_filter_param?(:identity_uid))
      end

      def scalar_filter_param?(key)
        params[key].is_a?(String) && params[key].present?
      end

      def compute_index_total(users, offset:, per_page:)
        return @users.size if offset.zero? && (@users.size < per_page || unique_user_filter?)
        return offset + @users.size if @users.any? && @users.size < per_page
        return users.count if filtered_user_params?

        cached_total = cached_total_users_count
        @users.any? ? [cached_total, offset + @users.size].max : cached_total
      end

      def cached_total_users_count
        Rails.cache.fetch(
          TOTAL_USERS_COUNT_CACHE_KEY,
          expires_in: TOTAL_USERS_COUNT_CACHE_EXPIRY,
          race_condition_ttl: TOTAL_USERS_COUNT_RACE_CONDITION_TTL,
        ) { User.count }
      end

      def preload_user_render_associations(users)
        records = users.to_a
        @role_names_by_user_id = {}
        return if records.empty?

        ActiveRecord::Associations::Preloader.new(
          records: records,
          associations: :identities,
          scope: Identity.select(*IDENTITY_RENDER_COLUMNS),
        ).call
        ActiveRecord::Associations::Preloader.new(
          records: records,
          associations: :profile,
          scope: Profile.select(*PROFILE_RENDER_COLUMNS),
        ).call
        @role_names_by_user_id = load_moderation_role_names(records.map(&:id))
      end

      def load_moderation_role_names(user_ids)
        UserRole.joins(:role)
          .where(user_id: user_ids, roles: { name: AdminApiUsersHelper::STATUS_PRIORITY.keys })
          .pluck(:user_id, "roles.name")
          .each_with_object({}) do |(user_id, role_name), map|
            (map[user_id] ||= []) << role_name
          end
      end

      def positive_integer(value, default:)
        n = value.to_i
        n.positive? ? n : default
      end

      # Given that we expect creators to use tools (e.g. their existing SSO,
      # Zapier, etc) to post to this endpoint I wanted to keep the param
      # structure as simple and flat as possible, hence slightly more manual
      # param handling.
      #
      # NOTE: username is required for the validations on User to succeed.
      def invite_params
        {
          email: params.require(:email),
          name: params[:name],
          username: params[:email],
          profile_image: ::Images::ProfileImageGenerator.call
        }.compact_blank
      end

      def apply_profile_errors!(user_record)
        profile_errors = user_record.profile&.errors&.messages || {}
        profile_errors.each { |attr, msgs| msgs.each { |m| user_record.errors.add(attr, m) } }
      end

      def diff_changed(before, after)
        before.each_with_object({}) do |(key, before_val), memo|
          after_val = after[key]
          memo[key.to_s] = [before_val, after_val] if before_val != after_val
        end
      end
    end
  end
end
