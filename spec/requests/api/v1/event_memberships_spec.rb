require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::EventMemberships" do
  before_all { RequestStore.clear! }

  let_it_be(:published_parent, refind: true) do
    create(:event, published: true, type_of: :conference, title: "Live Summit")
  end
  let_it_be(:draft_parent, refind: true) do
    create(:event, published: false, type_of: :conference, title: "Draft Summit")
  end
  let_it_be(:session_one) { create(:event, published: false, type_of: :live_stream, title: "Session 1") }
  let_it_be(:session_two) { create(:event, published: false, type_of: :live_stream, title: "Session 2") }
  let_it_be(:restricted_secret) do
    user = create(:user, :without_profile, profile_image: nil)
    user.add_role(:single_resource_admin, Event)
    SubPermissions.update_grant(
      user: user,
      resource_type: "Event",
      sub_permissions: SubPermissions.build(allow: []),
    )
    create(:api_secret, user: user)
  end
  let_it_be(:publisher_secret) do
    user = create(:user, :without_profile, profile_image: nil)
    user.add_role(:single_resource_admin, Event)
    SubPermissions.update_grant(
      user: user,
      resource_type: "Event",
      sub_permissions: SubPermissions.build(allow: %w[publish]),
    )
    create(:api_secret, user: user)
  end
  let(:v1_accept) { "application/vnd.forem.api-v1+json" }

  def api_headers_for(secret)
    {
      "Accept" => v1_accept,
      "api-key" => secret.secret,
      "Content-Type" => "application/json"
    }
  end

  before { Audit::Subscribe.listen :admin_api }
  after { Audit::Subscribe.forget :admin_api }

  it "reorders sub-event memberships via PATCH /reorder and logs audit entry", :aggregate_failures do
    m1 = create(:event_membership, parent_event: draft_parent, child_event: session_one, position: 0)
    m2 = create(:event_membership, parent_event: draft_parent, child_event: session_two, position: 1)
    restricted_headers = api_headers_for(restricted_secret)

    patch "/api/events/#{draft_parent.id}/memberships/#{m2.id}/reorder",
          params: { direction: "up" }.to_json,
          headers: restricted_headers

    expect(response).to have_http_status(:ok)
    expect(response.headers["Warning"]).to be_nil
    expect(draft_parent.child_event_memberships.ordered.ids).to eq([m2.id, m1.id])
    expect(AuditLog.last.slug).to eq("api_event_membership_reorder")

    patch "/api/events/#{draft_parent.id}/memberships/#{m2.id}/reorder",
          params: { direction: "sideways" }.to_json,
          headers: restricted_headers
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "blocks mutating memberships on a published parent without publish clause and allows once granted",
     :aggregate_failures do
    existing = create(:event_membership, parent_event: published_parent, child_event: session_one, position: 0)
    restricted_headers = api_headers_for(restricted_secret)

    post "/api/events/#{published_parent.id}/memberships",
         params: { event_membership: { child_event_id: session_two.id } }.to_json,
         headers: restricted_headers
    expect(response).to have_http_status(:forbidden)

    patch "/api/events/#{published_parent.id}/memberships/#{existing.id}",
          params: { event_membership: { role: "Keynote" } }.to_json,
          headers: restricted_headers
    expect(response).to have_http_status(:forbidden)

    patch "/api/events/#{published_parent.id}/memberships/#{existing.id}/reorder",
          params: { direction: "down" }.to_json,
          headers: restricted_headers
    expect(response).to have_http_status(:forbidden)

    delete "/api/events/#{published_parent.id}/memberships/#{existing.id}", headers: restricted_headers
    expect(response).to have_http_status(:forbidden)

    publisher_headers = api_headers_for(publisher_secret)
    post "/api/events/#{published_parent.id}/memberships",
         params: { event_membership: { child_event_id: session_two.id, role: "Panel" } }.to_json,
         headers: publisher_headers
    expect(response).to have_http_status(:created)
  end
end
