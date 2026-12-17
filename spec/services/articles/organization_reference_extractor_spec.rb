require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::OrganizationReferenceExtractor, type: :service do
  # Group setup runs before the per-example subforem reset. Re-fetch the
  # organizations so slug and verification changes stay local to each example.
  let_it_be(:sentry, refind: true) do
    RequestStore.clear!
    create(:published_article, organization: create(:organization, slug: "sentry")).organization
  end
  let_it_be(:strapi, refind: true) do
    create(:published_article, organization: create(:organization, slug: "strapi")).organization
  end
  let(:domains) { ["dev.to"] }

  def extract(body, organization_id: nil)
    article = Article.new(body_markdown: body, organization_id: organization_id)
    described_class.call(article, domains: domains)
  end

  it "finds organization embeds" do
    expect(extract("{% organization sentry %}\n\n{% org strapi %}"))
      .to eq(sentry.id => ["embed"], strapi.id => ["embed"])
  end

  it "counts an embed by URL as both an embed and a link" do
    expect(extract("{% org https://dev.to/strapi %}")).to eq(strapi.id => %w[embed link])
  end

  it "finds links to the organization's page and posts on this Forem" do
    body = "Read [their guide](https://dev.to/sentry/fix-it-faster-1abc) and https://www.dev.to/strapi."
    expect(extract(body)).to eq(sentry.id => ["link"], strapi.id => ["link"])
  end

  it "ignores relative links, which cross-posts copy from the author's own site", :aggregate_failures do
    expect(extract("See [Sentry](/sentry) for more.")).to eq({})
    expect(extract("See [Sentry][org] for more.\n\n[org]: /sentry")).to eq({})
  end

  it "ignores links to other pages under an organization's slug" do
    expect(extract("Upload it at https://dev.to/sentry/new or https://dev.to/strapi/settings/billing")).to eq({})
  end

  it "uses link destinations, not nested URLs, image sources or partial path matches", :aggregate_failures do
    expect(extract("[docs](https://example.com/?next=https://dev.to/strapi) ![logo](https://dev.to/sentry)")).to eq({})
    expect(extract("https://dev.to/sentry.json and https://dev.to/strapi/post-1/more")).to eq({})
    expect(extract("[read][org]\n\n[org]: https://dev.to/sentry/?ref=article#latest")).to eq(sentry.id => ["link"])
  end

  it "uses the configured Forem domains and skips invalid links without losing other references" do
    body = '<a href="https://[broken">Ignore</a> [See](https://other.test/strapi) [org](https://dev.to/sentry)'
    expect(described_class.call(Article.new(body_markdown: body), domains: ["other.test"])).to eq(strapi.id => ["link"])
  end

  it "resolves legacy organization slugs with current-slug precedence", :aggregate_failures do
    strapi.update!(slug: "strapi-new")
    expect(extract("{% org strapi %}")).to eq(strapi.id => ["embed"])
    expect(extract("See [old](https://dev.to/strapi)")).to eq(strapi.id => ["link"])
  end

  it "does not fall back to an old slug when the current owner is ineligible or the author", :aggregate_failures do
    strapi.update!(slug: "strapi-new")
    owner = create(:organization, slug: "strapi")
    expect(extract("@strapi")).to eq({})

    owner.update!(verified: true)
    expect(extract("@strapi", organization_id: owner.id)).to eq({})
    expect(extract("@strapi")).to eq(owner.id => ["mention"])
  end

  it "finds @slug mentions" do
    expect(extract("Thanks to @sentry for the traces.")).to eq(sentry.id => ["mention"])
  end

  it "requires the whole mention token even when a package starts with digits or underscores" do
    expect(extract("Install @sentry/123-tool, @sentry/3d and @strapi/_node.")).to eq({})
  end

  it "ignores code and attributes in inline HTML, but reads visible prose" do
    body = '<code>@sentry</code><span title="@sentry">Thanks, (@strapi)!</span>'
    expect(extract(body)).to eq(strapi.id => ["mention"])
  end

  it "does not count a draft as an organization's first published article", :aggregate_failures do
    org = create(:organization, slug: "exampleorg")
    create(:unpublished_article, organization: org)
    expect(extract("@exampleorg")).to eq({})

    create(:published_article, organization: org)
    expect(extract("@exampleorg")).to eq(org.id => ["mention"])
  end

  it "ignores email domains, npm scopes and CSS at-rules written like mentions", :aggregate_failures do
    keyframes = create(:organization, slug: "keyframes", verified: true)

    expect(extract("Use your @sentry.io address, not a personal @strapi.com one.")).to eq({})
    expect(extract("Install @sentry/node and @strapi/strapi.")).to eq({})
    expect(extract("The steam rises with CSS @keyframes.").keys).not_to include(keyframes.id)
    expect(extract("Thanks to @sentry.")).to eq(sentry.id => ["mention"])
  end

  it "ignores unverified organizations without posts, and keeps verified ones", :aggregate_failures do
    sentry.articles.update_all(published: false)
    expect(extract("Thanks to @sentry")).to eq({})

    sentry.update_column(:verified, true)
    expect(extract("Thanks to @sentry")).to eq(sentry.id => ["mention"])
  end

  it "records every way an organization is referenced" do
    expect(extract("@sentry wrote https://dev.to/sentry/post-1")).to eq(sentry.id => %w[link mention])
  end

  it "ignores links to other sites and email addresses" do
    body = "https://example.com/sentry and help@sentry.io and https://dev.to.evil.com/sentry"
    expect(extract(body)).to eq({})
  end

  it "ignores slugs inside fenced, indented, unclosed, and multi-backtick code", :aggregate_failures do
    body = <<~MARKDOWN
      `@sentry` and `` `@strapi` ``

      ````
      ```
      @sentry
      ```
      ````

          @strapi

      ```
      {% organization strapi %}
      https://dev.to/sentry
    MARKDOWN
    expect(extract(body)).to eq({})
  end

  it "ignores slugs that are not organizations" do
    user = create(:user)
    expect(extract("Hi @#{user.username} and https://dev.to/#{user.username}")).to eq({})
  end

  it "never references the article's own organization" do
    expect(extract("@sentry and @strapi", organization_id: sentry.id)).to eq(strapi.id => ["mention"])
  end

  describe "plain-text names" do
    let_it_be(:temporal, refind: true) do
      create(:organization, name: "Temporal Technologies", slug: "temporalio", verified: true)
    end

    it "finds a verified organization's exact name in the text" do
      expect(extract("We moved our cron jobs to Temporal Technologies last month."))
        .to eq(temporal.id => ["plain_text"])
    end

    it "is case-sensitive and ignores names inside code and URLs" do
      body = "temporal technologies\n\n`Temporal Technologies`\n\n[docs](https://x.io/Temporal Technologies)"
      expect(extract(body)).to eq({})
    end

    it "does not join words across punctuation or paragraph breaks", :aggregate_failures do
      expect(extract("Temporal\n\nTechnologies")).to eq({})
      expect(extract("Temporal, Technologies")).to eq({})
      expect(extract("Temporal. Technologies")).to eq({})
    end

    it "matches verified names with trailing punctuation or camelCase", :aggregate_failures do
      acme = create(:organization, name: "Acme Inc.", slug: "acme-inc", verified: true)
      ebay = create(:organization, name: "eBay", slug: "ebay-org", verified: true)

      expect(extract("We use Acme Inc. and eBay every day.")).to eq(
        acme.id => ["plain_text"],
        ebay.id => ["plain_text"],
      )
      expect(extract("We use ebay every day.")).to eq({})
    end

    it "ignores unverified organizations" do
      temporal.update_column(:verified, false)
      expect(extract("We use Temporal Technologies.")).to eq({})
    end

    it "ignores names that are also supported tags without consuming the result cap" do
      stub_const("#{described_class}::MAX_ORGANIZATIONS", 1)
      go = create(:organization, name: "Go", slug: "golang-org", verified: true)
      create(:tag, name: "rust", supported: true)
      rust = create(:organization, name: "Rust", slug: "rust-org", verified: true)

      expect(extract("Go and Rust and Temporal Technologies.")).to eq(temporal.id => ["plain_text"])
      expect(extract("Go and Rust are both fine.").keys).not_to include(go.id, rust.id)
    end

    it "adds the source to an explicit reference and keeps explicit references within the cap",
       :aggregate_failures do
      stub_const("#{described_class}::MAX_ORGANIZATIONS", 2)
      create(:organization, name: "Extra Corp", slug: "extra-corp", verified: true)

      references = extract("@sentry and @temporalio wrote about Temporal Technologies and Extra Corp.")

      expect(references.keys).to contain_exactly(sentry.id, temporal.id)
      expect(references[temporal.id]).to eq(%w[mention plain_text])
    end
  end
end
