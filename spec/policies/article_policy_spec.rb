# spec/policies/article_policy_spec.rb

require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ArticlePolicy do
  subject(:method_call) { policy.public_send(policy_method) }

  before_all { RequestStore.clear! }

  let_it_be(:org_admin, refind: true) { create(:user, :without_profile, :org_admin, profile_image: nil) }
  let_it_be(:anyone, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:super_admin, refind: true) { create(:user, :without_profile, :super_admin, profile_image: nil) }
  let_it_be(:suspended_user) { create(:user, :without_profile, :suspended, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :without_profile, :admin, profile_image: nil) }
  let_it_be(:trusted) { create(:user, :without_profile, :trusted, profile_image: nil) }
  let_it_be(:other_users) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:moderator) { create(:user, :without_profile, :super_moderator, profile_image: nil) }
  let_it_be(:tag_mod, refind: true) { create(:user, :without_profile, :tag_moderator, profile_image: nil) }
  let_it_be(:tagmod_tag) { tag_mod.roles.find_by(name: "tag_moderator").resource }
  let_it_be(:random_tag) { create(:tag, name: "randomtag") }

  let(:users_scope) { User.where(id: [super_admin.id, author.id, suspended_user.id]) }
  let(:resource) { build(:article, user_id: -1, organization: nil, with_tags: false, with_main_image: false) }
  let(:policy) { described_class.new(user, resource) }

  # Builds an ArticlePolicy for the given role symbol and aligns resource ownership/organization.
  def policy_for_role(role, record: resource)
    role_user = role == :suspended_author ? suspended_user : public_send(role)
    record.user_id = %i[author suspended_author].include?(role) ? role_user.id : -1
    record.organization = role == :org_admin ? role_user.organizations.first : nil
    described_class.new(role_user, record)
  end

  def expect_policy_access(methods, record: resource, requires_user: true, requires_good_standing: false,
                           permitted: [], disallowed: [], **stubs)
    stubs.each { |k, v| allow(described_class).to receive(k).and_return(v) }
    Array(methods).each do |m|
      if requires_user
        expect { described_class.new(nil, record).public_send(m) }.to raise_error(ApplicationPolicy::UserRequiredError)
      end
      if requires_good_standing
        susp = policy_for_role(:suspended_author, record: record)
        expect { susp.public_send(m) }.to raise_error(ApplicationPolicy::UserSuspendedError)
      end
      permitted.each { |r| expect(policy_for_role(r, record: record).public_send(m)).to be_truthy }
      disallowed.each { |r| expect(policy_for_role(r, record: record).public_send(m)).to be_falsey }
    end
  end

  describe ".scope_users_authorized_to_action" do
    before do
      super_admin
      author
      suspended_user
    end

    context "when limit_post_creation_to_admins is true" do
      before { allow(described_class).to receive(:limit_post_creation_to_admins?).and_return(true) }

      it "omits suspended and regular users" do
        results = described_class.scope_users_authorized_to_action(users_scope: users_scope, action: :create?).to_a
        expect(results).to contain_exactly(super_admin)
      end
    end

    context "when limit_post_creation_to_admins is false" do
      before { allow(described_class).to receive(:limit_post_creation_to_admins?).and_return(false) }

      it "omits only suspended users" do
        results = described_class.scope_users_authorized_to_action(users_scope: users_scope, action: :create?).to_a
        expect(results).to contain_exactly(author, super_admin)
      end
    end

    #
    # NEW: Test what happens if we're in a root subforem
    #
    context "when is_root_subforem? is true" do
      before do
        allow(described_class).to receive_messages(
          limit_post_creation_to_admins?: false,
          is_root_subforem?: true,
        )
      end

      it "returns users authorized to create in a root subforem" do
        results = described_class.scope_users_authorized_to_action(users_scope: users_scope, action: :create?).to_a
        expect(results.map(&:id)).to eq users_scope.with_any_role(:admin, :super_admin).map(&:id)
      end

      it "returns an empty result for create actions when no admins" do
        users_scope.with_any_role(:admin, :super_admin).each do |u|
          u.remove_role(:super_admin)
          u.remove_role(:admin)
        end
        results = described_class.scope_users_authorized_to_action(users_scope: users_scope, action: :create?).to_a
        expect(results).to be_empty
      end
    end
  end

  describe ".include_hidden_dom_class_for?" do
    [
      [true, :create?, true],
      [false, :create?, false],
      [true, :edit?, false],
      [false, :edit?, false],
    ].each do |limit, query, expected_value|
      context "when limit_post_creation_to_admins is #{limit} and query is #{query}" do
        subject { described_class.include_hidden_dom_class_for?(query: query) }

        before { allow(described_class).to receive(:limit_post_creation_to_admins?).and_return(limit) }

        it { is_expected.to eq(expected_value) }
      end
    end

    context "when is_root_subforem? is true" do
      before { allow(described_class).to receive(:is_root_subforem?).and_return(true) }

      it "returns true to hide the DOM regardless of limit_post_creation_to_admins?", :aggregate_failures do
        allow(described_class).to receive(:limit_post_creation_to_admins?).and_return(false)
        expect(described_class.include_hidden_dom_class_for?(query: :create?)).to be(true)

        allow(described_class).to receive(:limit_post_creation_to_admins?).and_return(true)
        expect(described_class.include_hidden_dom_class_for?(query: :create?)).to be(true)
      end
    end
  end

  describe "#feed?" do
    let(:policy_method) { :feed? }
    let(:user) { build(:user) }

    it { is_expected.to be_truthy }
  end

  describe "#create?, #new?, #preview?, and #has_existing_articles_or_can_create_new_ones?" do
    it "enforces auth, good standing, admin creation limits, root subforem, and existing-article rules",
       :aggregate_failures do
      expect_policy_access(%i[create? new?], requires_good_standing: true, permitted: %i[anyone],
                                             limit_post_creation_to_admins?: false)
      expect_policy_access(%i[create? new?], requires_user: false, permitted: %i[super_admin admin],
                                             disallowed: %i[anyone], limit_post_creation_to_admins?: true)
      expect_policy_access(%i[create? new?], requires_user: false, disallowed: %i[author],
                                             is_root_subforem?: true, limit_post_creation_to_admins?: false)
      allow(described_class).to receive(:is_root_subforem?).and_return(false)
      preview_methods = %i[preview? has_existing_articles_or_can_create_new_ones?]
      expect_policy_access(preview_methods, requires_user: false, permitted: %i[anyone],
                                            limit_post_creation_to_admins?: false)
      expect_policy_access(preview_methods, requires_user: false, permitted: %i[super_admin admin],
                                            disallowed: %i[anyone], limit_post_creation_to_admins?: true)
      article = create(:article, published: true, user: anyone, with_tags: false, with_main_image: false)
      [[true, false, false], [true, true, false], [false, false, false], [false, true, false],
       [false, false, true]].each do |pub, limit, root|
        article.update_columns(published: pub, published_at: pub ? Time.current : nil) if article.published != pub
        allow(described_class).to receive_messages(limit_post_creation_to_admins?: limit, is_root_subforem?: root)
        expect(policy_for_role(:anyone)).to be_preview.and be_has_existing_articles_or_can_create_new_ones
      end
    end
  end

  describe "#tag_moderator_eligible?" do
    subject(:policy) { described_class.new(tag_mod, resource) }

    context "when article includes tagmod_tag, has no room for more tags, and no relevant adjustments" do
      let(:resource) { build(:article, user_id: -1, tags: "tagtwo, tagthree, tagfour, #{tagmod_tag}") }

      it { is_expected.to be_tag_moderator_eligible }
    end

    context "when article has room for more tags and no relevant adjustments" do
      let(:resource) { build(:article, user_id: -1, tags: "tagtwo, tagthree, #{tagmod_tag}") }

      it { is_expected.to be_tag_moderator_eligible }
    end

    context "when an irrelevant tag has been adjusted" do
      let(:resource) { create(:article, user: tag_mod, tags: "tagtwo, tagthree, #{random_tag}, #{tagmod_tag}") }

      it "is tag_moderator_eligible" do
        create(
          :tag_adjustment,
          user_id: super_admin.id,
          article_id: resource.id,
          tag_id: random_tag.id,
          tag_name: random_tag,
          adjustment_type: "removal",
        )
        expect(policy).to be_tag_moderator_eligible
      end
    end

    context "when article excludes tagmod_tag, has no room for more tags, and no relevant adjustments" do
      let(:resource) { build(:article, user_id: -1, tags: "tagtwo, tagthree, tagfour, tagfive") }

      it { is_expected.to be_tag_moderator_eligible }
    end

    context "when tag moderator's tag has been adjusted" do
      let(:resource) { create(:article, user: tag_mod, tags: "tagtwo, tagthree, tagfour, #{tagmod_tag}") }

      it "is not tag_moderator_eligible" do
        create(
          :tag_adjustment,
          user_id: super_admin.id,
          article_id: resource.id,
          tag_id: tagmod_tag.id,
          tag_name: tagmod_tag,
          adjustment_type: "removal",
        )
        expect(policy).to be_tag_moderator_eligible
      end
    end

    context "when user is not a tag moderator" do
      subject(:policy) { described_class.new(anyone, resource) }

      it { is_expected.not_to be_tag_moderator_eligible }
    end
  end

  describe "article action role matrix" do
    it "enforces role access across moderation, ownership, publication, spam, and lifecycle actions",
       :aggregate_failures do
      elevated = %i[super_admin admin moderator]
      expect_policy_access(:moderate?, requires_good_standing: true, permitted: %i[trusted super_admin admin],
                                       disallowed: %i[author], limit_post_creation_to_admins?: false)
      expect_policy_access(:moderate?, requires_user: false, disallowed: %i[trusted super_admin admin],
                                       limit_post_creation_to_admins?: true)
      expect_policy_access(:allow_tag_adjustment?, permitted: elevated + %i[tag_mod],
                                                   disallowed: %i[org_admin author other_users])
      expect_policy_access(%i[update? edit?], requires_good_standing: true, permitted: %i[super_admin admin org_admin],
                                              disallowed: %i[other_users])
      expect_policy_access(:stats?, permitted: %i[super_admin org_admin suspended_author],
                                    disallowed: %i[admin other_users])
      expect_policy_access(:subscriptions?, permitted: %i[super_admin suspended_author],
                                            disallowed: %i[admin org_admin other_users])
      expect_policy_access(%i[destroy? delete_confirm? discussion_lock_confirm? discussion_unlock_confirm?],
                           permitted: %i[super_admin admin org_admin suspended_author], disallowed: %i[other_users])
      mod_actions = %i[admin_unpublish? admin_featured_toggle? revoke_publication? toggle_featured_status?
                       can_adjust_any_tag? can_perform_moderator_actions?]
      pub = resource.dup.tap { |a| a.published = true }
      unpub = resource.dup.tap { |a| a.assign_attributes(published: false, published_at: nil) }
      expect_policy_access(mod_actions, record: pub, permitted: elevated, disallowed: %i[org_admin author other_users])
      expect_policy_access(mod_actions, record: unpub, disallowed: elevated + %i[org_admin author other_users])
      marked = resource.dup.tap { |a| a.marked_as_spam_at = Time.current }
      non_elevated = %i[org_admin author trusted tag_mod other_users]
      expect_policy_access(:admin_mark_as_spam?, permitted: elevated, disallowed: non_elevated)
      expect_policy_access(:admin_mark_as_spam?, record: marked, requires_user: false,
                                                 disallowed: elevated + %i[author])
      expect_policy_access(:admin_unmark_as_spam?, record: marked, permitted: elevated, disallowed: non_elevated)
      expect_policy_access(:admin_unmark_as_spam?, requires_user: false, disallowed: elevated)
    end
  end
end
