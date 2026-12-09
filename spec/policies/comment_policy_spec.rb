require "rails_helper"

RSpec.describe CommentPolicy, type: :policy do
  subject(:comment_policy) { described_class.new(user, comment) }

  let(:article) { build_stubbed(:article) }
  let!(:comment) { create(:comment, commentable: create(:podcast_episode)) }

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

  context "when user is not signed-in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user wants to subscribe to a comment" do
    let(:user) { create(:user) }

    it { is_expected.to permit_actions(%i[subscribe]) }

    it { is_expected.to permit_mass_assignment_of(valid_attributes_for_subscribe).for_action(:subscribe) }
  end

  context "when user is not the author" do
    let!(:user) { create(:user) }

    it { is_expected.to permit_actions(%i[create]) }
    it { is_expected.to forbid_actions(%i[edit update destroy delete_confirm hide unhide moderator_create moderate]) }
    it { is_expected.to forbid_actions(%i[admin_delete]) }

    it { is_expected.to permit_mass_assignment_of(valid_attributes_for_create).for_action(:create) }

    context "with suspended status" do
      before { user.add_role(:suspended) }

      it { is_expected.to forbid_actions(%i[create edit update destroy delete_confirm hide unhide admin_delete]) }
      it { is_expected.to forbid_actions(%i[moderate subscribe]) }
      it { is_expected.to permit_actions(%i[unsubscribe]) }
    end

    context "with spam role" do
      before { user.add_role(:spam) }

      it { is_expected.to forbid_actions(%i[moderate subscribe]) }
      it { is_expected.to permit_actions(%i[unsubscribe]) }
    end

    context "with comment_suspended role" do
      before { user.add_role(:comment_suspended) }

      it { is_expected.to forbid_actions(%i[create edit update destroy delete_confirm hide unhide admin_delete]) }
      it { is_expected.to forbid_actions(%i[moderate]) }
    end

    context "when user is a tag moderator" do
      before do
        tag = create(:tag)
        user.add_role(:tag_moderator, tag)
      end

      it { is_expected.to permit_actions(%i[create moderator_create moderate]) }

      it do
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_moderator_create)
          .for_action(:moderator_create)
      end
    end

    context "when user is an admin or super_admin" do
      before { user.add_role(:admin) }

      it { is_expected.to permit_actions(%i[create moderator_create admin_delete moderate]) }

      it do
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_moderator_create)
          .for_action(:moderator_create)
      end
    end

    context "when user is trusted" do
      before { user.add_role(:trusted) }

      it { is_expected.to permit_actions(%i[moderator_create moderate]) }

      it "forbids moderating when user is also suspended" do
        user.add_role(:suspended)
        expect(comment_policy).to forbid_actions(%i[moderate])
      end

      it "forbids moderating when user is also marked as spam" do
        user.add_role(:spam)
        expect(comment_policy).to forbid_actions(%i[moderate])
      end
    end
  end

  context "when user is the author" do
    let(:user) { comment.user }

    it { is_expected.to permit_actions(%i[edit update new create delete_confirm destroy]) }
    it { is_expected.to forbid_actions(%i[moderator_create admin_delete moderate]) }

    it { is_expected.to permit_mass_assignment_of(valid_attributes_for_create).for_action(:create) }
    it { is_expected.to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update) }

    context "with suspended status" do
      before { user.add_role(:suspended) }

      it { is_expected.to permit_actions(%i[preview destroy delete_confirm]) }
      it { is_expected.to forbid_actions(%i[edit update create hide unhide moderator_create admin_delete moderate]) }

      it do
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)
      end
    end

    context "with comment_suspended role" do
      before { user.add_role(:comment_suspended) }

      it { is_expected.to permit_actions(%i[edit update destroy delete_confirm]) }
      it { is_expected.to forbid_actions(%i[create hide unhide moderator_create admin_delete moderate]) }

      it do
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)
      end
    end

    context "when user is a tag moderator" do
      before do
        tag = create(:tag)
        user.add_role(:tag_moderator, tag)
      end

      it { is_expected.to permit_actions(%i[edit update destroy delete_confirm moderator_create create moderate]) }
      it { is_expected.to forbid_actions(%i[admin_delete]) }

      it do
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_update).for_action(:update)
        expect(comment_policy).to permit_mass_assignment_of(valid_attributes_for_moderator_create)
          .for_action(:moderator_create)
      end
    end
  end

  context "when user is a support admin" do
    let(:user) { create(:user, :support_admin) }

    it { is_expected.to permit_actions(%i[admin_access]) }
    it { is_expected.to forbid_actions(%i[admin_delete]) }
  end

  context "when user is an admin" do
    let(:user) { create(:user, :admin) }

    it { is_expected.to permit_actions(%i[admin_access admin_delete]) }
  end

  context "when user is commentable author" do
    subject(:comment_policy) { described_class.new(commentable_author, comment) }

    let(:commentable_author) { comment.commentable.user }
    let(:comment) { build_stubbed(:comment, commentable: article) }

    it { is_expected.to permit_actions(%i[hide unhide create]) }
    it { is_expected.to forbid_actions(%i[edit update destroy delete_confirm moderate]) }
    it { is_expected.to forbid_actions(%i[moderator_create admin_delete]) }

    context "when comment author is the staff account" do
      let(:staff_account) { create(:user) }
      let(:comment) { build_stubbed(:comment, commentable: article, user: staff_account) }

      before do
        allow(User).to receive(:staff_account).and_return(staff_account)
      end

      it { is_expected.to permit_actions([:create]) }
      it { is_expected.to forbid_actions(%i[hide unhide edit update destroy delete_confirm]) }
      it { is_expected.to forbid_actions(%i[moderate moderator_create admin_delete]) }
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

      trusted_user = create(:user, :trusted)
      trusted_policy = described_class.new(trusted_user, comment)
      expect(trusted_policy).to forbid_actions(%i[create new moderator_create])
      expect(trusted_policy).to permit_actions(%i[moderate])

      tag_mod = create(:user)
      tag_mod.add_role(:tag_moderator, create(:tag))
      tag_mod_policy = described_class.new(tag_mod, comment)
      expect(tag_mod_policy).to forbid_actions(%i[create new moderator_create])
      expect(tag_mod_policy).to permit_actions(%i[moderate])
    end

    it "permits creating comments and moderator comments for admin and super_admin unless suspended",
       :aggregate_failures do
      admin = create(:user, :admin)
      expect(described_class.new(admin, comment)).to permit_actions(%i[create new moderator_create])

      super_admin = create(:user, :super_admin)
      expect(described_class.new(super_admin, comment)).to permit_actions(%i[create new moderator_create])

      admin.add_role(:comment_suspended)
      expect(described_class.new(admin, comment)).to forbid_actions(%i[create new moderator_create])
    end
  end

  context "when target commentable belongs to a subforem with limit_comment_creation_to_admins enabled" do
    let(:restricted_subforem) { create(:subforem, domain: "restricted-comments.example.com") }
    let(:open_subforem) { create(:subforem, domain: "open-comments.example.com") }
    let(:restricted_article) do
      create(:article, subforem_id: restricted_subforem.id, with_tags: false, with_main_image: false)
    end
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
      regular_user = create(:user)
      expect(described_class.new(regular_user, target_comment)).to forbid_actions(%i[create new moderator_create])

      trusted_user = create(:user, :trusted)
      expect(described_class.new(trusted_user, target_comment)).to forbid_actions(%i[create new moderator_create])

      admin = create(:user, :admin)
      expect(described_class.new(admin, target_comment)).to permit_actions(%i[create new moderator_create])
    end
  end
end
