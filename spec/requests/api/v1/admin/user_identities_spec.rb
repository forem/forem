require "rails_helper"

RSpec.describe "Api::V1::Admin::UserIdentities" do
  before do
    Audit::Subscribe.listen :admin_api
    # Identity linking checks Authentication::Providers.enabled?, which reads
    # Settings::Authentication.providers; default test config doesn't enable
    # the providers exercised below.
    allow(Settings::Authentication).to receive(:providers)
      .and_return(Authentication::Providers.available)
    # The identity factory reads OmniAuth.config.mock_auth for its
    # auth_data_dump — set it here so examples don't depend on spec order.
    omniauth_mock_mlh_payload
  end

  after { Audit::Subscribe.forget :admin_api }

  let!(:user) { create(:user) }

  describe "GET /api/admin/users/:user_id/identities" do
    it "returns identities without leaking secrets" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      identity = create(:identity, user: user, provider: "mlh", uid: "core-1",
                                   token: "topsecret", secret: "alsosecret")

      get "/api/admin/users/#{user.id}/identities", headers: admin_api_headers

      expect(response).to have_http_status(:ok)
      payload = response.parsed_body["identities"].first
      expect(payload).to include("id" => identity.id, "provider" => "mlh", "uid" => "core-1")
      expect(payload.keys).not_to include("token", "secret", "auth_data_dump")
    end

    it "returns [] for users without identities" do
      get "/api/admin/users/#{user.id}/identities", headers: admin_api_headers
      expect(response.parsed_body["identities"]).to eq([])
    end

    it "404s for missing user" do
      get "/api/admin/users/999999/identities", headers: admin_api_headers
      expect(response).to have_http_status(:not_found)
    end

    it "401s without api key" do
      get "/api/admin/users/#{user.id}/identities",
          headers: { "Accept" => "application/vnd.forem.api-v1+json" }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "POST /api/admin/users/:user_id/identities" do
    it "creates a new identity (state 1: clean)" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      expect do
        post "/api/admin/users/#{user.id}/identities",
             params: { provider: "mlh", uid: "core-12345" }, headers: admin_api_headers
      end.to change { user.reload.identities.count }.by(1)

      expect(response).to have_http_status(:created)
      body = response.parsed_body
      expect(body).to include("provider" => "mlh", "uid" => "core-12345")
    end

    it "is idempotent for the same (user, provider, uid) (state 2)" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      create(:identity, user: user, provider: "mlh", uid: "core-12345")

      expect do
        post "/api/admin/users/#{user.id}/identities",
             params: { provider: "mlh", uid: "core-12345" }, headers: admin_api_headers
      end.not_to change(Identity, :count)

      expect(response).to have_http_status(:ok)
    end

    it "409s when user has different uid for same provider (state 3)" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      create(:identity, user: user, provider: "mlh", uid: "core-old")

      post "/api/admin/users/#{user.id}/identities",
           params: { provider: "mlh", uid: "core-new" }, headers: admin_api_headers

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("user_already_has_identity_for_provider")
    end

    it "409s when (provider, uid) is already linked elsewhere (state 4)" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      other = create(:user)
      create(:identity, user: other, provider: "mlh", uid: "core-shared")

      post "/api/admin/users/#{user.id}/identities",
           params: { provider: "mlh", uid: "core-shared" }, headers: admin_api_headers

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("identity_uid_taken")
    end

    it "422s on unknown provider" do
      post "/api/admin/users/#{user.id}/identities",
           params: { provider: "doesnotexist", uid: "x" }, headers: admin_api_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("unknown_provider")
    end

    it "sets user.<provider>_username when 'username' param is provided" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      post "/api/admin/users/#{user.id}/identities",
           params: { provider: "mlh", uid: "core-12345", username: "jane_mlh" },
           headers: admin_api_headers

      expect(user.reload.mlh_username).to eq("jane_mlh")
    end

    it "avoids duplicate uniqueness SELECT queries on identities and skips no-op user updates" do
      user.update_column(:mlh_username, "jane_mlh")
      headers = admin_api_headers
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      post "/api/admin/users/#{user.id}/identities",
           params: { provider: "mlh", uid: "core-12345", username: "jane_mlh" },
           headers: headers
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber

      expect(response).to have_http_status(:created)
      identity_selects = queries.select { |sql| sql.include?('FROM "identities"') && sql.start_with?("SELECT") }
      expect(identity_selects.size).to eq(1)
      expect(identity_selects.first).not_to include("auth_data_dump")
      expect(queries.none? { |sql| sql.start_with?('UPDATE "users"') }).to be(true)
    end

    it "audits the link" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      expect do
        post "/api/admin/users/#{user.id}/identities",
             params: { provider: "mlh", uid: "audited" }, headers: admin_api_headers
      end.to change(AuditLog, :count).by(1)

      audit = AuditLog.last
      expect(audit.slug).to eq("link_identity")
      expect(audit.data).to include("provider" => "mlh", "uid" => "audited", "target_user_id" => user.id)
    end
  end

  describe "DELETE /api/admin/users/:user_id/identities/:id" do
    let!(:identity) do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      create(:identity, user: user, provider: "mlh", uid: "core-1")
    end

    before { user.update_column(:mlh_username, "jane_mlh") }

    it "destroys the identity and nulls user.<provider>_username" do
      expect do
        delete "/api/admin/users/#{user.id}/identities/#{identity.id}", headers: admin_api_headers
      end.to change(Identity, :count).by(-1)

      expect(response).to have_http_status(:no_content)
      expect(user.reload.mlh_username).to be_nil
    end

    it "destroys github_repos when unlinking github" do
      omniauth_mock_github_payload if defined?(omniauth_mock_github_payload)
      gh = create(:identity, user: user, provider: "github", uid: "gh-1")
      create(:github_repo, user: user)

      expect do
        delete "/api/admin/users/#{user.id}/identities/#{gh.id}", headers: admin_api_headers
      end.to change(GithubRepo, :count).by(-1)
    end

    it "404s when identity does not belong to user" do
      omniauth_mock_mlh_payload if defined?(omniauth_mock_mlh_payload)
      other = create(:user)
      foreign = create(:identity, user: other, provider: "mlh", uid: "core-2")

      delete "/api/admin/users/#{user.id}/identities/#{foreign.id}", headers: admin_api_headers
      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body["error_code"]).to eq("identity_not_found")
    end

    it "audits the unlink" do
      expect do
        delete "/api/admin/users/#{user.id}/identities/#{identity.id}", headers: admin_api_headers
      end.to change(AuditLog, :count).by(1)
      audit = AuditLog.last
      expect(audit.slug).to eq("unlink_identity")
      expect(audit.data).to include("provider" => "mlh", "uid" => "core-1", "identity_id" => identity.id)
    end

    it "skips user update and validations when provider username is already nil" do
      user.update_column(:mlh_username, nil)
      headers = admin_api_headers
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      delete "/api/admin/users/#{user.id}/identities/#{identity.id}", headers: headers
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber

      expect(response).to have_http_status(:no_content)
      expect(queries.none? { |sql| sql.start_with?('UPDATE "users"') }).to be(true)
    end
  end

  describe "POST /api/admin/users/identities/bulk" do
    def bulk_post(identities, provider: "mlh", headers: admin_api_headers)
      post "/api/admin/users/identities/bulk",
           params: { provider: provider, identities: identities }.to_json,
           headers: headers.merge("Content-Type" => "application/json")
    end

    it "links every entry and returns per-item results" do
      users = create_list(:user, 3)
      entries = users.each_with_index.map { |u, i| { user_id: u.id, uid: (1000 + i).to_s } }

      expect { bulk_post(entries) }.to change(Identity, :count).by(3)

      expect(response).to have_http_status(:ok)
      results = response.parsed_body["results"]
      expect(results.pluck("status")).to all(eq("created"))
      expect(results.pluck("user_id")).to match_array(users.map(&:id))
      expect(users.first.identities.find_by(provider: "mlh").uid).to eq("1000")
    end

    it "executes only the batch preload SELECTs and one batched INSERT without per-row writes" do
      users = create_list(:user, 3)
      entries = users.each_with_index.map { |u, i| { user_id: u.id, uid: (2000 + i).to_s } }
      headers = admin_api_headers
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      bulk_post(entries, headers: headers)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber

      expect(response).to have_http_status(:ok)
      identity_selects = queries.select { |sql| sql.include?('FROM "identities"') && sql.start_with?("SELECT") }
      identity_inserts = queries.select { |sql| sql.start_with?('INSERT INTO "identities"') }
      expect(identity_selects.size).to eq(2)
      expect(identity_selects.first).not_to include("auth_data_dump")
      expect(identity_inserts.size).to eq(1)
    end

    it "reports already_linked for idempotent repeats" do
      create(:identity, user: user, provider: "mlh", uid: "424242")

      expect { bulk_post([{ user_id: user.id, uid: "424242" }]) }.not_to change(Identity, :count)

      expect(response.parsed_body["results"].first["status"]).to eq("already_linked")
    end

    it "reports conflicts per item without failing the rest of the batch" do
      conflicted = create(:user)
      create(:identity, user: conflicted, provider: "mlh", uid: "111")
      taken = create(:user)
      create(:identity, user: create(:user), provider: "mlh", uid: "999")
      fine = create(:user)

      bulk_post([
                  { user_id: conflicted.id, uid: "222" },
                  { user_id: taken.id, uid: "999" },
                  { user_id: fine.id, uid: "333" },
                ])

      expect(response).to have_http_status(:ok)
      results = response.parsed_body["results"].index_by { |r| r["user_id"] }
      expect(results[conflicted.id]["status"]).to eq("conflict")
      expect(results[conflicted.id]["error_code"]).to eq("user_already_has_identity_for_provider")
      expect(results[taken.id]["status"]).to eq("conflict")
      expect(results[taken.id]["error_code"]).to eq("identity_uid_taken")
      expect(results[fine.id]["status"]).to eq("created")
    end

    it "reports non-object entries as invalid without failing the batch" do
      bulk_post(["not-a-hash", { user_id: user.id, uid: "55" }])

      statuses = response.parsed_body["results"].pluck("status")
      expect(statuses).to contain_exactly("invalid", "created")
    end

    it "reports a same-batch duplicate uid as a conflict" do
      first = create(:user)
      second = create(:user)

      bulk_post([{ user_id: first.id, uid: "777" }, { user_id: second.id, uid: "777" }])

      results = response.parsed_body["results"].index_by { |r| r["user_id"] }
      expect(results[first.id]["status"]).to eq("created")
      expect(results[second.id]["status"]).to eq("conflict")
      expect(results[second.id]["error_code"]).to eq("identity_uid_taken")
    end

    it "replays in input order when a concurrent write skips a reservation with dependents" do
      first = create(:user)
      second = create(:user)
      headers = admin_api_headers
      raced = false
      allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, **kwargs, &block|
        if !raced && kwargs[:requires_new]
          raced = true
          create(:identity, user: first, provider: "mlh", uid: "race-other")
        end
        original.call(*args, **kwargs, &block)
      end

      bulk_post([
                  { user_id: first.id, uid: "555" },
                  { user_id: second.id, uid: "555" },
                  { user_id: second.id, uid: "556" },
                ], headers: headers)

      results = response.parsed_body["results"]
      persisted = second.identities.find_by(provider: "mlh")
      expect(results.pluck("status")).to eq(%w[conflict created conflict])
      expect(results.last["error_code"]).to eq("user_already_has_identity_for_provider")
      expect(persisted.uid).to eq("555")
      expect(results[1]["identity_id"]).to eq(persisted.id)
    end

    it "reconsiders a user's alternate uid and retries replay deadlocks when its first reservation fails" do
      other = create(:user)
      headers = admin_api_headers
      raced = false
      allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, **kwargs, &block|
        if !raced && kwargs[:requires_new]
          raced = true
          create(:identity, user: other, provider: "mlh", uid: "555")
        end
        original.call(*args, **kwargs, &block)
      end
      alternate_attempts = 0
      allow(Identity).to receive(:insert_all).and_wrap_original do |original, rows, **kwargs|
        if rows.any? { |row| row[:uid] == "556" } && (alternate_attempts += 1) == 1
          raise ActiveRecord::Deadlocked, "deadlock detected"
        end

        original.call(rows, **kwargs)
      end

      expect do
        bulk_post([{ user_id: user.id, uid: "555" }, { user_id: user.id, uid: "556" }], headers: headers)
      end.to change(AuditLog, :count).by(1)

      results = response.parsed_body["results"]
      expect(results.pluck("status")).to eq(%w[conflict created])
      expect(alternate_attempts).to eq(2)
      expect(user.identities.find_by(provider: "mlh").uid).to eq("556")
    end

    it "refreshes existing identities before retrying after a deleted target user" do
      linked = create(:user)
      linked_identity = create(:identity, user: linked, provider: "mlh", uid: "559")
      deleted_user = create(:user)
      headers = admin_api_headers
      raced = false
      allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, **kwargs, &block|
        if !raced && kwargs[:requires_new]
          raced = true
          linked_identity.delete
          deleted_user.destroy!
        end
        original.call(*args, **kwargs, &block)
      end

      bulk_post([{ user_id: linked.id, uid: "559" }, { user_id: deleted_user.id, uid: "560" },
                 { user_id: user.id, uid: "561" }], headers: headers)

      expect(response.parsed_body["results"].pluck("status")).to eq(%w[created not_found created])
      expect(linked.identities.find_by(provider: "mlh").uid).to eq("559")
    end

    it "reports oversized or NUL-byte uids as invalid without dropping the rest of the batch" do
      bulk_post([
                  { user_id: user.id, uid: "x" * 2_001 },
                  { user_id: create(:user).id, uid: "bad\0uid" },
                  { user_id: create(:user).id, uid: "562" },
                ])

      expect(response.parsed_body["results"].pluck("status")).to eq(%w[invalid invalid created])
    end

    it "recovers from a deleted target user without rolling back unrelated links" do
      deleted_user = create(:user)
      headers = admin_api_headers
      raced = false
      allow(ActiveRecord::Base).to receive(:transaction).and_wrap_original do |original, *args, **kwargs, &block|
        if !raced && kwargs[:requires_new]
          raced = true
          deleted_user.destroy!
        end
        original.call(*args, **kwargs, &block)
      end

      bulk_post([{ user_id: user.id, uid: "557" }, { user_id: deleted_user.id, uid: "558" }], headers: headers)

      results = response.parsed_body["results"]
      expect(results.pluck("status")).to eq(%w[created not_found])
      expect(user.identities.find_by(provider: "mlh").uid).to eq("557")
    end

    it "retries the batched insert on deadlock and audits once" do
      attempts = 0
      allow(Identity).to receive(:insert_all).and_wrap_original do |original, *args, **kwargs|
        raise ActiveRecord::Deadlocked, "deadlock detected" if (attempts += 1) == 1

        original.call(*args, **kwargs)
      end

      expect { bulk_post([{ user_id: user.id, uid: "66" }]) }.to change(AuditLog, :count).by(1)

      expect(attempts).to eq(2)
      expect(response.parsed_body["results"].first["status"]).to eq("created")
    end

    it "reports a same-batch repeat of the same user and uid as already_linked" do
      repeated = create(:user)

      bulk_post([{ user_id: repeated.id, uid: "888" }, { user_id: repeated.id, uid: "888" }])

      expect(response).to have_http_status(:ok)
      results = response.parsed_body["results"]
      persisted = repeated.identities.find_by(provider: "mlh")
      expect(results.pluck("status")).to eq(%w[created already_linked])
      expect(results.first["identity_id"]).to eq(persisted.id)
      expect(results.last["identity_id"]).to eq(persisted.id)
      expect(repeated.identities.where(provider: "mlh").count).to eq(1)
    end

    it "reports a same-batch same user with a different uid as a per-item conflict" do
      repeated = create(:user)

      bulk_post([{ user_id: repeated.id, uid: "888" }, { user_id: repeated.id, uid: "999" }])

      expect(response).to have_http_status(:ok)
      results = response.parsed_body["results"]
      expect(results.pluck("status")).to eq(%w[created conflict])
      expect(results.last["error_code"]).to eq("user_already_has_identity_for_provider")
      expect(repeated.identities.where(provider: "mlh").pluck(:uid)).to eq(["888"])
    end

    it "reports not_found and invalid entries without failing the batch" do
      bulk_post([{ user_id: 999_999, uid: "1" }, { user_id: user.id, uid: "" }])

      statuses = response.parsed_body["results"].pluck("status")
      expect(statuses).to contain_exactly("not_found", "invalid")
    end

    it "rejects unknown providers" do
      bulk_post([{ user_id: user.id, uid: "1" }], provider: "carrier_pigeon")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("unknown_provider")
    end

    it "rejects an empty identities array" do
      bulk_post([])

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("invalid_identities")
    end

    it "rejects batches over the cap" do
      entries = Array.new(1001) { |i| { user_id: i + 1, uid: i.to_s } }

      bulk_post(entries)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_code"]).to eq("invalid_identities")
    end

    it "logs one audit entry for the batch" do
      expect do
        bulk_post([{ user_id: user.id, uid: "77" }])
      end.to change(AuditLog, :count).by(1)

      audit = AuditLog.last
      expect(audit.slug).to eq("bulk_link_identities")
      expect(audit.data["count"]).to eq(1)
    end

    it "requires an admin api key" do
      post "/api/admin/users/identities/bulk",
           params: { provider: "mlh", identities: [{ user_id: user.id, uid: "1" }] }.to_json,
           headers: { "Content-Type" => "application/json",
                      "Accept" => "application/vnd.forem.api-v1+json" }

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
