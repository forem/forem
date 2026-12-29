require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "api/v1/embed_pages" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:embed_pages_enabled) { true }

  before do
    FeatureFlag.add(:user_embed_pages)
    if embed_pages_enabled
      FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])
    else
      FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user])
    end
  end

  after do
    FeatureFlag.disable(:user_embed_pages)
    FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user])
  end

  path "/api/embed_pages" do
    describe "list the authenticated user's embedded HTML pages" do
      get("list user embedded HTML pages") do
        tags "embed_pages"
        description(<<~DESCRIBE.strip)
          Retrieve all sandboxed embedded HTML pages (`template: "embed_html"`) owned by the authenticated user, ordered by creation time. Each item includes its numeric `id` for `GET`, `PUT`, and `DELETE /api/embed_pages/{id}` requests.

          ### Requirements & Caching:
          - Requires authentication and the `user_embed_pages` feature flag enabled for the user (returns `404` when disabled).
          - Suspended, spam, limited, or unregistered accounts receive `401`.
          - Always returned with `Cache-Control: private, no-store`.
        DESCRIBE
        operationId "getUserEmbedPages"
        produces "application/json"

        response(200, "successful") do
          let(:"api-key") { api_secret.secret }

          before do
            create(
              :page,
              user: user,
              title: "Interactive Chart",
              description: "Sandboxed chart widget",
              slug: "#{user.username}/embed/interactive-chart",
              template: Page::EMBED_HTML_TEMPLATE,
              body_markdown: nil,
              body_html: "<div>Chart</div>",
            )
          end

          schema type: :array,
                 items: { "$ref": "#/components/schemas/UserEmbedPage" }
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "feature disabled" do
          let(:"api-key") { api_secret.secret }
          let(:embed_pages_enabled) { false }
          add_examples

          run_test!
        end
      end
    end

    describe "create a user embedded HTML page" do
      post("create a user embedded HTML page") do
        tags "embed_pages"
        description(<<~DESCRIBE.strip)
          Create a new sandboxed embedded HTML page owned by the authenticated user.

          ### Publishing, Sandbox & Limits:
          - Saving publishes the embedded HTML page on public Forems at `/{username}/embed/{slug_suffix}?mode=embed` (owner-only API management does not make the published embed private; the public endpoint enforces `Sec-Fetch-Dest: iframe` and HTTP `Content-Security-Policy` `sandbox` / `frame-ancestors` headers).
          - Served only inside strictly sandboxed opaque-origin iframes via `{% embed <embed_url> %}` (inline/first-party CSP only; no external scripts, stylesheets, or outbound network requests).
          - At least one of `slug_suffix` or `slug` (in `{username}/embed/{suffix}` form) is required and normalized to lowercase letters, digits, and hyphens.
          - `body_html` is stored verbatim (no Markdown or Liquid execution), must be at most #{Page::MAX_EMBED_HTML_BYTES / 1.kilobyte} KB, and must stay within HTML depth and DOM node limits.
          - Each user may create up to #{Page::MAX_USER_EMBED_PAGES} embedded HTML pages and is rate limited per window (`429` with `Retry-After`).
        DESCRIBE
        operationId "createUserEmbedPage"
        produces "application/json"
        consumes "application/json"

        create_embed_page_fields = {
          type: :object,
          properties: {
            title: { type: :string, description: "Display title of the embedded page" },
            slug_suffix: { type: :string, description: "URL suffix under '{username}/embed/{slug_suffix}' (lowercase letters, numbers, hyphens)" },
            slug: { type: :string, description: "Optional full slug '{username}/embed/{suffix}' or bare suffix if slug_suffix is omitted" },
            description: { type: :string, description: "Optional short description (defaults to user profile summary or name)" },
            body_html: { type: :string, description: "Raw HTML document for the sandboxed embed (max #{Page::MAX_EMBED_HTML_BYTES / 1.kilobyte} KB)" }
          },
          required: %w[title body_html],
          anyOf: [
            { required: %w[slug_suffix] },
            { required: %w[slug] },
          ]
        }

        parameter name: :embed_page, in: :body,
                  description: "Embedded HTML page parameters (accepted at the top level or wrapped under `embed_page` or `page`).",
                  schema: {
                    anyOf: [
                      create_embed_page_fields,
                      {
                        type: :object,
                        properties: { embed_page: create_embed_page_fields },
                        required: %w[embed_page]
                      },
                      {
                        type: :object,
                        properties: { page: create_embed_page_fields },
                        required: %w[page]
                      },
                    ]
                  }

        let(:embed_page) do
          {
            title: "Color Palette",
            slug_suffix: "color-palette",
            description: "Interactive palette demo",
            body_html: "<main><h1>Palette</h1></main>"
          }
        end

        response(201, "created") do
          let(:"api-key") { api_secret.secret }
          schema "$ref": "#/components/schemas/UserEmbedPage"
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "feature disabled" do
          let(:"api-key") { api_secret.secret }
          let(:embed_pages_enabled) { false }
          add_examples

          run_test!
        end

        response "422", "unprocessable" do
          let(:"api-key") { api_secret.secret }
          let(:embed_page) { { title: "Missing HTML", slug_suffix: "missing-html", body_html: "" } }
          add_examples

          run_test!
        end

        response "429", "too many requests" do
          let(:"api-key") { api_secret.secret }

          before do
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:embed_page_creation).and_return(0)
          end

          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/embed_pages/{id}" do
    let_it_be(:existing_embed, refind: true) do
      create(
        :page,
        user: user,
        title: "Existing Widget",
        description: "Widget description",
        slug: "#{user.username}/embed/existing-widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<div>Existing</div>",
      )
    end
    let(:id) { existing_embed.id }

    describe "show a user embedded HTML page" do
      get("show details for a user embedded HTML page") do
        tags "embed_pages"
        description(<<~DESCRIBE.strip)
          Retrieve details (including `body_html`, `embed_url`, and `liquid_tag`) for a single embedded HTML page owned by the authenticated user by numeric ID.
        DESCRIBE
        operationId "getUserEmbedPage"
        produces "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "The numeric ID of the user's embedded HTML page.",
                  schema: { type: :integer, format: :int64, minimum: 1 },
                  example: 1

        response(200, "successful") do
          let(:"api-key") { api_secret.secret }
          schema "$ref": "#/components/schemas/UserEmbedPage"
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "not found or feature disabled" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 999_999_999 }
          add_examples

          run_test!
        end
      end
    end

    describe "update a user embedded HTML page" do
      put("update a user embedded HTML page") do
        tags "embed_pages"
        description(<<~DESCRIBE.strip)
          Update an existing embedded HTML page owned by the authenticated user by numeric ID. The slug stays unchanged unless `slug_suffix` or `slug` is explicitly supplied, and `template` cannot be changed away from `embed_html`. Updates publish immediately to the public embed endpoint and enqueue asynchronous best-effort edge-cache invalidation for the current and previous slugs.
        DESCRIBE
        operationId "updateUserEmbedPage"
        produces "application/json"
        consumes "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "The numeric ID of the user's embedded HTML page.",
                  schema: { type: :integer, format: :int64, minimum: 1 },
                  example: 1
        update_embed_page_fields = {
          type: :object,
          properties: {
            title: { type: :string },
            slug_suffix: { type: :string },
            slug: { type: :string },
            description: { type: :string },
            body_html: { type: :string }
          }
        }

        parameter name: :embed_page, in: :body,
                  description: "Fields to update on the embedded HTML page (accepted at the top level or wrapped under `embed_page` or `page`).",
                  schema: {
                    anyOf: [
                      update_embed_page_fields,
                      {
                        type: :object,
                        properties: { embed_page: update_embed_page_fields },
                        required: %w[embed_page]
                      },
                      {
                        type: :object,
                        properties: { page: update_embed_page_fields },
                        required: %w[page]
                      },
                    ]
                  }

        let(:embed_page) { { title: "Updated Widget", body_html: "<div>Updated</div>" } }

        response(200, "successful") do
          let(:"api-key") { api_secret.secret }
          schema "$ref": "#/components/schemas/UserEmbedPage"
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "not found or feature disabled" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 999_999_999 }
          add_examples

          run_test!
        end

        response "422", "unprocessable" do
          let(:"api-key") { api_secret.secret }
          let(:embed_page) { { body_html: "" } }
          add_examples

          run_test!
        end

        response "429", "too many requests" do
          let(:"api-key") { api_secret.secret }

          before do
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:embed_page_update).and_return(0)
          end

          add_examples

          run_test!
        end
      end
    end

    describe "delete a user embedded HTML page" do
      delete("delete a user embedded HTML page") do
        tags "embed_pages"
        description(<<~DESCRIBE.strip)
          Permanently delete an embedded HTML page owned by the authenticated user by numeric ID. A `204 No Content` response confirms database deletion and enqueues asynchronous best-effort edge-cache invalidation; previously cached public copies may remain at the edge until the background purge completes or cache entries expire.
        DESCRIBE
        operationId "deleteUserEmbedPage"
        produces "application/json"

        parameter name: :id, in: :path, required: true,
                  description: "The numeric ID of the user's embedded HTML page.",
                  schema: { type: :integer, format: :int64, minimum: 1 },
                  example: 1

        response(204, "no content") do
          let(:"api-key") { api_secret.secret }

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "not found or feature disabled" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 999_999_999 }
          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/embed_pages/preview" do
    describe "preview wrapped embedded HTML" do
      post("wrap raw HTML for preview without saving") do
        tags "embed_pages"
        description(<<~DESCRIBE.strip)
          Sanitize and wrap raw `body_html` with a document-level `<meta http-equiv="Content-Security-Policy">` tag, base CSS, and the runtime guard script without saving a page.

          ### Client Rendering & Isolation Requirements:
          - This endpoint returns JSON (`{ "wrapped_html": "..." }`), **not** the published embed HTTP response, and does **not** send an HTTP `Content-Security-Policy: sandbox` header.
          - `wrapped_html` includes only a document-level `<meta>` CSP that permits inline scripts (`script-src 'unsafe-inline'`) and omits `sandbox` / `frame-ancestors`, so it remains untrusted, script-capable HTML.
          - Browser clients MUST render `wrapped_html` only inside a strictly sandboxed `<iframe>` without `allow-same-origin` (for example, `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox" credentialless referrerpolicy="no-referrer"`, as in Forem's preview editor) and MUST NEVER inject `wrapped_html` directly into the host DOM.
          - A `200` preview response does not guarantee that the document passes save-time validations (such as HTML nesting depth or DOM node limits, which may render a complexity notice in preview while failing with `422` on create/update).
        DESCRIBE
        operationId "previewUserEmbedPage"
        produces "application/json"
        consumes "application/json"

        preview_embed_page_fields = {
          type: :object,
          properties: {
            body_html: { type: :string, description: "Raw HTML document to sanitize and wrap (max #{Page::MAX_EMBED_HTML_BYTES / 1.kilobyte} KB)" }
          },
          required: %w[body_html]
        }

        parameter name: :preview_params, in: :body,
                  description: "Raw HTML payload to wrap for preview (accepted at the top level or wrapped under `embed_page` or `page`).",
                  schema: {
                    anyOf: [
                      preview_embed_page_fields,
                      {
                        type: :object,
                        properties: { embed_page: preview_embed_page_fields },
                        required: %w[embed_page]
                      },
                      {
                        type: :object,
                        properties: { page: preview_embed_page_fields },
                        required: %w[page]
                      },
                    ]
                  }

        let(:preview_params) { { body_html: "<p>Hello preview</p>" } }

        response(200, "successful") do
          let(:"api-key") { api_secret.secret }
          schema type: :object,
                 properties: {
                   wrapped_html: { type: :string }
                 },
                 required: %w[wrapped_html]
          add_examples

          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples

          run_test!
        end

        response "404", "feature disabled" do
          let(:"api-key") { api_secret.secret }
          let(:embed_pages_enabled) { false }
          add_examples

          run_test!
        end

        response "422", "unprocessable" do
          let(:"api-key") { api_secret.secret }
          let(:preview_params) { { body_html: "a" * (Page::MAX_EMBED_HTML_BYTES + 1) } }
          add_examples

          run_test!
        end

        response "429", "too many requests" do
          let(:"api-key") { api_secret.secret }

          before do
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:embed_page_preview).and_return(0)
          end

          add_examples

          run_test!
        end
      end
    end
  end
end

# rubocop:enable Layout/LineLength
# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
