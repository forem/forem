require "rails_helper"

RSpec.describe CommentPolicy, type: :policy do
  subject(:comment_policy) { described_class.new(user, comment) }

  let(:article) { build_stubbed(:article) }
  let(:podcast_episode) { build_stubbed(:podcast_episode) }
  let(:comment) { build_stubbed(:comment, commentable: podcast_episode) }

  let(:valid_attributes_for_create) do
    %i[body_markdown commentable_id commentable_type parent_id]
  end

  let(:valid_attributes_for_update) do
    %i[body_markdown receive_notifications]
  end

  let(:valid_attributes_for_subscribe) do
    %i[subscription_id comment_id article_id]
  end

  let(:valid_attributes_for_moderator_create) do
    %i[commentable_id commentable_type parent_id]
  end

  def create_role_user(*traits)
    create(:user, :without_profile, *traits, profile_image: nil)
  end

  context "when user is not signed-in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user wants to subscribe to a comment" do
    let(:user) { build_stubbed(:user) }

    it "permits subscribing and its mass-assigned attributes", :aggregate_failures do
      expect(comment_policy).to permit_actions(%i[subscribe])
      expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_subscribe).for_action(:subscribe)
    end
  end

  context "when user is not the author" do
    let(:user) { build_stubbed(:user) }

    it "permits create and forbids authoring or moderation actions", :aggregate_failures do
      expect(comment_policy).to permit_actions(%i[create])
      expect(comment_policy).to forbid_actions(
        %i[edit update destroy delete_confirm hide unhide moderator_create moderate admin_delete],
      )
      expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_create).for_action(:create)
    end

    context "with restricted roles" do
      let(:user) { create_role_user }

      it "enforces suspended, spam, and comment_suspended restrictions", :aggregate_failures do
        user.add_role(:suspended)
        expect(comment_policy).to forbid_actions(
          %i[create edit update destroy delete_confirm hide unhide admin_delete moderate subscribe],
        )
        expect(comment_policy).to permit_actions(%i[unsubscribe])

        user.remove_role(:suspended)
        user.add_role(:spam)
        expect(comment_policy).to forbid_actions(%i[moderate subscribe])
        expect(comment_policy).to permit_actions(%i[unsubscribe])

        user.remove_role(:spam)
        user.add_role(:comment_suspended)
        expect(comment_policy).to forbid_actions(
          %i[create edit update destroy delete_confirm hide unhide admin_delete moderate],
        )
      end
    end

    context "when user is a tag moderator" do
      let(:user) { create_role_user }

      before do
        user.add_role(:tag_moderator, build_stubbed(:tag))
      end

      it "permits moderation and moderator_create attributes", :aggregate_failures do
        expect(comment_policy).to permit_actions(%i[create moderator_create moderate])
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_moderator_create)
          .for_action(:moderator_create)
      end
    end

    context "when user is an admin or super_admin" do
      let(:user) { create_role_user(:admin) }

      it "permits moderation, admin_delete, and moderator_create attributes", :aggregate_failures do
        expect(comment_policy).to permit_actions(%i[create moderator_create admin_delete moderate])
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_moderator_create)
          .for_action(:moderator_create)
      end
    end

    context "when user is trusted" do
      let(:user) { create_role_user(:trusted) }

      it "permits moderation unless also suspended or marked as spam", :aggregate_failures do
        expect(comment_policy).to permit_actions(%i[moderator_create moderate])

        user.add_role(:suspended)
        expect(comment_policy).to forbid_actions(%i[moderate])

        user.remove_role(:suspended)
        user.add_role(:spam)
        expect(comment_policy).to forbid_actions(%i[moderate])
      end
    end
  end

  context "when user is the author" do
    let(:user) { comment.user }

    it "permits authoring actions and mass assignment while forbidding moderation", :aggregate_failures do
      expect(comment_policy).to permit_actions(%i[edit update new create delete_confirm destroy])
      expect(comment_policy).to forbid_actions(%i[moderator_create admin_delete moderate])
      expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_create).for_action(:create)
      expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)
    end

    context "with restricted or moderator roles" do
      let(:user) { create_role_user }
      let(:comment) { build_stubbed(:comment, commentable: podcast_episode, user: user) }

      it "enforces suspended and comment_suspended restrictions for authors", :aggregate_failures do
        user.add_role(:suspended)
        expect(comment_policy).to permit_actions(%i[preview destroy delete_confirm])
        expect(comment_policy).to forbid_actions(
          %i[edit update create hide unhide moderator_create admin_delete moderate],
        )
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)

        user.remove_role(:suspended)
        user.add_role(:comment_suspended)
        expect(comment_policy).to permit_actions(%i[edit update destroy delete_confirm])
        expect(comment_policy).to forbid_actions(%i[create hide unhide moderator_create admin_delete moderate])
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)
      end

      it "permits authoring and moderation actions for tag moderators", :aggregate_failures do
        user.add_role(:tag_moderator, build_stubbed(:tag))
        expect(comment_policy).to permit_actions(
          %i[edit update destroy delete_confirm moderator_create create moderate],
        )
        expect(comment_policy).to forbid_actions(%i[admin_delete])
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_moderator_create)
          .for_action(:moderator_create)
      end
    end
  end

  context "when user is a support admin" do
    let(:user) { create_role_user(:support_admin) }

    it "permits admin_access and forbids admin_delete", :aggregate_failures do
      expect(comment_policy).to permit_actions(%i[admin_access])
      expect(comment_policy).to forbid_actions(%i[admin_delete])
    end
  end

  context "when user is an admin" do
    let(:user) { create_role_user(:admin) }

    it { is_expected.to permit_actions(%i[admin_access admin_delete]) }
  end

  context "when user is commentable author" do
    subject(:comment_policy) { described_class.new(commentable_author, comment) }

    let(:commentable_author) { comment.commentable.user }
    let(:comment) { build_stubbed(:comment, commentable: article) }

    it "permits hide, unhide, and create while forbidding editing and moderation", :aggregate_failures do
      expect(comment_policy).to permit_actions(%i[hide unhide create])
      expect(comment_policy).to forbid_actions(
        %i[edit update destroy delete_confirm moderate moderator_create admin_delete],
      )
    end

    context "when comment author is the staff account" do
      let(:staff_account) { build_stubbed(:user) }
      let(:comment) { build_stubbed(:comment, commentable: article, user: staff_account) }

      before do
        allow(User).to receive(:staff_account).and_return(staff_account)
      end

      it "forbids hiding or moderating staff comments", :aggregate_failures do
        expect(comment_policy).to permit_actions([:create])
        expect(comment_policy).to forbid_actions(
          %i[hide unhide edit update destroy delete_confirm moderate moderator_create admin_delete],
        )
      end
    end
  end

  describe ".include_hidden_dom_class_for?" do
    it "hides create and new queries only when limit_comment_creation_to_admins? is true", :aggregate_failures do
      allow(described_class).to receive(:limit_comment_creation_to_admins?).and_return(false)
      %i[create create? new new? edit edit? update].each do |query|
        expect(described_class.include_hidden_dom_class_for?(query: query)).to be(false)
      end

      allow(described_class).to receive(:limit_comment_creation_to_admins?).and_return(true)
      %i[create create? new new?].each do |query|
        expect(described_class.include_hidden_dom_class_for?(query: query)).to be(true)
      end
      %i[edit edit? update destroy moderate?].each do |query|
        expect(described_class.include_hidden_dom_class_for?(query: query)).to be(false)
      end
    end
  end

  context "when limit_comment_creation_to_admins is enabled" do
    before do
      allow(described_class).to receive(:limit_comment_creation_to_admins?).and_return(true)
    end

    it "forbids creating comments for regular, trusted, and tag moderator users while keeping edit/destroy/moderate",
       :aggregate_failures do
      author_policy = described_class.new(comment.user, comment)
      expect(author_policy).to forbid_actions(%i[create new moderator_create])
      expect(author_policy).to permit_actions(%i[edit update destroy delete_confirm])

      role_user = create_role_user(:trusted)
      role_policy = described_class.new(role_user, comment)
      expect(role_policy).to forbid_actions(%i[create new moderator_create])
      expect(role_policy).to permit_actions(%i[moderate])

      role_user.remove_role(:trusted)
      role_user.add_role(:tag_moderator, build_stubbed(:tag))
      expect(role_policy).to forbid_actions(%i[create new moderator_create])
      expect(role_policy).to permit_actions(%i[moderate])
    end

    it "permits creating comments and moderator comments for admin and super_admin unless suspended",
       :aggregate_failures do
      role_user = create_role_user(:admin)
      role_policy = described_class.new(role_user, comment)
      expect(role_policy).to permit_actions(%i[create new moderator_create])

      role_user.add_role(:comment_suspended)
      expect(role_policy).to forbid_actions(%i[create new moderator_create])

      role_user.remove_role(:comment_suspended)
      role_user.remove_role(:admin)
      role_user.add_role(:super_admin)
      expect(role_policy).to permit_actions(%i[create new moderator_create])
    end
  end

  context "when target commentable belongs to a subforem with limit_comment_creation_to_admins enabled" do
    let(:restricted_subforem) { create(:subforem, domain: "restricted-comments.example.com") }
    let(:open_subforem) { create(:subforem, domain: "open-comments.example.com") }
    let(:restricted_article) { build_stubbed(:article, subforem_id: restricted_subforem.id) }
    let(:target_comment) { build_stubbed(:comment, commentable: restricted_article) }

    around do |example|
      original_subforem_id = RequestStore.store[:subforem_id]
      Settings::General.set_limit_comment_creation_to_admins(true, subforem_id: restricted_subforem.id)
      Settings::General.set_limit_comment_creation_to_admins(false, subforem_id: open_subforem.id)
      RequestStore.store[:subforem_id] = open_subforem.id
      example.run
    ensure
      RequestStore.store[:subforem_id] = original_subforem_id
    end

    it "forbids non-admins and permits admins even when posting via an unrestricted subforem", :aggregate_failures do
      regular_user = build_stubbed(:user)
      expect(described_class.new(regular_user, target_comment)).to forbid_actions(%i[create new moderator_create])

      role_user = create_role_user(:trusted)
      role_policy = described_class.new(role_user, target_comment)
      expect(role_policy).to forbid_actions(%i[create new moderator_create])

      role_user.remove_role(:trusted)
      role_user.add_role(:admin)
      expect(role_policy).to permit_actions(%i[create new moderator_create])
    end
  end
end
