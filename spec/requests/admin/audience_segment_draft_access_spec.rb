require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Restricted audience draft management" do
  # Re-fetch the helper after rollback because examples revoke access or delete the account.
  let_it_be(:helper_user, refind: true) do
    RequestStore.clear!
    create(:user, :single_resource_admin, resource: AudienceSegment)
  end
  let_it_be(:member, refind: true) { create(:user, username: "private_attendee") }
  let(:draft) { create(:audience_segment, name: "Workshop guests", review_state: :draft, draft_author: helper_user) }

  # These admin pages never render profiles or avatars, so skip building them for every user here.
  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  before do
    FeatureFlag.enable(:audience_segment_drafts)
    helper_user.roles.load
    SubPermissions.update_grant(user: helper_user, resource_type: "AudienceSegment",
                                sub_permissions: SubPermissions.build(allow: %w[manage_own_drafts]))
    sign_in helper_user
  end

  it "shows draft metadata and the stored member count without querying the roster or saved queries" do
    draft.segmented_users.create!(user: member)
    other = create(:audience_segment, name: "Other editor draft", review_state: :draft, draft_author: create(:user))
    legacy = create(:audience_segment, name: "Legacy audience")
    queries = []
    capture = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
      [admin_audience_segments_path, new_admin_audience_segment_path, admin_audience_segment_path(draft),
       edit_admin_audience_segment_path(draft)].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("1 member") unless path == new_admin_audience_segment_path
        expect(response.body).not_to include(other.name, legacy.name, member.email, member.username,
                                             "user_query_id", review_admin_audience_segment_path(draft))
      end
    end
    expect(queries.grep(/"segmented_users"|"user_queries"/i)).to be_empty
    expect(response.body).to include(draft.name, add_users_admin_audience_segment_path(draft))
    expect { get admin_audience_segment_path(other) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { get admin_audience_segment_path(legacy) }.to raise_error(ActiveRecord::RecordNotFound)
    get admin_audience_segment_path(draft, format: :csv)
    expect(response).to have_http_status(:not_acceptable)
  end

  it "creates a manual draft owned by the authenticated actor and audits only the segment ID" do
    allow(Audit::Logger).to receive(:log).and_call_original
    post admin_audience_segments_path, params: {
      audience_segment: { name: "Audience", draft_author_id: member.id, review_state: "approved", type_of: "posted" }
    }
    created = AudienceSegment.find_by!(name: "Audience")
    expect(created).to be_manual.and be_draft
    expect(created.draft_author).to eq(helper_user)
    expect(created.users).to be_empty
    expect(Audit::Logger).to have_received(:log).with(
      :internal, helper_user, { "action" => "audience_segment_create", "audience_segment_id" => created.id }
    )
    follow_redirect!
    expect(response.body).not_to include(member.email, member.username)
  end

  it "accepts blind membership edits without exposing matches, misses or eligibility" do
    allow(Audit::Logger).to receive(:log).and_call_original
    post add_users_admin_audience_segment_path(draft), params: { user_identifiers: member.username }
    expect(draft.reload).to have_attributes(users: [member], user_count: 1)
    message = flash[:success]
    expect(message).to eq(I18n.t("admin.audience_segments_controller.membership_processed"))
    expect(Audit::Logger).to have_received(:log).with(
      :internal, helper_user, { "action" => "audience_segment_add_users", "audience_segment_id" => draft.id }
    )
    post add_users_admin_audience_segment_path(draft), params: { user_identifiers: "unknown@example.com" }
    expect(flash[:success]).to eq(message)
    post remove_users_admin_audience_segment_path(draft), params: { user_identifiers: member.username }
    expect(flash[:success]).to eq(message)
    expect(draft.reload).to have_attributes(users: [], user_count: 0)
    expect(Audit::Logger).to have_received(:log).with(
      :internal, helper_user, { "action" => "audience_segment_remove_users", "audience_segment_id" => draft.id }
    )
  end

  it "never executes saved queries, rejects oversized or nested member input, and refuses review, approval " \
     "and deletion without writing or echoing identifiers", :aggregate_failures do
    allow(SegmentedUsers::UserIdentifierParser).to receive(:call).and_call_original
    post admin_audience_segments_path, params: { audience_segment: { name: "Unwanted" }, user_query_id: 1 }
    expect(response).to have_http_status(:forbidden)
    expect(AudienceSegment.exists?(name: "Unwanted")).to be(false)
    post add_users_admin_audience_segment_path(draft), params: { user_query_id: 1 }
    expect(response).to have_http_status(:forbidden)
    post add_users_admin_audience_segment_path(draft), params: { user_identifiers: (1..101).to_a.join(",") }
    expect(response).to have_http_status(:unprocessable_entity)
    post add_users_admin_audience_segment_path(draft), params: { user_identifiers: "a" * 8193 }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(SegmentedUsers::UserIdentifierParser).not_to have_received(:call)

    # Member input on creation is rejected without echoing the submitted identifiers
    post admin_audience_segments_path, params: { audience_segment: { name: "" }, user_identifiers: member.email }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include(member.email)

    # Nested membership selectors on metadata edits are rejected without echoing the supplied identifiers
    patch admin_audience_segment_path(draft), params: {
      audience_segment: { name: "Changed", user_identifiers: member.email }
    }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include(member.email)
    expect(draft.reload).to have_attributes(name: "Workshop guests", user_count: 0)

    # Review, approval and deletion are refused, including for the owner's draft
    get review_admin_audience_segment_path(draft)
    expect(response).to have_http_status(:forbidden)
    post approve_admin_audience_segment_path(draft), params: { review_token: draft.review_token }
    expect(response).to have_http_status(:forbidden)
    delete admin_audience_segment_path(draft)
    expect(response).to have_http_status(:forbidden)
    delete remove_user_admin_audience_segment_path(draft), params: { user_id: member.id }
    expect(response).to have_http_status(:forbidden)
    expect(draft.reload).to be_draft
    expect(AudienceSegment.where(draft_author: helper_user)).to contain_exactly(draft)
  end

  it "can rename its own draft after rollout is disabled, but cannot create another" do
    FeatureFlag.disable(:audience_segment_drafts)
    get new_admin_audience_segment_path
    expect(response).to have_http_status(:forbidden)
    post admin_audience_segments_path, params: { audience_segment: { name: "Unwanted" } }
    expect(response).to have_http_status(:forbidden)
    patch admin_audience_segment_path(draft), params: { audience_segment: { name: "Updated draft" } }
    expect(response).to redirect_to(admin_audience_segment_path(draft))
    expect(draft.reload.name).to eq("Updated draft")
  end

  it "stops showing and modifying a draft after staff approve it" do
    draft.segmented_users.create!(user: member)
    draft.approve!(review_token: draft.reload.review_token)
    expect { get admin_audience_segment_path(draft) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { patch admin_audience_segment_path(draft), params: { audience_segment: { name: "Changed" } } }
      .to raise_error(ActiveRecord::RecordNotFound)
    expect { post remove_users_admin_audience_segment_path(draft), params: { user_identifiers: member.username } }
      .to raise_error(ActiveRecord::RecordNotFound)
    expect(draft.users).to contain_exactly(member)
  end

  it "does not remove members if approval wins between lookup and acquiring the write lock" do
    draft.segmented_users.create!(user: member)
    approved = false
    approve_after_lookup = lambda do |*, payload|
      next if approved || payload[:class_name] != "AudienceSegment"

      approved = true
      draft.approve!(review_token: draft.reload.review_token)
    end

    ActiveSupport::Notifications.subscribed(approve_after_lookup, "instantiation.active_record") do
      post remove_users_admin_audience_segment_path(draft), params: { user_identifiers: member.username }
    end

    expect(response).to have_http_status(:forbidden)
    expect(draft.reload).to be_approved
    expect(draft.users).to contain_exactly(member)
  end

  it "removes access to the user's own drafts when the sub-permission is removed" do
    draft
    SubPermissions.update_grant(user: helper_user, resource_type: "AudienceSegment",
                                sub_permissions: SubPermissions.build(allow: []))
    expect { get admin_audience_segment_path(draft) }.to raise_error(Pundit::NotAuthorizedError)
  end

  it "never resolves private email addresses or unregistered users and still audits missed attempts" do
    unregistered = create(:user, username: "unreg_guest", registered: false)
    allow(Audit::Logger).to receive(:log).and_call_original

    post add_users_admin_audience_segment_path(draft),
         params: { user_identifiers: "#{member.email}, #{unregistered.username}" }
    expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.membership_processed"))
    expect(draft.reload).to have_attributes(users: [], user_count: 0)
    expect(Audit::Logger).to have_received(:log).with(
      :internal, helper_user, { "action" => "audience_segment_add_users", "audience_segment_id" => draft.id }
    )

    draft.segmented_users.create!(user: member)
    post remove_users_admin_audience_segment_path(draft), params: { user_identifiers: member.email }
    expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.membership_processed"))
    expect(draft.reload).to have_attributes(users: [member], user_count: 1)
    expect(Audit::Logger).to have_received(:log).with(
      :internal, helper_user, { "action" => "audience_segment_remove_users", "audience_segment_id" => draft.id }
    )
  end

  it "nullifies draft_author_id when the helper user is deleted without removing the segment" do
    expect(draft.draft_author_id).to eq(helper_user.id)
    # Users::Delete scrubs the profile, so give this user the profile production accounts always have
    create(:profile, user: helper_user)
    Users::Delete.call(helper_user)
    expect(User.exists?(helper_user.id)).to be(false)
    expect(AudienceSegment.exists?(draft.id)).to be(true)
    expect(draft.reload.draft_author_id).to be_nil
  end

  context "with an unrestricted AudienceSegment resource admin (non-global admin)" do
    let(:segment_admin) { create(:user, :single_resource_admin, resource: AudienceSegment) }
    let!(:system_segment) { AudienceSegment.create!(type_of: :trusted) }
    let!(:legacy_segment) { create(:audience_segment, name: "Manual legacy", users: [member]) }
    let!(:linked_email) { create(:email, subject: "Secret Campaign Subject", audience_segment: legacy_segment) }
    let!(:user_query) do
      create(:user_query, name: "Private Admin Query", created_by: create(:user),
                          query: "SELECT id FROM users WHERE username = '#{member.username}'")
    end

    before do
      sign_in segment_admin
    end

    it "manages manual segments and reviews drafts while hiding system segments, emails, and queries",
       :aggregate_failures do
      draft.segmented_users.create!(user: member)

      get admin_audience_segments_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(legacy_segment.name, draft.name)
      expect(response.body).not_to include("System Automatic Segments", system_segment.display_name, "Compose Email")

      expect { get admin_audience_segment_path(system_segment) }.to raise_error(ActiveRecord::RecordNotFound)

      get admin_audience_segment_path(legacy_segment)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(member.username)
      expect(response.body).not_to include(member.email, linked_email.subject, user_query.name, "user_query_id")

      get admin_audience_segment_path(legacy_segment, search: member.email)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(member.username)

      get review_admin_audience_segment_path(draft)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("@#{helper_user.username}")

      post approve_admin_audience_segment_path(draft), params: { review_token: draft.reload.review_token }
      expect(response).to redirect_to(admin_audience_segment_path(draft))
      expect(draft.reload).to be_approved
    end

    it "forbids saved UserQuery execution and ignores private email addresses on member addition",
       :aggregate_failures do
      other_member = create(:user, username: "other_attendee", email: "other_private@example.com")

      post admin_audience_segments_path, params: { audience_segment: { name: "Blocked" }, user_query_id: user_query.id }
      expect(response).to have_http_status(:forbidden)
      expect(AudienceSegment.exists?(name: "Blocked")).to be(false)

      post add_users_admin_audience_segment_path(legacy_segment), params: { user_query_id: user_query.id }
      expect(response).to have_http_status(:forbidden)

      post add_users_admin_audience_segment_path(legacy_segment), params: { user_identifiers: other_member.email }
      expect(response).to redirect_to(admin_audience_segment_path(legacy_segment))
      expect(legacy_segment.reload.users).not_to include(other_member)

      post add_users_admin_audience_segment_path(legacy_segment), params: { user_identifiers: other_member.username }
      expect(response).to redirect_to(admin_audience_segment_path(legacy_segment))
      expect(legacy_segment.reload.users).to include(other_member)
    end
  end
end
