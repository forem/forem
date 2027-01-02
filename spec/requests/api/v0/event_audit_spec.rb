require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Event API audit logs" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: admin) }
  let_it_be(:event, refind: true) { create(:event) }

  ["application/json", "application/vnd.forem.api-v1+json"].each do |accept|
    context "with #{accept}" do
      let(:headers) { { "Accept" => accept, "api-key" => api_secret.secret } }
      let(:event_params) { attributes_for(:event, title: "Community challenge") }

      before { Audit::Subscribe.listen :admin_api }
      after { Audit::Subscribe.forget :admin_api }

      it "logs create, update, and destroy without content or credentials", :aggregate_failures do
        post api_events_path, params: { event: event_params }, headers: headers

        expect(response).to have_http_status(:created)
        expect_audit("api_event_create", response.parsed_body["id"])

        patch api_event_path(event.id), params: { event: { title: "Updated challenge" } }, headers: headers

        expect(response).to have_http_status(:ok)
        expect_audit("api_event_update", event.id)

        delete api_event_path(event.id), headers: headers

        expect(response).to have_http_status(:no_content)
        expect(Event.exists?(event.id)).to be(false)
        expect_audit("api_event_destroy", event.id)
      end

      def expect_audit(action, id)
        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.user_id).to eq(admin.id)
        expect(log.slug).to eq(action)
        expect(log.data).to eq("action" => action, "event_id" => id)
      end
    end
  end

  # V0 and V1 share Api::EventsController; cover all non-logging failure paths once on V1.
  it "does not log invalid, aborted, or unauthorized mutations", :aggregate_failures do
    Audit::Subscribe.listen :admin_api
    headers = { "Accept" => "application/vnd.forem.api-v1+json", "api-key" => api_secret.secret }

    post api_events_path, params: { event: attributes_for(:event, title: "") }, headers: headers
    expect(response).to have_http_status(:unprocessable_entity)

    patch api_event_path(event.id), params: { event: { title: "" } }, headers: headers
    expect(response).to have_http_status(:unprocessable_entity)

    allow(Event).to receive(:find).with(event.id.to_s).and_return(event)
    allow(event).to receive(:destroy).and_return(false)
    delete api_event_path(event.id), headers: headers

    admin.remove_role(:admin)
    delete api_event_path(event.id), headers: headers
    expect(response).to have_http_status(:unauthorized)

    expect(AuditLog.where(category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)).not_to exist
  ensure
    Audit::Subscribe.forget :admin_api
  end
end
