require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup, RSpec/VariableName
RSpec.describe "Organization directory metadata" do
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:id) { create(:organization).id }
  let(:user) { create(:user, :single_resource_admin, resource: OrganizationDirectory) }
  let(:"api-key") { create(:api_secret, user: user).secret }
  let(:directory) { { directory_priority: 1 } }

  path "/api/organizations/{id}/directory" do
    patch "Update organization directory fields" do
      tags "organizations"
      operationId "updateOrganizationDirectory"
      description "Requires a super admin or an OrganizationDirectory grant covering every submitted field."
      consumes "application/json"
      produces "application/json"
      parameter name: :id, in: :path, type: :integer, required: true
      fields = {
        directory_categories: { type: :array, maxItems: 3,
                                items: { type: :string, enum: Organization::DIRECTORY_CATEGORIES } },
        directory_priority: { type: :integer, format: :int32 },
        directory_intro: { type: :string, maxLength: 160, nullable: true },
        directory_featured: {
          type: :boolean, nullable: true,
          description: "True forces Featured, false excludes from Featured, and null uses verified or Showcase status."
        }
      }
      parameter name: :directory, in: :body, required: true,
                schema: { type: :object, additionalProperties: false, minProperties: 1, properties: fields }

      response "200", "Updated directory fields" do
        schema type: :object, required: %w[id slug] + fields.keys.map(&:to_s),
               properties: fields.merge(id: { type: :integer }, slug: { type: :string })
        run_test!
      end

      response "401", "Authentication required" do
        let(:"api-key") { "invalid" }
        run_test!
      end

      response "403", "Field or role denied" do
        let(:user) { create(:user) }
        run_test!
      end

      response "404", "Organization not found" do
        let(:id) { 0 }
        run_test!
      end

      response "422", "Invalid directory metadata" do
        let(:directory) { { directory_categories: ["unknown"] } }
        run_test!
      end
    end
  end
end
# rubocop:enable RSpec/EmptyExampleGroup, RSpec/VariableName
