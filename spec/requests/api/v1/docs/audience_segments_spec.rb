require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

def id_schema
  {
    type: :integer,
    format: :int32,
    minimum: 1
  }
end

# rubocop:disable RSpec/VariableName
# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::AudienceSegments" do
  before_all { RequestStore.clear! }

  let_it_be(:admin_api_secret, refind: true) do
    create(:api_secret, user: create(:user, :without_profile, :admin, profile_image: nil))
  end
  let_it_be(:regular_api_secret, refind: true) do
    create(:api_secret, user: create(:user, :without_profile, profile_image: nil))
  end
  let_it_be(:helper_api_secret, refind: true) do
    create(:api_secret, user: create(:user, :without_profile, profile_image: nil)).tap do |key|
      key.user.add_role(:single_resource_admin, AudienceSegment)
      SubPermissions.update_grant(user: key.user, resource_type: "AudienceSegment",
                                  sub_permissions: SubPermissions.build(allow: %w[manage_own_drafts]))
    end
  end
  let_it_be(:segment, refind: true) { AudienceSegment.create!(type_of: "manual") }
  let_it_be(:automatic_segment, refind: true) { AudienceSegment.create!(type_of: "trusted") }
  let_it_be(:users, refind: true) { create_list(:user, 3, :without_profile, profile_image: nil) }

  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:helper_draft) { create(:audience_segment, review_state: :draft, draft_author: helper_api_secret.user) }
  let(:drafts_enabled) { true }

  before do
    FeatureFlag.enable(:audience_segment_drafts) if drafts_enabled
  end

  path "/api/segments" do
    describe "GET /segments" do
      get "Manually managed audience segments" do
        tags "segments"
        description "Retrieve a list of manually managed audience segments.

### Audience Segments Overview:
- Audience Segments are cohorts of users grouped together for targeting announcements, features, or promotional campaign banners (Billboards).
- This endpoint lists manual cohorts created and maintained by site administrators.
- Administrators with full segment access receive all manual segments and their user counts. Helpers with manage_own_drafts receive only metadata and the stored user_count for manual drafts they created.

The endpoint supports pagination, and each page will contain `30` segments by default."
        operationId "getSegments"
        produces "application/json"
        consumes "application/json"

        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "200", "A List of manually managed audience segments" do
          let(:"api-key") { admin_api_secret.secret }
          let(:second_segment) { AudienceSegment.create!(type_of: "manual") }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/Segment" }

          before do
            segment.users << users
            second_segment.users << regular_api_secret.user
          end

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }

          add_examples

          run_test!
        end
      end
    end

    describe "POST /segments" do
      post "Create a manually managed audience segment" do
        tags "segments"
        description "With full access, omit the body for a nameless legacy manual segment, or provide a name and review_state=draft for a draft. Helpers with manage_own_drafts can create only their own named manual drafts; review_state defaults to draft and the response includes the initial user_count. Creating drafts requires audience_segment_drafts. Helpers can prepare membership in batches of up to 10,000 but cannot inspect the roster, approve the draft, or use it for targeting."
        operationId "createSegment"
        produces "application/json"
        consumes "application/json"

        parameter name: :draft_attributes, in: :body, required: false,
                  schema: { type: :object, required: %w[name],
                            properties: { review_state: { type: :string, enum: ["draft"] },
                                          name: { type: :string, minLength: 1, maxLength: 255 } } }

        response "201", "A manually managed audience segment" do
          let(:"api-key") { admin_api_secret.secret }
          let(:draft_attributes) { { review_state: "draft", name: "Release reviewers" } }
          schema "$ref": "#/components/schemas/Segment"

          add_examples

          run_test!
        end

        response "404", "Draft creation is disabled" do
          let(:"api-key") { admin_api_secret.secret }
          let(:draft_attributes) { { review_state: "draft", name: "Release reviewers" } }
          let(:drafts_enabled) { false }

          run_test!
        end

        response "403", "Draft creation is disabled for restricted helpers" do
          let(:"api-key") { helper_api_secret.secret }
          let(:draft_attributes) { { name: "Release reviewers" } }
          let(:drafts_enabled) { false }

          run_test!
        end

        response "422", "Invalid name or review state" do
          let(:"api-key") { admin_api_secret.secret }
          let(:draft_attributes) { { review_state: "draft" } }

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }

          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/segments/{id}" do
    describe "GET /segments/:id" do
      get "A manually managed audience segment" do
        tags "segments"
        description "Retrieve segment metadata, including the exact user_count. Draft and approved summaries use a stored count without scanning the roster. Helpers with manage_own_drafts can read only their own draft summaries, without a review_token. With full access, save the draft's review_token before optionally inspecting individual members via the paginated /api/segments/{id}/users endpoint. Submit the same token for approval. Automatic segments are not returned."
        operationId "getSegment"
        produces "application/json"
        consumes "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "Unique segment numerical ID.",
                  schema: id_schema

        response "200", "The audience segment" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          schema allOf: [
            { "$ref": "#/components/schemas/Segment" },
            { type: :object, properties: { review_token: { type: :string, description: "Opaque draft roster review token, returned only for drafts to callers with full access." } } },
          ]

          before do
            segment.users << users
          end

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "404", "Audience Segment Not Found" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { automatic_segment.id }

          add_examples

          run_test!
        end
      end
    end

    describe "DELETE /segments/:id" do
      delete "Delete a manually managed audience segment" do
        tags "segments"
        description "Delete an audience segment specified by ID. Requires full segment access.

