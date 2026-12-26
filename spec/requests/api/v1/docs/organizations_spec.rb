require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName

RSpec.describe "Api::V1::Docs::Organizations" do
  before_all { RequestStore.clear! }

  let_it_be(:shared_organization, refind: true) { create(:organization) }
  let_it_be(:member_users) { create_list(:user, 2, profile_image: nil) }
  let_it_be(:shared_memberships) do
    member_users.map { |member| create(:organization_membership, user: member, organization: shared_organization) }
  end
  let_it_be(:shared_article) do
    create(:article, user: member_users.first, organization: shared_organization, with_main_image: false)
  end
  let_it_be(:shared_super_api_secret) do
    create(:api_secret, user: create(:user, :super_admin, :without_profile, profile_image: nil))
  end
  let_it_be(:shared_admin_api_secret) do
    create(:api_secret, user: create(:user, :admin, :without_profile, profile_image: nil))
  end
  let_it_be(:shared_member_api_secret) { create(:api_secret, user: member_users.first) }

  let(:Accept) { "application/vnd.forem.api-v1+json" }

  describe "GET /api/organizations/{username}" do
    let(:organization) { shared_organization }

    path "/api/organizations/{username}" do
      get "An organization (by username)" do
        tags "organizations"
        security []
        description "Retrieve public profile information for a single organization by its username.

### Integration Tip:
- Bypasses authentication.
- Returns details like Tech Stack, Tagline, Story, website URLs, and joined date."
        operationId "getOrganization"
        produces "application/json"
        parameter name: :username, in: :path, type: :string, required: true,
                  description: "The unique slugified username of the organization (e.g. `github`)."

        response "200", "An Organization" do
          let(:username) { organization.username }
          schema  type: :object,
                  items: { "$ref": "#/components/schemas/Organization" }
          add_examples
          run_test!
        end

        response "404", "Not Found" do
          let(:username) { "non-existent-username" }
          add_examples
          run_test!
        end
      end
    end

    path "/api/organizations/{organization_id_or_username}/users" do
      let(:memberships) { shared_memberships }

      get "Organization's users" do
        tags "organizations", "users"
        security []
        description "Retrieve a list of public user profiles associated with the organization.

### Path Parameter Options:
- **organization_id_or_username**: Supports either the organization's unique numerical ID OR its string username (slug).
- Ideal for displaying team member directory lists on organization/brand pages."
        operationId "getOrgUsers"
        produces "application/json"
        parameter name: :organization_id_or_username, in: :path, type: :string, required: true,
                  description: "The organization's numerical ID or string username."
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "200", "An Organization's users (with username)" do
          let(:organization_id_or_username) { organization.username }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/User" }
          add_examples
          run_test! do |response|
            expect(response.parsed_body.pluck("id")).to match_array(memberships.map(&:user_id))
          end
        end

        response "200", "An Organization's users (with ID)" do
          let(:organization_id_or_username) { organization.id }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/User" }
          add_examples
          run_test! do |response|
            expect(response.parsed_body.pluck("id")).to match_array(memberships.map(&:user_id))
          end
        end

        response "404", "Not Found" do
          let(:organization_id_or_username) { "non-existent-id-or-username" }
          add_examples
          run_test!
        end
      end
    end

    path "/api/organizations/{organization_id_or_username}/listings" do
      get "Organization's listings" do
        tags "organizations", "listings"
        security []
        description "This endpoint has been retired and always returns an empty array for an existing organization.

### Path Parameter Options:
- **organization_id_or_username**: Supports either the organization's numerical ID or its string username (slug)."
        operationId "getOrgListings"
        produces "application/json"
        parameter name: :organization_id_or_username, in: :path, type: :string, required: true,
                  description: "The organization's numerical ID or string username."

        response "200", "An Organization's listings (with username)" do
          let(:organization_id_or_username) { organization.username }
          schema  type: :array,
                  items: { type: :object }
          add_examples
          run_test! do |response|
            expect(response.parsed_body).to eq([])
          end
        end

        response "200", "An Organization's listings (with ID)" do
          let(:organization_id_or_username) { organization.id }
          schema  type: :array,
                  items: { type: :object }
          add_examples
          run_test! do |response|
            expect(response.parsed_body).to eq([])
          end
        end

        response "404", "Not Found" do
          let(:organization_id_or_username) { "non-existent-id-or-username" }
          add_examples
          run_test!
        end
      end
    end

    path "/api/organizations/{organization_id_or_username}/articles" do
      let(:article) { shared_article }

      get "Organization's Articles" do
        tags "organizations", "articles"
        security []
        description "Retrieve a list of articles published by the organization.

