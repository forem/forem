require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AudienceSegment do
  before_all { RequestStore.clear! }

  let_it_be(:member, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_member, refind: true) { create(:user, :without_profile, profile_image: nil) }

  subject(:audience_segment) { build(:audience_segment) }

  it { is_expected.to define_enum_for(:type_of) }
  it { is_expected.to be_valid }

  describe "manual audience review" do
    let(:draft) { create(:audience_segment, name: "Preview group", review_state: :draft) }

    it "leaves legacy manual and automatic audiences targetable but not approved" do
      manual = create(:audience_segment)
      automatic = create(:audience_segment, type_of: :trusted)

      expect(described_class.targetable.ids).to include(manual.id, automatic.id)
      expect(described_class.approved).to be_empty
      [manual, automatic].each do |segment|
        expect { segment.approve!(review_token: nil) }.to raise_error(ActiveRecord::RecordInvalid)
        expect(segment.reload).to be_legacy
      end
    end

    it "only accepts named manual drafts" do
      expect(build(:audience_segment, name: nil, review_state: :draft)).not_to be_valid
      expect(build(:audience_segment, type_of: :trusted, name: "Automatic", review_state: :draft)).not_to be_valid
    end

    it "keeps an empty draft out of targeting" do
      expect { draft.approve!(review_token: draft.review_token) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(draft.reload).to be_draft
      expect(described_class.targetable.ids).not_to include(draft.id)
    end

    it "requires a fresh review even when a membership change preserves the count" do
      replacement = other_member
      SegmentedUsers::BulkUpsert.call(draft, user_ids: [member.id])
      token = draft.reload.review_token
      SegmentedUsers::BulkDelete.call(draft, user_ids: [member.id])
      SegmentedUsers::BulkUpsert.call(draft, user_ids: [replacement.id])

      expect { draft.approve!(review_token: token) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(draft.reload).to be_draft
      draft.approve!(review_token: draft.review_token)
      expect(described_class.manual.approved.ids).to contain_exactly(draft.id)
      expect(described_class.targetable.ids).to include(draft.id)
    end

    it "rejects membership writes begun from a stale draft after approval" do
      SegmentedUsers::BulkUpsert.call(draft, user_ids: [member.id])
      earlier = described_class.find(draft.id)
      draft.approve!(review_token: earlier.review_token)

      expect { SegmentedUsers::BulkDelete.call(earlier, user_ids: [member.id]) }
        .to raise_error(ActiveRecord::RecordInvalid)
      expect { SegmentedUsers::BulkUpsert.call(earlier, user_ids: [other_member.id]) }
        .to raise_error(ActiveRecord::RecordInvalid)
      expect(draft.users).to contain_exactly(member)
    end

    it "counts actual membership changes, not duplicate IDs or retried batch requests" do
      ids = [member.id, member.id]
      SegmentedUsers::BulkUpsert.call(draft, user_ids: ids)
      token = draft.reload.review_token
      SegmentedUsers::BulkUpsert.call(draft, user_ids: ids)
      expect(draft.reload.user_count).to eq(1)
      expect(draft.review_token).to eq(token)

      SegmentedUsers::BulkDelete.call(draft, user_ids: ids)
      empty_token = draft.reload.review_token
      expect(empty_token).not_to eq(token)
      SegmentedUsers::BulkDelete.call(draft, user_ids: ids)
      expect(draft.reload.user_count).to eq(0)
      expect(draft.review_token).to eq(empty_token)
    end

    it "decrements the count and invalidates a review when an account is erased" do
      other = other_member
      SegmentedUsers::BulkUpsert.call(draft, user_ids: [member.id, other.id])
      token = draft.reload.review_token
      member.destroy!
      expect(draft.reload.user_count).to eq(1)
      expect { draft.approve!(review_token: token) }.to raise_error(ActiveRecord::RecordInvalid)
      draft.approve!(review_token: draft.review_token)
      other.destroy!
      expect(draft.reload).to be_approved
      expect(draft.user_count).to eq(0)
    end

    it "does not read the roster to get a draft's count, review token or approval" do
      SegmentedUsers::BulkUpsert.call(draft, user_ids: [member.id])
      draft.reload
      queries = []
      subscriber = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("segmented_users") }
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        expect(draft.user_count).to eq(1)
        draft.approve!(review_token: draft.review_token)
      end
      expect(queries).to be_empty
    end

    it "refuses to destroy a populated draft before loading its members" do
      stale = described_class.find(draft.id)
      SegmentedUsers::BulkUpsert.call(draft, user_ids: [member.id])
      expect(stale.destroy).to be(false)
      expect(stale.association(:segmented_users)).not_to be_loaded
      expect(draft.reload.user_count).to eq(1)
    end
  end

  context "when persisting" do
    let(:active_users) { class_double(User) }

    before do
      audience_segment.save!
      allow(User).to receive(:recently_active).and_return(active_users)
      allow(active_users).to receive(:where).and_return([])
    end

    describe "refresh!" do
      it "does not refresh when manual" do
        expect(audience_segment).to be_manual
        audience_segment.refresh!
        expect(active_users).not_to have_received(:where)
      end

      it "queries User to refresh segments" do
        audience_segment.type_of = "no_posts_yet"
        audience_segment.refresh!
        expect(active_users).to have_received(:where).with(articles_count: 0)
      end
    end

    describe "save" do
      it "does not query when manual" do
        audience_segment.save!
        expect(active_users).not_to have_received(:where)
      end

      it "queries all Users (instead of active_users)" do
        audience_segment.type_of = "no_posts_yet"
        audience_segment.save!
        expect(active_users).to have_received(:where).with(articles_count: 0)
      end
    end
  end

  describe "validations" do
    context "when name is present" do
      it "validates uniqueness case-insensitively" do
        create(:audience_segment, name: "Power Users")
        duplicate = build(:audience_segment, name: "power users")
        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:name]).to include("has already been taken")
      end

      it "validates maximum length" do
        too_long = build(:audience_segment, name: "a" * 256)
        expect(too_long).not_to be_valid
        expect(too_long.errors[:name]).to include("is too long (maximum is 255 characters)")
      end
    end

    context "when existing segment has no name" do
      let_it_be(:unnamed_segment, refind: true) { described_class.create!(type_of: :manual, name: nil) }

      it "is valid upon creation" do
        expect(unnamed_segment).to be_valid
      end

      it "remains valid on update when name is still blank" do
        unnamed_segment.touch
        expect(unnamed_segment).to be_valid
        expect(unnamed_segment.update(type_of: :manual)).to be(true)
      end

      it "allows setting a name on an existing unnamed segment" do
        expect(unnamed_segment.update(name: "Now Named")).to be(true)
        expect(unnamed_segment.reload.name).to eq("Now Named")
      end
    end

    context "when existing segment has a name" do
      let_it_be(:named_segment, refind: true) { create(:audience_segment, name: "Initial Name") }

      it "cannot be updated to have a blank name" do
        expect(named_segment.update(name: "")).to be(false)
        expect(named_segment.errors[:name]).to include("can't be blank")
      end

      it "cannot be updated to have a nil name" do
        expect(named_segment.update(name: nil)).to be(false)
        expect(named_segment.errors[:name]).to include("can't be blank")
      end

      it "can be updated to another valid name" do
        expect(named_segment.update(name: "Updated Name")).to be(true)
        expect(named_segment.reload.name).to eq("Updated Name")
      end
    end

    context "when segment is automatic" do
      subject { build(:audience_segment, type_of: :trusted, name: nil) }

      it { is_expected.to be_valid }
    end
  end

  describe "#display_name" do
    it "returns the name if present" do
      segment = build(:audience_segment, name: "Custom Beta Group")
      expect(segment.display_name).to eq("Custom Beta Group")
    end

    it "falls back to human readable description when name is blank" do
      segment = build(:audience_segment, type_of: :trusted, name: nil)
      expect(segment.display_name).to eq(described_class.human_readable_description_for(:trusted))
    end
  end

  describe "#user_count" do
    let(:segment) { create(:audience_segment) }
    let(:user) { member }

    it "returns the number of segmented users" do
      segment.segmented_users.create!(user: user)
      expect(segment.user_count).to eq(1)
    end

    it "uses cached system user counts for automatic segments" do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)

      system_segment = create(:audience_segment, type_of: :trusted, name: nil)
      system_segment.segmented_users.create!(user: user)

      expect(described_class.find(system_segment.id).user_count).to eq(1)
      expect(memory_store.read(described_class::SYSTEM_USER_COUNTS_CACHE_KEY)).to eq(system_segment.id => 1)

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("segmented_users") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(described_class.find(system_segment.id).user_count).to eq(1)
      end
      expect(queries).to be_empty
    end
  end

  describe ".with_cached_user_counts" do
    it "returns manual and system segments ordered by name (nulls last), type_of, id with cached system counts" do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)

      user = member
      manual_b = create(:audience_segment, name: "Beta Group")
      manual_a = create(:audience_segment, name: "Alpha Group")
      system_segment = create(:audience_segment, type_of: :trusted, name: nil)
      manual_a.segmented_users.create!(user: user)
      system_segment.segmented_users.create!(user: user)

      segments = described_class.with_cached_user_counts
      expect(segments.map(&:id)).to eq([manual_a.id, manual_b.id, system_segment.id])
      expect(segments.map(&:user_count)).to eq([1, 0, 1])

      # Subsequent calls hit the cache for system segments and only count manual segments
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("segmented_users") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        cached_segments = described_class.with_cached_user_counts
        expect(cached_segments.detect { |s| s.id == system_segment.id }.user_count).to eq(1)
      end
      expect(queries.none? { |sql| sql.include?("GROUP BY") }).to be(true)
    end
  end

  describe "destruction guards" do
    let!(:segment) { create(:audience_segment) }

    it "cannot be destroyed if associated with emails" do
      create(:email, status: "draft", audience_segment: segment)
      expect { segment.destroy }.not_to change(described_class, :count)
      expect(segment.errors[:base]).to include("Cannot delete record because dependent emails exist")
    end

    it "cannot be destroyed if associated with approved and published billboards" do
      create(:billboard, audience_segment: segment, approved: true, published: true, organization: nil)
      expect { segment.destroy }.not_to change(described_class, :count)
      expect(segment.errors[:base]).to include("Cannot delete audience segment while in use by billboards.")
    end

    it "can be destroyed if associated only with unpublished or unapproved billboards" do
      create(:billboard, audience_segment: segment, approved: false, published: false, organization: nil)
      expect { segment.destroy }.to change(described_class, :count).by(-1)
    end

    it "cannot destroy an automatic system segment" do
      system_segment = create(:audience_segment, type_of: :trusted, name: nil)
      expect { system_segment.destroy }.not_to change(described_class, :count)
      expect(system_segment.errors[:base]).to include("System audience segments cannot be destroyed.")
    end

    it "destroys clean manual segments successfully" do
      expect { segment.destroy }.to change(described_class, :count).by(-1)
    end
  end
end
