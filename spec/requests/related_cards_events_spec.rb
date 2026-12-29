require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "RelatedCards for Events" do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:published_article, user: author, tag_list: "aws, serverless") }
  let_it_be(:event, refind: true) do
    create(:event, title: "In the Field, w/ AWS", description: "Join AWS live for In the Field.",
                   tags_array: %w[serverless], start_time: 1.day.from_now, end_time: 2.days.from_now)
  end

  before { FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG) }

  def card_html
    get related_card_path(article.id)
    Nokogiri::HTML(response.body)
  end

  def reference(organization)
    ArticleOrganizationReference.create!(article: article, organization: organization, source: :mention)
  end

  it "renders the card of an upcoming Event sharing a tag, without storing a billboard", :aggregate_failures do
    expect { card_html }.not_to change(Billboard, :count)

    html = card_html
    expect(html.text).to include("#{Settings::Community.community_name} Live Events", "In the Field, w/ AWS",
                                 "Live stream", "Join AWS live for In the Field.", "Event details")
    expect(html.at_css("a.crayons-btn")["href"]).to eq(event.path)
    expect(html.at_css(".rel-card__date")["aria-hidden"]).to be_nil
    expect(response.headers["Surrogate-Key"].split).to contain_exactly(
      "related-card-#{article.id}", article.record_key, event.record_key
    )
  end

  it "renders the challenge variant for a challenge", :aggregate_failures do
    event.update!(type_of: :challenge, title: "Sentry Challenge")

    html = card_html

    expect(html.text).to include("#{Settings::Community.community_name} Challenges", "Sentry Challenge", "Ends ",
                                 "#serverless", "Join the challenge")
  end

  it "leaves out Events that have ended, are unpublished or share no tag", :aggregate_failures do
    event.update!(start_time: 3.days.ago, end_time: 1.day.ago)
    expect(card_html.text).to be_empty

    event.update!(start_time: 1.day.from_now, end_time: 2.days.from_now, published: false)
    expect(card_html.text).to be_empty

    event.update!(published: true, tags_array: ["ruby"])
    expect(card_html.text).to be_empty
  end

  it "renders Event text as text" do
    event.update!(title: "<em>Demo</em>", description: "<script>alert(1)</script>")

    html = card_html

    expect(html.text).to include("<em>Demo</em>", "<script>alert(1)</script>")
    expect(html.css(".rel-card em, .rel-card script")).to be_empty
  end

  it "ranks a Pro organization's card first, then the Event, then a standard organization", :aggregate_failures do
    pro = create(:organization, name: "Pro Org")
    standard = create(:organization, name: "Standard Org")
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[pro])
    reference(pro)
    reference(standard)

    expect(card_html.text).to include("Pro Org")
    ArticleOrganizationReference.where(organization: pro).delete_all
    expect(card_html.text).to include("In the Field, w/ AWS")
    event.update!(published: false)
    expect(card_html.text).to include("Standard Org")
  end

  it "keeps an admin-made Event billboard in the related slot out of broadcast scheduling", :aggregate_failures do
    event.update!(broadcast_config: :tagged_broadcast, start_time: 1.day.ago, end_time: 1.day.from_now)
    billboard = create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, event: event, organization: nil,
                                   approved: false, published: true)

    Events::ManageBroadcastBillboardsWorker.new.perform

    expect(billboard.reload).to have_attributes(approved: false, published: true)

    # Teardown path also leaves approved related-slot Event billboards alone even when the Event
    # is no longer broadcasting.
    event.update!(broadcast_config: :no_broadcast)
    billboard.update!(approved: true, published: true)
    broadcast_bb = create(:billboard, placement_area: "feed_first", event: event, organization: nil,
                                      approved: true, published: true)

    Events::ManageBroadcastBillboardsWorker.new.perform

    expect(billboard.reload).to have_attributes(approved: true, published: true)
    expect(broadcast_bb.reload.approved).to be(false)
  end
end
