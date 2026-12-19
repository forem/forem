require "rails_helper"

RSpec.describe "/admin/content_manager/read_only_database" do
  let(:admin) { create(:user, :admin) }
  let(:regular_user) { create(:user) }

  describe "authorization" do
    it "rejects unauthenticated requests with Pundit::NotAuthorizedError", :aggregate_failures do
      expect { get admin_read_only_database_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { post test_connection_admin_read_only_database_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { post reset_pool_admin_read_only_database_path }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "rejects non-admins and unrelated single-resource admins", :aggregate_failures do
      sign_in regular_user
      expect { get admin_read_only_database_path }.to raise_error(Pundit::NotAuthorizedError)

      regular_user.add_role(:single_resource_admin, Article)
      expect { get admin_read_only_database_path }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "when signed in as an admin" do
    before { sign_in admin }

    it "renders the read-only database status page", :aggregate_failures do
      allow(ReadOnlyDatabaseService).to receive_messages(
        available?: false,
        connection_info: nil,
        health_check: { status: "not_configured", message: "Read-only database not configured" },
      )

      get admin_read_only_database_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Read-Only Database Status")
      expect(response.body).to include(test_connection_admin_read_only_database_path)
      expect(response.body).to include(reset_pool_admin_read_only_database_path)
    end

    it "handles test_connection for HTML and JSON", :aggregate_failures do
      allow(ReadOnlyDatabaseService).to receive(:with_connection).and_yield(ActiveRecord::Base.connection)

      post test_connection_admin_read_only_database_path
      expect(response).to redirect_to(admin_read_only_database_path)

      post test_connection_admin_read_only_database_path, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("success" => true)
    end

    it "resets the connection pool and redirects back to status", :aggregate_failures do
      allow(ReadOnlyDatabaseService).to receive(:reset_connection_pool!)

      post reset_pool_admin_read_only_database_path

      expect(ReadOnlyDatabaseService).to have_received(:reset_connection_pool!)
      expect(response).to redirect_to(admin_read_only_database_path)
    end
  end

  describe "removed legacy routes" do
    it "does not route POST /admin/settings/mandatory_settings" do
      expect { post "/admin/settings/mandatory_settings" }.to raise_error(ActionController::RoutingError)
    end
  end
end
