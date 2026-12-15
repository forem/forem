require "rails_helper"
require "requests/shared_examples/comment_hide_or_unhide_request"

RSpec.describe "Comments" do
  let(:user) { create(:user) }
  let(:admin) { create(:user, :admin) }
  let(:article) { create(:article, user: user) }
  let(:podcast) { create(:podcast) }
  let(:podcast_episode) { create(:podcast_episode, podcast_id: podcast.id) }
  let(:comment) { create(:comment, commentable: article, user: user) }

  def create(name, *traits, **options)
    return super(:user, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  describe "agent guidance discovery" do
    before { sign_in user }

    it "links to site guidance without advertising an unlaunched comment workflow" do
      allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)

      get article.path

      expect(response.body).to include('rel="describedby"')
      expect(response.body).not_to include("data-agent-posting-policy")
      expect(response.body).not_to include("Review our AI disclosure policy")
    end
  end

  describe "GET comment index" do
    it "keeps decoded comment title text HTML-escaped inside the rendered <title> tag", :aggregate_failures do
      xss_comment = create(
        :comment,
        commentable: article,
        user: user,
        body_markdown: "Rust &amp; Ruby &lt;script&gt;alert(1)&lt;/script&gt;",
      )
      expect(xss_comment.title).not_to be_html_safe

      get xss_comment.path

      expect(response).to have_http_status(:ok)
      title_tag = response.body[%r{<title>.*?</title>}m]
      expect(title_tag).to include("Rust &amp; Ruby &lt;script&gt;alert(1)&lt;/script&gt;")
      expect(title_tag).not_to include("<script>")
    end

    it "displays the comment without noindex, reuses the loaded user, and projects article columns",
       :aggregate_failures do
      allow(Organization).to receive(:find_by).and_call_original
      allow(Podcast).to receive(:find_by).and_call_original
      allow(User).to receive(:staff_account).and_return(nil)
      comment_path = comment.path

      user_id_queries = []
      article_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        sql = payload[:sql]
        user_id_queries << sql if sql.include?('FROM "users"') && sql.include?('"users"."id" =')
        article_queries << sql if sql.match?(/FROM "articles" WHERE "articles"."id" =/)
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get comment_path }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(comment.processed_html, CGI.escapeHTML(article.title))
      expect(response.body).not_to include('<meta name="googlebot" content="noindex">')
      expect(Organization).not_to have_received(:find_by).with(slug: user.username)
      expect(Podcast).not_to have_received(:find_by).with(slug: user.username)
      expect(user_id_queries).to be_empty
      expect(article_queries.size).to eq(1)
      expect(article_queries.first).to include(%("articles"."processed_html"))
        .and(exclude("body_markdown"))
        .and(exclude("body_html"))
        .and(exclude("semantic_embedding"))
        .and(exclude("reading_list_document"))
    end

    it "checks the lock in the permalink query and still renders the full discussion's reason", :aggregate_failures do
      comment_path = comment.path
      reply_button = %(data-testid="reply-button-#{comment.id}")
      lock_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        lock_queries << sql if sql.include?("discussion_locks") && payload[:name] != "SCHEMA"
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get comment_path }
      expect(response.body).to include(reply_button)

      lock = create(:discussion_lock, article: article, locking_user: user)
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get comment_path }
      expect(response.body).to include(comment.processed_html)
      expect(response.body).not_to include(reply_button)
      expect(lock_queries.size).to eq(2)
      expect(lock_queries).to all(include('FROM "comments"'))

      get "#{article.path}/comments"
      expect(response.body).to include(lock.reason)
    end

    it "loads the root comment and its replies without the semantic_embedding vector", :aggregate_failures do
      reply = create(:comment, commentable: article, parent: comment, user: user)
      comment_path = comment.path
      comment_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        next unless sql.include?('FROM "comments"')

        comment_queries << sql if sql.include?(%("comments"."id" =)) || sql.include?(%("comments"."ancestry"))
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get comment_path }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(comment.processed_html).and(include(reply.processed_html))
      expect(comment_queries.size).to be >= 2
      expect(comment_queries).to all(exclude("semantic_embedding", '"comments".*'))
    end

    it "loads the article by slug without the semantic_embedding vector or search tsvector", :aggregate_failures do
      article_path = article.path
      slug_queries = []
      callback = lambda do |*, payload|
        slug_queries << payload[:sql] if payload[:sql].include?(%("articles"."slug" =))
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "#{article_path}/comments" }

      expect(response).to have_http_status(:ok)
      expect(slug_queries).not_to be_empty
      expect(slug_queries).to all(
        include(%("articles"."processed_html"))
          .and(exclude("body_markdown"))
          .and(exclude("body_html"))
          .and(exclude("semantic_embedding"))
          .and(exclude("reading_list_document")),
      )
    end

    context "when there are comments with different score" do
      let!(:spam_comment) do
        create(:comment, commentable: article, user: user, score: -1000, body_markdown: "spammer-comment")
      end
      let!(:mediocre_comment) do
        create(:comment, commentable: article, user: user, score: -50, body_markdown: "mediocre-comment")
      end

      before do
        create(:comment, commentable: article, user: user, score: -100, body_markdown: "bad-comment")
        create(:comment, commentable: article, user: user, score: 10, body_markdown: "good-comment")
      end

      it "filters negative-score comments for signed-out viewers and displays them appropriately when signed in",
         :aggregate_failures do
        create(:comment, user: user, parent: mediocre_comment, commentable: article,
                         body_markdown: "child-of-a-negative-comment")

        get "#{article.path}/comments"
        expect(response.body).to include("good-comment")
        expect(response.body).not_to include(
          "mediocre-comment", "bad-comment", "spammer-comment", "child-of-a-negative-comment"
        )

        sign_in user
        get "#{article.path}/comments"
        expect(response.body).to include("mediocre-comment", "low quality", "bad-comment", "good-comment")
        expect(response.body).not_to include("spammer-comment")

        create(:comment, user: user, parent: spam_comment, commentable: article,
                         body_markdown: "child-of-a-spam-comment")
        get "#{article.path}/comments"
        expect(response.body).not_to include("spammer-comment")
        expect(response.body).to include("Comment deleted", "child-of-a-spam-comment")
      end
    end

    context "when viewing massive comment pages" do
      let!(:top_level_1) do
        create(:comment, commentable: article, user: user, score: 100, body_markdown: "Top level one")
      end

      before do
        stub_const("CommentsHelper::MAX_TOP_LEVEL_COMMENTS_UNAUTHENTICATED", 2)
        stub_const("CommentsHelper::MAX_DESCENDANT_COMMENTS_UNAUTHENTICATED", 1)

        create(:comment, commentable: article, user: user, score: 50, body_markdown: "Top level two")
        create(:comment, commentable: article, user: user, score: 10, body_markdown: "Top level three")
        # Add 2 descendants to top_level_1 which is guaranteed to be first
        create(:comment, parent: top_level_1, commentable: article, user: user, body_markdown: "Sub one", score: 10)
        create(:comment, parent: top_level_1, commentable: article, user: user, body_markdown: "Sub two", score: 5)
      end

      it "truncates in one native call for signed-out visitors and renders the full thread when signed in",
         :aggregate_failures do
        allow(ForemNative).to receive(:render_comment_tree).and_call_original
        text = I18n.t("views.comments.limited_unauthenticated.text_html",
                      sign_in: "placeholder").split("placeholder").first

        get "#{article.path}/comments"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Top level one", "Top level two", "Sub one", text)
        expect(response.body).not_to include("Top level three", "Sub two")
        expect(ForemNative).to have_received(:render_comment_tree).once.with(
          anything, anything, anything, anything, 2
        )

        sign_in user
        get "#{article.path}/comments"
        expect(response.body).to include("Top level one", "Top level two", "Top level three", "Sub one", "Sub two")
        expect(response.body).not_to include(text)
      end
    end

    context "when there are child spam comments" do
      it "hides child spam comment if it has no children" do
        create(:comment, commentable: article, user: user, score: -500, body_markdown: "child-spam-comment",
                         parent: comment)
        sign_in user
        get "#{article.path}/comments"
        expect(response.body).not_to include("child-spam-comment")
        expect(response.body).not_to include("Comment deleted")
      end
    end

    context "when the comment is a root" do
      it "renders noindex for negative scores and displays hidden root thread in its permalink", :aggregate_failures do
        comment.update_column(:score, -5)
        get comment.path
        expect(response.body).to include('<meta name="googlebot" content="noindex">')

        comment.update_column(:score, 0)
        comment.commentable.update_column(:score, -5)
        get comment.path
        expect(response.body).to include('<meta name="googlebot" content="noindex">')

        comment.commentable.update_column(:score, 0)
        child_comment = create(:comment, parent: comment, user: user, commentable: article)
        comment.update(hidden_by_commentable_user: true)
        get comment.path
        hidden_comment_message = "Comment hidden by post author - thread only visible in this permalink"
        expect(response.body).to include(hidden_comment_message, comment.processed_html, child_comment.processed_html)
      end
    end

    context "when the comment is a child comment" do
      let(:child) { create(:comment, parent: comment, commentable: article, user: user) }

      it "links to the parent without loading markdown or embeddings and shows deleted parent title",
         :aggregate_failures do
        allow(User).to receive(:staff_account).and_return(nil)
        child
        parent_queries = []
        user_id_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"

          sql = payload[:sql]
          bind_values = Array(payload[:type_casted_binds])
          user_id_queries << sql if sql.include?('FROM "users"') && sql.include?('"users"."id" =')
          next unless sql.include?('FROM "comments" WHERE "comments"."id" =')

          parent_queries << sql if bind_values.include?(comment.id) || sql.include?(%(= #{comment.id} ))
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get child.path }

        expect(response.body).to include(comment.path, CGI.escapeHTML(comment.title(150)), child.processed_html)
        expect(parent_queries).not_to be_empty
        expect(parent_queries.join).not_to include('"comments".*', "semantic_embedding", "body_markdown")
        expect(user_id_queries).to be_empty

        comment.update_columns(deleted: true)
        get child.path
        expect(response.body).to include(CGI.escapeHTML(Comment.title_deleted))
      end

      it "preloads only id and username when the parent comment belongs to a different user", :aggregate_failures do
        allow(User).to receive(:staff_account).and_return(nil)
        replier = create(:user)
        reply = create(:comment, parent: comment, commentable: article, user: replier)
        parent_user_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"

          sql = payload[:sql]
          parent_user_queries << sql if sql.include?('FROM "users"') && sql.include?('"users"."id" =')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get reply.path }

        expect(response.body).to include(comment.path, CGI.escapeHTML(comment.title(150)))
        expect(parent_user_queries.size).to eq(1)
        expect(parent_user_queries.first).to include(%("users"."id"), %("users"."username"))
          .and(exclude('"users".*'))
      end
    end

    context "when the comment is two levels nested and hidden" do # child of a child
      let(:child) { create(:comment, parent: comment, commentable: article, user: user) }

      it "marks the comment as hidden in the child's permalink and article comments section", :aggregate_failures do
        create(:comment, parent_id: child.id, commentable: article, user: user, hidden_by_commentable_user: true)

        get child.path
        expect(response.body).to include("element-hidden-by-commentable-user", "comment-hidden-by-author-text")

        get "#{article.path}/comments"
        expect(response.body).to include("element-hidden-by-commentable-user", "comment-hidden-by-author-text")
      end
    end

    context "when the comment is a sibling of a child comment and is hidden" do
      let(:child) { create(:comment, parent: comment, commentable: article, user: user) }
      let!(:sibling) do
        create(:comment, parent: comment, commentable: article, user: user, hidden_by_commentable_user: true)
      end

      it "shows the hidden sibling only in its own permalink", :aggregate_failures do
        get "#{article.path}/comments"
        expect(response.body).to include("element-hidden-by-commentable-user", "comment-hidden-by-author-text")

        get child.path
        expect(response.body).not_to include(sibling.processed_html)

        get sibling.path
        hidden_comment_message = "Comment hidden by post author - thread only visible in this permalink"
        expect(response.body).to include(hidden_comment_message, sibling.processed_html)
        expect(response.body).not_to include("element-hidden-by-commentable-user")
      end
    end

    context "when the comment is three levels nested and hidden" do # child of a child of a child
      let(:child) { create(:comment, parent: comment, commentable: article, user: user) }
      let(:second_level_child) { create(:comment, parent: child, commentable: article, user: user) }
      let(:third_level_child) do
        create(:comment, parent: second_level_child, commentable: article, user: user, hidden_by_commentable_user: true)
      end
      let(:fourth_level_child) do
        create(:comment, parent_id: third_level_child.id, commentable: article, user: user)
      end

      # When opening a hidden comment by a permalink we want to see the full thread including hidden comments.
      it "renders hidden comments and their children across parent and hidden permalinks", :aggregate_failures do
        fourth_level_child

        get second_level_child.path
        expect(response.body).to include(fourth_level_child.processed_html)

        get third_level_child.path
        expect(response.body).to include(third_level_child.processed_html, fourth_level_child.processed_html)

        child.update_column(:hidden_by_commentable_user, true)
        get child.path
        expect(response.body).to include(third_level_child.processed_html)
      end
    end

    context "when the comment is low quality and below hiding threshold" do
      let(:low_comment) do
        create(:comment, commentable: article, user: user, score: -1000, body_markdown: "low-comment")
      end

      it "enforces visibility for childless, parent, and negative child comments across viewer roles",
         :aggregate_failures do
        expect { get low_comment.path }.to raise_error(ActiveRecord::RecordNotFound)

        create(:comment, commentable: article, user: user, score: -10, parent: comment,
                         body_markdown: "low-child of a comment")
        get comment.path
        expect(response.body).not_to include("low-child of a comment")

        sign_in user
        expect { get low_comment.path }.to raise_error(ActiveRecord::RecordNotFound)

        sign_in admin
        get low_comment.path
        expect(response).to be_successful
        expect(response.body).to include("low-comment")

        create(:comment, commentable: article, user: user, parent: low_comment,
                         body_markdown: "child of a low-quality comment")
        sign_out admin
        expect { get low_comment.path }.to raise_error(ActiveRecord::RecordNotFound)

        sign_in user
        get low_comment.path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Comment deleted", "child of a low-quality comment")

        sign_in admin
        get low_comment.path
        expect(response).to be_successful
        expect(response.body).to include("low-comment", "child of a low-quality comment")
      end
    end

    context "when the comment is low quality and above hiding threshold" do
      let(:low_comment) do
        create(:comment, commentable: article, user: user, score: -100, body_markdown: "low-comment")
      end

      it "raises 404 when signed out (with or without children) and displays low quality marker when signed in",
         :aggregate_failures do
        expect { get low_comment.path }.to raise_error(ActiveRecord::RecordNotFound)

        create(:comment, commentable: article, user: user, parent: low_comment,
                         body_markdown: "child of a low-quality comment")
        expect { get low_comment.path }.to raise_error(ActiveRecord::RecordNotFound)

        sign_in user
        get low_comment.path
        expect(response).to be_successful
        expect(response.body).to include("low quality")
      end
    end

    context "when the comment is for a podcast's episode" do
      let!(:podcast_comment) { create(:comment, commentable: podcast_episode, user: user) }

      it "renders permalink and episode index URL and raises 404 when low quality", :aggregate_failures do
        get podcast_comment.path
        expect(response).to have_http_status(:ok)

        get "/#{podcast.slug}/#{podcast_episode.slug}/comments"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(podcast_comment.processed_html)

        podcast_comment.update_column(:score, -500)
        expect { get podcast_comment.path }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "when the article is unpublished" do
      before do
        new_markdown = article.body_markdown.gsub("published: true", "published: false")
        comment
        article.update(body_markdown: new_markdown)
      end

      it "raises a Not Found error" do
        expect { get comment.path }.to raise_error("Not Found")
      end
    end

    context "when the article is deleted" do
      it "raises not found on index and renders regular and low-quality comments from a deleted post",
         :aggregate_failures do
        path = "#{article.path}/comments"
        comment
        low_comment = create(:comment, commentable: article, user: user, score: -500, body_markdown: "low-comment")
        create(:comment, commentable: article, user: user, parent: low_comment, body_markdown: "child comment")
        article.destroy

        expect { get path }.to raise_error(ActiveRecord::RecordNotFound)

        get comment.reload.path
        expect(response.body).to include("Comment from a deleted post")

        sign_in user
        get low_comment.reload.path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Comment from a deleted post")
      end
    end

    context "when the podcast episode is deleted" do
      it "renders deleted_commentable_comment view" do
        podcast_comment = create(:comment, commentable: podcast_episode, user: user)
        podcast_episode.destroy

        get podcast_comment.path
        expect(response.body).to include("Comment from a deleted post")
      end
    end
  end

  describe "GET /:username/:slug/comments/:id_code/edit" do
    it "authorizes access and renders edit for both active and deleted articles", :aggregate_failures do
      edit_path = "/#{user.username}/#{article.slug}/comments/#{comment.id_code_generated}/edit"

      expect { get edit_path }.to raise_error(Pundit::NotAuthorizedError)

      sign_in user
      get edit_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include CGI.escapeHTML(comment.body_markdown)

      article.destroy
      get edit_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /:username/comment/:id_code/settings" do
    let(:settings_path) { "/#{user.username}/comment/#{comment.id_code_generated}/settings" }

    it "renders mute/unsubscribe controls without loading body or embeddings and denies non-authors",
       :aggregate_failures do
      path = settings_path
      sign_in user
      comment_queries = []
      callback = lambda do |*, payload|
        comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get path }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/notification_subscriptions/Comment/#{comment.id}")
      expect(comment_queries).to be_present
      expect(comment_queries).to all(exclude("semantic_embedding", "body_markdown", '"comments".*'))

      create(:notification_subscription, user: user, notifiable: article, config: "all_comments")
      get path
      expect(response.body).to include("/notification_subscriptions/Article/#{article.id}")

      sign_in create(:user)
      expect { get path }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "PUT /comments/:id" do
    before do
      sign_in user
    end

    it "handles invalid liquid tags, preserves reply parent headers, and updates after article deletion",
       :aggregate_failures do
      put "/comments/#{comment.id}", params: { comment: { body_markdown: "{% gist flsnjfklsd %}" } }
      expect(response).to have_http_status(:ok)
      expect(flash[:error]).not_to be_nil

      child = create(:comment, commentable: article, user: user, parent: comment)
      put "/comments/#{child.id}", params: { comment: { body_markdown: "edited reply" } }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(comment.path, CGI.escapeHTML(comment.title(150)))

      article.destroy
      put "/comments/#{comment.id}", params: { comment: { body_markdown: "{edited comment}" } }
      expect(comment.reload.processed_html).to include("edited comment")
    end
  end

  describe "POST /comments/preview" do
    it "returns 401 when signed out and 200 JSON when signed in", :aggregate_failures do
      post "/comments/preview",
           params: { comment: { body_markdown: "hi" } },
           headers: { HTTP_ACCEPT: "application/json" }
      expect(response).to have_http_status(:unauthorized)

      sign_in user
      post "/comments/preview",
           params: { comment: { body_markdown: "hi" } },
           headers: { HTTP_ACCEPT: "application/json" }
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/json")
    end
  end

  describe "POST /comments" do
    let(:base_comment_params) do
      {
        comment: {
          commentable_id: article.id,
          commentable_type: "Article",
          user: user,
          body_markdown: "New comment #{rand(10)}"
        }
      }
    end

    context "when a user is comment_suspended" do
      before do
        sign_in user
        user.add_role(:comment_suspended)
      end

      it "returns not authorized" do
        post "/comments", params: base_comment_params
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when part of field test" do
      before do
        sign_in user
        allow(Users::RecordFieldTestEventWorker).to receive(:perform_async)
      end

      it "converts field test" do
        post "/comments", params: base_comment_params

        expected_args = [user.id, "user_creates_comment"]
        expect(Users::RecordFieldTestEventWorker).to have_received(:perform_async).with(*expected_args)
      end
    end

    context "when not part of field test" do
      before do
        sign_in user
        allow(FieldTest).to receive(:config).and_return({ "experiments" => nil })
        allow(Users::RecordFieldTestEventWorker).to receive(:perform_async)
      end

      it "skips field test conversion and records feed events only for articles reached through a feed",
         :aggregate_failures do
        user.update_column(:created_at, 1.week.ago)
        create(:feed_event, category: :click, article: article, user: create(:user))

        expect { post "/comments", params: base_comment_params }.not_to change(FeedEvent, :count)
        expect(Users::RecordFieldTestEventWorker).not_to have_received(:perform_async)
        expect(user.feed_events).to be_empty

        podcast_episode_params = {
          comment: { commentable_id: podcast_episode.id, commentable_type: "PodcastEpisode", body_markdown: "Pod!" }
        }
        expect { post "/comments", params: base_comment_params.merge(podcast_episode_params) }
          .not_to change(FeedEvent, :count)
        expect(user.feed_events).to be_empty

        create(:feed_event, category: :click, article: article, user: user)
        expect { post "/comments", params: base_comment_params.deep_merge(comment: { body_markdown: "Feed comment" }) }
          .to change(FeedEvent, :count).by(1)
        expect(user.feed_events.last).to have_attributes(
          category: "comment",
          article_id: article.id,
          user_id: user.id,
        )
      end
    end
  end

  describe "PATCH /comments/:comment_id/hide" do
    include_examples "PATCH /comments/:comment_id/hide or unhide", path: "hide", hidden: "true"

    context "with notifications" do
      let(:user2) { create(:user) }
      let(:article) { create(:article, :with_notification_subscription, user: user, with_tags: false) }
      let(:comment) { create(:comment, commentable: article, user: user2) }

      before do
        sign_in user
        Notification.send_new_comment_notifications_without_delay(comment)
      end

      it "deletes parent and child notifications when hiding a comment and its children", :aggregate_failures do
        notification = user.notifications.last
        patch "/comments/#{comment.id}/hide", headers: { HTTP_ACCEPT: "application/json" }
        expect(Notification.exists?(id: notification.id)).to be(false)

        child_comment = create(:comment, commentable: article, user: user2, parent: comment)
        Notification.send_new_comment_notifications_without_delay(child_comment)
        child_notification = child_comment.notifications.last
        patch "/comments/#{comment.id}/hide", params: { hide_children: "1" },
                                              headers: { HTTP_ACCEPT: "application/json" }
        expect(child_comment.reload.hidden_by_commentable_user).to be true
        expect(Notification.exists?(id: child_notification.id)).to be(false)
      end
    end

    context "with hiding child comments" do
      let(:commentable_author) { create(:user) }
      let(:article) { create(:article, user: commentable_author, with_tags: false) }
      let(:parent_comment) { create(:comment, commentable: article, user: commentable_author) }
      let!(:child_comment) { create(:comment, commentable: article, parent: parent_comment, user: commentable_author) }

      before do
        sign_in commentable_author
      end

      it "hides nested child comments only when hide_children is 1", :aggregate_failures do
        patch "/comments/#{parent_comment.id}/hide", params: { hide_children: "0" },
                                                     headers: { HTTP_ACCEPT: "application/json" }
        expect(child_comment.reload.hidden_by_commentable_user).to be false

        second_level_child = create(:comment, parent: child_comment, commentable: article, user: commentable_author)
        patch "/comments/#{parent_comment.id}/hide", params: { hide_children: "1" },
                                                     headers: { HTTP_ACCEPT: "application/json" }
        expect(child_comment.reload.hidden_by_commentable_user).to be true
        expect(second_level_child.reload.hidden_by_commentable_user).to be true
      end
    end

    context "with comment by staff account" do
      let(:staff_account) { create(:user) }
      let(:commentable_author) { create(:user) }
      let(:article) { create(:article, user: commentable_author, with_tags: false) }
      let(:comment) { create(:comment, commentable: article, user: staff_account) }

      before do
        allow(User).to receive(:staff_account).and_return(staff_account)
        sign_in commentable_author
      end

      it "does not permit hiding the comment" do
        expect do
          patch "/comments/#{comment.id}/hide", headers: { HTTP_ACCEPT: "application/json" }
        end.to raise_error(Pundit::NotAuthorizedError)

        comment.reload
        expect(comment.hidden_by_commentable_user).to be false
      end
    end
  end

  describe "PATCH /comments/:comment_id/unhide" do
    include_examples "PATCH /comments/:comment_id/hide or unhide", path: "unhide", hidden: "false"

    it "updates article any_comments_hidden when some vs all comments are unhidden", :aggregate_failures do
      sign_in commentable_author
      second_comment = create(:comment, commentable: article, user: commentable_author,
                                        hidden_by_commentable_user: true)
      parent_comment.update_column(:hidden_by_commentable_user, true)

      comment_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        patch "/comments/#{second_comment.id}/unhide", headers: { HTTP_ACCEPT: "application/json" }
      end
      expect(article.reload.any_comments_hidden).to be(true)
      expect(comment_queries).to include(a_string_including('SELECT 1 AS one FROM "comments"', "LIMIT"))
      expect(comment_queries).to all(exclude('SELECT "comments"."hidden_by_commentable_user"'))

      patch "/comments/#{parent_comment.id}/unhide", headers: { HTTP_ACCEPT: "application/json" }
      expect(article.reload.any_comments_hidden).to be(false)
    end
  end

  describe "DELETE /comments/:comment_id" do
    # we're using local article and comments, to avoid removing data used by other tests,
    # which will incur in ordering issues
    let!(:article) { create(:article, user: user, with_tags: false) }
    let!(:comment) { create(:comment, commentable: article, user: user) }

    before { sign_in user }

    it "deletes comments when the article is present and after the article is deleted", :aggregate_failures do
      second_comment = create(:comment, commentable: article, user: user)

      delete "/comments/#{comment.id}"
      expect(Comment.find_by(id: comment.id)).to be_nil
      expect(response).to redirect_to(comment.commentable.path)
      expect(flash[:notice]).to eq("Comment was successfully deleted.")

      article.destroy!
      delete "/comments/#{second_comment.id}"
      expect(Comment.find_by(id: second_comment.id)).to be_nil
      expect(response).to redirect_to(user_path(user))
      expect(flash[:notice]).to eq("Comment was successfully deleted.")
    end
  end

  describe "comment creation UI visibility when limit_comment_creation_to_admins is toggled" do
    let!(:article) { create(:article, user: user, show_comments: true, with_tags: false, with_main_image: false) }
    let!(:existing_comment) { create(:comment, commentable: article, user: user) }

    it "toggles comment creation UI visibility while leaving edit visible", :aggregate_failures do
      get article.path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("js-policy-comment-create")

      get "#{article.path}/comments"
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("js-policy-comment-create")

      allow(Settings::General).to receive(:limit_comment_creation_to_admins).and_return(true)

      get article.path
      expect(response).to have_http_status(:ok)
      article_doc = Nokogiri::HTML(response.body)
      expect(article_doc.css("div.js-policy-comment-create.hidden form.comment-form")).to be_present
      expect(article_doc.css("span.js-policy-comment-create.hidden button.toggle-reply-form")).to be_present

      get "#{article.path}/comments"
      expect(response).to have_http_status(:ok)
      comments_doc = Nokogiri::HTML(response.body)
      expect(comments_doc.css("div.js-policy-comment-create.hidden form.comment-form")).to be_present
      expect(comments_doc.css("span.js-policy-comment-create.hidden button.toggle-reply-form")).to be_present

      sign_in user
      get "#{existing_comment.path}/edit"
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("js-policy-comment-create")
    end
  end
end
