require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/api/admin/users" do
  let_it_be(:shared_super_admin, refind: true) do
    RequestStore.clear!
    create(:user, :super_admin, :without_profile, profile_image: nil)
  end
  let_it_be(:shared_admin_api_secret) { create(:api_secret, user: shared_super_admin) }
  let_it_be(:shared_regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:shared_non_admin_api_secret) { create(:api_secret, user: shared_regular_user) }

  def admin_api_headers(user: nil)
    return super if user

    { "api-key" => shared_admin_api_secret.secret, "Accept" => "application/vnd.forem.api-v1+json" }
  end

  def non_admin_api_headers
    { "api-key" => shared_non_admin_api_secret.secret, "Accept" => "application/vnd.forem.api-v1+json" }
  end

  def create(name, *traits, with_profile: false, **options)
    if name == :user
      traits = [:without_profile, *traits] unless with_profile || traits.include?(:without_profile)
      options = { profile_image: nil }.merge(options)
    elsif name == :article
      options = { with_tags: false, with_main_image: false }.merge(options)
    end

    super(name, *traits, **options)
  end

  def capture_sql_queries(&block)
    queries = []
    callback = lambda do |*, payload|
      queries << payload[:sql] unless payload[:cached] || payload[:name] == "SCHEMA"
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    queries
  end

  def expect_trimmed_render_queries(sql_queries)
    identity_query = sql_queries.detect { |sql| sql.include?('FROM "identities"') }
    expect(identity_query).to include('"identities"."provider"')
    expect(identity_query).not_to include('"identities".*', "auth_data_dump", "token", "secret")
    profile_query = sql_queries.detect { |sql| sql.include?('FROM "profiles"') }
    expect(profile_query).to include('"profiles"."summary"')
    expect(profile_query).not_to include('"profiles".*', '"profiles"."data"')
    expect(sql_queries.grep(/SELECT "users_roles"\.\*/)).to be_empty
    expect(sql_queries.grep(/FROM "users_roles" INNER JOIN "roles"/).size).to eq(1)
  end

  describe "POST /api/admin/users" do
    let(:params) { { email: "test@example.com" } }
    let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

    context "when unauthorized" do
      it "rejects requests without a token, with a non-admin token, or with a regular admin token",
         :aggregate_failures do
        expect { post api_admin_users_path, params: params, headers: v1_headers }.not_to change(User, :count)
        expect(response).to have_http_status(:unauthorized)

        caller_user = shared_regular_user
        headers = non_admin_api_headers

        expect { post api_admin_users_path, params: params, headers: headers }.not_to change(User, :count)
        expect(response).to have_http_status(:unauthorized)

        caller_user.add_role(:admin)
        expect { post api_admin_users_path, params: params, headers: headers }.not_to change(User, :count)
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authorized" do
      let!(:headers) { admin_api_headers }

      it "invites an unregistered user with a super-admin token and enqueues custom invitation email",
         :aggregate_failures do
        allow(DeviseMailer).to receive(:invitation_instructions).and_call_original

        expect do
          assert_enqueued_with(job: Devise.mailer.delivery_job) do
            params = { email: "hey#{rand(1000)}@email.co",
                       custom_invite_subject: "Custom Subject!",
                       custom_invite_message: "**Custom message**",
                       custom_invite_footnote: "Custom footnote" }

            post api_admin_users_path, params: params, headers: headers
          end
        end.to change(User, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(User.last.registered).to be false
        expect(DeviseMailer).to have_received(:invitation_instructions) do |_user, _token, args|
          expect(args).to include(
            custom_invite_subject: "Custom Subject!",
            custom_invite_message: "**Custom message**",
          )
        end
        expect(enqueued_jobs.first[:args]).to match(array_including("invitation_instructions"))
      end
    end
  end

  describe "GET /api/admin/users" do
    before { Audit::Subscribe.listen :admin_api }
    after  { Audit::Subscribe.forget :admin_api }

    it "rejects requests without an api key or from non-super-admin callers", :aggregate_failures do
      get "/api/admin/users", headers: { "Accept" => "application/vnd.forem.api-v1+json" }
      expect(response).to have_http_status(:unauthorized)

      get "/api/admin/users", headers: non_admin_api_headers
      expect(response).to have_http_status(:unauthorized)
    end

    context "with existing users" do
      let_it_be(:older, refind: true) do
        create(:user, :without_profile, profile_image: nil, email: "alpha@example.com", username: "alpha_user",
                                        created_at: 2.days.ago)
      end
      let_it_be(:newer, refind: true) do
        create(:user, :without_profile, profile_image: nil, email: "beta@example.com", username: "beta_user",
                                        created_at: 1.day.ago)
      end
      let(:headers) { admin_api_headers }

      it "returns users in DESC order without auditing, paginates/clamps per_page, and filters cleanly",
         :aggregate_failures do
        expect do
          get "/api/admin/users", headers: headers
        end.not_to change(AuditLog, :count)

        expect(response).to have_http_status(:ok)
        ids = response.parsed_body["users"].pluck("id")
        # `admin_api_headers` creates a super_admin caller (created_at = Time.current),
        # so the caller appears first. Newer/older follow it in DESC order.
        newer_index = ids.index(newer.id)
        older_index = ids.index(older.id)
        expect(newer_index).not_to be_nil
        expect(older_index).not_to be_nil
        expect(newer_index).to be < older_index

        get "/api/admin/users", params: { page: 1, per_page: 1 }, headers: headers
        body = response.parsed_body
        expect(body["users"].size).to eq(1)
        expect(body["page"]).to eq(1)
        expect(body["per_page"]).to eq(1)
        expect(body["total"]).to be >= 2

        get "/api/admin/users", params: { per_page: 999 }, headers: headers
        expect(response.parsed_body["per_page"]).to eq(100)

        get "/api/admin/users", params: { email: "alpha@example.com" }, headers: headers
        expect(response.parsed_body["users"].pluck("id")).to eq([older.id])

        get "/api/admin/users", params: { username: "beta_user" }, headers: headers
        expect(response.parsed_body["users"].pluck("id")).to eq([newer.id])

        omniauth_mock_mlh_payload
        create(:identity, user: older, provider: "mlh", uid: "core-12345")

        sql_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql_queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/api/admin/users",
              params: { identity_provider: "mlh", identity_uid: "core-12345" },
              headers: headers
        end

        expect(response.parsed_body["users"].pluck("id")).to eq([older.id])
        expect(response.parsed_body["total"]).to eq(1)
        expect(sql_queries.grep(/SELECT DISTINCT|SELECT COUNT/i)).to be_empty
      end

      it "projects rendered columns, batches moderation roles in one query, and skips COUNT on unique per_page=1",
         :aggregate_failures do
        target = create(:user, :trusted, :suspended, with_profile: true, email: "trimmed@example.com")
        target.profile.update!(summary: "Short bio", location: "Toronto", website_url: "https://example.com")
        omniauth_mock_mlh_payload
        create(:identity, user: target, provider: "mlh", uid: "core-trimmed-1")
        headers

        sql_queries = capture_sql_queries do
          get "/api/admin/users", params: { email: "trimmed@example.com", per_page: 1 }, headers: headers
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["total"]).to eq(1)
        expect(response.parsed_body["users"].first).to include(
          "id" => target.id,
          "status" => "Suspended",
          "profile" => { "summary" => "Short bio", "location" => "Toronto", "website_url" => "https://example.com" },
        )
        user_query = sql_queries.detect { |sql| sql.include?('WHERE "users"."email"') }
        expect(user_query).to include('"users"."username"')
        expect(user_query).not_to include('"users".*', "encrypted_password", "ORDER BY")
        expect_trimmed_render_queries(sql_queries)
        expect(sql_queries.grep(/SELECT COUNT/i)).to be_empty
      end

      it "caches unfiltered totals, preserves auth/array-filter counts, and avoids under-reporting or extra COUNTs",
         :aggregate_failures do
        cache_store = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(cache_store)
        headers
        non_admin_headers = non_admin_api_headers
        total_users = User.count

        first_queries = capture_sql_queries do
          get "/api/admin/users", params: { page: 1, per_page: 1 }, headers: headers
        end
        expect(response.parsed_body["total"]).to eq(total_users)
        expect(first_queries.grep(/COUNT\(\*\)/).size).to eq(1)

        cached_queries = capture_sql_queries do
          get "/api/admin/users", params: { page: 2, per_page: 1 }, headers: headers
        end
        expect(response.parsed_body["total"]).to eq(total_users)
        expect(cached_queries.grep(/COUNT\(\*\)/)).to be_empty

        get "/api/admin/users", params: { page: 2, per_page: 1 }, headers: non_admin_headers
        expect(response).to have_http_status(:unauthorized)

        array_queries = capture_sql_queries do
          get "/api/admin/users", params: { email: [older.email, newer.email], per_page: 1 }, headers: headers
        end
        expect(response.parsed_body["users"].pluck("id")).to eq([newer.id])
        expect(response.parsed_body["total"]).to eq(2)
        array_user_query = array_queries.detect do |sql|
          sql.include?('"users"."username"') && sql.include?('WHERE "users"."email"')
        end
        expect(array_user_query).to include("ORDER BY")
        expect(cache_store.read(Api::Admin::UsersController::TOTAL_USERS_COUNT_CACHE_KEY)).to eq(total_users)

        create(:user)
        get "/api/admin/users", params: { page: total_users + 1, per_page: 1 }, headers: headers
        expect(response.parsed_body["total"]).to eq(total_users + 1)
        get "/api/admin/users", params: { page: total_users + 2, per_page: 1 }, headers: headers
        expect(response.parsed_body["total"]).to eq(total_users)

        cache_store.clear
        partial_queries = capture_sql_queries do
          get "/api/admin/users", params: { page: 2, per_page: total_users }, headers: headers
        end
        expect(response.parsed_body["total"]).to eq(total_users + 1)
        expect(partial_queries.grep(/COUNT\(\*\)/)).to be_empty
      end
    end
  end

  describe "GET /api/admin/users/:id" do
    let(:user) { create(:user) }

    it "returns the user payload without auditing and returns 404 for missing users", :aggregate_failures do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      create(:identity, user: user, provider: "mlh", uid: "core-99")
      headers = admin_api_headers

      expect do
        get "/api/admin/users/#{user.id}", headers: headers
      end.not_to change(AuditLog, :count)

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["id"]).to eq(user.id)
      expect(body["username"]).to eq(user.username)
      expect(body["identities"].pluck("uid")).to include("core-99")

      get "/api/admin/users/999999", headers: headers
      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body["error_code"]).to eq("not_found")
    end

    it "projects rendered columns and loads moderation status in a single query", :aggregate_failures do
      target = create(:user, :trusted, with_profile: true)
      target.profile.update!(summary: "Show bio", location: "NYC", website_url: "https://example.org")
      omniauth_mock_mlh_payload
      create(:identity, user: target, provider: "mlh", uid: "core-show-1")
      headers = admin_api_headers

      sql_queries = capture_sql_queries { get "/api/admin/users/#{target.id}", headers: headers }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => target.id, "status" => "Trusted")
      user_query = sql_queries.grep(/FROM "users"/).last
      expect(user_query).to include('"users"."username"')
      expect(user_query).not_to include('"users".*', "encrypted_password")
      expect_trimmed_render_queries(sql_queries)
    end
  end

  describe "PATCH /api/admin/users/:id" do
    before { Audit::Subscribe.listen :admin_api }
    after  { Audit::Subscribe.forget :admin_api }

    let!(:target) { create(:user, name: "Old Name", username: "old_username") }

    it "updates user and profile fields, ignores unsupported fields, logs an audit entry, and validates",
       :aggregate_failures do
      headers = admin_api_headers

      expect do
        patch "/api/admin/users/#{target.id}",
              params: {
                name: "New Name",
                username: "new_username",
                summary: "New summary",
                location: "Brooklyn",
                website_url: "https://example.com",
                reputation_modifier: 99
              },
              headers: headers
      end.to change(AuditLog, :count).by(1)

      expect(response).to have_http_status(:ok)
      target.reload
      expect(target.name).to eq("New Name")
      expect(target.username).to eq("new_username")
      expect(target.reputation_modifier).not_to eq(99)

      profile = target.profile
      expect(profile.summary).to eq("New summary")
      expect(profile.location).to eq("Brooklyn")
      expect(profile.website_url).to eq("https://example.com")

      audit = AuditLog.last
      expect(audit.slug).to eq("update_user")
      expect(audit.data["target_user_id"]).to eq(target.id)
      expect(audit.data["changed"]).to include("name", "username", "summary", "location", "website_url")

      patch "/api/admin/users/#{target.id}",
            params: { username: shared_regular_user.username },
            headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      body = response.parsed_body
      expect(body["error_code"]).to eq("validation_failed")
      expect(body["errors"]).to have_key("username")
    end
  end

  describe "PUT /api/admin/users/:id/email" do
    before { Audit::Subscribe.listen :admin_api }
    after  { Audit::Subscribe.forget :admin_api }

    let_it_be(:target, refind: true) do
      create(:user, :without_profile, profile_image: nil, email: "old@example.com")
    end

    # update_columns bypasses the Trackable after_commit, so the endpoint
    # must emit explicitly or Core never learns the new address.
    it "emits user_updated to the DEV -> Core sync" do
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
      Settings::General.customerio_cdp_enabled = true
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[target])

      with_trackable_events do
        put "/api/admin/users/#{target.id}/email",
            params: { email: "new@example.com" },
            headers: admin_api_headers
      end

      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", [target.id], hash_including("email" => "new@example.com"), anything)
    ensure
      FeatureFlag.remove(:dev_core_user_sync)
    end

    it "updates and normalizes email without confirmation, busts cache, audits, and rejects invalid or taken emails",
       :aggregate_failures do
      headers = admin_api_headers
      ActionMailer::Base.deliveries.clear

      put "/api/admin/users/#{target.id}/email",
          params: { email: shared_regular_user.email },
          headers: headers

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("email_taken")

      expect do
        sidekiq_assert_enqueued_with(job: Users::BustCacheWorker, args: [target.id]) do
          put "/api/admin/users/#{target.id}/email",
              params: { email: "  Mixed.Case@Example.COM  " },
              headers: headers
        end
      end.to change(AuditLog, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(target.reload.email).to eq("mixed.case@example.com")
      expect(ActionMailer::Base.deliveries).to be_empty

      audit = AuditLog.last
      expect(audit.slug).to eq("update_user_email")
      expect(audit.data).to include(
        "target_user_id" => target.id,
        "old_email" => "old@example.com",
        "new_email" => "mixed.case@example.com",
      )

      put "/api/admin/users/#{target.id}/email",
          params: { email: "not-an-email" },
          headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("validation_failed")
    end
  end

  describe "PUT /api/admin/users/:id/notification_settings" do
    before { Audit::Subscribe.listen :admin_api }
    after  { Audit::Subscribe.forget :admin_api }

    let_it_be(:target, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let(:headers) { admin_api_headers.merge("Content-Type" => "application/json") }

    it "uses the same Core-synced consent allowlist as the event emitter" do
      expect(Api::Admin::UsersController::ALLOWED_NOTIFICATION_SETTINGS)
        .to equal(Users::NotificationSetting::CORE_SYNCED_EMAIL_SETTINGS)
    end

    def put_settings(body, id: target.id)
      put "/api/admin/users/#{id}/notification_settings",
          params: body.to_json,
          headers: headers
    end

    it "updates allowlisted settings, returns every allowlisted key, and logs audit entries",
       :aggregate_failures do
      target.notification_setting.update!(email_newsletter: true)

      expect do
        put_settings({ notification_setting: { email_newsletter: false } })
      end.to change(AuditLog, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(target.notification_setting.reload.email_newsletter).to be(false)
      expect(response.parsed_body["notification_setting"]["email_newsletter"]).to be(false)
      expect(response.parsed_body["notification_setting"].keys).to match_array(
        Api::Admin::UsersController::ALLOWED_NOTIFICATION_SETTINGS.map(&:to_s),
      )

      audit = AuditLog.last
      expect(audit.slug).to eq("update_notification_settings")
      expect(audit.data["target_user_id"]).to eq(target.id)
      expect(audit.data["changes"]).to eq("email_newsletter" => [true, false])

      put_settings({ notification_setting: { email_newsletter: true, email_digest_periodic: true } })
      expect(target.notification_setting.reload.email_newsletter).to be(true)

      expect do
        put_settings({ notification_setting: { email_digest_periodic: false } })
      end.to change(AuditLog, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(target.notification_setting.reload.email_digest_periodic).to be(false)
      expect(AuditLog.last.data["changes"]).to eq("email_digest_periodic" => [true, false])

      target.notification_setting.update!(email_newsletter: true, email_digest_periodic: true)
      put_settings({ notification_setting: { email_newsletter: false,
                                             email_digest_periodic: false } })
      setting = target.notification_setting.reload
      expect(setting.email_newsletter).to be(false)
      expect(setting.email_digest_periodic).to be(false)
    end

    # Core pushes ITS OWN consent state through this endpoint; if the write
    # emitted the CDP newsletter/digest events, Core would consume its own
    # push as a user consent change (destroying the layered
    # global-unsubscribe / list-preference distinction).
    it "does not emit CDP newsletter, digest, or per-notification events for admin-API writes",
       :aggregate_failures do
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
      Settings::General.customerio_cdp_enabled = true
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[target])
      target.notification_setting.update!(email_newsletter: true, email_digest_periodic: true)

      with_trackable_events do
        put_settings({ notification_setting: { email_newsletter: false } })
        put_settings({ notification_setting: { email_digest_periodic: false } })
        put_settings({ notification_setting: { email_comment_notifications: false,
                                               email_badge_notifications: false } })
      end

      setting = target.notification_setting.reload
      expect(setting.email_newsletter).to be(false)
      expect(setting.email_digest_periodic).to be(false)
      expect(setting.email_comment_notifications).to be(false)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
    ensure
      FeatureFlag.remove(:dev_core_user_sync)
    end

    it "rejects missing wrapper or unpermitted settings with 422 and returns 404 for unknown users",
       :aggregate_failures do
      put_settings({ email_newsletter: false })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("invalid_notification_settings")

      put_settings({ notification_setting: { welcome_notifications: false } })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("invalid_notification_settings")

      put_settings({ notification_setting: { mobile_comment_notifications: false } })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(target.notification_setting.reload.mobile_comment_notifications).to be(true)

      put_settings({ notification_setting: { email_newsletter: false } }, id: 999_999)
      expect(response).to have_http_status(:not_found)
    end

    it "coalesces base_email_eligible and updated_at into a single user UPDATE when email_newsletter changes",
       :aggregate_failures do
      target.notification_setting.update!(email_newsletter: false)
      target.update_columns(base_email_eligible: false, updated_at: 1.day.ago)
      headers # warm up super_admin caller before recording queries

      user_updates = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        user_updates << payload[:sql] if payload[:sql]&.start_with?('UPDATE "users"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        put_settings({ notification_setting: { email_newsletter: true } })
      end

      expect(response).to have_http_status(:ok)
      expect(user_updates.size).to eq(1)
      expect(target.reload.base_email_eligible).to be(true)
      expect(target.updated_at).to be > 1.minute.ago
    end
  end

  describe "PUT /api/admin/users/:id/status" do
    before { Audit::Subscribe.listen :admin_api }
    after  { Audit::Subscribe.forget :admin_api }

    let(:target) { create(:user) }
    let(:headers) { admin_api_headers }

    # Per-status role side effects are covered in spec/services/moderator/manage_activity_and_roles_spec.rb.
    it "applies moderation statuses, clears them with Good standing, audits changes, and rejects invalid statuses",
       :aggregate_failures do
      expect(Api::Admin::UsersController::ALLOWED_STATUSES).to eq(
        ["Good standing", "Suspended", "Spam", "Warned", "Comment Suspended", "Trusted", "Limited"],
      )

      expect do
        put "/api/admin/users/#{target.id}/status", params: { status: "Limited", note: "for testing" }, headers: headers
      end.to change(AuditLog, :count).by(1)
      expect(response).to have_http_status(:ok)
      expect(target.reload.limited?).to be true
      expect(AuditLog.last.slug).to eq("update_user_status")
      expect(AuditLog.last.data).to include(
        "target_user_id" => target.id, "old_status" => "Good standing", "new_status" => "Limited",
      )

      put "/api/admin/users/#{target.id}/status",
          params: { status: "Good standing", note: "rehab" },
          headers: headers

      expect(response).to have_http_status(:ok)
      expect(target.reload.limited?).to be false
      expect(AuditLog.last.data).to include("old_status" => "Limited", "new_status" => "Good standing")

      allow(Moderator::ManageActivityAndRoles).to receive(:handle_user_roles)
      ["Suspended", "Spam", "Warned", "Comment Suspended", "Trusted"].each do |status|
        expect do
          put "/api/admin/users/#{target.id}/status", params: { status: status, note: "for testing" }, headers: headers
        end.to change(AuditLog, :count).by(1)
        expect(response).to have_http_status(:ok)
        expect(Moderator::ManageActivityAndRoles).to have_received(:handle_user_roles).with(
          admin: shared_super_admin, user: target,
          user_params: { user_status: status, note_for_current_role: "for testing" }
        )
        expect(AuditLog.last.data).to include("target_user_id" => target.id, "new_status" => status)
      end

      put "/api/admin/users/#{target.id}/status",
          params: { status: "Banishedish" }, headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("invalid_status")

      put "/api/admin/users/#{target.id}/status",
          params: { status: "Admin" }, headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("invalid_status")
    end
  end

  describe "POST /api/admin/users/:id/merge" do
    before { Audit::Subscribe.listen :admin_api }
    after  { Audit::Subscribe.forget :admin_api }

    let_it_be(:keeper, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let(:loser) { create(:user, with_profile: true) }
    let(:headers) { admin_api_headers }

    it "merges loser into keeper, handles backfilled MLH identities, audits the merge, and enqueues loser deletion",
       :aggregate_failures do
      omniauth_mock_providers_payload
      keep_mlh = create(:identity, user: keeper, provider: "mlh", uid: "api-keep-mlh")
      lose_mlh = create(:identity, user: loser, provider: "mlh", uid: "api-lose-mlh")
      lose_github = create(:identity, user: loser, provider: "github", uid: "api-lose-gh")
      article = create(:article, user: loser)
      comment = create(:comment, user: loser, commentable: article)

      expect do
        sidekiq_assert_enqueued_with(job: Users::DeleteWorker, args: [loser.id, true, "merge"]) do
          post "/api/admin/users/#{keeper.id}/merge",
               params: { merge_user_id: loser.id },
               headers: headers
        end
      end.to change(AuditLog, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(keep_mlh.reload.user_id).to eq(keeper.id)
      expect(Identity.exists?(lose_mlh.id)).to be(false)
      expect(lose_github.reload.user_id).to eq(keeper.id)
      expect(article.reload.user_id).to eq(keeper.id)
      expect(comment.reload.user_id).to eq(keeper.id)
      # Users::DeleteWorker execution for merge deletions is covered by
      # spec/services/moderator/merge_user_spec.rb and spec/workers/users/delete_worker_spec.rb.
      expect(loser.reload).to be_access_locked
      audit = AuditLog.last
      expect(audit.slug).to eq("merge_users")
      expect(audit.data).to include("keep_user_id" => keeper.id, "deleted_user_id" => loser.id)
    end

    it "returns 409 on self-merge or identity conflict and 404 when merge_user_id does not exist",
       :aggregate_failures do
      post "/api/admin/users/#{keeper.id}/merge",
           params: { merge_user_id: keeper.id }, headers: headers

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("cannot_merge_user_into_itself")

      post "/api/admin/users/#{keeper.id}/merge",
           params: { merge_user_id: 999_999 }, headers: headers

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body["error_code"]).to eq("not_found")

      omniauth_mock_github_payload if defined?(omniauth_mock_github_payload)
      omniauth_mock_twitter_payload if defined?(omniauth_mock_twitter_payload)
      create(:identity, user: loser, provider: "github", uid: "1")
      create(:identity, user: loser, provider: "twitter", uid: "2")

      post "/api/admin/users/#{keeper.id}/merge",
           params: { merge_user_id: loser.id }, headers: headers

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("merge_identity_conflict")
    end
  end
end