### Constraints:
- Audience segments cannot be deleted if they are currently assigned to any active or pending Billboards.
- Only empty drafts can be deleted. First remove members in batches of up to 10,000 via remove_users. Approved segments cannot be deleted."
        operationId "deleteSegment"
        produces "application/json"
        consumes "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "Unique segment numerical ID.",
                  schema: id_schema

        response "200", "The deleted audience segment" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "404", "Audience Segment Not Found" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { automatic_segment.id }

          add_examples

          run_test!
        end

        response "409", "Audience segment in use, or draft still has members" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:billboard) { create(:billboard, published: true, approved: true, organization: nil) }

          before do
            billboard.update!(audience_segment: segment)
          end

          add_examples

          run_test!
        end

        response "403", "Restricted helpers cannot delete segments" do
          let(:"api-key") { helper_api_secret.secret }
          let(:id) { helper_draft.id }

          run_test!
        end

        response "422", "Approved segments cannot be deleted" do
          let(:"api-key") { admin_api_secret.secret }
          let(:segment) { create(:audience_segment, review_state: :draft) }
          let(:id) do
            segment.users << users
            segment.approve!(review_token: segment.reload.review_token)
            segment.id
          end

          run_test!
        end
      end
    end
  end

  path "/api/segments/{id}/approve" do
    put "Approve a reviewed manual audience segment" do
      tags "segments"
      description "An administrator with full segment access can approve a named, nonempty draft while audience_segment_drafts is enabled. Review the draft summary and, if needed, inspect pages of members. Submit the token from that summary to approve the same revision without scanning the roster. A stale token requires a fresh review. The token identifies the reviewed revision; it does not grant approval permission or prove a human reviewed every member. Approved segments are available for targeting and their membership cannot be edited."
      operationId "approveSegment"
      produces "application/json"
      consumes "application/json"
      parameter name: :id, in: :path, required: true, schema: id_schema
      parameter name: :approval, in: :body, required: true,
                schema: { type: :object, required: ["review_token"], properties: { review_token: { type: :string } } }

      let(:segment) { create(:audience_segment, review_state: :draft, users: users) }
      let(:id) { segment.id }
      let(:"api-key") { admin_api_secret.secret }
      let(:approval) { { review_token: segment.reload.review_token } }

      response "200", "The approved audience segment" do
        schema "$ref": "#/components/schemas/Segment"
        run_test!
      end

      response "401", "Unauthorized" do
        let(:"api-key") { regular_api_secret.secret }
        run_test!
      end

      response "404", "Approval is disabled or manual segment not found" do
        let(:id) { automatic_segment.id }
        run_test!
      end

      response "403", "Restricted helpers cannot approve segments" do
        let(:"api-key") { helper_api_secret.secret }
        let(:segment) { helper_draft }

        run_test!
      end

      response "422", "Not an approvable draft, or review token missing or stale" do
        let(:approval) { { review_token: "stale" } }
        run_test!
      end
    end
  end

  describe "GET /segments/:id/users" do
    path "/api/segments/{id}/users" do
      get "Users in a manually managed audience segment" do
        tags "segments"
        description "Retrieve a paginated list of users enrolled in the specified manual audience segment. Requires full segment access, even for the draft's author.

