require "rails_helper"

RSpec.describe "PATCH /api/organizations/:id/page_management" do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, :single_resource_admin, resource: OrganizationPageManagement) }
  let(:headers) do
    { "Accept" => "application/vnd.forem.api-v1+json", "api-key" => create(:api_secret, user: user).secret }
  end
  let(:path) { "/api/organizations/#{organization.id}/page_management" }
  let(:actor) { FeatureFlag::Actor[organization] }

  before { Audit::Subscribe.listen :admin_api }

  after do
    Audit::Subscribe.forget :admin_api
    FeatureFlag.disable(:org_readme, actor)
  end

  it "updates branding and the organization flag and audits the actual changes" do
    fields = { org_readme: true, bg_color_hex: "#123456", header_cta: { text: "Docs", url: "https://example.org" } }
    expect { patch path, params: fields, headers: headers, as: :json }.to change(AuditLog, :count).by(1)
    expect(response).to have_http_status(:ok)
    expect(organization.reload).to have_attributes(bg_color_hex: "#123456",
                                                   header_cta: fields[:header_cta].stringify_keys)
    expect(FeatureFlag.enabled?(:org_readme, actor)).to be(true)
    expect(AuditLog.last).to have_attributes(user_id: user.id, slug: "api_organization_page_management_update",
                                             data: include("organization_id" => organization.id,
                                                           "fields" => match_array(fields.keys.map(&:to_s))))

    patch path, params: fields.merge(org_readme: false), headers: headers, as: :json
    expect(FeatureFlag.enabled?(:org_readme, actor)).to be(false)
    expect(AuditLog.last.data.fetch("fields")).to eq(["org_readme"])
  end

  it "accepts a multipart cover image" do
    patch path, params: { cover_image: fixture_file_upload("800x600.jpg", "image/jpeg") }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(organization.reload.cover_image.url).to be_present
  end

  it "applies a restricted branding grant and rejects mixed requests atomically" do
    SubPermissions.update_grant(user: user, resource_type: "OrganizationPageManagement",
                                sub_permissions: SubPermissions.build(allow: ["update_branding"]))
    patch path, params: { text_color_hex: "#abcdef" }, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect do
      patch path, params: { text_color_hex: "#123456", org_readme: false }, headers: headers, as: :json
    end.not_to change(AuditLog, :count)
    expect(response).to have_http_status(:forbidden)
    expect(organization.reload.text_color_hex).to eq("#abcdef")
  end

  it "changes only the target actor with a restricted README grant" do
    other_actor = FeatureFlag::Actor[create(:organization)]
    SubPermissions.update_grant(user: user, resource_type: "OrganizationPageManagement",
                                sub_permissions: SubPermissions.build(allow: ["enable_readme"]))
    patch path, params: { org_readme: true }, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(FeatureFlag.enabled?(:org_readme, actor)).to be(true)
    expect(FeatureFlag.enabled?(:org_readme, other_actor)).to be(false)
    expect(user.org_admin?(organization)).to be(false)
    expect(user.administrative_access_to?(resource: Organization)).to be(false)
  end

  it "rejects invalid values before changing the flag" do
    expect do
      patch path, params: { org_readme: true, header_cta: { url: 1 } }, headers: headers, as: :json
    end.not_to change(AuditLog, :count)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(FeatureFlag.enabled?(:org_readme, actor)).to be(false)
  end

  it "updates summary, tag_line, and url with update_branding and logs the changed fields" do
    SubPermissions.update_grant(user: user, resource_type: "OrganizationPageManagement",
                                sub_permissions: SubPermissions.build(allow: ["update_branding"]))
    params = { summary: "New org summary", tag_line: "Short tagline", url: "https://example.com" }
    expect { patch path, params: params, headers: headers, as: :json }.to change(AuditLog, :count).by(1)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("summary" => "New org summary", "tag_line" => "Short tagline",
                                            "url" => "https://example.com")
    expect(AuditLog.last.data["fields"]).to match_array(%w[summary tag_line url])
  end
end