### Path Parameter Options:
- **organization_id_or_username**: Supports either the organization's unique numerical ID OR its string username (slug).
- Returns articles in reverse chronological publication order.
- Ideal for populating an organization's custom blog feed or publication listing."
        operationId "getOrgArticles"
        produces "application/json"
        parameter name: :organization_id_or_username, in: :path, type: :string, required: true,
                  description: "The organization's numerical ID or string username."
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "200", "An Organization's Articles (with username)" do
          let(:organization_id_or_username) { organization.username }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples
          run_test! do |response|
            expect(response.parsed_body.pluck("id")).to eq([article.id])
          end
        end

        response "200", "An Organization's Articles (with ID)" do
          let(:organization_id_or_username) { organization.id }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples
          run_test! do |response|
            expect(response.parsed_body.pluck("id")).to eq([article.id])
          end
        end

        response "404", "Not Found" do
          let(:organization_id_or_username) { "non-existent-username" }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "GET /api/organizations" do
    path "/api/organizations" do
      get "Organizations" do
        tags "organizations"
        security []
        description "This endpoint allows the client to retrieve a list of Dev organizations.

  It supports pagination, each page will contain 10 tags by default."
        operationId "getOrganizations"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam10to1000"

        response "200", "A list of all organizations" do
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/Organization" }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /api/organizations/{id}" do
    let(:organization) { shared_organization }

    path "/api/organizations/{id}" do
      get "An organization (by id)" do
        tags "organizations"
        security []
        description "This endpoint allows the client to retrieve a single organization by their id"
        operationId "getOrganizationById"
        produces "application/json"
        parameter name: :id, in: :path, type: :integer, required: true

        response "200", "An Organization" do
          let(:id) { organization.id }
          schema type: :object,
                 items: { "$ref": "#/components/schemas/Organization" }
          add_examples

          run_test!
        end

        response "404", "Not Found" do
          let(:id) { 0 }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "POST /api/organizations" do
    let(:api_secret) { shared_super_api_secret }
    let(:image_url) { "https://dummyimage.com/800x600.jpg" }
    let(:org_params) do
      {
        name: "New Test Org",
        summary: "a newly created test org",
        url: "https://testorg.io",
        profile_image: image_url,
        slug: "org10001",
        tag_line: "a test org's tagline"
      }
    end

    path "/api/organizations" do
      post "Create an Organization" do
        tags "organizations"
        description "Create an organization using a remote profile image URL in JSON, or upload an image using " \
                    "multipart/form-data with the organization[profile_image] field. Requires super admin privileges."
        operationId "createOrganization"
        produces "application/json"
        consumes "application/json"

        fields = {
          name: { type: :string },
          slug: { type: :string },
          summary: { type: :string },
          tag_line: { type: :string },
          url: { type: :string },
          profile_image: { type: :string, description: "Remote profile image URL" }
        }
        required_fields = %w[name slug profile_image]
        multipart_fields = fields.transform_keys { |field| "organization[#{field}]" }
        multipart_fields["organization[profile_image]"] = { type: :string, format: :binary }

        # Rswag uses one body schema for the declared media types, so supply the distinct file upload schema here.
        metadata[:operation][:requestBody] = {
          content: {
            "multipart/form-data" => {
              schema: {
                type: :object,
                properties: multipart_fields,
                required: required_fields.map { |field| "organization[#{field}]" }
              }
            }
          }
        }

        parameter name: :organization,
                  in: :body,
                  required: true,
                  description: "Representation of Organization to be created",
                  schema: {
                    type: :object,
                    required: %w[organization],
                    properties: {
                      organization: { type: :object, properties: fields, required: required_fields }
                    }
                  }

        response "201", "Successful" do
          before do
            # mocking out the process where carrierwave takes the image at the url and uploads
            stub_request(:get, "https://dummyimage.com").to_return(body: "", status: 200)
            organization = Organization.new(org_params)
            allow(Organization).to receive(:new).and_return(organization)
            profile_image = Images::ProfileImageGenerator.call
            # presence of image file allows save, mocking the upload in specs means file won't respond to :url
            profile_image_url = "uploads/organization/profile_image/1/400x400.jpg"
            allow(organization).to receive_messages(profile_image: profile_image,
                                                    profile_image_url: profile_image_url)
          end

          let(:"api-key") { api_secret.secret }
          let(:organization) do
            {
              organization: {
                name: "New Test Org",
                summary: "a newly created test org",
                url: "https://testorg.io",
                profile_image: image_url,
                slug: "org10001",
                tag_line: "a test org's tagline"
              }
            }
          end
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          # Only site admins can create organizations through the v1 api
          let(:"api-key") { shared_admin_api_secret.secret }
          let(:organization) { {} }
          examples
          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:organization) { {} }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "PUT /api/organizations/{id}" do
    let(:api_secret) { shared_admin_api_secret }
    let(:org_to_update) { shared_organization }

    path "/api/organizations/{id}" do
      put "Update an organization by id" do
        tags "organizations"
        description "This endpoint allows the client to update an existing organization."
        produces "application/json"
        consumes "application/json"
        parameter name: :id,
                  in: :path,
                  required: true,
                  description: "The ID of the organization to update.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 123
        parameter name: :organization,
                  in: :body,
                  description: "Representation of Organization to be updated",
                  schema: { "$ref": "#/components/schemas/Organization" }

        response "200", "An Organization" do
          let(:"api-key") { api_secret.secret }
          let(:id) { org_to_update.id }
          let(:organization) { { organization: { summary: "An updated summary for the organization." } } }
          add_examples

          run_test!
        end

        response "404", "organization Not Found" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 1_234_567_890 }
          let(:organization) { org_to_update.assign_attributes(name: "this won't update, unfindable id") }
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { shared_member_api_secret.secret }
          let(:id) { org_to_update.id }
          let(:organization) { org_to_update.assign_attributes(summary: "won't update, non-admin user privileges") }

          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:id) { org_to_update.id }
          let(:organization) { { profile_image: "" } }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "DELETE /api/organizations/{id}" do
    let(:super_api_secret) { shared_super_api_secret }
    let(:org_to_delete) { shared_organization }

    path "/api/organizations/{id}" do
      delete "Delete an Organization by id" do
        tags "organizations"
        description "This endpoint allows the client to delete a single organization, specified by id"

        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "The ID of the organization.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 1

        let(:id) { org_to_delete.id }

        response(200, "successful") do
          let(:"api-key") { super_api_secret.secret }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end
      end
    end
  end
end

# rubocop:enable RSpec/EmptyExampleGroup
# rubocop:enable RSpec/VariableName
