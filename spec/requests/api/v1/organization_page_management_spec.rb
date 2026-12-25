require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "PATCH /api/organizations/:id/page_management" do
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:user, refind: true) do
    create(:user, :single_resource_admin, :without_profile, resource: OrganizationPageManagement, profile_image: nil)
  end
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json", "api-key" => api_secret.secret } }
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

  it "allows clearing nullable summary, tag_line, and url on an unverified organization" do
    organization.update!(summary: "Old", tag_line: "Old tag", url: "https://example.com")
    patch path, params: { summary: nil, tag_line: nil, url: nil }, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(organization.reload).to have_attributes(summary: nil, tag_line: nil, url: nil)
  end

  it "returns 422 on branding model validation failures without changing org_readme or auditing" do
    expect do
      patch path, params: { org_readme: true, tag_line: "a" * 61, url: "ftp://example.com" },
                  headers: headers, as: :json
    end.not_to change(AuditLog, :count)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(FeatureFlag.enabled?(:org_readme, actor)).to be(false)
  end

  context "when the organization is verified" do
    let_it_be(:organization, refind: true) do
      create(:organization, verified: true, verified_at: Time.current, url: "https://example.org")
    end

    before do
      SubPermissions.update_grant(user: user, resource_type: "OrganizationPageManagement",
                                  sub_permissions: SubPermissions.build(allow: ["update_branding"]))
    end

    it "allows same-host url updates while preserving verification" do
      patch path, params: { url: "https://www.example.org/docs", summary: "Updated" }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(organization.reload).to have_attributes(url: "https://www.example.org/docs", verified: true)
    end

    it "rejects host changes and url clearing for non-super-admins without mutating state" do
      SubPermissions.update_grant(user: user, resource_type: "OrganizationPageManagement",
                                  sub_permissions: SubPermissions.build(allow: %w[enable_readme update_branding]))
      [nil, "", "https://other.example"].each do |new_url|
        expect do
          patch path, params: { org_readme: true, url: new_url }, headers: headers, as: :json
        end.not_to change(AuditLog, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end
      expect(organization.reload).to have_attributes(url: "https://example.org", verified: true)
      expect(FeatureFlag.enabled?(:org_readme, actor)).to be(false)
    end

    it "rejects setting a new url on a verified organization with a blank url for non-super-admins" do
      organization.update_columns(url: nil)
      expect do
        patch path, params: { url: "https://other.example" }, headers: headers, as: :json
      end.not_to change(AuditLog, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(organization.reload).to have_attributes(url: nil, verified: true)
    end

    it "allows super admins to change host, resets verification, and logs verification_reset" do
      user.add_role(:super_admin)
      expect do
        patch path, params: { url: "https://other.example" }, headers: headers, as: :json
      end.to change(AuditLog, :count).by(1)
      expect(response).to have_http_status(:ok)
      expect(organization.reload).to have_attributes(url: "https://other.example", verified: false, baseline_score: 0)
      expect(AuditLog.last.data).to include("fields" => ["url"], "verification_reset" => true)
    end
  end
end
