require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Moderations" do
  before_all { RequestStore.clear! }

  let_it_be(:trusted_user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, commentable: article, user: author) }
  let(:staff_account) { build_stubbed(:user) }

  def create(name, *traits, **options)
    options[:with_main_image] = false if name == :article && !options.key?(:with_main_image)
    super
  end

  describe "elevated privilege authorization" do
    let(:restricted_paths) do
      %w[/username/random-article/mod /username/comment/1/mod /username/random-article/actions_panel]
    end

    it "returns not found for logged-out and non-trusted users across moderation endpoints",
       :aggregate_failures, :proper_status do
      restricted_paths.each do |path|
        get path
        expect(response).to have_http_status(:not_found)
      end

      sign_in regular_user
      restricted_paths.each do |path|
        get path
        expect(response).to have_http_status(:not_found)
      end
    end

    it "raises Pundit::NotAuthorizedError internally for logged-out and non-trusted users", :aggregate_failures do
      restricted_paths.each { |path| expect { get path }.to raise_error(Pundit::NotAuthorizedError) }

      sign_in regular_user
      restricted_paths.each { |path| expect { get path }.to raise_error(Pundit::NotAuthorizedError) }
    end
  end

  context "when user is trusted" do
    before do
      sign_in trusted_user
      allow(User).to receive(:staff_account).and_return(staff_account)
    end

    it "grants access to moderation pages, actions panel, and /mod feeds while excluding [Boost] articles",
       :aggregate_failures do
      get "#{comment.path}/mod"
      expect(response).to have_http_status(:ok)

      get "#{article.path}/mod"
      expect(response).to have_http_status(:ok)

      get "#{article.path}/actions_panel"
      expect(response.body).not_to include "other-things-btn adjust-tags"
      expect(response.body).to include "other-things-btn set-experience"
      expect(response.body).not_to include 'id="mark-article-spam-btn"'

      boost_article = create(:article, user: author, title: "[Boost]", with_tags: false)
      get "/mod"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(article.title))
      expect(response.body).not_to include(CGI.escapeHTML(boost_article.title))

      get "/mod/#{article.tags.first}"
      expect(response.body).to include("##{article.tags.first.name}")
      expect(response.body).to include(CGI.escapeHTML(article.title))
    end

    it "returns not found for missing, unpublished, scheduled, or deleted moderation targets", :aggregate_failures do
      expect { get "/mod/dsdsdsweweedsdseweww" }.to raise_exception(ActiveRecord::RecordNotFound)
      expect do
        get "/#{trusted_user.username}/dsdsdsweweedsdseweww/mod/"
      end.to raise_exception(ActiveRecord::RecordNotFound)

      draft_article = create(:article, user: author, published: true, with_tags: false)
      draft_comment = create(:comment, commentable: draft_article, user: author)
      draft_article.update_columns(published: false)
      scheduled_article = create(:article, user: author, published: true, published_at: 2.days.from_now,
                                           with_tags: false)
      unpublished_podcast = create(:podcast, published: false)
      unpublished_episode = create(:podcast_episode, podcast: unpublished_podcast)
      episode_comment = create(:comment, commentable: unpublished_episode, user: author)
      deleted_comment = create(:comment, commentable: article, user: author, deleted: true)

      expect { get "#{draft_article.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{draft_article.path}/actions_panel" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{scheduled_article.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{scheduled_article.path}/actions_panel" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{draft_comment.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{episode_comment.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "#{deleted_comment.path}/mod" }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "forbids suspended or spam trusted users from moderating comments or viewing /mod", :aggregate_failures do
      %i[suspended spam].each do |role|
        trusted_user.add_role(role)

        expect { get "#{comment.path}/mod" }.to raise_error(Pundit::NotAuthorizedError)

        get "/mod"
        expect(response).to have_http_status(:forbidden)
        expect(response.body).not_to include("mod-center")

        trusted_user.remove_role(role)
      end
    end
  end

  context "when user is a support admin" do
    let(:support_admin) { create(:user, :support_admin, :without_profile, profile_image: nil) }
    let(:deleted_comment) { create(:comment, commentable: article, user: author, deleted: true) }

    before do
      sign_in support_admin
      allow(User).to receive(:staff_account).and_return(staff_account)
    end

    it "forbids support-only accounts from comment moderation unless also trusted", :aggregate_failures do
      expect { get "#{deleted_comment.path}/mod" }.to raise_error(Pundit::NotAuthorizedError)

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

  context "when the user is an admin" do
    let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
    let(:article) { create(:article, user: author, tags: "javascript, cool, beans") }

    before { sign_in admin }

    it "shows admin tag, spam, and approval actions and allows moderating unpublished articles and deleted comments",
       :aggregate_failures do
      get "#{article.path}/actions_panel"
      expect(response.body).to include "admin-add-tag"
      expect(response.body).to include "circle centered-icon remove-icon"
      expect(response.body).to include 'id="mark-article-spam-btn"'
      expect(response.body).not_to include 'id="unmark-article-spam-btn"'

      create(:tag, name: "unrelated", requires_approval: true)
      get "#{article.path}/mod"
      expect(response.body).not_to include 'action="/article_approvals"'

      Tag.find_by(name: "cool").update!(requires_approval: true)
      get "#{article.path}/mod"
      expect(response.body).to include 'action="/article_approvals"'

      deleted_comment = create(:comment, commentable: article, user: author, deleted: true)

      article.update_columns(published: false, marked_as_spam_at: Time.current)
      get "#{article.path}/actions_panel"
      expect(response.body).to include 'id="unmark-article-spam-btn"'
      expect(response.body).not_to include 'id="mark-article-spam-btn"'

      get "#{article.path}/mod"
      expect(response).to have_http_status(:ok)

      get "#{deleted_comment.path}/mod"
      expect(response).to have_http_status(:ok)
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

    before do
      allow(Settings::Community).to receive(:community_name).and_return("DEV")
    end

    it "warns logged-out visitors and shows community moderation copy when signed in", :aggregate_failures do
      get "/mod"
      expect(response.body).to include logged_out_copy

      sign_in regular_user
      get "/mod"
      expect(response.body).to include dev_name_copy
      expect(response.body).to include coc_guides_copy
      expect(response.body).to include become_mod_copy
      expect(response.body).not_to include logged_out_copy
    end

    context "when user is trusted" do
      let(:first_article) { article }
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
    let_it_be(:super_mod, refind: true) { create(:user, :super_moderator, :without_profile, profile_image: nil) }
    let_it_be(:target_user, refind: true) { create(:user, profile_image: nil) }
    let_it_be(:default_note_target, refind: true) { create(:user, profile_image: nil) }

    before do
      sign_in super_mod
      Audit::Subscribe.listen(:moderator)
    end

    after { Audit::Subscribe.forget(:moderator) }

    it "records notes and audit logs when unpublishing one or all posts of a user", :aggregate_failures do
      target_article = create(:article, user: target_user, published: true, with_tags: false)
      expected_single_note = "#{super_mod.username} unpublished post with ID #{target_article.id}"
      expect do
        patch "/articles/#{target_article.id}/admin_unpublish",
              params: { slug: target_article.slug, username: target_user.username }
      end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
      expect(Note.last.content).to eq(expected_single_note)

      second_article = create(:article, user: target_user, published: true, with_tags: false)
      note_content = "Unpublish due to Spam"
      expect do
        post "/admin/member_manager/users/#{target_user.id}/unpublish_all_articles",
             params: { note: { content: note_content } }
        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker)
      end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
      expect(Note.last.content).to eq(note_content)
      expect(second_article.reload.published).to be(false)

      expected_default_note = "#{super_mod.username} unpublished all articles"
      expect do
        post "/admin/member_manager/users/#{target_user.id}/unpublish_all_articles"
      end.to change(Note, :count).by(1)
      expect(Note.last.content).to eq(expected_default_note)
    end

    it "records custom and default notes with audit logs when suspending or marking a user as spam",
       :aggregate_failures do
      { "Suspended" => "suspended", "Spam" => "spam" }.each do |user_status, role_name|
        target_user.roles.clear
        default_note_target.roles.clear
        note_content = "#{user_status} due to policy violation"
        expect do
          patch "/admin/member_manager/users/#{target_user.id}/user_status",
                params: { user: { user_status: user_status, note_for_current_role: note_content } }
        end.to change(Note, :count).by(1).and change(AuditLog, :count).by(1)
        expect(Note.last.content).to eq(note_content)
        expect(target_user.reload.roles.pluck(:name)).to include(role_name)

        expected_note = "#{super_mod.username} updated #{default_note_target.username}"
        expect do
          patch "/admin/member_manager/users/#{default_note_target.id}/user_status",
                params: { user: { user_status: user_status } }
        end.to change(Note, :count).by(1)
        expect(Note.last.content).to eq(expected_note)
      end
    end
  end
end
