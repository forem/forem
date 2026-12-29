require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Billboards::RelatedCardSelector, type: :service do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    create(:published_article, user: author, tag_list: "javascript, sentrychallenge")
  end
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:other_organization, refind: true) { create(:organization) }

  before { FeatureFlag.enable(described_class::FEATURE_FLAG) }

  def related_card(**attributes)
    create(:billboard, placement_area: Billboard::RELATED_PLACEMENT, approved: true, published: true,
                       type_of: :in_house, **attributes)
  end

  def reference(org)
    ArticleOrganizationReference.create!(article: article, organization: org, source: :mention)
  end

  def select(for_article: article)
    described_class.call(article: for_article&.decorate)
  end

  def count_sql(pattern, &block)
    count = 0
    cb = ->(*, payload) { count += 1 if payload[:sql].match?(pattern) }
    [ActiveSupport::Notifications.subscribed(cb, "sql.active_record", &block), count]
  end

  # Referenced organizations also get a card rendered from the organization; these examples are
  # about which billboard wins.
  def selected_billboard
    card = select
    card if card.is_a?(Billboard)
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

    expect(selected_billboard).to eq(billboard)
  end

  it "matches organizations whose related tags the article carries" do
    organization.update!(related_tag_names: ["sentrychallenge"])
    other_organization.update!(related_tag_names: ["rust"])
    billboard = related_card(organization: organization)
    related_card(organization: other_organization)

    expect(selected_billboard).to eq(billboard)
  end

  it "renders the card of an organization matched by a related tag" do
    organization.update!(related_tag_names: ["javascript"])

    expect(select).to have_attributes(class: Organizations::RelatedCard, organization: organization)
  end

  it "never matches the article's own organization by a related tag" do
    organization.update!(related_tag_names: ["javascript"])
    article.update_column(:organization_id, organization.id)

    expect(select).to be_nil
  end

  it "ranks an organization the article references above a Pro organization matched only by a tag" do
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[other_organization])
    other_organization.update!(related_tag_names: ["javascript"])
    reference(organization)

    expect(select).to have_attributes(class: Organizations::RelatedCard, organization: organization)
  end

  it "leaves out organizations whose related cards an admin hid, billboards included" do
    reference(organization)
    organization.update!(related_tag_names: ["javascript"], related_cards_hidden: true)
    related_card(organization: organization)

    expect(select).to be_nil
  end

  it "falls back to the Event card when a hidden organization's billboard also names the Event", :aggregate_failures do
    event = create(:event, published: true, tags_array: ["sentrychallenge"],
                           start_time: 1.day.ago, end_time: 1.day.from_now)
    related_card(organization: organization, event: event)
    organization.update!(related_cards_hidden: true)

    expect(select).to have_attributes(class: Events::RelatedCard, event: event)

    ownerless = related_card(event: event, organization: nil)
    expect(select).to eq(ownerless)
  end

  it "ranks a Pro organization first among many matched by a tag, loading only the one it shows",
     :aggregate_failures do
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[other_organization])
    create_list(:organization, 3, related_tag_names: ["javascript"])
    other_organization.update!(related_tag_names: ["javascript"])
    allow(Organizations::RelatedCard).to receive(:new).and_call_original

    expect(select).to have_attributes(organization: other_organization, featured?: true)
    expect(Organizations::RelatedCard).to have_received(:new).once
  end

  it "picks a standard organization matched by a tag next to authors who opt out of sponsors" do
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[other_organization])
    [organization, other_organization].each { |org| org.update!(related_tag_names: ["javascript"]) }
    article.user.setting.update!(permit_adjacent_sponsors: false)

    expect(select(for_article: article.reload)).to have_attributes(organization: organization, featured?: false)
  end

  it "leaves out a referenced organization hidden after its id was read" do
    reference(organization)
    selector = described_class.new(article: article.decorate)
    selector.__send__(:referenced_organization_ids)
    organization.update!(related_cards_hidden: true)

    expect(selector.call).to be_nil
  end

  context "when the Pro flag also follows a rule beyond single organizations" do
    let(:pro_ids) { [] }

    before do
      ids = pro_ids
      Flipper.register(:related_card_test_pro) { |actor| ids.include?(actor.flipper_id) }
      FeatureFlag.add(:org_readme)
      Flipper.enable_group(:org_readme, :related_card_test_pro)
      stub_const("Organizations::RelatedCard::FEATURED_SAMPLE_SIZE", 1)
    end

    after { Flipper.unregister_groups }

    it "lets the rule read the organization's attributes" do
      Flipper.register(:related_card_test_verified) { |actor| actor.respond_to?(:verified?) && actor.verified? }
      Flipper.enable_group(:org_readme, :related_card_test_verified)
      other_organization.update!(related_tag_names: ["javascript"], verified: true)

      expect(select).to have_attributes(organization: other_organization, featured?: true)
    end

    it "keeps an organization enabled on its own even when the sample misses it" do
      stub_const("Organizations::RelatedCard::FEATURED_SAMPLE_BATCHES", 1)
      create_list(:organization, 3, related_tag_names: ["javascript"])
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[other_organization])
      other_organization.update!(related_tag_names: ["javascript"])

      expect(select).to have_attributes(organization: other_organization, featured?: true)
    end

    it "looks past the first batch for a standard organization next to authors who opt out of sponsors" do
      pros = create_list(:organization, 2, related_tag_names: ["javascript"])
      pro_ids.concat(pros.map(&:id))
      organization.update!(related_tag_names: ["javascript"])
      article.user.setting.update!(permit_adjacent_sponsors: false)

      expect(select(for_article: article.reload)).to have_attributes(organization: organization, featured?: false)
    end
  end

  it "ranks a tag-matched organization's billboard below referenced organizations and Events", :aggregate_failures do
    other_organization.update!(related_tag_names: ["javascript"])
    tagged_billboard = related_card(organization: other_organization, type_of: :external)
    reference(organization)

    expect(select).to have_attributes(class: Organizations::RelatedCard, organization: organization)

    ArticleOrganizationReference.delete_all
    event = create(:event, published: true, tags_array: ["sentrychallenge"],
                           start_time: 1.day.ago, end_time: 1.day.from_now)
    expect(select).to have_attributes(class: Events::RelatedCard, event: event)

    event.update!(end_time: 1.hour.ago, start_time: 2.hours.ago)
    expect(select).to eq(tagged_billboard)
  end

  it "ignores billboards in other placement areas" do
    reference(organization)
    create(:billboard, placement_area: "post_sidebar", organization: organization, approved: true, published: true)

    expect(selected_billboard).to be_nil
  end

  it "ignores unapproved and expired cards" do
    reference(organization)
    related_card(organization: organization, approved: false)
    related_card(organization: organization).update_column(:expires_at, 1.hour.ago)

    expect(selected_billboard).to be_nil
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

    expect(selected_billboard).to be_nil
  end

  it "still serves an untargeted card next to targeted ones" do
    reference(organization)
    related_card(organization: organization, requires_cookies: true)
    billboard = related_card(organization: organization)

    expect(selected_billboard).to eq(billboard)
  end

  it "serves untargeted cards even when nullable array columns are NULL" do
    reference(organization)
    billboard = related_card(organization: organization)
    billboard.update_columns(
      target_role_names: nil,
      exclude_role_names: nil,
      target_geolocations: nil,
      exclude_article_ids: nil,
      include_subforem_ids: nil,
    )

    expect(selected_billboard).to eq(billboard)
  end

  it "returns the card of an upcoming Event that shares a tag with the article" do
    event = create(:event, published: true, tags_array: ["sentrychallenge"],
                           start_time: 1.day.ago, end_time: 1.day.from_now)
    billboard = related_card(event: event, organization: nil)

    expect(selected_billboard).to eq(billboard)
  end

  it "ignores Events that have ended or share no tag" do
    ended = create(:event, published: true, tags_array: ["javascript"], start_time: 3.days.ago, end_time: 1.day.ago)
    unrelated = create(:event, published: true, tags_array: ["ruby"], start_time: 1.day.ago, end_time: 1.day.from_now)
    related_card(event: ended, organization: nil)
    related_card(event: unrelated, organization: nil)

    expect(selected_billboard).to be_nil
  end

  it "does not suggest a challenge from the generic devchallenge tag alone" do
    post = create(:published_article, user: author, tag_list: "devchallenge")
    create(:event, type_of: :challenge, published: true, tags_array: %w[devchallenge presagechallenge],
                   start_time: 1.day.ago, end_time: 1.day.from_now)

    expect(select(for_article: post)).to be_nil
  end

  it "matches the specific challenge even when another challenge has a related billboard" do
    post = create(:published_article, user: author, tag_list: "devchallenge, openclawchallenge, ai, security")
    presage = create(:event, type_of: :challenge, published: true, tags_array: %w[devchallenge presagechallenge],
                             start_time: 1.day.ago, end_time: 1.day.from_now)
    openclaw = create(:event, type_of: :challenge, published: true, tags_array: %w[devchallenge openclawchallenge],
                              start_time: 1.day.ago, end_time: 1.day.from_now)
    related_card(event: presage, organization: nil)

    expect(select(for_article: post)).to have_attributes(class: Events::RelatedCard, event: openclaw)
  end

  it "prefers paid billboards" do
    reference(organization)
    reference(other_organization)
    related_card(organization: organization)
    paid = related_card(organization: other_organization, type_of: :external)

    expect(selected_billboard).to eq(paid)
  end

  it "leaves out paid cards on articles whose authors opt out of adjacent sponsors" do
    article.user.setting.update!(permit_adjacent_sponsors: false)
    reference(organization)
    related_card(organization: organization, type_of: :external)

    expect(selected_billboard).to be_nil
  end

  it "leaves out billboards shown only to signed-in or signed-out viewers, since every viewer shares the answer" do
    reference(organization)
    related_card(organization: organization, display_to: :logged_in)
    related_card(organization: organization, display_to: :logged_out)

    expect(selected_billboard).to be_nil
  end

  it "excludes billboards belonging to paused organizations while keeping event billboards", :aggregate_failures do
    reference(organization)
    related_card(organization: organization)
    allow(Organizations::TrackPromotionalBillboardImpressionsWorker)
      .to receive(:paused_organization_ids).and_return([organization.id])

    expect(selected_billboard).to be_nil

    event = create(:event, published: true, tags_array: ["sentrychallenge"],
                           start_time: 1.day.ago, end_time: 1.day.from_now)
    event_billboard = related_card(event: event, organization: nil)

    expect(selected_billboard).to eq(event_billboard)
  end

  it "returns nothing when the article hides the related placement" do
    reference(organization)
    related_card(organization: organization)
    article.update_column(:hidden_billboard_locations, [Billboard::RELATED_PLACEMENT])

    expect(select).to be_nil
  end

  it "is never served by the general rotation" do
    reference(organization)
    related_card(organization: organization)

    expect(Billboard.for_display(area: Billboard::RELATED_PLACEMENT, user_signed_in: false,
                                 article: article.decorate)).to be_nil
  end

  context "with related card caching" do
    let(:shared_cache) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(shared_cache)
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    after do
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    it "skips display_ads while inactive, memoizes the check, and selects once activated", :aggregate_failures do
      allow(Billboard).to receive(:active_placement_areas).and_call_original
      organization.update!(related_tag_names: ["javascript"])

      expect(select).to have_attributes(class: Organizations::RelatedCard, organization: organization)
      expect(Billboard).to have_received(:active_placement_areas).once

      RequestStore.clear!
      expect(count_sql(/FROM "display_ads"/) { select })
        .to match([have_attributes(class: Organizations::RelatedCard, organization: organization), 0])

      billboard = related_card(organization: organization)
      expect(select).to eq(billboard)
    end

    it "does not let scoped Billboard.for_display calls poison active_placement_areas", :aggregate_failures do
      organization.update!(related_tag_names: ["javascript"])
      billboard = related_card(organization: organization)
      RequestStore.clear!
      MemoryFirstCache.reset_memory_store!
      shared_cache.clear

      scoped = Billboard.where(page_id: 0, cached_tag_list: ["", nil])
      expect(scoped.for_display(area: "agent_page", user_signed_in: false)).to be_nil
      expect(shared_cache.read(Billboard::ACTIVE_PLACEMENT_AREAS_CACHE_KEY)).to include(Billboard::RELATED_PLACEMENT)

      RequestStore.clear!
      expect(select).to eq(billboard)
    end

    it "caches active org tags, ignores stale refills, resolves aliases, and busts on changes", :aggregate_failures do
      # Destroyed below, which removes its CarrierWave upload on disk; keep a fresh row instead of shared let_it_be.
      tagged_org = create(:organization)
      expect(select).to be_nil
      RequestStore.clear!
      expect(count_sql(/FROM "tags"|related_tag_names/) { select }).to eq([nil, 0])
      Organization.bust_active_related_tag_names_cache
      allow(Organization).to receive(:fetch_active_related_tag_names).and_wrap_original do |orig|
        orig.call.tap { tagged_org.update!(related_tag_names: ["rust"]) if tagged_org.related_tag_names.empty? }
      end
      expect(Organization.active_related_tag_names).to be_empty
      RequestStore.clear!
      expect(count_sql(/related_tag_names/) { select }).to eq([nil, 1])
      expect(Organization.active_related_tag_names).to eq(Set["rust"])
      RequestStore.clear!
      expect(count_sql(/related_tag_names/) { select }).to eq([nil, 0])
      create(:tag, name: "js", alias_for: "javascript")
      article.update_column(:cached_tag_list, "js")
      expect(article.reload.cached_tag_list_array).to eq(["js"])
      Organization.transaction do
        tagged_org.update!(related_tag_names: ["javascript"])
        tagged_org.update!(summary: "Updated summary")
      end
      expect(Organization.where(verified: true).active_related_tag_names).to include("javascript")
      expect(select).to have_attributes(organization: tagged_org)
      tagged_org.update!(related_cards_hidden: true)
      expect(Organization.active_related_tag_names).to be_empty
      tagged_org.update!(related_cards_hidden: false)
      expect(select).to have_attributes(organization: tagged_org)
      tagged_org.destroy!
      expect(Organization.active_related_tag_names).to be_empty
    end
  end

  it "skips querying events when a referenced Pro organization wins and no related billboards are active",
     :aggregate_failures do
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
    reference(organization)
    allow(Billboard).to receive(:active_placement_areas).and_return(Set.new)

    card, skipped_queries = count_sql(/FROM "(?:display_ads|events)"/) { select }
    expect(card).to have_attributes(class: Organizations::RelatedCard, organization: organization, featured?: true)
    expect(skipped_queries).to eq(0)
  end
end
