require "rails_helper"
require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName

RSpec.describe "api/v1/billboards" do
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:api_secret) { create(:api_secret) }
  let(:billboard) { create(:billboard) }
  let(:user) { api_secret.user }

  before { user.add_role(:admin) }

  path "/api/billboards" do
    describe "GET /billboards" do
      get("Billboards") do
        tags "billboards"
        description(<<-DESCRIBE.strip)
        Retrieve a list of all billboards configured in the system.

        ### Billboards Overview:
        - Billboards are custom promotional ads, notification banners, or call-to-actions shown on the Forem website.
        - Requires administrative privileges.
        - Returned objects include layout code, scheduling parameters, geo-targeting configurations, and custom target audience segment associations.
        DESCRIBE

        produces "application/json"

        response(200, "successful") do
          schema type: :array,
                 items: { "$ref": "#/components/schemas/Billboard" }
          let(:"api-key") { api_secret.secret }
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

    describe "POST /billboards" do
      post "Create a billboard" do
        tags "billboards"
        description(<<-DESCRIBE.strip)
        Create a new billboard.  Successful writes log `api_billboard_create` with the actor and target ids in the admin API audit log.

        ### Parameter Options & Tips:
        - **body_markdown**: The HTML/Markdown advertisement copy.
        - **placement_area**: Target region in layouts (e.g. `post_comments` below comments, `sidebar` in sidebars, `home_feed` between posts).
        - **display_to**: Cohort target rules (e.g. `all` for everyone, `logged_in`, `guests`, or customized segments).
        - **target_geolocations**: Comma-separated ISO codes for country/region targeting.
        - **approved** & **published**: Set to `true` to activate billboard rotation instantly.

        ### Restricted Billboard admins:
        A Billboard admin whose grant has restricted sub-permissions gets a 403 naming what is missing when the
        request would approve or publish a billboard without the `approve` or `publish` sub-permission.
        DESCRIBE

        produces "application/json"
        consumes "application/json"
        parameter name: :billboard, in: :body,
                  description: "Billboard parameters.",
                  schema: { type: :object, items: { "$ref": "#/components/schemas/Billboard" } }

        let(:billboard) do
          {
            body_markdown: "# Hi, this is ad\nYep, it's an ad",
            name: "Example Billboard",
            display_to: "all",
            approved: true,
            published: true,
            placement_area: placement_area,
            target_geolocations: "US-WA, CA-BC"
          }
        end

        let(:placement_area) { "post_comments" }

        response "201", "A billboard" do
          schema  type: :object,
                  items: { "$ref": "#/components/schemas/Billboard" }
          let(:"api-key") { api_secret.secret }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "403", "missing sub-permissions" do
          let(:restricted_secret) { create(:api_secret) }
          let(:"api-key") { restricted_secret.secret }

          before do
            restricted_secret.user.add_role(:single_resource_admin, Billboard)
            SubPermissions.update_grant(user: restricted_secret.user, resource_type: "Billboard",
                                        sub_permissions: SubPermissions.build(allow: []))
          end

          add_examples

          run_test!
        end

        # Clean up or handle unprocessable values
        response "422", "unprocessable" do
          let(:"api-key") { api_secret.secret }
          let(:placement_area) { "moon" }
          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/billboards/{id}" do
    describe "GET /billboards/:id" do
      get "A billboard (by id)" do
        tags "billboards"
        description(<<-DESCRIBE.strip)
        Retrieve full configurations of a single billboard by ID. Requires admin credentials.
        DESCRIBE

        produces "application/json"
        parameter name: :id,
                  in: :path,
                  required: true,
                  description: "The ID of the billboard.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 123

        response(200, "successful") do
          let(:id) { billboard.id }
          let(:"api-key") { api_secret.secret }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id) { 10_000 }
          add_examples

          run_test!
        end

        response "404", "Unknown Billboard ID" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 10_000 }
          add_examples

          run_test!
        end
      end
    end

    describe "PUT /billboards/:id" do
      put "Update a billboard by ID" do
        tags "billboards"
        description(<<-DESCRIBE.strip)
        Update an existing billboard's configurations.  Successful writes log `api_billboard_update` with the actor and target ids in the admin API audit log.

        ### Integration Guidance:
        - Allows changing placement area, geolocations, target segments, or text copy.
        - A draft audience segment ID is rejected; the previous audience is preserved.
        - Updating an active billboard takes effect instantly in the layout delivery cache.

        ### Restricted Billboard admins:
        A Billboard admin whose grant has restricted sub-permissions gets a 403 naming what is missing when the
        update would approve or publish the billboard, or change one that is already approved, without the
        matching sub-permission (`approve`, `publish` or `modify_approved`). Unpublishing or unapproving a
        billboard never needs a sub-permission.
        DESCRIBE

        produces "application/json"
        consumes "application/json"

        parameter name: :id,
                  in: :path,
                  required: true,
                  description: "The ID of the billboard to update.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 123

        parameter name: :billboard, in: :body,
                  description: "Billboard updated attributes.",
                  schema: { type: :object, items: { "$ref": "#/components/schemas/Billboard" } }

        let(:placement_area) { "post_comments" }

        response(200, "successful") do
          schema  type: :object,
                  items: { "$ref": "#/components/schemas/Billboard" }
          let(:"api-key") { api_secret.secret }
          let(:id) { billboard.id }
          add_examples

          run_test!
        end

        response(403, "missing sub-permissions") do
          let(:restricted_secret) { create(:api_secret) }
          let(:"api-key") { restricted_secret.secret }

          before do
            restricted_secret.user.add_role(:single_resource_admin, Billboard)
            SubPermissions.update_grant(user: restricted_secret.user, resource_type: "Billboard",
                                        sub_permissions: SubPermissions.build(allow: []))
          end

          let(:id) { create(:billboard, approved: true, published: true).id }
          let(:billboard) { { body_markdown: "Changed after approval" } }
          add_examples

          run_test!
        end

        response(404, "not found") do
          let(:"api-key") { api_secret.secret }
          let(:id) { 10_000 }
          add_examples

          run_test!
        end

        response(422, "audience segment unavailable") do
          let(:"api-key") { api_secret.secret }
          let(:id) { create(:billboard).id }
          let(:billboard) { { audience_segment_id: create(:audience_segment, review_state: :draft).id } }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id) { billboard.id }
          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/billboards/{id}/unpublish" do
    describe "PUT /billboards/:id/unpublish" do
      put "Unpublish a billboard" do
        tags "billboards"
        description(<<-DESCRIBE.strip)
        Remove a billboard from active rotation by unpublishing it.  Successful writes log `api_billboard_unpublish` with the actor and target ids in the admin API audit log.

        ### Usage:
        - Instantly disables display across all pages while keeping the configuration stored in the database for later reactivations or historical reporting.
        DESCRIBE

        produces "application/json"

        parameter name: :id,
                  in: :path,
                  required: true,
                  description: "The ID of the billboard to unpublish.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 123

        response(204, "no content") do
          let(:"api-key") { api_secret.secret }
          let(:id) { billboard.id }
          add_examples

          run_test!
        end

        response(404, "not found") do
          let(:"api-key") { api_secret.secret }
          let(:id) { 10_000 }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id) { billboard.id }
          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/billboards/preview" do
    describe "POST /billboards/preview" do
      post "Preview a billboard" do
        tags "billboards"
        description(<<-DESCRIBE.strip)
        Preview a draft or supply its id to override a stored billboard in memory. Returns the full billboard HTML along with stylesheet URLs. Preview links omit the persisted `?bb=<id>` query parameter, and `rendered_html` preserves draft scripts so consumers should render it inside a sandboxed iframe.
        DESCRIBE
        operationId "previewBillboard"
        produces "application/json"
        consumes "application/json"

        parameter name: :billboard, in: :body,
                  description: "Billboard markdown and rendering parameters to preview.",
                  schema: {
                    type: :object,
                    properties: {
                      id: { type: :integer },
                      organization_id: { type: :integer },
                      page_id: { type: :integer },
                      template: { type: :string },
                      type_of: { type: :string },
                      custom_display_label: { type: :string },
                      color: { type: :string },
                      isolate_content: { type: :boolean },
                      special_behavior: { type: :string },
                      dismissal_sku: { type: :string },
                      browser_context: { type: :string },
                      body_markdown: { type: :string, description: "The text (in markdown or raw HTML) of the ad" },
                      minimized_body_markdown: {
                        type: :string, nullable: true, description: "Optional minimized markdown copy"
                      },
                      placement_area: { type: :string, enum: Billboard::ALLOWED_PLACEMENT_AREAS, nullable: true },
                      render_mode: { type: :string, enum: Billboard.render_modes.keys, default: "forem_markdown" }
                    }
                  }

        let(:billboard) do
          {
            body_markdown: "# Billboard Preview",
            placement_area: "post_comments"
          }
        end

        response(200, "successful") do
          let(:"api-key") { api_secret.secret }
          schema type: :object,
                 required: %w[processed_html minimized_processed_html rendered_html stylesheet_urls],
                 properties: {
                   rendered_html: { type: :string },
                   processed_html: { type: :string },
                   minimized_processed_html: { type: :string, nullable: true },
                   stylesheet_urls: { type: :array, items: { type: :string, format: :uri },
                                      description: "Stylesheets for rendered billboard HTML" }
                 }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "billboard not found" do
          let(:"api-key") { api_secret.secret }
          let(:billboard) { { id: -1 } }

          run_test!
        end

        response "422", "unprocessable" do
          let(:"api-key") { api_secret.secret }
          let(:billboard) { { body_markdown: "{% link invalid_link_that_does_not_exist %}" } }
          add_examples

          run_test!
        end
      end
    end
  end
end

# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
