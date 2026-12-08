require "rails_helper"

RSpec.describe OrganizationArticleNotice do
  let(:organization) { create(:organization) }
  let(:article) { create(:article, organization: organization, with_tags: false, with_main_image: false) }
  let(:attributes) { { message: "Version one is retired.", placement: "body" } }

  it "does not accept an issuer other than the article's organization" do
    notice = described_class.new(**attributes, article: article, organization: create(:organization))
    expect(notice).not_to be_valid
    expect(notice.errors[:organization]).to be_present
  end

  it "removes the original organization's notice on transfer but preserves the site's", :aggregate_failures do
    site_notice = article.create_site_notice!(**attributes)
    old_notice = article.create_organization_notice!(**attributes, organization: organization)
    new_organization = create(:organization)
    allow(EdgeCache::PurgeByKey).to receive(:call).and_call_original
    article.update!(organization: new_organization)

    expect(EdgeCache::PurgeByKey).to have_received(:call)
      .with(article.record_key, fallback_paths: [article.path, "#{article.path}/comments"])
    expect(described_class.exists?(old_notice.id)).to be(false)
    expect(article.visible_notices).to eq([site_notice])
    new_notice = article.create_organization_notice!(**attributes, organization: new_organization)
    expect(article.reload.visible_notices).to eq([site_notice, new_notice])
  end

  it "rejects a link without a host" do
    notice = described_class.new(**attributes, article: article, organization: organization, link_url: "https://")
    expect(notice).not_to be_valid
    expect(notice.errors[:link_url]).to be_present
  end

  it "removes notices left by any earlier organization on transfer" do
    stale_organization = create(:organization)
    stale_notice = described_class.new(**attributes, article: article, organization: stale_organization)
    stale_notice.save!(validate: false)
    article.update!(organization: create(:organization))

    expect(described_class.where(article_id: article.id)).to be_empty
  end

  it "does not show a previous organization's notice if a transfer bypasses callbacks" do
    article.create_organization_notice!(**attributes, organization: organization)
    article.update_column(:organization_id, create(:organization).id)
    expect(article.reload.visible_notices).to be_empty
  end
end
