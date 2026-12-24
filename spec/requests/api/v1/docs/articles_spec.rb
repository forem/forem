require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::Articles" do
  let_it_be(:organization, refind: true) do
    RequestStore.clear!
    create(:organization)
  end
  let_it_be(:tag, refind: true) { create(:tag, :with_colors, name: "discuss") }
  let_it_be(:author, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:published_article, refind: true) do
    create(:article, user: author, featured: true, tags: "discuss", published: true)
  end
  let_it_be(:unpublished_aricle, refind: true) do
    create(:article, user: author, published: false, with_tags: false, with_main_image: false)
  end
  let_it_be(:user, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:api_secret, refind: true) { create(:api_secret, user: user) }
  let(:user_article) do
    create(:article, featured: true, tags: "discuss", published: true, user: user, with_main_image: false)
  end
  let(:Accept) { "application/vnd.forem.api-v1+json" }

  before { stub_const("FlareTag::FLARE_TAG_IDS_HASH", { "discuss" => tag.id }) }

  describe "GET /articles" do
    before do
      published_article.update_columns(organization_id: organization.id)
    end

    path "/api/articles" do
      post "Publish article" do
        tags "articles"
        description "This endpoint allows the client to create a new article.

\"Articles\" are all the posts that users create on DEV/Forem that typically show up in the feed. They can be a blog post, a discussion question, a help thread etc. but are referred to as articles within the code.

### Body Parameter Tips:
- **title**: A compelling and descriptive title for the article.
- **body_markdown**: The main text of the article in Markdown format. You can use standard Markdown as well as Forem-specific Liquid tags (e.g., `{% embed ... %}`). You can also include YAML front matter at the very beginning of the markdown to specify metadata such as tags, series, and cover image.
- **published**: Set to `true` to immediately publish the article and make it visible in feeds. Set to `false` (default) to save it as a draft.
- **tags**: An array of up to 4 tag strings, e.g. `['ruby', 'rails']`. Tags help categorize your post and improve discoverability.
- **series**: Group articles together by specifying a series name. If the series does not exist, it will be created.
- **main_image**: Absolute URL of the cover image for the article. Use `POST /api/images` to upload an image, or `POST /api/images/generate` to generate one, and get back a URL to use here or in `body_markdown`.
- **canonical_url**: If this post was originally published elsewhere, specify the canonical URL to maintain SEO integrity.
- **description**: A short summary of the article used for previews and SEO meta description.
- **ai_disclosure_level**: AI tooling usage disclosure (`not_disclosed`, `no_ai`, `some_ai`, `fully_autonomous`). Omitting it records `not_disclosed`, unless `body_markdown` front matter sets a level. When the saved article is `not_disclosed` and the request did not send that value, the response includes a `warnings` array with the request that adds a disclosure. Send `not_disclosed` to leave the article undisclosed on purpose, without a warning. An unrecognized value returns `422`. Ignored when AI disclosure is turned off."
        operationId "createArticle"
        produces "application/json"
        consumes "application/json"
        parameter name: :article,
                  in: :body,
                  description: "Representation of Article to be created",
                  schema: { "$ref": "#/components/schemas/Article" }

        response "201", "An Article" do
          let(:"api-key") { api_secret.secret }
          let(:article) do
            {
              article: {
                title: "New article",
                body_markdown: "**New** body for the article",
                published: true,
                series: "custom series",
                main_image: "https://res.cloudinary.com/practicaldev/image/fetch/s--Jbk_rL1D--/c_imagga_scale,f_auto,fl_progressive,h_420,q_auto,w_1000/https://thepracticaldev.s3.amazonaws.com/i/5wfo25724gzgk5e5j50g.jpg",
                canonical_url: "https://dev.to/fdocr/headless-chrome-dual-mode-tests-for-ruby-on-rails-4p6g",
                description: "New post example",
                tags: %w[ruby selenium capybara rspec],
                ai_disclosure_level: "some_ai",
                organization_id: organization.id
              }
            }
          end
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { published_article.id }
          let(:article) { { article: {} } }
          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:id) { user_article.id }
          let(:article) { { article: {} } }
          add_examples

          run_test!
        end
      end

      get "Published articles" do
        security []
        tags "articles"
        description "This endpoint allows the client to retrieve a list of articles.

\"Articles\" are all the posts that users create on DEV/Forem that typically show up in the feed. They can be a blog post, a discussion question, a help thread etc. but are referred to as articles within the code.

