require "rails_helper"

RSpec.describe Events::UpcomingSidebarEvents do
  def build_event(title, start_at:, end_at:, **attrs)
    create(:event, title: title, elevated: true, published: true, start_time: start_at, end_time: end_at, **attrs)
  end

  it "evaluates global, FeatureFlag::Actor, and direct User flags in .enabled_for?", :aggregate_failures do
    user = build_stubbed(:user)
    other_user = build_stubbed(:user)
    expect(described_class.enabled_for?).to be(false)
    expect(described_class.enabled_for?(user: user)).to be(false)
    [FeatureFlag::Actor[user], user].each do |actor|
      FeatureFlag.remove(described_class::FEATURE_FLAG)
      FeatureFlag.enable(described_class::FEATURE_FLAG, actor)
      expect(described_class.enabled_for?(user: user)).to be(true)
      expect(described_class.enabled_for?(user: other_user)).to be(false)
      expect(described_class.enabled_for?).to be(false)
    end
    FeatureFlag.enable(described_class::FEATURE_FLAG)
    expect(described_class.enabled_for?).to be(true)
  ensure
    FeatureFlag.remove(described_class::FEATURE_FLAG)
  end

  it "caps at 5 events, promotes live streams and priority_elevation, and caches results", :aggregate_failures do
    now = Time.current
    5.times { |i| build_event("Regular #{i + 1}", start_at: now + (i + 1).hours, end_at: now + (i + 2).hours) }
    expect(described_class.call(now: now)).to have_attributes(events: have_attributes(size: 5), has_more: false)
    priority = build_event("Priority", priority_elevation: true, start_at: now + 10.days, end_at: now + 11.days)
    over_limit = described_class.call(now: now)
    expect(over_limit.events.map(&:title)).to eq(["Regular 1", "Regular 2", "Regular 3", "Regular 4", priority.title])
    expect(over_limit.has_more).to be(true)
    build_event("Live Challenge", type_of: "challenge", start_at: now - 1.hour, end_at: now + 1.day)
    expect(described_class.call(now: now).featured_live_stream).to be_nil
    regular_live = build_event("Regular Live", start_at: now - 20.minutes, end_at: now + 40.minutes)
    live_result = described_class.call(now: now)
    expect(live_result).to have_attributes(featured_live_stream: regular_live, events: start_with(regular_live))
    prio_live = build_event("Prio Live", priority_elevation: true, start_at: now - 5.minutes, end_at: now + 2.minutes)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache.lookup_store(:memory_store))
    expect(described_class.call(now: now).featured_live_stream).to eq(prio_live)
    allow(Event).to receive(:published).and_call_original
    expect(described_class.call(now: now + 3.minutes).featured_live_stream).to eq(regular_live)
    expect(Event).not_to have_received(:published)
  end
end
