require "rails_helper"

RSpec.describe "Organizations Members" do
  let(:organization) { create(:organization) }
  let(:active_user1) { create(:user) }
  let(:active_user2) { create(:user) }
  let(:pending_user) { create(:user) }

  before do
    create(:organization_membership, user: active_user1, organization: organization, type_of_user: "admin")
    create(:organization_membership, user: active_user2, organization: organization, type_of_user: "member")
    create(:organization_membership, user: pending_user, organization: organization, type_of_user: "pending")
  end

  describe "GET /:slug/members" do
    it "returns only active members (excludes pending)" do
      get organization_members_path(slug: organization.slug)
      expect(response).to have_http_status(:success)

      members = assigns(:members)
      expect(members.count).to eq(2)
      expect(members.pluck(:id)).to contain_exactly(active_user1.id, active_user2.id)
      expect(members.pluck(:id)).not_to include(pending_user.id)
    end

    it "returns JSON with only active members and selects only id, name, and username", :aggregate_failures do
      user_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        user_queries << payload[:sql] if payload[:sql].include?('FROM "users"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get organization_members_path(slug: organization.slug), as: :json
      end
      expect(response).to have_http_status(:success)

      json = response.parsed_body
      expect(json.count).to eq(2)
      expect(json).to contain_exactly(
        { "id" => active_user1.id, "name" => active_user1.name, "username" => active_user1.username },
        { "id" => active_user2.id, "name" => active_user2.name, "username" => active_user2.username },
      )
      expect(user_queries).not_to be_empty
      expect(user_queries).to all(
        include('"users"."id"', '"users"."name"', '"users"."username"')
          .and(exclude('"users".*', "encrypted_password")),
      )
    end

    it "returns 404 for non-existent organization slug" do
      get organization_members_path(slug: "non-existent-org")
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 for non-existent organization slug in JSON format" do
      get organization_members_path(slug: "non-existent-org"), as: :json
      expect(response).to have_http_status(:not_found)
    end
  end
end

