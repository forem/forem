require "rails_helper"

RSpec.describe Billboards::RelatedCardSelector, type: :service do
  let(:article) { create(:published_article, tag_list: "javascript, sentrychallenge") }
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }

  before { FeatureFlag.enable(described_class::FEATURE_FLAG) }

  def related_card(**attributes)
    create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, approved: true, published: true,
                       type_of: :in_house, **attributes)
  end

  def reference(org)
    ArticleOrganizationReference.create!(article: article, organization: org, source: :mention)
  end

  def select(user_signed_in: false, for_article: article)
    described_class.call(billboards: Billboard.all, article: for_article&.decorate, user_signed_in: user_signed_in)
  end

  it "returns nothing while the feature flag is off" do
    FeatureFlag.disable(described_class::FEATURE_FLAG)
    reference(organization)
    related_card(organization: organization)

    expect(select).to be_nil
  end

  it "returns nothing without an article" do
    expect(select(for_article: nil)).to be_nil
  end

  it "returns the card of an organization the article references" do
    reference(organization)
    billboard = related_card(organization: organization)
    related_card(organization: other_organization)

    expect(select).to eq(billboard)
  end

  it "ignores billboards in other placement areas" do
    reference(organization)
    create(:billboard, placement_area: "post_sidebar", organization: organization, approved: true, published: true)

    expect(select).to be_nil
  end

  it "ignores unapproved and expired cards" do
    reference(organization)
    related_card(organization: organization, approved: false)
    related_card(organization: organization).update_column(:expires_at, 1.hour.ago)

    expect(select).to be_nil
  end

  it "never serves a card that sets viewer targeting the selector doesn't evaluate" do
    reference(organization)
    segment = AudienceSegment.create!(type_of: :manual)
    related_card(organization: organization, audience_segment: segment)
    related_card(organization: organization, requires_cookies: true)
    related_card(organization: organization, target_role_names: ["admin"])
    related_card(organization: organization, exclude_role_names: ["trusted"])
    related_card(organization: organization, browser_context: :mobile_in_app)
    related_card(organization: organization, exclude_article_ids: [article.id])

    expect(select(user_signed_in: true)).to be_nil
  end

  it "still serves an untargeted card next to targeted ones" do
    reference(organization)
    related_card(organization: organization, requires_cookies: true)
    billboard = related_card(organization: organization)

    expect(select(user_signed_in: true)).to eq(billboard)
  end

  it "returns the card of an upcoming Event that shares a tag with the article" do
    event = create(:event, published: true, tags_array: ["sentrychallenge"],
                           start_time: 1.day.ago, end_time: 1.day.from_now)
    billboard = related_card(event: event, organization: nil)

    expect(select).to eq(billboard)
  end

  it "ignores Events that have ended or share no tag" do
    ended = create(:event, published: true, tags_array: ["javascript"], start_time: 3.days.ago, end_time: 1.day.ago)
    unrelated = create(:event, published: true, tags_array: ["ruby"], start_time: 1.day.ago, end_time: 1.day.from_now)
    related_card(event: ended, organization: nil)
    related_card(event: unrelated, organization: nil)

    expect(select).to be_nil
  end

  it "prefers paid cards, then Event cards, then organization cards", :aggregate_failures do
    reference(organization)
    reference(other_organization)
    event = create(:event, published: true, tags_array: ["javascript"], start_time: 1.day.ago,
                           end_time: 1.day.from_now)
    standard = related_card(organization: organization)
    event_card = related_card(event: event, organization: nil)
    paid = related_card(organization: other_organization, type_of: :external)

    expect(select).to eq(paid)
    paid.update!(approved: false)
    expect(select).to eq(event_card)
    event_card.update!(approved: false)
    expect(select).to eq(standard)
  end

  it "leaves out paid cards on articles whose authors opt out of adjacent sponsors" do
    article.user.setting.update!(permit_adjacent_sponsors: false)
    reference(organization)
    related_card(organization: organization, type_of: :external)

    expect(select).to be_nil
  end

  it "respects the signed-in audience of a card", :aggregate_failures do
    reference(organization)
    billboard = related_card(organization: organization, display_to: :logged_in)

    expect(select(user_signed_in: false)).to be_nil
    expect(select(user_signed_in: true)).to eq(billboard)
  end

  it "is what Billboard.for_display serves for the related placement area" do
    reference(organization)
    billboard = related_card(organization: organization)

    expect(Billboard.for_display(area: Billboard::RELATED_PLACEMENT, user_signed_in: false,
                                 article: article.decorate)).to eq(billboard)
  end
end
