require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::ArticleNotices" do
  let_it_be(:admin, refind: true) do
    RequestStore.clear!
    create(:user, :admin, :without_profile, profile_image: nil)
  end
  let_it_be(:admin_api_secret, refind: true) { create(:api_secret, user: admin) }
  let_it_be(:article, refind: true) do
    create(:article, user: admin, with_tags: false, with_main_image: false)
  end
  let_it_be(:notice, refind: true) do
    article.article_notices.create!(
      body_markdown: "Please review our [community guidelines](https://example.com/guidelines).",
      placement: "body",
    )
  end
  let(:Accept) { "application/vnd.forem.api-v1+json" }

  path "/api/articles/{article_id}/notices" do
    get "List notices for a published article" do
      tags "articles", "article_notices"
      security []
      description "Retrieve all attributed notices attached to a published, non-scheduled article, ordered with site notices first, followed by organization and user notices chronologically.

### Caching & Filtering:
- Publicly accessible without authentication and edge-cached with the article's surrogate key.
- Optional `filter` query parameter narrows results to `body` or `discussion` placements."
      operationId "getArticleNotices"
      produces "application/json"
      parameter name: :article_id, in: :path, required: true,
                description: "The ID of the published article.",
                schema: { type: :integer, format: :int64 }
      parameter name: :filter, in: :query, required: false,
                description: "Optional placement filter (`body` or `discussion`).",
                schema: { type: :string, enum: %w[body discussion] }

      response "200", "List of notices for the article" do
        let(:article_id) { article.id }
        schema type: :array, items: { "$ref": "#/components/schemas/ArticleNotice" }
        add_examples
        run_test!
      end

      response "404", "Article not found or not published" do
        let(:article_id) { 0 }
        add_examples
        run_test!
      end
    end

    post "Create a site notice on a published article" do
      tags "articles", "article_notices"
      description "Attach a new site-attributed Markdown notice to a published, non-scheduled article.

