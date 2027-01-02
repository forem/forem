require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ArticlesUpdate" do
  before_all { RequestStore.clear! }

  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:organization2, refind: true) { create(:organization) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:third_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:other_article, refind: true) { create(:article, user: user2, with_tags: false, with_main_image: false) }

  let(:user_org) do
    create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
    organization
  end
  let(:collection) { create(:collection, user: user) }

  before do
    sign_in user
  end

  it "updates ordinary, front matter, and video thumbnail params while rejecting invalid or unpermitted attributes",
     :aggregate_failures do
    new_title = "NEW TITLE #{rand(100)}"
    put "/articles/#{article.id}", params: {
      article: {
        title: new_title,
        body_markdown: "Yo ho ho#{rand(100)}",
        tag_list: "yo",
        hidden_billboard_locations: ["post_fixed_bottom"]
      }
    }
    expect(article.reload.title).to eq(new_title)
    expect(article.hidden_billboard_locations).to eq([])

    put "/articles/#{article.id}", params: {
      article: { title: "", body_markdown: "Hello World" },
      format: :json
    }
    expect(response).to have_http_status(:unprocessable_entity)

    put "/articles/#{article.id}", params: {
      article: {
        title: "hello",
        body_markdown: "---\ntitle: hey hey hahuu\npublished: false\n---\nYo ho ho#{rand(100)}",
        tag_list: "yo",
        version: "v1"
      }
    }
    expect(article.reload.edited_at).to be > 5.seconds.ago
    expect(article.reload.title).to eq("hey hey hahuu")

    put "/articles/#{article.id}", params: {
      article: { video_thumbnail_url: "https://i.imgur.com/HPiu7N4.jpg" }
    }
    expect(response).to redirect_to "#{article.path}/edit"
    expect(article.reload.video_thumbnail_url).to include "https://i.imgur.com/HPiu7N4.jpg"

    put "/articles/#{article.id}", params: { article: { archived: true } }
    expect(article.archived).to be(false)
    expect(article.reload.archived).to be(true)
  end

  it "adds, preserves, and removes organization ID when user updates", :aggregate_failures do
    user_org_id = user_org.id
    put "/articles/#{article.id}", params: {
      article: { organization_id: user_org_id }
    }
    expect(article.reload.organization_id).to eq user_org_id

    put "/articles/#{article.id}", params: {
      article: { title: "new_title", body_markdown: "Yo ho ho#{rand(100)}", tag_list: "yo" }
    }
    expect(article.reload.organization_id).to eq user_org_id

    put "/articles/#{article.id}", params: {
      # use empty string instead of nil to mock article form submission
      article: { organization_id: "" }
    }
    expect(article.reload.organization_id).to be_nil
  end

  it "moves an organization article to the selected personal series", :aggregate_failures do
    personal_collection = create(:collection, user: user, slug: "shared-series")
    create(:article, user: user, with_collection: personal_collection, with_tags: false, with_main_image: false)
    org_collection = create(:collection, user: user, organization: user_org, slug: personal_collection.slug)
    article.update_columns(organization_id: user_org.id, collection_id: org_collection.id)

    put "/articles/#{article.id}", params: {
      article: { organizationId: "", series: personal_collection.slug, bodyMarkdown: "Sample article body" }
    }, as: :json

    expect(response).to have_http_status(:ok)
    expect(article.reload.organization_id).to be_nil
    expect(article.collection).to eq(personal_collection)
  end

  it "allows an org admin to manage member co-authors and reassign the author while rejecting outsiders",
     :aggregate_failures do
    admin_org_id = user_org.id
    article.update_columns(organization_id: admin_org_id)
    other_user = user2
    create(:organization_membership, user: other_user, organization: user_org)
    outsider = third_user

    put "/articles/#{article.id}", params: { article: { co_author_ids_list: outsider.id.to_s }, format: :json }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(article.reload.co_author_ids).to eq([])

    put "/articles/#{article.id}", params: { article: { user_id: other_user.id } }
    expect(article.reload.user).to eq(other_user)
    expect(article.organization_id).to eq(admin_org_id)

    put "/articles/#{article.id}", params: { article: { co_author_ids_list: user.id.to_s } }
    expect(article.reload.co_author_ids).to eq([user.id])
  end

  it "enforces org admin permissions when moving articles between orgs or combining user_id and organization_id",
     :aggregate_failures do
    admin_org = user_org
    create(:organization_membership, user: user2, organization: admin_org)
    other_article.update_columns(organization_id: admin_org.id)
    article.update_columns(organization_id: admin_org.id)

    put "/articles/#{other_article.id}", params: { article: { organization_id: organization2.id } }
    expect(response).to have_http_status(:ok)
    expect(other_article.reload.organization_id).to eq(admin_org.id)

    # Even if the editor is a regular member of the target organization, only admins of that org may reassign into it
    editor_org2_membership = create(:organization_membership, user: user, organization: organization2,
                                                              type_of_user: "member")
    # Cannot simultaneously reassign author to user2 and move to organization2 where user2 is not a member
    put "/articles/#{article.id}", params: { article: { user_id: user2.id, organization_id: organization2.id } }
    expect(response).to have_http_status(:ok)
    expect(article.reload.organization_id).to eq(admin_org.id)
    expect(article.user_id).to eq(user2.id)

    # Add user2 as a member of organization2; editor is still only a member of org2
    create(:organization_membership, user: user2, organization: organization2, type_of_user: "member")
    put "/articles/#{other_article.id}", params: { article: { organization_id: organization2.id } }
    expect(response).to have_http_status(:ok)
    expect(other_article.reload.organization_id).to eq(admin_org.id)

    article.update_columns(user_id: user.id, organization_id: admin_org.id)
    put "/articles/#{article.id}", params: { article: { user_id: user2.id, organization_id: organization2.id } }
    expect(response).to have_http_status(:ok)
    expect(article.reload.organization_id).to eq(admin_org.id)
    expect(article.user_id).to eq(user2.id)

    # Cannot simultaneously detach an org article into a personal post while reassigning authorship to another user
    article.update_columns(user_id: user.id, organization_id: admin_org.id)
    put "/articles/#{article.id}", params: { article: { user_id: user2.id, organization_id: "" } }
    expect(response).to have_http_status(:ok)
    expect(article.reload.organization_id).to be_nil
    expect(article.user_id).to eq(user.id)

    # Promoting editor to admin of organization2 allows moving a shared member's article between them
    editor_org2_membership.update!(type_of_user: "admin")
    put "/articles/#{other_article.id}", params: { article: { organization_id: organization2.id } }
    expect(response).to have_http_status(:ok)
    expect(other_article.reload.organization_id).to eq(organization2.id)
  end

  describe "co-author invitations" do
    let(:follower) { third_user }

    def put_invitees(invitee_ids, on: article)
      put "/articles/#{on.id}", params: { article: { co_author_invitee_ids: invitee_ids } }, as: :json
    end

    before { follower.follow(user) }

    context "when toggling and using the feature" do
      before { FeatureFlag.enable(:co_author_invitations) }

      it "ignores invitees when disabled, then invites, preserves when omitted, and withdraws when enabled",
         :aggregate_failures do
        FeatureFlag.disable(:co_author_invitations)
        put_invitees([follower.id])
        expect(article.co_author_invitations).to be_empty

        FeatureFlag.enable(:co_author_invitations)
        put_invitees([follower.id])
        expect(article.co_author_invitations.reload.pluck(:user_id)).to eq([follower.id])

        put "/articles/#{article.id}", params: { article: { title: "A new title" } }, as: :json
        expect(article.co_author_invitations.count).to eq(1)

        CoAuthorInvitations::Accept.call(article.co_author_invitations.first)
        put_invitees([])

        expect(article.co_author_invitations.reload).to be_empty
        expect(article.reload.co_author_ids).to eq([])
      end

      it "rejects invalid invitees and ignores the list when edited by a non-author", :aggregate_failures do
        put "/articles/#{article.id}", params: { article: { title: "A new title", co_author_invitee_ids: [user2.id] } },
                                       as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(article.reload.title).not_to eq("A new title")

        follower.follow(user2) # so the invitation itself would be valid
        user.add_role(:super_admin)

        put_invitees([follower.id], on: other_article)

        expect(other_article.co_author_invitations).to be_empty
      end
    end
  end

  it "forbids other users from editing an article unless super_admin and preserves org ownership",
     :aggregate_failures do
    expect do
      put "/articles/#{other_article.id}", params: { article: { body_markdown: "hello" } }
    end.to raise_error(Pundit::NotAuthorizedError)

    create(:organization_membership, user: user2, organization: organization2)
    other_article.update_columns(organization_id: organization2.id)
    user.add_role(:super_admin)
    put "/articles/#{other_article.id}",
        params: { article: { title: "new", body_markdown: "hello", post_under_org: true } }
    expect(other_article.reload.title).to eq("new")
    expect(other_article.organization_id).to be_in(user2.organization_ids)
  end

  it "creates a new collection, assigns an existing series, and resets when empty series is passed",
     :aggregate_failures do
    expect do
      put "/articles/#{article.id}", params: {
        article: { series: "new slug", body_markdown: "blah" }
      }
    end.to change(Collection, :count).by(1)
    expect(article.reload.collection_id).not_to be_nil

    put "/articles/#{article.id}", params: {
      article: { series: collection.slug, body_markdown: "blah" }
    }
    expect(article.reload.collection_id).to eq(collection.id)

    put "/articles/#{article.id}", params: {
      article: { series: "", body_markdown: "blah" }
    }
    expect(article.reload.collection).to be_nil
  end

  it "removes published notifications on unpublish, busts author cache, and skips re-notifying on republish",
     :aggregate_failures do
    user2.follow(user)
    allow(EdgeCache::BustUser).to receive(:call)

    sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) do
      Notification.send_to_followers(article, "Published")
    end
    expect(article.notifications.size).to eq 1

    put "/articles/#{article.id}", params: {
      article: { body_markdown: article.body_markdown.gsub("published: true", "published: false"), version: "v1" }
    }
    expect(article.notifications.reload.size).to eq 0
    expect(EdgeCache::BustUser).to have_received(:call).with(user)

    sidekiq_assert_not_enqueued_with(job: Notifications::NotifiableActionWorker) do
      put "/articles/#{article.id}", params: {
        article: { published: true, body_markdown: "blah", version: "v1" }
      }
    end
  end

  it "preserves video_source_url when omitted or unsupported and clears it when empty or null",
     :aggregate_failures do
    article.update!(video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    expect(article.reload.video).to be_present

    put "/articles/#{article.id}",
        params: { article: { title: "New title" } }.to_json,
        headers: { "Content-Type" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(article.reload.video_source_url).to eq("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    expect(article.video).to be_present

    put "/articles/#{article.id}",
        params: { article: { video_source_url: "https://vimeo.com/123456" } }.to_json,
        headers: { "Content-Type" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(article.reload.video_source_url).to eq("https://www.youtube.com/watch?v=dQw4w9WgXcQ")

    put "/articles/#{article.id}", params: { article: { video_source_url: "" } }
    expect(response).to have_http_status(:ok)
    expect(article.reload.video_source_url).to be_nil
    expect(article.video).to be_nil

    article.update!(video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    put "/articles/#{article.id}",
        params: { article: { video_source_url: nil } }.to_json,
        headers: { "Content-Type" => "application/json" }
    expect(response).to have_http_status(:ok)
    expect(article.reload.video_source_url).to be_nil
    expect(article.video).to be_nil
  end

  context "when setting published_at in editor v2" do
    let(:tomorrow) { 1.day.from_now }
    let(:published_at) { "#{tomorrow.strftime('%d.%m.%Y')} 18:00" }
    let(:published_at_date) { tomorrow.strftime("%d.%m.%Y") }
    let(:published_at_time) { "18:00" }
    let(:attributes) do
      { title: "NEW TITLE #{rand(100)}", body_markdown: "Yo ho ho#{rand(100)}",
        published_at_date: published_at_date, published_at_time: published_at_time }
    end

    it "handles scheduled => scheduled, scheduled => immediate, draft => scheduled, and published => published",
       :aggregate_failures do
      # scheduled => scheduled
      article.update_column(:published_at, 3.days.from_now)
      put "/articles/#{article.id}", params: { article: attributes.merge(published: true, timezone: "Europe/Moscow") }
      published_at_utc = article.reload.published_at.in_time_zone("UTC").strftime("%m/%d/%Y %H:%M")
      expect(published_at_utc).to eq("#{tomorrow.strftime('%m/%d/%Y')} 15:00")

      # scheduled => published immediately
      article.update_column(:published_at, 3.days.from_now)
      now = Time.current
      put "/articles/#{article.id}", params: { article: attributes.except(:published_at_date).merge(published: true) }
      expect(article.reload.published_at).to be_within(1.minute).of(now)

      # draft => scheduled
      article.update_columns(published: false, published_at: nil)
      put "/articles/#{article.id}",
          params: { article: attributes.merge(published: true, timezone: "America/Mexico_City") }
      article.reload
      expect(article.published_at.in_time_zone("UTC").strftime("%m/%d/%Y %H:%M"))
        .to eq("#{(tomorrow + 1.day).strftime('%m/%d/%Y')} 00:00")
      expect(article.published).to be true

      # published => published
      published_at = DateTime.parse("2022-01-01 15:00 -0400")
      article.update_column(:published_at, published_at)
      put "/articles/#{article.id}", params: { article: attributes.merge(timezone: "Europe/Moscow") }
      expect(article.reload.published_at).to eq(published_at)
    end

    it "keeps the scheduled time when saved again from a legacy timezone name" do
      scheduled_at = 3.days.from_now.beginning_of_minute
      article.update_column(:published_at, scheduled_at)
      # the editor shows the scheduled time in the browser's zone and sends it back unchanged
      local = scheduled_at.in_time_zone("Asia/Kolkata")
      put "/articles/#{article.id}", params: {
        article: attributes.merge(published: true, timezone: "Asia/Calcutta",
                                  published_at_date: local.strftime("%Y-%m-%d"),
                                  published_at_time: local.strftime("%H:%M"))
      }
      expect(article.reload.published_at).to eq(scheduled_at)
    end
  end

  context "when setting published_at in editor v1" do
    it "handles scheduled => scheduled, published => published, draft => published, and exported date frontmatter",
       :aggregate_failures do
      published_at = 3.days.from_now.in_time_zone("Asia/Dhaka")
      article.update_columns(published: true, published_at: 1.day.from_now)
      body_markdown = "---\ntitle: super-article\npublished: true\ndescription:\ntags: heytag
      \npublished_at: #{published_at.strftime('%Y-%m-%d %H:%M %z')}\n---\n\nHey this is the article"

      put "/articles/#{article.id}", params: { article: { body_markdown: body_markdown } }
      expect(article.reload.published_at).to be_within(1.minute).of(published_at)

      past_published_at = DateTime.parse("2022-05-23 18:00 +0030")
      article.update_columns(published: true, published_at: past_published_at)
      next_markdown = "---\ntitle: super-article\npublished: true\ndescription:\ntags: heytag
      \npublished_at: #{1.day.from_now.strftime('%Y-%m-%d %H:%M %z')}\n---\n\nHey this is the article"

      put "/articles/#{article.id}", params: { article: { body_markdown: next_markdown } }
      expect(article.reload.published_at).to eq(past_published_at)

      article.update_columns(published: false, published_at: nil)
      draft_markdown = "---\ntitle: super-article\npublished: true\ndescription:\ntags: heytag
      \n---\n\nHey this is the article"
      put "/articles/#{article.id}", params: { article: { body_markdown: draft_markdown } }
      expect(article.reload.published_at).to be_within(1.minute).of(Time.current)

      date_was = "2022-05-02 19:00:30 UTC"
      date_new = "2022-08-30 19:00:30 UTC"
      article.update_columns(published: false, published_from_feed: true, published_at: nil)
      exported_markdown = "---\ntitle: super-article\npublished: true\ndescription:\ntags: heytag
      \ndate: #{date_was}---\n\nHey this is the article"
      put "/articles/#{article.id}", params: { article: { body_markdown: exported_markdown, version: "v1" } }
      article.reload
      expect(article.published).to be true
      expect(article.published_at).to be_within(1.minute).of(DateTime.parse(date_was))

      updated_markdown = "---\ntitle: super-article\npublished: true\ndescription:\ntags: heytag
      \ndate: #{date_new}---\n\nHey this is the article"
      put "/articles/#{article.id}", params: { article: { body_markdown: updated_markdown, version: "v1" } }
      expect(article.reload.published_at).to be_within(1.minute).of(DateTime.parse(date_was))
    end
  end

  context "when changing an author inside an organization" do
    before do
      user.add_role(:admin)
      user.organization_memberships.create(organization: organization, type_of_user: "admin")
    end

    let(:draft) do
      create(:article, user: user2, published: false, organization: organization,
                       with_tags: false, with_main_image: false)
    end
    let(:scheduled_article) do
      create(:article, user: user2, published_at: 2.days.from_now, published: false, organization: organization,
                       with_tags: false, with_main_image: false)
    end

    it "changes the author and preserves published_at for scheduled draft and scheduled published articles",
       :aggregate_failures do
      put "/articles/#{draft.id}", params: {
        article: { user_id: user.id, from_dashboard: true }
      }
      expect(draft.reload.user_id).to eq(user.id)

      published_at_was = scheduled_article.published_at
      put "/articles/#{scheduled_article.id}", params: {
        article: { user_id: user.id, from_dashboard: true }
      }
      scheduled_article.reload
      expect(scheduled_article.user_id).to eq(user.id)
      expect(scheduled_article.published_at).to be_within(1.second).of(published_at_was)

      # mirrors the original "scheduled article" case: published with a future published_at
      scheduled_article.update_columns(user_id: user2.id, published: true)
      put "/articles/#{scheduled_article.id}", params: {
        article: { user_id: user.id, from_dashboard: true }
      }
      scheduled_article.reload
      expect(scheduled_article.user_id).to eq(user.id)
      expect(scheduled_article.published_at).to be_within(1.second).of(published_at_was)
    end
  end

  describe "ai_disclosure_level" do
    it "returns 422 for unrecognized values, normalizes synonyms, and ignores the field when disabled",
       :aggregate_failures do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
      article.update!(ai_disclosure_level: :no_ai)

      put "/articles/#{article.id}", params: { article: { title: "Should Not Save", aiDisclosureLevel: "bogus" } },
                                     as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["ai_disclosure_level"]).to include("is invalid")
      expect(article.reload).to be_no_ai
      expect(article.title).not_to eq("Should Not Save")

      FeatureFlag.enable(:co_author_invitations)
      third_user.follow(user)
      put "/articles/#{article.id}",
          params: { article: { ai_disclosure_level: "bogus", co_author_invitee_ids: [third_user.id] } }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(article.co_author_invitations).to be_empty

      put "/articles/#{article.id}", params: { article: { ai_disclosure_level: "AI Assisted" } }, as: :json
      expect(response).to have_http_status(:ok)
      expect(article.reload).to be_some_ai

      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false)
      put "/articles/#{article.id}", params: { article: { ai_disclosure_level: "bogus" } }, as: :json
      expect(response).to have_http_status(:ok)
      expect(article.reload).to be_some_ai
    end
  end
end
