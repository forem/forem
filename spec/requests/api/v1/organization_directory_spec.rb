require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "PATCH /api/organizations/:id/directory" do
  before_all { RequestStore.clear! }

  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let(:headers) do
    { "Accept" => "application/vnd.forem.api-v1+json", "api-key" => api_secret.secret }
  end
  let(:fields) do
    { "directory_categories" => %w[security], "directory_priority" => 5,
      "directory_featured" => true, "directory_intro" => "Security tools" }
  end

  def update_directory(payload, request_headers = headers)
    patch "/api/organizations/#{organization.id}/directory",
          params: payload.to_json, headers: request_headers.merge("Content-Type" => "application/json")
  end

  it "requires authentication" do
    update_directory(fields, headers.except("api-key"))
    expect(response).to have_http_status(:unauthorized)
  end

  it "denies an ordinary user and an organization admin" do
    update_directory(fields)
    expect(response).to have_http_status(:forbidden)
    create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
    update_directory(fields)
    expect(response).to have_http_status(:forbidden)
  end

  it "allows a super admin" do
    user.add_role(:super_admin)
    update_directory(fields)
    expect(response).to have_http_status(:ok)
  end

  context "with a directory grant" do
    let_it_be(:granted_user, refind: true) do
      create(:user, :single_resource_admin, :without_profile, resource: OrganizationDirectory, profile_image: nil)
    end
    let_it_be(:granted_secret) { create(:api_secret, user: granted_user) }
    let(:user) { granted_user }
    let(:api_secret) { granted_secret }

    before do
      Audit::Subscribe.listen :admin_api
    end

    after { Audit::Subscribe.forget :admin_api }

    it "updates all directory fields and identifies the actor and organization in the audit log" do
      expect { update_directory(fields) }.to change(AuditLog, :count).by(1)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(fields.merge("id" => organization.id, "slug" => organization.slug))
      expect(organization.reload.attributes.slice(*fields.keys)).to eq(fields)
      expect(AuditLog.last).to have_attributes(user_id: user.id, slug: "api_organization_directory_update",
                                               data: include("organization_id" => organization.id))
    end

    it "can un-feature an organization and reset it to automatic" do
      [false, nil].each do |value|
        update_directory(directory_featured: value)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.fetch("directory_featured")).to eq(value)
        expect(organization.reload.directory_featured).to eq(value)
      end
    end

    it "rejects fields outside the directory" do
      original = organization.reload.attributes
      update_directory(fields.merge("slug" => "changed"))
      expect(response).to have_http_status(:forbidden)
      expect(organization.reload.attributes).to eq(original)
    end

    [{ directory_categories: ["unknown"] }, { directory_categories: Organization::DIRECTORY_CATEGORIES.first(4) },
     { directory_intro: "x" * 161 }, { directory_categories: "security" },
     { directory_featured: "false" }, { directory_featured: 0 }].each do |invalid|
      it "rejects #{invalid.inspect}" do
        original = organization.reload.attributes
        expect { update_directory(invalid) }.not_to change(AuditLog, :count)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(organization.reload.attributes).to eq(original)
      end
    end

    context "when restricted to categories and priority" do
      before do
        SubPermissions.update_grant(user: user, resource_type: "OrganizationDirectory",
                                    sub_permissions: SubPermissions.build(allow: %w[update_categories update_priority]))
      end

      it "requires update_featured to un-feature or reset an organization" do
        organization.update!(directory_featured: true)
        [false, nil].each do |value|
          update_directory(directory_featured: value)
          expect(response).to have_http_status(:forbidden)
          expect(organization.reload.directory_featured).to be(true)
        end
      end

      it "persists both allowed fields" do
        allowed = fields.slice("directory_categories", "directory_priority")
        update_directory(allowed)
        expect(response).to have_http_status(:ok)
        expect(organization.reload.attributes.slice(*allowed.keys)).to eq(allowed)
      end

      %w[directory_featured directory_intro].each do |field|
        it "rejects a mixed patch even when #{field} has its stored value" do
          original = organization.reload.attributes
          expect do
            update_directory(field => original[field], "directory_priority" => 8)
          end.not_to change(AuditLog, :count)
          expect(response).to have_http_status(:forbidden)
          expect(organization.reload.attributes).to eq(original)
        end
      end
    end
  end
end
