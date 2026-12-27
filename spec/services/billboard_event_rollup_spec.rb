require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe BillboardEventRollup, type: :service do
  let_it_be(:organization, refind: true) do
    RequestStore.clear!
    create(:organization)
  end
  let_it_be(:billboard1, refind: true) { create(:billboard, organization: organization) }
  let_it_be(:billboard2, refind: true) { create(:billboard, organization: organization) }
  let_it_be(:user1, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }

  def override_timestamps
    BillboardEvent.record_timestamps = false
    yield
    BillboardEvent.record_timestamps = true
  end

  def days_ago_as_range(num)
    (Date.current - num.days).all_day
  end

  it "handles statement timeout when compacting records" do
    override_timestamps do
      create_list(:billboard_event, 3, created_at: Date.current - 2, billboard: billboard1, user_id: user1.id,
                                       updated_at: Date.current)
    end

    allow(BillboardEvent.connection).to receive(:execute).and_call_original

    expect do
      described_class.rollup(Date.current - 2)
    end.not_to raise_error

    expect(BillboardEvent.connection).to have_received(:execute)
      .with("SET LOCAL statement_timeout = '#{BillboardEventRollup::STATEMENT_TIMEOUT}s'").once
    expect(BillboardEvent.connection).to have_received(:execute).with("RESET statement_timeout").once
  end

  it "fails if new attributes would be lost" do
    attributes_considered = described_class::ATTRIBUTES_PRESERVED + described_class::ATTRIBUTES_DESTROYED
    expect(BillboardEvent.column_names.map(&:to_sym)).to match_array(attributes_considered)
  end

  context "when compacting many rows" do
    before do
      override_timestamps do
        create(:billboard_event, created_at: Date.current - 2, billboard: billboard1, user_id: nil,
                                 updated_at: Date.current)
        create(:billboard_event, created_at: Date.current - 2, billboard: billboard1, user_id: nil,
                                 updated_at: Date.current)
        create(:billboard_event, created_at: Date.current - 2, billboard: billboard1, user_id: nil,
                                 updated_at: Date.current)

        create(:billboard_event, created_at: Date.current - 2, billboard: billboard1, user_id: user1.id,
                                 updated_at: Date.current)
        create(:billboard_event, created_at: Date.current - 2, billboard: billboard2, user_id: nil,
                                 updated_at: Date.current)
      end
    end

    it "compacts one day's billboard_events" do
      expect(BillboardEvent.where(created_at: days_ago_as_range(2)).count).to eq(5)

      described_class.rollup(Date.current - 2)

      expectations = [
        [billboard1.id, nil, 3],
        [billboard1.id, user1.id, 1],
        [billboard2.id, nil, 1],
      ]
      results_mapped = BillboardEvent.where(created_at: days_ago_as_range(2)).map do |event|
        [event.billboard_id, event.user_id, event.counts_for]
      end
      expect(results_mapped).to match_array(expectations)
    end
  end

  # separate category
  it "groups by category" do
    create(:billboard_event, category: "impression", billboard: billboard1, user_id: nil)
    create(:billboard_event, category: "impression", billboard: billboard1, user_id: nil)
    create(:billboard_event, category: "impression", billboard: billboard1, user_id: nil)
    create(:billboard_event, category: "click", billboard: billboard1, user_id: nil)
    create(:billboard_event, category: "click", billboard: billboard1, user_id: nil)

    described_class.rollup(Date.current)
    results = BillboardEvent.where(created_at: Date.current.all_day)
    by_category = results.index_by { |r| r["category"] }
    expect(by_category["impression"]["counts_for"]).to eq(3)
    expect(by_category["click"]["counts_for"]).to eq(2)
  end

  # separate billboard_id
  it "groups by billboard_id" do
    create(:billboard_event, billboard: billboard1, user_id: nil)
    create(:billboard_event, billboard: billboard1, user_id: nil)
    create(:billboard_event, billboard: billboard1, user_id: nil)
    create(:billboard_event, billboard: billboard2, user_id: nil)
    create(:billboard_event, billboard: billboard2, user_id: nil)

    described_class.rollup(Date.current)
    results = BillboardEvent.where(created_at: Date.current.all_day)
    by_ad = results.index_by { |r| r["billboard_id"] }
    expect(by_ad[billboard1.id]["counts_for"]).to eq(3)
    expect(by_ad[billboard2.id]["counts_for"]).to eq(2)
  end

  # separate user_id / null
  it "groups by user_id (including null / logged-out user)" do
    create(:billboard_event, billboard: billboard1, user: user1)
    create(:billboard_event, billboard: billboard1, user: user2)
    create(:billboard_event, billboard: billboard1, user: user2)
    create(:billboard_event, billboard: billboard1, user: nil)
    create(:billboard_event, billboard: billboard1, user: nil)
    create(:billboard_event, billboard: billboard1, user: nil)
    create(:billboard_event, billboard: billboard1, user: nil)
    create(:billboard_event, billboard: billboard1, user: nil)

    described_class.rollup(Date.current)
    results = BillboardEvent.where(created_at: Date.current.all_day)
    by_user = results.index_by { |r| r["user_id"] }
    expect(by_user[user1.id]["counts_for"]).to eq(1)
    expect(by_user[user2.id]["counts_for"]).to eq(2)
    expect(by_user[nil]["counts_for"]).to eq(5)
  end

  # sums counts_for > 1
  it "counts previously crunched" do
    create(:billboard_event, billboard: billboard1, counts_for: 10, user_id: nil)
    create(:billboard_event, billboard: billboard1, counts_for: 15, user_id: nil)
    create(:billboard_event, billboard: billboard1, user_id: nil)
    create(:billboard_event, billboard: billboard1, user_id: nil)
    create(:billboard_event, billboard: billboard1, user_id: nil)

    described_class.rollup(Date.current)
    results = BillboardEvent.where(created_at: Date.current.all_day)
    expect(results.count).to eq(1)
    expect(results.first.counts_for).to eq(28)
  end

  # sums seconds_visible
  it "sums seconds_visible of compacted events" do
    create(:billboard_event, billboard: billboard1, seconds_visible: 20, user_id: nil)
    create(:billboard_event, billboard: billboard1, seconds_visible: 30, user_id: nil)
    create(:billboard_event, billboard: billboard1, seconds_visible: 10, user_id: nil)

    described_class.rollup(Date.current)
    results = BillboardEvent.where(created_at: Date.current.all_day)
    expect(results.count).to eq(1)
    expect(results.first.seconds_visible).to eq(60)
  end

  it "compacts repeat signups by the same user without failing conversion validations" do
    override_timestamps do
      # Saved without validations: the second signup by a user would fail them, as the compacted row used to.
      2.times do
        build(:billboard_event, category: "signup", billboard: billboard1, user_id: user1.id,
                                created_at: Date.current - 2, updated_at: Date.current).save!(validate: false)
      end
    end

    expect(described_class.rollup(Date.current - 2)).to eq(1)
    results = BillboardEvent.where(created_at: days_ago_as_range(2))
    expect(results.pluck(:category, :user_id, :counts_for)).to eq([["signup", user1.id, 2]])
  end

  it "only compacts rows the given relation selects" do
    create_list(:billboard_event, 2, category: "impression", billboard: billboard1, user_id: nil)
    clicks = create_list(:billboard_event, 2, category: "click", billboard: billboard1, user_id: nil)

    described_class.rollup(Date.current, relation: BillboardEvent.impressions)

    expect(BillboardEvent.impressions.pluck(:counts_for)).to eq([2])
    expect(BillboardEvent.clicks.ids).to match_array(clicks.map(&:id))
  end

  it "keeps the earliest created_at on the compacted row" do
    override_timestamps do
      create(:billboard_event, billboard: billboard1, user_id: nil, created_at: (Date.current - 2).noon,
                               updated_at: Date.current)
      create(:billboard_event, billboard: billboard1, user_id: nil, created_at: (Date.current - 2).midnight,
                               updated_at: Date.current)
    end

    described_class.rollup(Date.current - 2)
    expect(BillboardEvent.where(created_at: days_ago_as_range(2)).pluck(:created_at))
      .to eq([(Date.current - 2).midnight.in_time_zone])
  end

  it "does not split compacted groups by user_agent and discards user_agent on rolled up record" do
    create(:billboard_event, billboard: billboard1, user_id: nil, user_agent: "Mozilla/5.0 Chrome/120.0")
    create(:billboard_event, billboard: billboard1, user_id: nil, user_agent: "Mozilla/5.0 Firefox/121.0")
    create(:billboard_event, billboard: billboard1, user_id: nil, user_agent: nil)

    described_class.rollup(Date.current)
    results = BillboardEvent.where(created_at: Date.current.all_day)
    expect(results.count).to eq(1)
    expect(results.first.counts_for).to eq(3)
    expect(results.first.user_agent).to be_nil
  end
end
