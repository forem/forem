require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Moderator::BanishUser, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let_it_be(:moderator, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  describe "DEV → Core moderation sync" do
    before do
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
      Settings::General.customerio_cdp_enabled = true
      FeatureFlag.enable(:dev_core_user_sync)
    end

    after { FeatureFlag.remove(:dev_core_user_sync) }

    it "emits user_banished carrying the pre-banish username without emitting user_suspended", :aggregate_failures do
      original_username = user.username

      with_trackable_events do
        described_class.call(user: user, admin: admin)
      end

      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_banished", [user.id],
              hash_including("old_username" => original_username), anything)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
        .with(anything, "user_suspended", anything, anything, anything)
    end
  end

  it "suspends, renames, clears profile fields, busts user cache keys, and attributes BanishedUser",
     :aggregate_failures do
    original_username = user.username
    profile_field = create(:profile_field, label: "Test field")
    attr_name = profile_field.attribute_name
    user.profile.update!("summary" => "bio", "location" => "NYC", "website_url" => "https://example.com",
                         attr_name => "text is here")
    allow(EdgeCache::BustUser).to receive(:call).and_call_original

    described_class.call(user: user, admin: admin)

    expect(user.suspended?).to be(true)
    expect(user.username).to include "spam_"
    expect(user.old_username).to eq(original_username)
    expect(EdgeCache::BustUser).to have_received(:call).with(user).at_least(:once)
    expect(user.profile.summary).to be_blank
    expect(user.profile.location).to be_blank
    expect(user.profile.website_url).to be_blank
    expect(user.profile.data).to be_empty
    expect(user.profile.public_send(attr_name)).to be_blank
    expect(user.github_username).to be_blank
    expect(user.twitter_username).to be_blank
    expect(user.facebook_username).to be_blank
    banished_record = BanishedUser.find_by(username: original_username)
    expect(banished_record).to be_present
    expect(banished_record.banished_by).to eq(admin)
  end

  it "also records synthetic Google and Apple provider usernames without banishing bare Apple first names",
     :aggregate_failures do
    oauth_user = create(
      :user,
      profile_image: nil,
      username: "ada_lovelace",
      google_oauth2_username: "Ada_Lovelace_a1b2c3d4e5f6",
      apple_username: "ada_lovelace_f6e5d4c3b2a1",
    )
    bare_apple_user = create(:user, profile_image: nil, username: "grace_hopper", apple_username: "grace")

    described_class.call(user: oauth_user, admin: admin)
    described_class.call(user: bare_apple_user, admin: admin)

    expect(BanishedUser.exists?(username: "ada_lovelace")).to be(true)
    expect(BanishedUser.exists?(username: "ada_lovelace_a1b2c3d4e5f6")).to be(true)
    expect(BanishedUser.exists?(username: "ada_lovelace_f6e5d4c3b2a1")).to be(true)
    expect(BanishedUser.exists?(username: "grace_hopper")).to be(true)
    expect(BanishedUser.exists?(username: "grace")).to be(false)
  end

  it "removes only the banished member's draft even when the studio is disabled", :aggregate_failures do
    draft = ProfileDraft.create!(user: user, story: "My first project")
    other_draft = ProfileDraft.create!(user: moderator)
    expect(FeatureFlag.enabled_for_user?(:profile_studio, user)).to be(false)

    sidekiq_perform_enqueued_jobs do
      described_class.call(user: user, admin: admin)
    end

    expect(User.exists?(user.id)).to be(true)
    expect(ProfileDraft.exists?(draft.id)).to be(false)
    expect(ProfileDraft.exists?(other_draft.id)).to be(true)
  end

  it "removes everything", :aggregate_failures do
    # should remove:
    #   articles, comments, follows, reactions, podcasts, organizations, abuse_reports, and vomit reactions

    article = create(:article, user: user, published: true, with_tags: false, with_main_image: false)
    other_article = create(:article, user: moderator, published: true, with_tags: false, with_main_image: false)
    podcast = create(:podcast, creator: user)
    create(:podcast_ownership, owner: user, podcast: podcast)
    create(:comment, user: user, commentable: article)
    create(:reaction, category: "like", reactable: other_article, user: user)
    create(:reaction, category: "vomit", reactable: user, user: moderator)
    user.follow(moderator)
    create(:feedback_message, :abuse_report, reporter_id: moderator.id, offender_id: user.id)
    create(:organization_membership, user: user, type_of_user: "admin")

    expect do
      sidekiq_assert_enqueued_with(job: Users::ResolveSpamReportsWorker, args: [user.id]) do
        described_class.call(user: user, admin: admin)
      end
    end.to change { user.comments.count }.by(-1)
      .and change { user.articles.count }.by(-1)
      .and change { user.follows.count }.by(-1)
      .and change { user.reactions.count }.by(-1)
      .and change { user.created_podcasts.count }.by(-1)
      .and change { user.organizations.count }.by(-1)
      .and change { Reaction.where(reactable: user).count }.by(-1)
      .and change { user.offender_feedback_messages.first.status }.from("Open").to("Resolved")
      .and change(Organization, :count).by(-1)
  end
end