By default it will return featured, published articles ordered by descending popularity.

It supports pagination, each page will contain `30` articles by default.

### Query Parameter Usage Tips:
- **Filtering by Tags**:
  - Use `tag` to filter articles containing a single exact tag (e.g. `tag=discuss`).
  - Use `tags` to retrieve articles containing *any* of the comma-separated list of tags (e.g. `tags=javascript,css`).
  - Use `tags_exclude` to filter out articles containing any of the comma-separated list of tags (e.g. `tags_exclude=node,java`).
- **Filtering by User / Organization**:
  - Use `username` to retrieve articles belonging to a specific User or Organization. Articles are returned in reverse chronological publication order.
- **State Options**:
  - Use `state=fresh` to fetch fresh articles.
  - Use `state=rising` to fetch rising/trending articles.
  - Combine `state=all` with `username` to fetch up to `1000` articles (both published and unpublished) from that user/organization in a single page.
- **Top / Popularity**:
  - Use `top=N` to return the most popular articles published in the last `N` days (e.g. `top=7` for top articles of the week, `top=30` for top of the month). This parameter can be combined with `tag` to find top articles in a specific niche.
- **Collections**:
  - Use `collection_id` to retrieve articles belonging to a specific collection/series, sorted chronologically.
- **Pagination Limits**:
  - Unauthenticated requests are limited to `page <= 1000` and a maximum pagination offset (`(page - 1) * per_page`) of `30000`. Provide a valid `api-key` header to paginate deeper."
        operationId "getArticles"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"
        parameter name: :tag, in: :query, required: false,
                  description: "Using this parameter will retrieve articles that contain the requested tag. Articles
will be ordered by descending popularity.This parameter can be used in conjuction with `top`.",
                  schema: { type: :string },
                  example: "discuss"
        parameter name: :tags, in: :query, required: false,
                  description: "Using this parameter will retrieve articles with any of the comma-separated tags.
Articles will be ordered by descending popularity.",
                  schema: { type: :string },
                  example: "javascript, css"
        parameter name: :tags_exclude, in: :query, required: false,
                  description: "Using this parameter will retrieve articles that do _not_ contain _any_
of comma-separated tags. Articles will be ordered by descending popularity.",
                  schema: { type: :string },
                  example: "node, java"
        parameter name: :username, in: :query, required: false,
                  description: "Using this parameter will retrieve articles belonging
            to a User or Organization ordered by descending publication date.
            If `state=all` the number of items returned will be `1000` instead of the default `30`.
            This parameter can be used in conjuction with `state`.",
                  schema: { type: :string },
                  example: "ben"
        parameter name: :state, in: :query, required: false,
                  description: "Using this parameter will allow the client to check which articles are fresh or rising.
            If `state=fresh` the server will return fresh articles.
            If `state=rising` the server will return rising articles.
            This param can be used in conjuction with `username`, only if set to `all`.",
                  schema: {
                    type: :string,
                    enum: %i[fresh rising all]
                  },
                  example: "fresh"
        parameter name: :top, in: :query, required: false,
                  description: "Using this parameter will allow the client to return the most popular articles
in the last `N` days (clamped to a maximum of `730` days).
`top` indicates the number of days since publication of the articles returned.
This param can be used in conjuction with `tag`.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1,
                    maximum: 730
                  },
                  example: 2
        parameter name: :collection_id, in: :query, required: false,
                  description: "Adding this will allow the client to return the list of articles
belonging to the requested collection, ordered by ascending publication date.",
                  schema: {
                    type: :integer,
                    format: :int32
                  },
                  example: 99

        response "200", "A List of Articles" do
          let(:"api-key") { nil }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /api/articles/search" do
    path "/api/articles/search" do
      get "Search for articles" do
        security []
        tags "articles"
        description "This endpoint allows the client to search for articles.

