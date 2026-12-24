require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "RelatedCards for organizations" do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:published_article, user: author) }
  let_it_be(:organization, refind: true) do
    create(:organization, name: "Temporal", tag_line: "Open-source durable execution",
                          summary: "Durable execution for everyone.", github_username: "temporalio",
                          header_cta: { "text" => "Read the Docs", "url" => "https://docs.temporal.io" })
  end
  let_it_be(:organization_reference) do
    ArticleOrganizationReference.create!(article: article, organization: organization, source: :mention)
  end

  before do
    FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
  end

  def card_html
    get related_card_path(article.id)
    Nokogiri::HTML(response.body)
  end

  def make_pro(org)
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])
  end

  it "renders the standard card from the organization without storing a billboard", :aggregate_failures do
    expect { card_html }.not_to change(Billboard, :count)

    html = card_html
    expect(html.at_css("details[data-related-organization][open] > summary").text).to include("Related organization")
    expect(html.at_css("summary .rel-card-frame__collapsed-label strong").text).to eq("Temporal")
    expect(html.at_css("summary .rel-card-frame__meta").text.strip).to eq("Related")
    expect(html.css("summary [hidden]").map(&:name)).to eq(%w[img span])
    expect(html.text).to include("Related organization", "Temporal", "Durable execution for everyone.", "View page")
    expect(html.text).not_to include("Promoted", "Open-source durable execution", "Read the Docs")
    expect(html.at_css(".follow-action-button")["data-info"]).to include("\"className\":\"Organization\"")
    expect(html.at_css("[data-display-unit]")).to be_nil
    expect(html.at_css("[data-promoted-related-card]")).to be_nil
    expect(response.headers["Surrogate-Key"].split).to contain_exactly(
      "related-card-#{article.id}", article.record_key, organization.record_key
    )
  end

  it "shows public post count rather than drafts or open-source label on standard cards", :aggregate_failures do
    organization.update!(directory_categories: ["open_source"])
    create(:unpublished_article, organization: organization, user: author)

    html = card_html

    expect(html.text).to include("0 posts")
    expect(html.text).not_to include("1 post", "Open source project")
  end

  it "pairs the collapsed name with a decorative copy of the organization's logo", :aggregate_failures do
    html = card_html
    logo = html.at_css("summary img")

    expect(logo["src"]).to eq(html.at_css(".rel-card__logo")["src"])
    expect(logo["alt"]).to eq("")
    expect([logo["width"], logo["height"]]).to eq(%w[36 36])
  end

  it "purges the organization's cached cards only once a hide commits", :aggregate_failures do
    allow(Organizations::BustCacheWorker).to receive(:perform_async)

    Organization.transaction do
      organization.update!(related_cards_hidden: true)
      expect(Organizations::BustCacheWorker).not_to have_received(:perform_async)
    end
    expect(Organizations::BustCacheWorker).to have_received(:perform_async).with(organization.id, organization.slug)
  end

  it "drops the purge when the hide rolls back" do
    organization
    allow(Organizations::BustCacheWorker).to receive(:perform_async)

    Organization.transaction do
      organization.update!(related_cards_hidden: true)
      raise ActiveRecord::Rollback
    end
    expect(Organizations::BustCacheWorker).not_to have_received(:perform_async)
  end

  it "stops showing the card once an admin hides the organization's related cards" do
    organization.update!(related_cards_hidden: true)

    expect(card_html.text).not_to include("Temporal")
  end

  it "shows the organization's current details" do
    card_html
    organization.update!(summary: "Now with more durability.")

    expect(card_html.text).to include("Now with more durability.")
  end

  context "with a Pro organization" do
    let_it_be(:pro_author, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:pro_article, refind: true) do
      create(:published_article, organization: organization, user: pro_author, title: "Durable MCP Gateway")
    end

    before do
      make_pro(organization)
    end

    it "renders the featured company card, labelled Promoted, and excludes spam-authored posts", :aggregate_failures do
      spammer = create(:user, :spam, :without_profile, profile_image: nil)
      create(:published_article, organization: organization, user: spammer, title: "Spam Promo Post")

      html = card_html

      expect(html.text).to include("Promoted", "Open-source durable execution", "Latest from Temporal",
                                   "Durable MCP Gateway")
      expect(html.text).not_to include("Spam Promo Post")
      expect(html.at_css("[data-promoted-related-card='true']")).to be_present
      expect(html.at_css("summary .rel-card-frame__collapsed-label strong").text).to eq("Temporal")
      expect(html.at_css("summary .rel-card-frame__meta").text).to include("Related", "Promoted")
      expect(html.at_css("summary .crayons-bb__indicator").text).to eq("Promoted")
      expect(html.at_css("a[href^='https://docs.temporal.io']").text).to eq("Read the Docs")
      expect(html.at_css(".follow-action-button")).to be_present
    end

    it "renders the open source variant with a follow button and the GitHub account", :aggregate_failures do
      organization.update!(directory_categories: ["open_source"])

      html = card_html

      expect(html.text).to include("Open source project", "github.com/temporalio", "View page")
      expect(html.text).not_to include("Read the Docs")
      expect(html.at_css(".follow-action-button")).to be_present
    end

    it "omits a dropdown header CTA that has no single URL and falls back to View page", :aggregate_failures do
      organization.update!(
        header_cta: {
          "text" => "Resources",
          "links" => [{ "text" => "Docs", "url" => "https://docs.temporal.io" }]
        },
        cta_button_text: nil,
        cta_button_url: nil,
      )

      html = card_html

      expect(html.text).to include("View page")
      expect(html.text).not_to include("Resources")
      expect(html.at_css(".rel-card__actions a[href='']")).to be_nil
    end

    it "prefers a Pro organization over a standard one" do
      standard = create(:organization, name: "Standard Org")
      ArticleOrganizationReference.create!(article: article, organization: standard, source: :mention)

      expect(card_html.text).to include("Temporal")
    end

    it "omits featured cards and falls back to a standard card next to authors who opt out of sponsors",
       :aggregate_failures do
      article.user.setting.update!(permit_adjacent_sponsors: false)
      expect(card_html.text).not_to include("Temporal")

      standard = create(:organization, name: "Standard Org")
      ArticleOrganizationReference.create!(article: article, organization: standard, source: :mention)
      expect(card_html.text).to include("Standard Org")
    end
  end

  it "lets an admin-made billboard for the organization win" do
    create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, organization: organization,
                       approved: true, published: true, body_markdown: "Hand-made card")

    expect(card_html.text).to include("Hand-made card")
  end
end
