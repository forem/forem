require "rails_helper"

RSpec.describe "RelatedCards" do
  let(:article) { create(:published_article) }
  let(:organization) { create(:organization) }

  before do
    FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
    ArticleOrganizationReference.create!(article: article, organization: organization, source: :mention)
  end

  it "renders the selected billboard, edge-cached and without cookies", :aggregate_failures do
    billboard = create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, organization: organization,
                                   approved: true, published: true, body_markdown: "Related to the post")

    get related_card_path(article.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Related to the post", "data-id=\"#{billboard.id}\"")
    expect(response.headers["Surrogate-Key"]).to eq("related-card-#{article.id}")
    expect(response.headers["Set-Cookie"]).to be_blank
  end

  it "renders nothing when nothing matches" do
    get related_card_path(article.id)

    expect(response.body).to be_empty
  end

  it "renders nothing for an unpublished article" do
    article.update_column(:published, false)

    get related_card_path(article.id)

    expect(response.body).to be_empty
  end
end