### Search Guidance:
- **q**: The search query term. Matches against article titles, tags, and body content.
- **top**: Restricts search results to articles published within the last `N` days.
- **page** & **per_page**: Standard pagination support. Unauthenticated requests are limited to `page <= 1000` and a maximum pagination offset (`(page - 1) * per_page`) of `30000`; provide a valid `api-key` header to paginate deeper."
        operationId "searchArticles"
        produces "application/json"
        parameter name: :q, in: :query, required: false,
                  description: "The search query term. Matches against article titles, tags, and body content.",
                  schema: { type: :string }
        parameter name: :top, in: :query, required: false,
                  description: "Restricts search results to articles published within the last `N` days (clamped to a maximum of `730` days).",
                  schema: { type: :integer, minimum: 1, maximum: 730 }
        parameter name: :page, in: :query, required: false,
                  description: "Pagination page index.",
                  schema: { type: :integer }
        parameter name: :per_page, in: :query, required: false,
                  description: "The number of items to return per page.",
                  schema: { type: :integer }

        response "200", "A List of Articles" do
          let(:q) { "Rails" }
          schema type: :array, items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "/api/articles/latest" do
    before { create_list(:article, 3, user: author, with_tags: false, with_main_image: false) }

    path "/api/articles/latest" do
      get "Published articles sorted by published date" do
        security []
        tags "articles"
        description "This endpoint allows the client to retrieve a list of articles ordered strictly by descending publication date.

### Usage Tips:
- Bypasses all Forem/DEV feed personalization and popularity algorithms.
- Ideal for building RSS feeds, chronological timelines, or \"latest posts\" widgets.
- Supports standard `page` and `per_page` query parameters. Unauthenticated requests are limited to `page <= 1000` and a maximum pagination offset (`(page - 1) * per_page`) of `30000`; provide a valid `api-key` header to paginate deeper."
        operationId "getLatestArticles"
        produces "application/json"

        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "200", "A List of Articles" do
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "/api/articles/{id}" do
    path "/api/articles/{id}" do
      get "Published article by id" do
        security []
        tags "articles"
        description "This endpoint allows the client to retrieve a single published article given its unique numerical `id`.

### Integration Tip:
- Returns the complete serialized article object including its HTML/markdown representation, tags, and author profile details.
- To retrieve an article using its URL path structure instead of its numeric ID, use the `/api/articles/{username}/{slug}` endpoint."
        operationId "getArticleById"
        produces "application/json"
        parameter name: :id, in: :path, type: :integer, required: true,
                  description: "The unique numerical ID of the published article."

        response "200", "An Article" do
          let(:id) { published_article.id }
          schema  type: :object,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end

        response "404", "Article Not Found" do
          let(:id) { 1_234_567_890 }
          add_examples

          run_test!
        end
      end

      put "Update an article by id" do
        tags "articles"
        description "This endpoint allows the client to update an existing article by its unique numerical `id`.

### Authorization Constraints:
- The API key provided must belong to the author of the article, an admin of the article's organization, or a site admin.
- Edits by anyone other than the author are recorded in the audit log.
- Returns `404` if the article does not exist or the API key's user may not edit it.
- Supports updating individual fields such as `title`, `body_markdown`, `published`, `tags`, `ai_disclosure_level`, etc.
- An unrecognized `ai_disclosure_level` returns `422` (allowed: `not_disclosed`, `no_ai`, `some_ai`, `fully_autonomous`).
- Setting `published: false` on an already published article will revert it to draft status."
        operationId "updateArticle"
        produces "application/json"
        consumes "application/json"
        parameter name: :id,
                  in: :path,
                  required: true,
                  description: "The unique numerical ID of the article to update.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 123
        parameter name: :article,
                  in: :body,
                  description: "Representation of Article to be updated",
                  schema: { "$ref": "#/components/schemas/Article" }

        response "200", "An Article" do
          let(:"api-key") { api_secret.secret }
          let(:id) { user_article.id }
          let(:article) { { article: { body_markdown: "**New** body for the article" } } }
          add_examples

          run_test!
        end

        response "404", "Article Not Found" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 1_234_567_890 }
          let(:article) { { article: {} } }
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:id) { published_article.id }
          let(:article) { { article: {} } }
          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:id) { user_article.id }
          let(:article) { { article: {} } }
          add_examples

          run_test!
        end
      end
    end
  end

  path "/api/articles/{username}/{slug}" do
    get "Published article by path" do
      security []
      tags "articles"
      description "This endpoint allows the client to retrieve a single published article given its `username` and `slug` (the URL-friendly path identifier).