### Authorization & Constraints:
- Requires an API key (or delegated Bearer token) belonging to a site admin (`admin` or `super_admin`). Single-resource admins and post authors are not permitted.
- Accepts Markdown up to 300 characters (`body_markdown`) and a `placement` of `body` or `discussion`.
- Images, embeds, Liquid tags, and unsafe link schemes are rejected.
- Writes an `:admin_api` audit log entry and invalidates the article's edge cache."
      operationId "createArticleNotice"
      consumes "application/json"
      produces "application/json"
      parameter name: :article_id, in: :path, required: true,
                description: "The ID of the published article.",
                schema: { type: :integer, format: :int64 }
      parameter name: :article_notice, in: :body, required: true,
                description: "Site notice payload.",
                schema: { "$ref": "#/components/schemas/ArticleNoticeInput" }

      response "201", "Site notice created" do
        let(:"api-key") { admin_api_secret.secret }
        let(:article_id) { article.id }
        let(:article_notice) do
          {
            article_notice: {
              body_markdown: "Please keep comments constructive and on topic.",
              placement: "discussion"
            }
          }
        end
        schema "$ref": "#/components/schemas/ArticleNotice"
        add_examples
        run_test!
      end

      response "401", "Unauthorized" do
        let(:"api-key") { "invalid" }
        let(:article_id) { article.id }
        let(:article_notice) { { article_notice: { body_markdown: "Hello", placement: "body" } } }
        add_examples
        run_test!
      end

      response "422", "Validation failed or article ineligible" do
        let(:"api-key") { admin_api_secret.secret }
        let(:article_id) { article.id }
        let(:article_notice) do
          { article_notice: { body_markdown: "![forbidden](https://example.com/img.png)", placement: "body" } }
        end
        add_examples
        run_test!
      end
    end
  end

  path "/api/articles/{article_id}/notices/{id}" do
    get "Retrieve a single notice on a published article" do
      tags "articles", "article_notices"
      security []
      description "Retrieve a specific attributed notice belonging to a published, non-scheduled article."
      operationId "getArticleNotice"
      produces "application/json"
      parameter name: :article_id, in: :path, required: true,
                description: "The ID of the published article.",
                schema: { type: :integer, format: :int64 }
      parameter name: :id, in: :path, required: true,
                description: "The ID of the article notice.",
                schema: { type: :integer, format: :int64 }

      response "200", "The article notice" do
        let(:article_id) { article.id }
        let(:id) { notice.id }
        schema "$ref": "#/components/schemas/ArticleNotice"
        add_examples
        run_test!
      end

      response "404", "Article or notice not found" do
        let(:article_id) { article.id }
        let(:id) { 0 }
        add_examples
        run_test!
      end
    end

    patch "Update a site notice on a published article" do
      tags "articles", "article_notices"
      description "Update the Markdown body or placement of an existing site-owned notice on a published, non-scheduled article. Requires site admin credentials."
      operationId "updateArticleNotice"
      consumes "application/json"
      produces "application/json"
      parameter name: :article_id, in: :path, required: true,
                description: "The ID of the published article.",
                schema: { type: :integer, format: :int64 }
      parameter name: :id, in: :path, required: true,
                description: "The ID of the site notice to update.",
                schema: { type: :integer, format: :int64 }
      parameter name: :article_notice, in: :body, required: true,
                description: "Updated notice attributes.",
                schema: {
                  type: :object,
                  properties: {
                    article_notice: {
                      type: :object,
                      properties: {
                        body_markdown: { type: :string, maxLength: 300 },
                        placement: { type: :string, enum: %w[body discussion] }
                      }
                    }
                  }
                }

      response "200", "Site notice updated" do
        let(:"api-key") { admin_api_secret.secret }
        let(:article_id) { article.id }
        let(:id) { notice.id }
        let(:article_notice) do
          {
            article_notice: {
              body_markdown: "Updated guidance with **Markdown**.",
              placement: "discussion"
            }
          }
        end
        schema "$ref": "#/components/schemas/ArticleNotice"
        add_examples
        run_test!
      end

      response "401", "Unauthorized" do
        let(:"api-key") { "invalid" }
        let(:article_id) { article.id }
        let(:id) { notice.id }
        let(:article_notice) { { article_notice: { placement: "discussion" } } }
        add_examples
        run_test!
      end

      response "422", "Validation failed" do
        let(:"api-key") { admin_api_secret.secret }
        let(:article_id) { article.id }
        let(:id) { notice.id }
        let(:article_notice) { { article_notice: { placement: "invalid" } } }
        add_examples
        run_test!
      end
    end

    delete "Delete a site notice from an article" do
      tags "articles", "article_notices"
      description "Remove an existing site-owned notice from an article. Requires site admin credentials."
      operationId "deleteArticleNotice"
      produces "application/json"
      parameter name: :article_id, in: :path, required: true,
                description: "The ID of the article.",
                schema: { type: :integer, format: :int64 }
      parameter name: :id, in: :path, required: true,
                description: "The ID of the site notice to remove.",
                schema: { type: :integer, format: :int64 }

      response "204", "Site notice removed" do
        let(:"api-key") { admin_api_secret.secret }
        let(:article_id) { article.id }
        let(:id) { notice.id }
        run_test!
      end

      response "401", "Unauthorized" do
        let(:"api-key") { "invalid" }
        let(:article_id) { article.id }
        let(:id) { notice.id }
        add_examples
        run_test!
      end

      response "404", "Notice not found" do
        let(:"api-key") { admin_api_secret.secret }
        let(:article_id) { article.id }
        let(:id) { 0 }
        add_examples
        run_test!
      end
    end
  end
end

# rubocop:enable RSpec/EmptyExampleGroup
# rubocop:enable RSpec/VariableName
# rubocop:enable Layout/LineLength
