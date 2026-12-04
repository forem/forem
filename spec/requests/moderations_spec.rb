require "rails_helper"

RSpec.shared_examples "an elevated privilege required request" do |path|
  context "when not logged-in" do
    it "does not grant access", :proper_status do
      get path
      expect(response).to have_http_status(:not_found)
    end

    it "raises Pundit::NotAuthorizedError internally" do
      expect { get path }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  context "when user is not trusted" do
    before { sign_in create(:user, :without_profile, profile_image: nil) }

    it "does not grant access", :proper_status do
      get path
      expect(response).to have_http_status(:not_found)
    end

    it "internally raise Pundit::NotAuthorized internally" do
      expect { get path }.to raise_error(Pundit::NotAuthorizedError)
    end
  end
end

RSpec.describe "Moderations" do
  let(:trusted_user) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: author) }
  let(:comment) { create(:comment, commentable: article, user: author) }
  let(:staff_account) { build_stubbed(:user) }

  it_behaves_like "an elevated privilege required request", "/username/random-article/mod"
  it_behaves_like "an elevated privilege required request", "/username/comment/1/mod"
  it_behaves_like "an elevated privilege required request", "/username/random-article/actions_panel"

  context "when user is trusted" do
    before do
      sign_in trusted_user
      allow(User).to receive(:staff_account).and_return(staff_account)
    end

    it "grants access to comment moderation" do
      get "#{comment.path}/mod"
      expect(response).to have_http_status(:ok)
    end

    it "grant access to article moderation" do
      get "#{article.path}/mod"
      expect(response).to have_http_status(:ok)
    end

    it "grants access to /mod index and excludes [Boost] articles", :aggregate_failures do
      article
      boost_article = create(:article, user: author, title: "[Boost]", with_tags: false)
      get "/mod"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(article.title))
      expect(response.body).not_to include(CGI.escapeHTML(boost_article.title))
    end

    it "grants access to /mod/:tag index with articles", :aggregate_failures do
      get "/mod/#{article.tags.first}"
      expect(response.body).to include("##{article.tags.first.name}")
      expect(response.body).to include(CGI.escapeHTML(article.title))
    end

    it "returns not found for inappropriate tags or missing articles", :aggregate_failures do
      expect { get "/mod/dsdsdsweweedsdseweww" }.to raise_exception(ActiveRecord::RecordNotFound)
      expect do
        get "/#{trusted_user.username}/dsdsdsweweedsdseweww/mod/"
      end.to raise_exception(ActiveRecord::RecordNotFound)
    end

    it "returns not found for unpublished or scheduled articles", :aggregate_failures do
      draft_article = create(:article, user: author, published: false, with_tags: false)
      scheduled_article = create(:article, user: author, published: true, published_at: 2.days.from_now,
                                           with_tags: false)

      expect { get "#{draft_article.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{draft_article.path}/actions_panel" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{scheduled_article.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{scheduled_article.path}/actions_panel" }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "returns not found for comments on unpublished content or deleted comments", :aggregate_failures do
      draft_article = create(:article, user: author, published: true, with_tags: false)
      draft_comment = create(:comment, commentable: draft_article, user: author)
      draft_article.update_columns(published: false)
      unpublished_podcast = create(:podcast, published: false)
      unpublished_episode = create(:podcast_episode, podcast: unpublished_podcast)
      episode_comment = create(:comment, commentable: unpublished_episode, user: author)
      deleted_comment = create(:comment, commentable: article, user: author, deleted: true)

      expect { get "#{draft_comment.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{episode_comment.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{deleted_comment.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "forbids suspended trusted users from moderating comments or viewing /mod", :aggregate_failures do
      trusted_user.add_role(:suspended)

      expect { get "#{comment.path}/mod" }.to raise_error(Pundit::NotAuthorizedError)

      get "/mod"
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("mod-center")
    end

    it "forbids spam trusted users from moderating comments or viewing /mod", :aggregate_failures do
      trusted_user.add_role(:spam)

      expect { get "#{comment.path}/mod" }.to raise_error(Pundit::NotAuthorizedError)

      get "/mod"
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("mod-center")
    end
  end

  context "when user is a support admin" do
    let(:support_admin) { create(:user, :support_admin, :without_profile, profile_image: nil) }
    let(:deleted_comment) { create(:comment, commentable: article, user: author, deleted: true) }

    before do
      sign_in support_admin
      allow(User).to receive(:staff_account).and_return(staff_account)
    end

    it "forbids support-only accounts from comment moderation" do
      expect { get "#{deleted_comment.path}/mod" }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "allows support admins who are also trusted to view deleted comments in moderation" do
      support_admin.add_role(:trusted)

      get "#{deleted_comment.path}/mod"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "actions_panel" do
    context "when the user is a tag moderator" do
      let(:tag_mod) { create(:user, :tag_moderator, :without_profile, profile_image: nil) }
      let(:tag) { tag_mod.roles.find_by(name: "tag_moderator").resource }
      let(:article1) { create(:article, user: author, tags: tag) }
      let(:article2) { create(:article, user: author, tags: "javascript, cool, beans") }

      it "shows remove option when article has tag and add option when it does not", :aggregate_failures do
        tag_mod.add_role(:trusted)
        sign_in tag_mod

        get "#{article1.path}/actions_panel"
        expect(response.body).to include "circle centered-icon remove-icon"

        get "#{article2.path}/actions_panel"
        expect(response.body).to include "circle centered-icon add-icon"
      end
    end
  end

  context "when the user is trusted" do
    it "shows the experience level option without adjust tags options", :aggregate_failures do
      sign_in trusted_user
      get "#{article.path}/actions_panel"

      expect(response.body).not_to include "other-things-btn adjust-tags"
      expect(response.body).to include "other-things-btn set-experience"
      expect(response.body).not_to include 'id="mark-article-spam-btn"'
    end
  end

  context "when the user is an admin" do
    let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
    let(:article) { create(:article, user: author, tags: "javascript, cool, beans") }

    before do
      sign_in admin
      get "#{article.path}/actions_panel"
    end

    it "shows the admin tag options", :aggregate_failures do
      expect(response.body).to include "admin-add-tag"
      expect(response.body).to include "circle centered-icon remove-icon"
    end

    it "offers to mark the article as spam" do
      expect(response.body).to include 'id="mark-article-spam-btn"'
    end

    it "offers to remove the spam mark from a spam-marked article", :aggregate_failures do
      article.update_columns(published: false, marked_as_spam_at: Time.current)

      get "#{article.path}/actions_panel"

      expect(response.body).to include 'id="unmark-article-spam-btn"'
      expect(response.body).not_to include 'id="mark-article-spam-btn"'
    end

    it "allows moderating unpublished articles and deleted comments", :aggregate_failures do
      draft_article = create(:article, user: author, published: false, with_tags: false)
      deleted_comment = create(:comment, commentable: article, user: author, deleted: true)

      get "#{draft_article.path}/mod"
      expect(response).to have_http_status(:ok)

      get "#{deleted_comment.path}/mod"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "article approval on /mod" do
    let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
    let!(:article) { create(:article, user: author, tags: "javascript, cool, beans") }

    before { sign_in admin }

    it "shows the approval button only when one of the article's tags requires approval", :aggregate_failures do
      create(:tag, name: "unrelated", requires_approval: true)
      get "#{article.path}/mod"
      expect(response.body).not_to include 'action="/article_approvals"'

      Tag.find_by(name: "cool").update!(requires_approval: true)
      get "#{article.path}/mod"
      expect(response.body).to include 'action="/article_approvals"'
    end
  end

  describe "/mod" do
    let(:dev_name_copy) { "We periodically award some DEV members with heightened privileges" }
    # rubocop:disable Layout/LineLength
    let(:coc_guides_copy) do
      'Check out our <a href="/code-of-conduct">Code of Conduct</a> and read through our <a href="/community-moderation">Trusted User Guide</a> and <a href="/tag-moderation">Tag Moderation Guide</a>.'
    end
    # rubocop:enable Layout/LineLength
    let(:become_mod_copy) { "If you'd like to assist us as a trusted user or tag mod" }
    let(:logged_out_copy) { "P.S. You are not currently signed in." }
    let(:user) { create(:user, :without_profile, profile_image: nil) }

    before do
      allow(Settings::Community).to receive(:community_name).and_return("DEV")
    end

    context "when user logged in" do
      it "indicates community name, codes of conduct/guides, and describes how to become a mod" do
        sign_in user
        get "/mod"

        expect(response.body).to include dev_name_copy
        expect(response.body).to include coc_guides_copy
        expect(response.body).to include become_mod_copy
        expect(response.body).not_to include logged_out_copy
      end
    end

    context "when user logged out" do
      it "warns that user is not signed in" do
        get "/mod"

        expect(response.body).to include logged_out_copy
      end
    end

    context "when user is trusted" do
      let!(:first_article) { create(:article, user: author, with_tags: false) }
      let!(:second_article) { create(:article, user: author, score: 0, with_tags: false) }
      let(:spamer) { create(:user, :spam, :without_profile, profile_image: nil) }
      let(:suspended_user) { create(:user, :suspended, :without_profile, profile_image: nil) }

      before do
        sign_in trusted_user
      end

      it "includes non-spam articles on latest and excludes reacted, spam, and suspended articles from inbox",
         :aggregate_failures do
        spam_article = create(:article, user: spamer, score: -10, with_tags: false) # Below minimum score threshold
        suspended_article = create(:article, user: suspended_user, score: -8, with_tags: false)

        get "/mod?state=latest"

        expect(response.body).to include(CGI.escapeHTML(first_article.title))
        expect(response.body).to include(CGI.escapeHTML(second_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(spam_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(suspended_article.title))

        create(:reaction, user: trusted_user, reactable: second_article, category: "like")

        get "/mod"

        expect(response.body).to include(CGI.escapeHTML(first_article.title))
        expect(response.body).not_to include(
          CGI.escapeHTML(second_article.title),
          CGI.escapeHTML(spam_article.title),
          CGI.escapeHTML(suspended_article.title),
        )
      end
    end
  end

  describe "Super moderator Note & AuditLog" do
    let(:super_mod) { create(:user, :super_moderator, :without_profile, profile_image: nil) }
    let(:target_user) { create(:user, profile_image: nil) }

    before do
      sign_in super_mod
      Audit::Subscribe.listen(:moderator)
    end

    after { Audit::Subscribe.forget(:moderator) }

    context "when unpublish a post of user" do
      it "creates a note on a user and an AuditLog for the action taken", :aggregate_failures do
        expected_note = "#{super_mod.username} unpublished post with ID #{article.id}"
        expect do
          patch "/articles/#{article.id}/admin_unpublish",
                params: { slug: article.slug, username: article.user.username }
        end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
        expect(Note.last.content).to eq(expected_note)
      end
    end

    context "when unpublish all posts of user" do
      it "creates a note on a user when note content is provided, unpublishes articles, and logs an AuditLog",
         :aggregate_failures do
        target_article = create(:article, user: target_user, published: true, with_tags: false)
        note_content = "Unpublish due to Spam"
        expect do
          post "/admin/member_manager/users/#{target_user.id}/unpublish_all_articles",
               params: { note: { content: note_content } }
          sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker)
        end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
        expect(Note.last.content).to eq(note_content)
        expect(target_article.reload.published).to be(false)
      end

      it "creates a default note on a user when note content isn't provided" do
        expected_note = "#{super_mod.username} unpublished all articles"
        expect do
          post "/admin/member_manager/users/#{target_user.id}/unpublish_all_articles"
        end.to change(Note, :count).by(1)
        expect(Note.last.content).to eq(expected_note)
      end
    end

    context "when suspend user" do
      it "creates a note on a user when note content is provided and logs an AuditLog", :aggregate_failures do
        note_content = "Unpublish due to Spam"
        expect do
          patch "/admin/member_manager/users/#{target_user.id}/user_status",
                params: { user: { user_status: "Suspend", note_for_current_role: note_content } }
        end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
        expect(Note.last.content).to eq(note_content)
      end

      it "creates a default note on a user when note content isn't provided" do
        expected_note = "#{super_mod.username} updated #{target_user.username}"
        expect do
          patch "/admin/member_manager/users/#{target_user.id}/user_status",
                params: { user: { user_status: "Suspend" } }
        end.to change(Note, :count).by(1)
        expect(Note.last.content).to eq(expected_note)
      end
    end

    context "when adding the spam role to the user" do
      it "creates a note on a user when note content is provided and logs an AuditLog", :aggregate_failures do
        note_content = "Spam acount"
        expect do
          patch "/admin/member_manager/users/#{target_user.id}/user_status",
                params: { user: { user_status: "Spam", note_for_current_role: note_content } }
        end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
        expect(Note.last.content).to eq(note_content)
      end

      it "creates a default note on a user when note content isn't provided" do
        expected_note = "#{super_mod.username} updated #{target_user.username}"
        expect do
          patch "/admin/member_manager/users/#{target_user.id}/user_status",
                params: { user: { user_status: "Spam" } }
        end.to change(Note, :count).by(1)
        expect(Note.last.content).to eq(expected_note)
      end
    end
  end
end
