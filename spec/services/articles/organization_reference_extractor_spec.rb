require "rails_helper"

RSpec.describe Articles::OrganizationReferenceExtractor, type: :service do
  let!(:sentry) { create(:organization, slug: "sentry", articles_count: 1) }
  let!(:strapi) { create(:organization, slug: "strapi", articles_count: 1) }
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

  it "resolves legacy organization slugs with current-slug precedence", :aggregate_failures do
    strapi.update!(slug: "strapi-new")
    expect(extract("{% org strapi %}")).to eq(strapi.id => ["embed"])
    expect(extract("See [old](https://dev.to/strapi)")).to eq(strapi.id => ["link"])
  end

  it "finds @slug mentions" do
    expect(extract("Thanks to @sentry for the traces.")).to eq(sentry.id => ["mention"])
  end

  it "ignores email domains, npm scopes and CSS at-rules written like mentions", :aggregate_failures do
    keyframes = create(:organization, slug: "keyframes", articles_count: 1)

    expect(extract("Use your @sentry.io address, not a personal @strapi.com one.")).to eq({})
    expect(extract("Install @sentry/node and @strapi/strapi.")).to eq({})
    expect(extract("The steam rises with CSS @keyframes.").keys).not_to include(keyframes.id)
    expect(extract("Thanks to @sentry.")).to eq(sentry.id => ["mention"])
  end

  it "ignores unverified organizations without posts, and keeps verified ones", :aggregate_failures do
    sentry.update_column(:articles_count, 0)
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
    let!(:temporal) { create(:organization, name: "Temporal Technologies", slug: "temporalio", verified: true) }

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