### Usage Tip:
- Handy for resolving absolute Forem/DEV article URLs (e.g., `https://dev.to/username/slug`) into their corresponding API data models."
      operationId "getArticleByPath"
      produces "application/json"
      parameter name: :username, in: :path, type: :string, required: true,
                description: "The username of the article's author or organization."
      parameter name: :slug, in: :path, type: :string, required: true,
                description: "The URL-friendly slug of the article (e.g. `my-first-post-1234`)."

      response "200", "An Article" do
        let(:username) { published_article.username }
        let(:slug) { published_article.slug }
        schema  type: :object,
                items: { "$ref": "#/components/schemas/ArticleIndex" }
        add_examples

        run_test!
      end

      response "404", "Article Not Found" do
        let(:username) { "invalid" }
        let(:slug) { "invalid" }
        add_examples

        run_test!
      end
    end
  end

  describe "GET /articles/me" do
    path "/api/articles/me" do
      get "User's articles" do
        tags "articles", "users"
        description "This endpoint allows the client to retrieve a list of published articles on behalf of an authenticated user.

\"Articles\" are all the posts that users create on DEV that typically show up in the feed. They can be a blog post, a discussion question, a help thread etc. but is referred to as article within the code.

Published articles will be in reverse chronological publication order.

It will return published articles with pagination. By default a page will contain 30 articles."
        operationId "getUserArticles"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          add_examples

          run_test!
        end

        response "200", "A List of the authenticated user's Articles" do
          let(:"api-key") { api_secret.secret }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end
      end
    end

    path "/api/articles/me/published" do
      get "User's published articles" do
        tags "articles", "users"
        description "This endpoint allows the client to retrieve a list of published articles on behalf of an authenticated user.

\"Articles\" are all the posts that users create on DEV that typically show up in the feed. They can be a blog post, a discussion question, a help thread etc. but is referred to as article within the code.

Published articles will be in reverse chronological publication order.

It will return published articles with pagination. By default a page will contain 30 articles."
        operationId "getUserPublishedArticles"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          add_examples

          run_test!
        end

        response "200", "A List of the authenticated user's Articles" do
          let(:"api-key") { api_secret.secret }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end
      end
    end

    path "/api/articles/me/unpublished" do
      get "User's unpublished articles" do
        tags "articles", "users"
        description "This endpoint allows the client to retrieve a list of unpublished articles on behalf of an authenticated user.

\"Articles\" are all the posts that users create on DEV that typically show up in the feed. They can be a blog post, a discussion question, a help thread etc. but is referred to as article within the code.

Unpublished articles will be in reverse chronological creation order.

It will return unpublished articles with pagination. By default a page will contain 30 articles."
        operationId "getUserUnpublishedArticles"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          add_examples

          run_test!
        end

        response "200", "A List of the authenticated user's Articles" do
          let(:"api-key") { api_secret.secret }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end
      end
    end

    path "/api/articles/me/all" do
      get "User's all articles" do
        tags "articles", "users"
        description "This endpoint allows the client to retrieve a list of all articles on behalf of an authenticated user.

\"Articles\" are all the posts that users create on DEV that typically show up in the feed. They can be a blog post, a discussion question, a help thread etc. but is referred to as article within the code.

It will return both published and unpublished articles with pagination.

Unpublished articles will be at the top of the list in reverse chronological creation order. Published articles will follow in reverse chronological publication order.

By default a page will contain 30 articles."
        operationId "getUserAllArticles"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          add_examples

          run_test!
        end

        response "200", "A List of the authenticated user's Articles" do
          let(:"api-key") { api_secret.secret }
          schema  type: :array,
                  items: { "$ref": "#/components/schemas/ArticleIndex" }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "PUT /articles/:id/unpublish" do
    before do
      user.add_role(:admin)
    end

    path "/api/articles/{id}/unpublish" do
      put "Unpublish an article" do
        tags "articles"
        description "This endpoint allows the client to unpublish an article.

The user associated with the API key must have any 'admin' or 'moderator' role.

