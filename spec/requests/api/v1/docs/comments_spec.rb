require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::Comments" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:comments, refind: true) { create(:comment, commentable: article, user: user) }
  let_it_be(:reply_comment, refind: true) { create(:comment, commentable: article, parent: comments, user: user) }
  let_it_be(:api_secret, refind: true) { create(:api_secret, user: user) }
  let(:Accept) { "application/vnd.forem.api-v1+json" }

  describe "GET /comments" do
    path "/api/comments" do
      get "Comments" do
        security []
        tags "comments"
        description "This endpoint allows the client to retrieve all comments belonging to an article or podcast episode as threaded conversations.

### Threaded Structure & Pagination Tips:
- **Threaded Format**: Comments are returned as a tree structure (nested arrays of replies). Each top-level comment contains its nested child comments recursively.
- **Query Constraints**: You must provide either `a_id` (Article ID) OR `p_id` (Podcast Episode ID) to fetch comments. Specifying both is not supported.
- **Pagination**: When paginating, the `page` parameter filters the *top-level* comments only. All replies to those top-level comments are returned nested inline, regardless of page index.
- If the `page` parameter is omitted, the response returns the full comment tree in a single payload."
        operationId "getCommentsByArticleId"
        produces "application/json"
        parameter "$ref" => "#/components/parameters/pageParam"
        parameter "$ref" => "#/components/parameters/perPageParam30to1000"
        parameter name: :a_id, in: :query, required: false,
                  description: "Article identifier. Provide this to fetch comments belonging to a specific article.",
                  schema: { type: :string },
                  example: "321"
        parameter name: :p_id, in: :query, required: false,
                  description: "Podcast Episode identifier. Provide this to fetch comments belonging to a specific podcast episode.",
                  schema: { type: :string },
                  example: "321"
        parameter name: :page, in: :query, required: false,
                  description: "Pagination page index for top-level comments.",
                  schema: { type: :string },
                  example: "321"

        response "200", "A List of Comments" do
          let!(:second_root_comment) { create(:comment, commentable: article, user: user) }
          let(:a_id) { article.id }
          let(:page) { 1 }
          let(:per_page) { 1 }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/Comment" }
          add_examples

          run_test! do |response|
            body = response.parsed_body
            expect(body.size).to eq(1)
            expect(body.first["id_code"]).to eq(comments.id_code_generated)
            expect(body.first["id_code"]).not_to eq(second_root_comment.id_code_generated)
            expect(body.first["children"].pluck("id_code")).to eq([reply_comment.id_code_generated])
          end
        end

        response "404", "Resource Not Found" do
          let(:id) { 1_000_000 }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /comments/{id}" do
    path "/api/comments/{id}" do
      get "Comment by id" do
        security []
        tags "comments"
        description "This endpoint allows the client to retrieve a specific comment and all of its nested descendant replies.

### Integration Tip:
- Handy for linking directly to a deep comment thread or loading individual comment replies on demand."
        operationId "getCommentById"
        produces "application/json"
        parameter name: :id, in: :path, required: false,
                  description: "Comment identifier (the unique alpha-numeric `id_code` of the comment).",
                  schema: { type: :string },
                  example: "321"

        response "200", "A List of the Comments" do
          let(:id) { comments.id_code }
          add_examples

          run_test! do |response|
            body = response.parsed_body
            expect(body["type_of"]).to eq("comment")
            expect(body["id_code"]).to eq(comments.id_code_generated)
            expect(body).to include("body_html", "created_at", "ai_disclosure_level", "ai_disclosure_label", "user")
            expect(body["children"].pluck("id_code")).to eq([reply_comment.id_code_generated])
          end
        end

        response "404", "Comment Not Found" do
          let(:id) { 1_000_000 }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "POST /comments/preview" do
    path "/api/comments/preview" do
      post "Preview a comment" do
        tags "comments"
        description "This endpoint allows the client to preview a comment's rendered HTML from Markdown without saving it."
        operationId "previewComment"
        produces "application/json"
        consumes "application/json"
        parameter name: :comment,
                  in: :body,
                  description: "Comment markdown to preview",
                  schema: {
                    type: :object,
                    properties: {
                      body_markdown: { type: :string, description: "The comment body in Markdown format" }
                    }
                  }

        response "200", "Rendered Comment Preview" do
          let(:"api-key") { api_secret.secret }
          let(:comment) { { body_markdown: "Great post! **Thanks** for sharing." } }
          schema type: :object,
                 properties: {
                   processed_html: { type: :string }
                 }
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:comment) { { body_markdown: "Hello" } }
          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:comment) { { body_markdown: "{% link invalid_link_that_does_not_exist %}" } }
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