### Pagination Guidance:
- Supports standard `page` and `per_page` controls, returning 30 users per page by default."
        operationId "getUsersInSegment"
        produces "application/json"
        consumes "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "Unique segment numerical ID.",
                  schema: id_schema
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "403", "Restricted helpers cannot read the roster" do
          let(:"api-key") { helper_api_secret.secret }
          let(:id) { helper_draft.id }

          run_test!
        end

        response "200", "A List of users in the audience segment" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          # Legacy rosters join profiles and serialize each member's profile and image.
          let(:users) { create_list(:user, 3) }

          schema  type: :array,
                  items: { "$ref": "#/components/schemas/User" }

          before do
            segment.users << users
          end

          add_examples

          run_test! do |response|
            expect(response.parsed_body.pluck("id")).to match_array(users.map(&:id))
          end
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }
          let(:id) { segment.id }

          add_examples

          run_test!
        end

        response "404", "Audience Segment Not Found" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { automatic_segment.id }

          add_examples

          run_test!
        end
      end
    end
  end

  describe "PUT /segments/:id/add_users" do
    path "/api/segments/{id}/add_users" do
      put "Add users to a manually managed audience segment" do
        tags "segments"
        description "Add users in bulk to the specified manual audience segment.

### Bulk Update Behavior:
- Accepts a JSON array of `user_ids` in the request body.
- With full access, returns lists of successful and failed IDs. Successful additions include users already present in the segment.
- Helpers with manage_own_drafts can submit up to 10,000 integer IDs per request for their own drafts. Success returns 204 with no per-user results. Retrying already-added members does not increase the count twice. Read user_count from the draft summary to check the resulting total.
- An approved segment rejects edits with 422 for full-access callers. Helpers receive 404 for any segment outside their own drafts, including after approval."
        operationId "addUsersToSegment"
        produces "application/json"
        consumes "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "Unique segment numerical ID.",
                  schema: id_schema
        parameter name: :user_ids,
                  in: :body,
                  description: "Map containing user IDs to enroll in the segment.",
                  schema: { "$ref": "#/components/schemas/SegmentUserIds" }

        response "200", "Result of adding the users to the segment." do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "204", "Helper's request processed without returning member identifiers" do
          let(:"api-key") { helper_api_secret.secret }
          let(:id) { helper_draft.id }
          let(:user_ids) { { user_ids: [helper_api_secret.user_id] } }

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "404", "Audience Segment Not Found" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { automatic_segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: [] } }

          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { (1..10_100).to_a }

          add_examples

          run_test!
        end
      end
    end
  end

  describe "PUT /segments/:id/remove_users" do
    path "/api/segments/{id}/remove_users" do
      put "Remove users from a manually managed audience segment" do
        tags "segments"
        description "Remove users in bulk from the specified manual audience segment.

### Bulk Update Behavior:
- Accepts a JSON array of `user_ids` in the request body.
- With full access, returns lists of successful and failed IDs (users who were not members).
- Helpers with manage_own_drafts can submit up to 10,000 integer IDs per request for their own drafts. Success returns 204 with no per-user results. Retrying already-removed members does not decrease the count twice. Read user_count from the draft summary to check the resulting total.
- An approved segment rejects edits with 422 for full-access callers. Helpers receive 404 for any segment outside their own drafts, including after approval."
        operationId "removeUsersFromSegment"
        produces "application/json"
        consumes "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "Unique segment numerical ID.",
                  schema: id_schema
        parameter name: :user_ids,
                  in: :body,
                  description: "Map containing user IDs to remove from the segment.",
                  schema: { "$ref": "#/components/schemas/SegmentUserIds" }

        before do
          segment.users << users
        end

        response "200", "Result of removing the users to the segment." do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "204", "Helper's request processed without returning member identifiers" do
          let(:"api-key") { helper_api_secret.secret }
          let(:segment) { helper_draft }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: [users.first.id] } }

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { regular_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "404", "Audience Segment Not Found" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { automatic_segment.id }
          let(:user_ids) { { user_ids: users.map(&:id) } }

          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { { user_ids: [] } }

          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { segment.id }
          let(:user_ids) { (1..10_100).to_a }

          add_examples

          run_test!
        end
      end
    end
  end
end

# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
# rubocop:enable Layout/LineLength
