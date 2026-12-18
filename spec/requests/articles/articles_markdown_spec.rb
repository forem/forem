require "rails_helper"

RSpec.describe "Article Markdown export" do
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:parser) { FrontMatterParser::Parser.new(:md) }

  describe "GET /articles/:id/markdown" do
    it "redirects signed-out visitors to sign in" do
      article = create(:article, user: author, with_tags: false, with_main_image: false)

      get markdown_article_path(article)

      expect(response).to redirect_to(new_magic_link_path)
    end

    it "downloads a published V2 post with round-trip YAML frontmatter and no-cache headers", :aggregate_failures do
      collection = create(:collection, user: author, slug: "rails-deep-dive")
      published_at = Time.utc(2026, 12, 10, 14, 30, 0)
      article = create(
        :published_article,
        user: author,
        title: 'Ruby & Rails: "Practical" Guide',
        description: "Tips: clean patterns #1",
        tag_list: "ruby, rails",
        main_image: "https://example.com/images/cover-image-with-a-very-long-url-path-for-wrapping-check.png",
        canonical_url: "https://example.com/posts/ruby-rails-practical-guide",
        collection: collection,
        body_markdown: "\r\n## Intro\r\n\r\nHello **world**!\r\n",
      )
      article.update_column(:published_at, published_at)
      sign_in author

      get markdown_article_path(article)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.charset).to eq("utf-8")
      expect(response.headers["Content-Disposition"]).to include('attachment; filename="ruby-rails-practical-guide.md"')
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Surrogate-Control"]).to be_nil

      parsed = parser.call(response.body)
      expect(parsed.front_matter).to eq(
        "title" => 'Ruby & Rails: "Practical" Guide',
        "published" => true,
        "description" => "Tips: clean patterns #1",
        "tags" => "ruby, rails",
        "cover_image" => "https://example.com/images/cover-image-with-a-very-long-url-path-for-wrapping-check.png",
        "canonical_url" => "https://example.com/posts/ruby-rails-practical-guide",
        "series" => "rails-deep-dive",
        "published_at" => "2026-12-10T14:30:00Z",
      )
      expect(parsed.content).to eq("## Intro\n\nHello **world**!\n")
    end

    it "exports drafts, scheduled posts, and edge-case filenames cleanly", :aggregate_failures do
      draft = create(
        :unpublished_article,
        user: author,
        title: "日本語のメモ",
        tag_list: "",
        description: nil,
        canonical_url: nil,
        body_markdown: "",
      )
      draft.update_columns(description: nil, slug: "article-slug")
      scheduled_time = 2.days.from_now.utc.change(usec: 0)
      scheduled = create(
        :published_article,
        user: author,
        title: "A" * 100,
        tag_list: "",
        published_at: scheduled_time,
        body_markdown: "Scheduled body",
      )
      sign_in author

      get markdown_article_path(draft)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include('filename="article-slug.md"')
      parsed_draft = parser.call(response.body)
      expect(parsed_draft.front_matter).to eq("title" => "日本語のメモ", "published" => false)
      expect(parsed_draft.content).to eq("")

      draft.update_column(:slug, "!!!")
      get markdown_article_path(draft)
      expect(response.headers["Content-Disposition"]).to include(%(filename="article-#{draft.id}.md"))

      get markdown_article_path(scheduled)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include(%(filename="#{'a' * 80}.md"))
      parsed_scheduled = parser.call(response.body)
      expect(parsed_scheduled.front_matter["published"]).to be(true)
      expect(parsed_scheduled.front_matter["published_at"]).to eq(scheduled_time.iso8601)
      expect(parsed_scheduled.content).to eq("Scheduled body\n")
    end

    it "preserves existing V1 frontmatter and body verbatim without duplicating delimiters", :aggregate_failures do
      v1_markdown = "---\r\ntitle: V1 Post\r\npublished: true\r\ntags: ruby\r\n---\r\n\r\nOriginal body\r\n\r\n"
      article = create(
        :article,
        user: author,
        with_tags: false,
        with_main_image: false,
        body_markdown: v1_markdown,
      )
      sign_in author

      get markdown_article_path(article)

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(v1_markdown)
      expect(response.body.scan(/^---\r?$/).size).to eq(2)
    end

    it "collapses multi-line V2 frontmatter fields so exports round-trip through ContentRenderer",
       :aggregate_failures do
      article = create(
        :published_article,
        user: author,
        description: "Summary \\d+ line one\r\nSummary line two\n",
        tag_list: "",
        body_markdown: "Post body",
      )
      status_post = create(
        :published_article,
        user: author,
        type_of: "status",
        title: "First line\nSecond line",
        tag_list: "",
        body_markdown: "",
      )
      sign_in author

      get markdown_article_path(article)
      expect(response).to have_http_status(:ok)
      rendered = ContentRenderer.new(response.body, user: author).process_article
      expect(rendered.front_matter["description"]).to eq("Summary \\d+ line one Summary line two")

      get markdown_article_path(status_post)
      expect(response).to have_http_status(:ok)
      rendered_status = ContentRenderer.new(response.body, user: author).process_article
      expect(rendered_status.front_matter["title"]).to eq("First line Second line")
    end

    it "enforces Pundit authorization for other users, org members, org admins, super admins, and suspended users",
       :aggregate_failures do
      organization = create(:organization)
      create(:organization_membership, user: author, organization: organization, type_of_user: "member")
      org_member = create(:user, :without_profile, profile_image: nil)
      create(:organization_membership, user: org_member, organization: organization, type_of_user: "member")
      org_admin = create(:user, :without_profile, profile_image: nil)
      org_admin_membership = create(:organization_membership, user: org_admin, organization: organization,
                                                              type_of_user: "admin")
      other_user = create(:user, :without_profile, profile_image: nil)
      super_admin = create(:user, :super_admin, :without_profile, profile_image: nil)
      draft = create(:article, user: author, organization: organization, published: false,
                               with_tags: false, with_main_image: false)

      sign_in other_user
      expect { get markdown_article_path(draft) }.to raise_error(Pundit::NotAuthorizedError)

      sign_in org_member
      expect { get markdown_article_path(draft) }.to raise_error(Pundit::NotAuthorizedError)

      sign_in org_admin
      get markdown_article_path(draft)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Surrogate-Control"]).to be_nil

      org_admin_membership.update!(type_of_user: "member")
      expect { get markdown_article_path(draft) }.to raise_error(Pundit::NotAuthorizedError)

      sign_in super_admin
      get markdown_article_path(draft)
      expect(response).to have_http_status(:ok)

      author.add_role(:suspended)
      sign_in author
      get markdown_article_path(draft)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /dashboard" do
    it "renders Download Markdown links in the post action menu for published and draft posts", :aggregate_failures do
      published_post = create(:article, user: author, published: true, with_tags: false, with_main_image: false)
      draft_post = create(:article, user: author, published: false, with_tags: false, with_main_image: false)
      sign_in author

      get "/dashboard"

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      [published_post, draft_post].each do |post|
        link = doc.at_css("#ellipsis-menu-dropdown-#{post.id} a[href='#{markdown_article_path(post)}']")
        expect(link).to be_present
        expect(link.text.strip).to eq(I18n.t("views.dashboard.article.download_markdown"))
        expect(link["data-no-instant"]).not_to be_nil
        expect(link["download"]).not_to be_nil
      end
    end
  end
end
