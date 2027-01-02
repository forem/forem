require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SegmentedUsers::BulkUpsert, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:users, refind: true) { create_list(:user, 5, :without_profile, profile_image: nil) }
  let_it_be(:existing_users, refind: true) { create_list(:user, 3, :without_profile, profile_image: nil) }
  let(:audience_segment) { AudienceSegment.create!(type_of: "manual") }

  it "adds the users to the segment" do
    user_ids = users.map(&:id)
    result = described_class.call(audience_segment, user_ids: user_ids)
    expect(result.succeeded).to match_array(user_ids)
    expect(result.failed).to be_empty
    expect(audience_segment.users).to match_array(users)
  end

  it "retains any existing users in the segment" do
    existing_user = existing_users.first
    audience_segment.users << [existing_user]

    user_ids = users.map(&:id)
    result = described_class.call(audience_segment, user_ids: user_ids)
    expect(result.succeeded).to match_array(user_ids)
    expect(result.failed).to be_empty
    expect(audience_segment.users).to contain_exactly(*users, existing_user)
  end

  it "only touches segmented users already in the list" do
    created_time = Time.current
    upsert_time = 3.days.from_now
    existing_user_ids = existing_users.map(&:id)

    Timecop.freeze(created_time) do
      audience_segment.users << existing_users
    end

    Timecop.freeze(upsert_time) do
      user_ids = users.map(&:id) + existing_user_ids
      result = described_class.call(audience_segment, user_ids: user_ids)
      expect(result.succeeded).to match_array(user_ids)
      expect(result.failed).to be_empty

      existing_segmented_users = audience_segment.segmented_users.where(user_id: existing_user_ids)
      expect(existing_segmented_users.map(&:created_at)).to all(be_within(1.second).of(created_time))
      expect(existing_segmented_users.map(&:updated_at)).to all(be_within(1.second).of(upsert_time))
    end
  end

  it "only touches the segment if any users were successfully upserted" do
    user = users.first
    time = Time.current

    Timecop.freeze(time) do
      described_class.call(audience_segment, user_ids: [user.id])
      expect(audience_segment.updated_at).to be_within(1.second).of(time)

      Timecop.travel(1.day.from_now) do
        described_class.call(audience_segment, user_ids: [])
        expect(audience_segment.updated_at).to be_within(1.second).of(time)
      end

      Timecop.travel(2.days.from_now) do
        described_class.call(audience_segment, user_ids: [user.id])
        expect(audience_segment.updated_at).to be_within(1.second).of(Time.current)
      end
    end
  end

  it "gracefully handles users that don't exist" do
    real_user = users.first
    user_ids = [real_user.id, "foo", 1_234_567_890]
    result = described_class.call(audience_segment, user_ids: user_ids)

    expect(result.succeeded).to contain_exactly(real_user.id)
    expect(result.failed).to contain_exactly("foo", 1_234_567_890)
    expect(audience_segment.users).to contain_exactly(real_user)
  end

  it "skips unregistered accounts when registered_only is true and includes them by default", :aggregate_failures do
    registered_user = users.first
    unregistered_user = existing_users.first
    unregistered_user.update_column(:registered, false)

    restricted = described_class.call(audience_segment, user_ids: [registered_user.id, unregistered_user.id],
                                                        registered_only: true)
    expect(restricted.succeeded).to contain_exactly(registered_user.id)
    expect(restricted.failed).to contain_exactly(unregistered_user.id)
    expect(audience_segment.users).to contain_exactly(registered_user)

    unrestricted = described_class.call(audience_segment, user_ids: [unregistered_user.id])
    expect(unrestricted.succeeded).to contain_exactly(unregistered_user.id)
    expect(unrestricted.failed).to be_empty
    expect(audience_segment.reload.users).to contain_exactly(registered_user, unregistered_user)
  end

  it "returns immediately if the segment is not persisted" do
    audience_segment.destroy

    user_ids = users.map(&:id)
    result = described_class.call(audience_segment, user_ids: user_ids)
    expect(result).to be_nil
    expect(SegmentedUser.where(audience_segment_id: audience_segment.id)).to be_empty
  end
end
