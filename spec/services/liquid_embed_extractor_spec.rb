require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe LiquidEmbedExtractor do
  before_all { RequestStore.clear! }

  let_it_be(:shared_user, refind: true) { create(:user, :without_profile, username: "alice_embed", profile_image: nil) }
  let_it_be(:second_user, refind: true) { create(:user, :without_profile, username: "bob_embed", profile_image: nil) }
  let_it_be(:shared_org, refind: true) { create(:organization, slug: "test_org") }
  let_it_be(:second_org) { create(:organization, slug: "sharedslug") }
  let_it_be(:shared_article, refind: true) do
    create(:article, user: shared_user, title: "Test Article", with_tags: false, with_main_image: false)
  end
  let_it_be(:shared_org_article, refind: true) do
    create(:article, user: second_user, organization: shared_org, with_tags: false, with_main_image: false)
  end
  let_it_be(:shared_comment) { create(:comment, commentable: shared_article, user: second_user) }

  # Only reference targets need persistence; extraction reads the source's markdown directly.
  describe ".extract" do
    it "returns an empty array if the record has no markdown" do
      comment = Comment.new(body_markdown: "")
      expect(described_class.extract(comment)).to eq([])
    end

    it "extracts standard liquid tags accurately" do
      body = <<~MARKDOWN
        Hey check out these videos!
        {% youtube dQw4w9WgXcQ %}
        {% twitter 1234567890 %}
      MARKDOWN

      comment = Comment.new(body_markdown: body)
      data = described_class.extract(comment)

      # NOTE: Historically TweetTag registered as 'tweet', but regex matches raw 'twitter'.
      expect(data).to contain_exactly(
        { tag_name: "youtube", url: "dQw4w9WgXcQ", options: "dQw4w9WgXcQ", referenced_type: nil, referenced_id: nil },
        { tag_name: "twitter", url: "1234567890", options: "1234567890", referenced_type: nil, referenced_id: nil },
      )
    end

    it "correctly delegates UnifiedEmbed links into their normalized class trackers" do
      body = <<~MARKDOWN
        {% embed https://youtube.com/watch?v=dQw4w9WgXcQ %}
      MARKDOWN

      comment = Comment.new(body_markdown: body)
      data = described_class.extract(comment)

      # The raw URL remains assigned to embed inherently bypassing ActionView.
      expect(data).to contain_exactly(
        { tag_name: "embed", url: "https://youtube.com/watch?v=dQw4w9WgXcQ",
          options: "https://youtube.com/watch?v=dQw4w9WgXcQ", referenced_type: nil, referenced_id: nil },
      )
    end

    it "captures internal explicit Ruby ApplicationRecord instances into polymorphic references sequentially" do
      # UserTag explicitly scopes User objects from records
      user_record = shared_user.tap { |u| u.update_columns(username: "benhalpern") }

      body = <<~MARKDOWN
        {% user benhalpern %}
      MARKDOWN

      comment = Comment.new(body_markdown: body)
      data = described_class.extract(comment)

      expect(data).to contain_exactly(
        { tag_name: "user", url: "benhalpern", options: "benhalpern", referenced_type: "User",
          referenced_id: user_record.id },
      )
    end

    it "correctly captures org_posts and explicit organization Liquid Tags into polymorphic references sequentially" do
      org = shared_org

      body = <<~MARKDOWN
        {% organization test_org %}
        {% org_posts test_org %}
      MARKDOWN

      article = Article.new(body_markdown: body)
      data = described_class.extract(article)

      expect(data).to contain_exactly(
        { tag_name: "organization", url: "test_org", options: "test_org", referenced_type: "Organization",
          referenced_id: org.id },
        { tag_name: "org_posts", url: "test_org", options: "test_org", referenced_type: "Organization",
          referenced_id: org.id },
      )
    end

    it "resolves internal DEV Article links wrapped in UnifiedEmbeds into polymorphic relationships" do
      shared_user.update_columns(username: "testuser")
      dev_article = shared_article.tap { |a| a.update_columns(path: "/testuser/#{a.slug}") }

      domain = Settings::General.app_domain || "localhost:3000"
      article_url = "http://#{domain}/testuser/#{dev_article.slug}"

      stub_request(:head, article_url).to_return(status: 200, body: "", headers: {})
      stub_request(:get, article_url).to_return(status: 200, body: "<html><head></head><body>Example</body></html>",
                                                headers: {})

      body = <<~MARKDOWN
        {% embed #{article_url} %}
      MARKDOWN

      comment = Comment.new(body_markdown: body)
      data = described_class.extract(comment)

      expect(data).to contain_exactly(
        { tag_name: "embed", url: article_url, options: article_url, referenced_type: "Article",
          referenced_id: dev_article.id },
      )
    end

    it "correctly resolves direct Comment tags into native polymorphic relationships" do
      target_comment = shared_comment

      body = <<~MARKDOWN
        {% comment #{target_comment.id_code} %}
      MARKDOWN

      parent = Comment.new(body_markdown: body)
      data = described_class.extract(parent)

      expect(data).to contain_exactly(
        { tag_name: "comment", url: target_comment.id_code, options: target_comment.id_code,
          referenced_type: "Comment", referenced_id: target_comment.id },
      )
    end

    it "correctly resolves general fallback URL embeds bypassing native OpenGraph mappings securely" do
      stub_request(:head, "https://example.com/unsupported-embed").to_return(status: 200, body: "", headers: {})
      stub_request(:get, "https://example.com/unsupported-embed").to_return(
        status: 200,
        body: "<html><head></head><body>Example</body></html>",
        headers: {},
      )

      body = <<~MARKDOWN
        {% embed https://example.com/unsupported-embed %}
      MARKDOWN

      parent = Comment.new(body_markdown: body)
      data = described_class.extract(parent)

      expect(data).to contain_exactly(
        { tag_name: "embed", url: "https://example.com/unsupported-embed",
          options: "https://example.com/unsupported-embed", referenced_type: nil, referenced_id: nil },
      )
    end

    it "batches reference resolution queries by tag type and skips tags inside codeblocks" do
      user1 = shared_user
      user2 = second_user

      body = <<~MARKDOWN
        {% user alice_embed %}
        {% user bob_embed %}
        {% user alice_embed %}
        ```
        {% user ignored_fenced_user %}
        ```
        Inline `{% user ignored_inline_user %}` tag.
      MARKDOWN

      comment = Comment.new(body_markdown: body)
      user_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        user_queries << sql if sql.include?('"users"') && !payload[:cached]
      end

      data = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.extract(comment)
      end

      expect(data).to eq(
        [
          {
            tag_name: "user",
            url: "alice_embed",
            options: "alice_embed",
            referenced_type: "User",
            referenced_id: user1.id
          },
          {
            tag_name: "user",
            url: "bob_embed",
            options: "bob_embed",
            referenced_type: "User",
            referenced_id: user2.id
          },
        ],
      )
      expect(user_queries.size).to eq(1)
    end

    it "resolves {% link %} and {% post %} tags for both user and organization articles (including legacy org slugs)" do
      shared_user.update_columns(username: "linkauthor")
      user_article = shared_article.tap { |a| a.update_columns(path: "/linkauthor/#{a.slug}") }
      shared_org.update_columns(slug: "currentorg", old_slug: "legacyorg")
      org_article = shared_org_article.tap { |a| a.update_columns(path: "/currentorg/#{a.slug}") }
      domain = Settings::General.app_domain || "localhost:3000"

      body = <<~MARKDOWN
        {% link /linkauthor/#{user_article.slug} %}
        {% post http://#{domain}/currentorg/#{org_article.slug} %}
        {% link legacyorg/#{org_article.slug} %}
      MARKDOWN

      holder = Article.new(body_markdown: body)
      data = described_class.extract(holder)

      expect(data).to contain_exactly(
        {
          tag_name: "link",
          url: "/linkauthor/#{user_article.slug}",
          options: "/linkauthor/#{user_article.slug}",
          referenced_type: "Article",
          referenced_id: user_article.id
        },
        {
          tag_name: "post",
          url: "http://#{domain}/currentorg/#{org_article.slug}",
          options: "http://#{domain}/currentorg/#{org_article.slug}",
          referenced_type: "Article",
          referenced_id: org_article.id
        },
        {
          tag_name: "link",
          url: "legacyorg/#{org_article.slug}",
          options: "legacyorg/#{org_article.slug}",
          referenced_type: "Article",
          referenced_id: org_article.id
        },
      )
    end

    it "resolves {% embed %} for organization articles, minimal mode, and subforem domains" do
      shared_org.update_columns(slug: "embedorg")
      org_article = shared_org_article.tap { |a| a.update_columns(path: "/embedorg/#{a.slug}") }
      subforem_article = shared_article
      allow(Subforem).to receive(:cached_domains).and_return(["sub.example.test"])

      domain = Settings::General.app_domain || "localhost:3000"
      org_url = "https://#{domain}#{org_article.path}"
      subforem_url = "https://sub.example.test#{subforem_article.path}"

      body = <<~MARKDOWN
        {% embed minimal #{org_url} %}
        {% embed #{subforem_url} minimal %}
      MARKDOWN

      holder = Article.new(body_markdown: body)
      data = described_class.extract(holder)

      expect(data).to contain_exactly(
        {
          tag_name: "embed",
          url: org_url,
          options: "minimal #{org_url}",
          referenced_type: "Article",
          referenced_id: org_article.id
        },
        {
          tag_name: "embed",
          url: subforem_url,
          options: "#{subforem_url} minimal",
          referenced_type: "Article",
          referenced_id: subforem_article.id
        },
      )
    end

    it "resolves {% feed %} references for organizations and tags" do
      org = shared_org.tap { |o| o.update_columns(slug: "feedorg") }
      ruby_tag = create(:tag, name: "rubyfeed")
      rails_tag = create(:tag, name: "railsfeed")

      body = <<~MARKDOWN
        {% feed org=feedorg tag=rubyfeed limit=3 %}
        {% feed tags=rubyfeed,railsfeed sort=reactions %}
      MARKDOWN

      holder = Article.new(body_markdown: body)
      data = described_class.extract(holder)

      expect(data).to contain_exactly(
        {
          tag_name: "feed",
          url: "feedorg",
          options: "org=feedorg tag=rubyfeed limit=3",
          referenced_type: "Organization",
          referenced_id: org.id
        },
        {
          tag_name: "feed",
          url: "rubyfeed",
          options: "tags=rubyfeed,railsfeed sort=reactions",
          referenced_type: "Tag",
          referenced_id: ruby_tag.id
        },
        {
          tag_name: "feed",
          url: "railsfeed",
          options: "tags=rubyfeed,railsfeed sort=reactions",
          referenced_type: "Tag",
          referenced_id: rails_tag.id
        },
      )
    end

    it "resolves {% org %} and {% devcomment %} aliases" do
      org = shared_org.tap { |o| o.update_columns(slug: "aliasorg") }
      target_comment = shared_comment

      holder = Article.new(body_markdown: "{% org aliasorg %}\n{% devcomment #{target_comment.id_code} %}")

      expect(described_class.extract(holder)).to contain_exactly(
        {
          tag_name: "org",
          url: "aliasorg",
          options: "aliasorg",
          referenced_type: "Organization",
          referenced_id: org.id
        },
        {
          tag_name: "devcomment",
          url: target_comment.id_code,
          options: target_comment.id_code,
          referenced_type: "Comment",
          referenced_id: target_comment.id
        },
      )
    end

    it "extracts embeds from body and minimized markdown on forem_markdown Billboards and skips raw mode" do
      article1 = shared_article
      article2 = shared_org_article
      org = shared_org.tap { |o| o.update_columns(slug: "bbfeedorg") }

      billboard = build(
        :billboard,
        render_mode: :forem_markdown,
        body_markdown: "{% link #{article1.path} %}\n{% feed org=bbfeedorg %}",
        minimized_body_markdown: "{% link #{article2.path} %}",
      )

      expect(described_class.extract(billboard)).to contain_exactly(
        {
          tag_name: "link",
          url: article1.path,
          options: article1.path,
          referenced_type: "Article",
          referenced_id: article1.id
        },
        {
          tag_name: "feed",
          url: "bbfeedorg",
          options: "org=bbfeedorg",
          referenced_type: "Organization",
          referenced_id: org.id
        },
        {
          tag_name: "link",
          url: article2.path,
          options: article2.path,
          referenced_type: "Article",
          referenced_id: article2.id
        },
      )

      billboard.render_mode = :raw
      expect(described_class.extract(billboard)).to eq([])
    end

    it "resolves organization-owned articles via both organization path and author username path" do
      author = second_user.tap { |u| u.update_columns(username: "orgpostauthor") }
      org = shared_org.tap { |o| o.update_columns(slug: "owningorg") }
      org_article = shared_org_article.tap { |a| a.update_columns(path: "/owningorg/#{a.slug}") }
      domain = Settings::General.app_domain || "localhost:3000"

      author_url = "https://#{domain}/#{author.username}/#{org_article.slug}"
      org_url = "https://#{domain}/#{org.slug}/#{org_article.slug}"

      holder = Article.new(
        body_markdown: "{% embed #{author_url} %}\n" \
                       "{% link /#{author.username}/#{org_article.slug} %}\n{% embed #{org_url} %}",
      )

      expect(described_class.extract(holder)).to contain_exactly(
        {
          tag_name: "embed",
          url: author_url,
          options: author_url,
          referenced_type: "Article",
          referenced_id: org_article.id
        },
        {
          tag_name: "link",
          url: "/#{author.username}/#{org_article.slug}",
          options: "/#{author.username}/#{org_article.slug}",
          referenced_type: "Article",
          referenced_id: org_article.id
        },
        {
          tag_name: "embed",
          url: org_url,
          options: org_url,
          referenced_type: "Article",
          referenced_id: org_article.id
        },
      )
      expect(described_class.derive_reference("embed", author_url)).to eq(["Article", org_article.id])
    end

    it "preserves global current-slug precedence over legacy slugs across organizations" do
      # Seed the legacy-slug holder with a smaller PK so a naive PK-ordered scan would pick the wrong org.
      current_org = second_org
      shared_org.update_columns(slug: "renamedslug", old_slug: "sharedslug")

      holder = Article.new(body_markdown: "{% feed org=sharedslug %}")

      expect(described_class.extract(holder)).to contain_exactly(
        {
          tag_name: "feed",
          url: "sharedslug",
          options: "org=sharedslug",
          referenced_type: "Organization",
          referenced_id: current_org.id
        },
      )
    end
  end
end
