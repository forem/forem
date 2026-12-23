require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "RelatedCards" do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:published_article, user: author) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:organization_reference) do
    ArticleOrganizationReference.create!(article: article, organization: organization, source: :mention)
  end
  let_it_be(:reader, refind: true) { create(:user, :without_profile, profile_image: nil) }

  before do
    FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
  end

  it "renders the selected billboard, edge-cached and without cookies", :aggregate_failures do
    billboard = create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, organization: organization,
                                   approved: true, published: true, body_markdown: "Related to the post")

    get related_card_path(article.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Related to the post", "data-id=\"#{billboard.id}\"")
    expect(response.headers["Surrogate-Key"].split).to contain_exactly(
      "related-card-#{article.id}", article.record_key, billboard.record_key, organization.record_key
    )
    expect(response.headers["Cache-Control"]).to eq("public, no-cache")
    expect(response.headers["Set-Cookie"]).to be_blank
  end

  it "edge-caches signed-in requests without setting cookies or querying users", :aggregate_failures do
    create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, organization: organization,
                       approved: true, published: true, body_markdown: "Related to the post")
    login_as(reader, scope: :user, run_callbacks: false)
    cookies["remember_user_token"] = "token"

    user_queries = 0
    callback = lambda do |_name, _start, _finish, _id, payload|
      user_queries += 1 if payload[:sql].include?('FROM "users"')
    end

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      get related_card_path(article.id)
    end

    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to eq("public, no-cache")
    expect(response.headers["Surrogate-Control"]).to include("max-age=")
    expect(response.headers["Set-Cookie"]).to be_blank
    expect(user_queries).to eq(0)
  end

  it "never edge-caches a response that sets cookies", :aggregate_failures do
    create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, organization: organization,
                       approved: true, published: true, body_markdown: "Related to the post")
    login_as(reader, scope: :user, event: :authentication)

    get related_card_path(article.id)

    expect(response).to have_http_status(:ok)
    expect(response.headers["Set-Cookie"]).to include("remember_user_token")
    expect(response.headers["Surrogate-Control"]).to be_nil
    expect(response.headers["Cache-Control"]).not_to include("public")
  end

  it "renders nothing for invalid or out-of-range article IDs", :aggregate_failures do
    get related_card_path("not-a-number")
    expect(response).to have_http_status(:ok)
    expect(response.body).to be_empty

    get related_card_path("999999999999999999999999999")
    expect(response).to have_http_status(:ok)
    expect(response.body).to be_empty
  end

  it "renders nothing when DISABLE_BILLBOARDS is enabled" do
    create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, organization: organization,
                       approved: true, published: true, body_markdown: "Related to the post")
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("DISABLE_BILLBOARDS").and_return("yes")

    get related_card_path(article.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to be_empty
  end

  it "renders nothing when nothing matches" do
    ArticleOrganizationReference.delete_all

    get related_card_path(article.id)

    expect(response.body).to be_empty
  end

  it "renders nothing for an unpublished article" do
    article.update_column(:published, false)

    get related_card_path(article.id)

    expect(response.body).to be_empty
  end
end
