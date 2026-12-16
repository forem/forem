require "rails_helper"

RSpec.describe "Api::V1::EventMemberships" do
  let(:v1_accept) { "application/vnd.forem.api-v1+json" }
  let!(:published_parent) { create(:event, published: true, type_of: :conference, title: "Live Summit") }
  let!(:draft_parent) { create(:event, published: false, type_of: :conference, title: "Draft Summit") }
  let!(:session_one) { create(:event, published: false, type_of: :live_stream, title: "Session 1") }
  let!(:session_two) { create(:event, published: false, type_of: :live_stream, title: "Session 2") }

  def api_headers_for(user)
    {
      "Accept" => v1_accept,
      "api-key" => create(:api_secret, user: user).secret,
      "Content-Type" => "application/json"
    }
  end

  def restricted_event_admin(*clauses)
    create(:user, :without_profile, profile_image: nil).tap do |u|
      u.add_role(:single_resource_admin, Event)
      SubPermissions.update_grant(
        user: u,
        resource_type: "Event",
        sub_permissions: SubPermissions.build(allow: clauses),
      )
    end
  end

  before { Audit::Subscribe.listen :admin_api }
  after { Audit::Subscribe.forget :admin_api }

  it "reorders sub-event memberships via PATCH /reorder and logs audit entry", :aggregate_failures do
    m1 = create(:event_membership, parent_event: draft_parent, child_event: session_one, position: 0)
    m2 = create(:event_membership, parent_event: draft_parent, child_event: session_two, position: 1)
    restricted_headers = api_headers_for(restricted_event_admin)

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
    restricted_headers = api_headers_for(restricted_event_admin)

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

    publisher_headers = api_headers_for(restricted_event_admin("publish"))
    post "/api/events/#{published_parent.id}/memberships",
         params: { event_membership: { child_event_id: session_two.id, role: "Panel" } }.to_json,
         headers: publisher_headers
    expect(response).to have_http_status(:created)
  end
end