The article will be unpublished and will no longer be visible to the public. It will remain
in the database and will set back to draft status on the author's posts dashboard. Any
notifications associated with the article will be deleted. Any comments on the article
will remain."
        operationId "unpublishArticle"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "The ID of the article to unpublish.",
                  schema: {
                    type: :integer,
                    format: :int32,
                    minimum: 1
                  },
                  example: 1

        parameter name: :note, in: :query, required: false,
                  description: "Content for the note that's created along with unpublishing",
                  schema: { type: :string },
                  example: "Admin requested unpublishing all articles via API"

        response "204", "Article successfully unpublished" do
          let(:"api-key") { api_secret.secret }
          let(:id) { published_article.id }
          add_examples

          run_test!
        end

        response "401", "Article already unpublished" do
          let(:"api-key") { api_secret.secret }
          let(:id) { unpublished_aricle.id }
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:low_security_api_secret) { create(:api_secret, user: author) }
          let(:"api-key") { low_security_api_secret.secret }
          let(:id) { published_article.id }
          add_examples

          run_test!
        end

        response "404", "Article Not Found" do
          let(:"api-key") { api_secret.secret }
          let(:id) { 0 }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /api/articles/semantic_search" do
    path "/api/articles/semantic_search" do
      get "Perform a semantic fuzzy search on articles" do
        tags "articles"
        description "Allows authenticated clients to search articles using Forem's hybrid lexical (Algolia/database) " \
                    "and semantic embeddings search pipeline, with optional Jev shortlist re-ranking."
        produces "application/json"
        parameter name: :q, in: :query, required: true,
                  description: "The search query term to match semantically.",
                  schema: { type: :string }
        parameter name: :per_page, in: :query, required: false,
                  description: "Limit of articles returned (default 30, max 100).",
                  schema: { type: :integer }
        parameter name: :page, in: :query, required: false,
                  description: "Pagination page index.",
                  schema: { type: :integer }
        parameter name: :threshold, in: :query, required: false,
                  description: "Optional cosine distance threshold (between 0.0 and 2.0) to filter results.",
                  schema: { type: :number }

        before do
          embedding = instance_double(Ai::Embedding, call: Array.new(768, 0.1))
          allow(Ai::Embedding).to receive(:new).and_return(embedding)
          published_article.update_column(:semantic_embedding, Array.new(768, 0.1))
        end

        response "200", "successful" do
          let(:"api-key") { api_secret.secret }
          let(:q) { "databases" }
          let(:per_page) { 5 }
          let(:page) { 1 }
          let(:threshold) { 0.5 }
          schema type: :array, items: {
            type: :object,
            properties: {
              id: { type: :integer },
              title: { type: :string },
              description: { type: :string, nullable: true },
              cover_image: { type: :string, nullable: true },
              slug: { type: :string },
              path: { type: :string },
              url: { type: :string },
              comments_count: { type: :integer },
              public_reactions_count: { type: :integer },
              published_at: { type: :string },
              distance: { type: :number },
              similarity: { type: :number }
            }
          }
          add_examples
          run_test!
        end

        response "400", "bad request" do
          let(:"api-key") { api_secret.secret }
          let(:q) { "" }
          let(:per_page) { nil }
          let(:page) { nil }
          let(:threshold) { nil }
          add_examples
          run_test!
        end

        response "401", "unauthorized" do
          let(:"api-key") { nil }
          let(:q) { "databases" }
          let(:per_page) { nil }
          let(:page) { nil }
          let(:threshold) { nil }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "POST /api/articles/preview" do
    path "/api/articles/preview" do
      post "Preview an article" do
        tags "articles"
        description "This endpoint allows the client to preview an article's rendered HTML and parsed front matter without saving it to the database."
        operationId "previewArticle"
        produces "application/json"
        consumes "application/json"
        parameter name: :article,
                  in: :body,
                  description: "Article markdown and optional attributes to preview",
                  schema: { "$ref": "#/components/schemas/Article" }

        response "200", "Rendered Article Preview" do
          let(:"api-key") { api_secret.secret }
          let(:article) do
            {
              article: {
                title: "Preview article",
                body_markdown: "**Preview** body for the article",
                tags: %w[ruby rails],
                ai_disclosure_level: "some_ai"
              }
            }
          end
          schema type: :object,
                 properties: {
                   processed_html: { type: :string },
                   body_html: { type: :string },
                   title: { type: :string, nullable: true },
                   description: { type: :string, nullable: true },
                   tags: { type: :array, items: { type: :string }, nullable: true },
                   cover_image: { type: :string, nullable: true },
                   reading_time_minutes: { type: :integer },
                   ai_disclosure_level: { type: :string, nullable: true }
                 }
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { nil }
          let(:article) { { article: { body_markdown: "Hello" } } }
          add_examples

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:article) { { article: { body_markdown: "{% link invalid_link_that_does_not_exist %}" } } }
          add_examples

          run_test!
        end
      end
    end
  end
  # rubocop:enable RSpec/VariableName
  # rubocop:enable RSpec/EmptyExampleGroup
  # rubocop:enable Layout/LineLength
end
