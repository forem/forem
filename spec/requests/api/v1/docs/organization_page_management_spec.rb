require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup, RSpec/VariableName
RSpec.describe "Organization page management settings" do
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:user, refind: true) do
    create(:user, :single_resource_admin, :without_profile, resource: OrganizationPageManagement, profile_image: nil)
  end
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:id) { organization.id }
  let(:"api-key") { api_secret.secret }
  let(:settings) { { bg_color_hex: "#123456" } }

  path "/api/organizations/{id}/page_management" do
    patch "Update organization page management fields" do
      tags "organizations"
      operationId "updateOrganizationPageManagement"
      description "Requires a super admin or an OrganizationPageManagement grant covering every submitted field. " \
                  "Branding fields require update_branding."
      consumes "application/json", "multipart/form-data"
      produces "application/json"
      parameter name: :id, in: :path, type: :integer, required: true
      string = { type: :string }
      link = { type: :object, additionalProperties: false, required: %w[text url],
               properties: { text: string, url: string, logo_url: string } }
      fields = {
        org_readme: { type: :boolean,
                      description: "Requires enable_readme. Changes only the organization actor gate." },
        bg_color_hex: { type: :string, nullable: true },
        text_color_hex: { type: :string, nullable: true },
        header_cta: { type: :object, additionalProperties: false,
                      properties: { text: string, url: string, links: { type: :array, items: link } } },
        cover_image: { type: :string, format: :binary, description: "File upload via multipart/form-data only." },
        summary: { type: :string, nullable: true, maxLength: 250 },
        tag_line: { type: :string, nullable: true, maxLength: 60 },
        url: { type: :string, nullable: true, maxLength: 200,
               description: "Website URL. Non-super-admin callers cannot change or clear " \
                            "the domain on a verified organization." }
      }
      parameter name: :settings, in: :body, required: true,
                schema: { type: :object, additionalProperties: false, minProperties: 1, properties: fields }

      response "200", "Updated page management fields" do
        schema type: :object, required: %w[id slug] + fields.keys.map(&:to_s),
               properties: fields.merge(id: { type: :integer }, slug: string,
                                        cover_image: { type: :string, nullable: true })
        run_test!
      end

      response "401", "Authentication required" do
        let(:"api-key") { "invalid" }
        run_test!
      end

      response "403", "Field or role denied" do
        let(:"api-key") { create(:api_secret, user: create(:user, :without_profile, profile_image: nil)).secret }
        run_test!
      end

      response "404", "Organization not found" do
        let(:id) { 0 }
        run_test!
      end

      response "422", "Invalid page management settings" do
        let(:settings) { { org_readme: "yes" } }
        run_test!
      end
    end
  end
end
# rubocop:enable RSpec/EmptyExampleGroup, RSpec/VariableName
