require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "CommentsCreate" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, _skip_creating_profile: false, profile_image: nil) }
  let_it_be(:blocker, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let(:new_body) { -> { "NEW BODY #{rand(100)}" } }
  let(:rate_limit_checker) { RateLimitChecker.new(user) }

  before do
    sign_in user
  end

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  def comment_params(**kwargs)
    comment_attrs = {
      body_markdown: new_body.call,
      commentable_type: "Article"
    }.merge(kwargs)
    comment_attrs[:commentable_id] = article.id unless comment_attrs.key?(:commentable_id)
    { comment: comment_attrs }
  end

  it "creates a comment with proper params, ai_disclosure_level, and a NotificationSubscription",
     :aggregate_failures do
    expect do
      post comments_path, params: comment_params(ai_disclosure_level: "some_ai")
    end.to change(user.comments, :count).by(1)

    comment = Comment.last
    expect(comment.ai_disclosure_level).to eq("some_ai")
    expect(NotificationSubscription.last.notifiable).to eq(comment)
  end

  it "renders newly posted comments immediately on an article previously cached with zero displayed comments",
     :aggregate_failures do
    # Initial visit before any comments caches displayed_comments_count = 0
    get article.path
    expect(response).to have_http_status(:ok)
    expect(article.reload.displayed_comments_count).to eq(0)

    # Posting a comment updates displayed_comments_count synchronously even before async score calculation runs
    post comments_path, params: comment_params(body_markdown: "First visible comment on fresh article")
    expect(response).to be_successful
    created_comment = Comment.last
    expect(article.reload.displayed_comments_count).to eq(1)

    get article.path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-comments-count="1"')
    expect(response.body).to include(%(id="comment-node-#{created_comment.id}"))
    expect(response.body).to include("First visible comment on fresh article")
  end

  it "renders moderator_create comments immediately on an article previously cached with zero displayed comments",
     :aggregate_failures do
    create(:profile, user: blocker)
    allow(Settings::General).to receive(:mascot_user_id).and_return(blocker.id)
    template = create(:response_template, type_of: "mod_comment", content: "Moderator welcome note", user_id: nil)
    user.add_role(:admin)

    get article.path
    expect(article.reload.displayed_comments_count).to eq(0)

    post moderator_create_comments_path, params: comment_params.merge(response_template: { id: template.id })
    expect(response).to be_successful
    expect(article.reload.displayed_comments_count).to eq(1)

    get article.path
    expect(response.body).to include('data-comments-count="1"')
    expect(response.body).to include("Moderator welcome note")
  end

  it "rejects a reply to a deleted comment", :aggregate_failures do
    parent_comment = create(:comment, commentable: article, user: user, deleted: true)

    expect do
      post comments_path, params: comment_params(parent_id: parent_comment.id)
    end.not_to change(Comment, :count)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error"]).to include(I18n.t("models.comment.parent_deleted"))
  end

  context "when users hit their rate limits" do
    before do
      allow(RateLimitChecker).to receive(:new).and_return(rate_limit_checker)
    end

    it "returns 429 Too Many Requests for new and existing users reaching their rate limits", :aggregate_failures do
      allow(rate_limit_checker).to receive(:limit_by_action)
        .with(:comment_antispam_creation)
        .and_return(true)

      post comments_path, params: comment_params(commentable_id: 0)
      expect(response).to have_http_status(:too_many_requests)

      # avoid hitting new user rate limit check
      allow(user).to receive(:created_at).and_return(1.week.ago)
      allow(rate_limit_checker).to receive(:limit_by_action)
        .with(:comment_creation)
        .and_return(true)

      post comments_path, params: comment_params(commentable_id: 0)
      expect(response).to have_http_status(:too_many_requests)
      expect(rate_limit_checker).to have_received(:limit_by_action).with(:comment_creation)
    end
  end

  context "when user has been blocked" do
    it "allows commenting on an unblocked author but rejects commenting on a blocking author", :aggregate_failures do
      user.update(blocked_by_count: 1)
      blocker_article = create(:article, user: blocker)

      post comments_path, params: comment_params(
        body_markdown: "something allowed",
        commentable_id: blocker_article.id,
      )

      new_comment = Comment.last
      expect(new_comment.body_markdown).to eq("something allowed")
      expect(new_comment.id).not_to be_nil

      create(:user_block, blocker: blocker, blocked: user, config: "default")

      post comments_path, params: comment_params(commentable_id: blocker_article.id)
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  context "when limit_comment_creation_to_admins is enabled" do
    before do
      allow(Settings::General).to receive(:limit_comment_creation_to_admins).and_return(true)
    end

    it "rejects comment creation from non-admins and allows admins", :aggregate_failures do
      expect do
        post comments_path, params: comment_params
      end.not_to change(Comment, :count)
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:admin)
      expect do
        post comments_path, params: comment_params
      end.to change(Comment, :count).by(1)
      expect(response).to be_successful
    end

    it "rejects moderator_create from non-admin trusted users and allows admins", :aggregate_failures do
      allow(Settings::General).to receive(:mascot_user_id).and_return(blocker.id)
      template = create(:response_template, type_of: "mod_comment", content: "Moderator notice", user_id: nil)
      user.add_role(:trusted)

      expect do
        post moderator_create_comments_path, params: comment_params.merge(response_template: { id: template.id })
      end.not_to change(Comment, :count)
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:admin)
      expect do
        post moderator_create_comments_path, params: comment_params.merge(response_template: { id: template.id })
      end.to change(Comment, :count).by(1)
      expect(response).to be_successful
    end
  end

  context "when user is commenting on a comment by an author who has blocked the user" do
    let(:third_party_user) { other_user }
    let(:third_party_article) { create(:article, user: third_party_user) }

    before do
      create(:user_block, blocker: blocker, blocked: user, config: "default")
      # Manually manage the blocked_by_count attribute that counter_culture manages in prod
      user.update_column(:blocked_by_count, 1)
    end

    it "raises a ModerationUnauthorizedError for direct and downthread replies to the blocker", :aggregate_failures do
      blocker_comment = create(:comment, user: blocker, body_markdown: "I just block and then keep it moving",
                                         commentable: third_party_article)
      expect do
        post comments_path, params: comment_params(body_markdown: "trolling attempted!",
                                                   commentable_id: third_party_article.id,
                                                   parent_id: blocker_comment.id)
      end.not_to change(Comment, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to eq("Not allowed due to moderation action")

      # Simulate a conversation between the blocking user and two other users who aren't blocking anyone
      replier_two = create(:user)
      first_reply = create(:comment, user: third_party_user, commentable: third_party_article, body_markdown: "+1!",
                                     parent_id: blocker_comment.id)
      downthread_reply = create(:comment, user: replier_two, commentable: third_party_article, body_markdown: "<3",
                                          parent_id: first_reply.id)
      expect do
        post comments_path, params: comment_params(body_markdown: "I'd love to derail this convo!",
                                                   commentable_id: third_party_article.id,
                                                   parent_id: downthread_reply.id)
      end.not_to change(Comment, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to eq("Not allowed due to moderation action")
    end
  end

  context "when an error is raised before authorization is performed" do
    before do
      allow(RateLimitChecker).to receive(:new).and_return(rate_limit_checker)
      allow(rate_limit_checker).to receive(:check_limit!).and_raise(StandardError)
    end

    it "returns an unprocessable_entity response code" do
      post comments_path, params: comment_params(commentable_id: 0)

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  context "when a comment is invalid" do
    it "returns the proper JSON response" do
      post comments_path, params: comment_params(body_markdown: "a" * 25_001)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to be_present
    end
  end

  context "when there's already a notification for comment" do
    let(:comment_author) { blocker }
    let(:user_replier) { other_user }
    let(:moderator_replier) { create(:user, :admin) }
    let(:response_template) do
      create(:response_template, type_of: "mod_comment",
                                 content: text_mentioning_comment_author, user_id: nil)
    end
    let(:text_mentioning_comment_author) do
      "Hello, @#{comment_author.username}"
    end

    it "doesn't create mention notifications when replying as a regular user or moderator", :aggregate_failures do
      comment = comment_on_article

      reply_and_mention_comment_author(comment)
      perform_mention_jobs
      expect_no_duplicate_notifications_for_comment_author(expected_count: 1)

      reply_and_mention_comment_author_as_moderator(comment)
      perform_mention_jobs
      expect_no_duplicate_notifications_for_comment_author(expected_count: 2)
    end

    private

    def perform_mention_jobs
      sidekiq_perform_enqueued_jobs(only: Mentions::CreateAllWorker)
      sidekiq_perform_enqueued_jobs(only: Notifications::MentionWorker)
    end

    def comment_on_article
      sign_in comment_author
      post comments_path, params: comment_params
      expect_request_to_be_successful

      Comment.first
    end

    def reply_and_mention_comment_author(comment)
      sign_in user_replier
      post comments_path, params: comment_params(
        parent_id: comment.id,
        body_markdown: text_mentioning_comment_author,
      )
      expect_request_to_be_successful
    end

    def reply_and_mention_comment_author_as_moderator(comment)
      allow(Settings::General).to receive(:mascot_user_id)
        .and_return(moderator_replier.id)

      sign_in moderator_replier
      post moderator_create_comments_path, params: comment_params(
        parent_id: comment.id,
      ).merge(response_template: { id: response_template.id })
      expect(response).to be_successful
    end

    def expect_no_duplicate_notifications_for_comment_author(expected_count:)
      expect(Mention.count).to eq 0
      expect(Notification.where(user: comment_author).count).to eq expected_count
    end

    def expect_request_to_be_successful
      expect(response.parsed_body["error"]).to be_nil
      expect(response).to be_successful
    end
  end
end
