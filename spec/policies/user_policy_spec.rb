require "rails_helper"

RSpec.describe UserPolicy, type: :policy do
  subject { described_class.new(user, other_user) }

  let(:other_user) { build_stubbed(:user, profile_image: nil) }

  def build(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  def insert_articles(target_user, count, published:)
    now = Time.current
    published_at = published ? now - 1.minute : nil
    rows = Array.new(count) do
      { user_id: target_user.id, published: published, published_at: published_at, created_at: now, updated_at: now }
    end
    Article.insert_all!(rows)
  end

  def insert_comments(target_user, count, deleted:)
    now = Time.current
    rows = Array.new(count) do
      { user_id: target_user.id, deleted: deleted, created_at: now, updated_at: now }
    end
    Comment.insert_all!(rows)
  end

  context "when user is not signed-in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user is signed-in" do
    let(:user) { other_user }

    permitted_actions = %i[
      edit analytics update onboarding_update join_org dashboard_show remove_identity destroy
    ]

    it { is_expected.to permit_actions(permitted_actions) }

    context "with suspended status" do
      let(:other_user) { build(:user, :suspended) }

      it { is_expected.to forbid_actions(%i[join_org moderation_routes update]) }
    end
  end

  context "when user is trusted" do
    let(:user) { build(:user, :trusted) }

    it { is_expected.to permit_actions(%i[moderation_routes]) }
  end

  context "when user is not trusted" do
    let(:user) { build_stubbed(:user, profile_image: nil) }

    it { is_expected.to forbid_actions(%i[moderation_routes]) }
  end

  context "when the user is an admin" do
    let(:user) { build(:user, :admin) }

    it { is_expected.to permit_actions(%i[moderation_routes admin_delete]) }

    it "forbids admin_delete when targeting self" do
      expect(described_class.new(user, user)).to forbid_action(:admin_delete)
    end

    it "forbids admin_delete when targeting another admin or super admin" do
      expect(described_class.new(user, build(:user, :admin))).to forbid_action(:admin_delete)
      expect(described_class.new(user, build(:user, :super_admin))).to forbid_action(:admin_delete)
    end

    it "forbids admin_delete when target user has reached the published activity threshold" do
      target = create(:user, :without_profile, profile_image: nil)
      insert_articles(target, 3, published: true)
      insert_comments(target, 2, deleted: false)

      expect(described_class.new(user, target)).to forbid_action(:admin_delete)
    end

    it "permits admin_delete when unpublished drafts and deleted comments do not reach the published threshold" do
      target = create(:user, :without_profile, profile_image: nil)
      insert_articles(target, 2, published: true)
      insert_articles(target, 4, published: false)
      insert_comments(target, 2, deleted: false)
      insert_comments(target, 3, deleted: true)

      expect(described_class.new(user, target)).to permit_action(:admin_delete)
    end
  end

  context "when the user is a super admin" do
    let(:user) { build(:user, :super_admin) }

    it { is_expected.to permit_actions(%i[moderation_routes admin_delete]) }

    it "forbids admin_delete when targeting self" do
      expect(described_class.new(user, user)).to forbid_action(:admin_delete)
    end

    it "permits admin_delete even when target user exceeds the published activity threshold or is an admin" do
      target = create(:user, :without_profile, profile_image: nil)
      insert_articles(target, 5, published: true)

      expect(described_class.new(user, target)).to permit_action(:admin_delete)
      expect(described_class.new(user, build(:user, :admin))).to permit_action(:admin_delete)
    end
  end

  context "when the user is a moderator" do
    let(:user) { build(:user, :super_moderator) }

    it { is_expected.to permit_actions(%i[moderation_routes]) }
    it { is_expected.to forbid_actions(%i[admin_delete]) }
  end
end
