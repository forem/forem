require "rails_helper"

RSpec.describe Articles::OrganizationReferenceExtractor, type: :service do
  let!(:sentry) { create(:organization, slug: "sentry") }
  let!(:strapi) { create(:organization, slug: "strapi") }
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

  it "finds relative links to the organization's page" do
    expect(extract("See [Sentry](/sentry) for more.")).to eq(sentry.id => ["link"])
  end

  it "finds @slug mentions" do
    expect(extract("Thanks to @sentry for the traces.")).to eq(sentry.id => ["mention"])
  end

  it "records every way an organization is referenced" do
    expect(extract("@sentry wrote https://dev.to/sentry/post-1")).to eq(sentry.id => %w[link mention])
  end

  it "ignores links to other sites and email addresses" do
    body = "https://example.com/sentry and help@sentry.io and https://dev.to.evil.com/sentry"
    expect(extract(body)).to eq({})
  end

  it "ignores slugs inside code" do
    body = "`@sentry`\n\n```\n{% organization strapi %}\nhttps://dev.to/sentry\n```\n"
    expect(extract(body)).to eq({})
  end

  it "ignores slugs that are not organizations" do
    user = create(:user)
    expect(extract("Hi @#{user.username} and https://dev.to/#{user.username}")).to eq({})
  end

  it "never references the article's own organization" do
    expect(extract("@sentry and @strapi", organization_id: sentry.id)).to eq(strapi.id => ["mention"])
  end
end
