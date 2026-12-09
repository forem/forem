require "rails_helper"

RSpec.describe "NotificationSubscriptions" do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:article) { create(:article, :with_notification_subscription, user: user) }
  let(:other_article) { create(:article, :with_notification_subscription, user: other_user) }
  let(:headers) { { Accept: "application/json" } }
  let(:comment) { create(:comment, commentable: article, user: user) }
  let(:parent_comment_by_og)                    { create(:comment, commentable: article, user: user) }
  let(:child_of_parent_by_other) do
    create(:comment, commentable: article, user: other_user, ancestry: parent_comment_by_og.id.to_s)
  end
  let(:child_of_child_by_og) do
    create(:comment, commentable: article, user: user,
                     ancestry: "#{parent_comment_by_og.id}/#{child_of_parent_by_other.id}")
  end
  let(:child_of_child_of_child_by_other) do
    create(:comment, commentable: article, user: other_user,
                     ancestry: "#{parent_comment_by_og.id}/#{child_of_parent_by_other.id}/#{child_of_child_by_og.id}")
  end
  let(:child_of_child_of_child_by_og) do
    path = "#{parent_comment_by_og.id}/#{child_of_parent_by_other.id}"
    ancestry = "#{path}/#{child_of_child_by_og.id}/#{child_of_child_by_other.id}"

    create(:comment, commentable: article, user: user, ancestry: ancestry)
  end
  let(:child_of_child_by_other) do
    create(:comment, commentable: article, user: other_user,
                     ancestry: "#{parent_comment_by_og.id}/#{child_of_parent_by_other.id}")
  end
  let(:child2_of_child_of_child_by_og) do
    ancestry = "#{parent_comment_by_og.id}/#{child_of_parent_by_other.id}/#{child_of_child_by_other.id}"
    create(:comment, commentable: article, user: user, ancestry: ancestry)
  end
  let(:parent_comment_by_other) { create(:comment, commentable: article, user: other_user) }

  describe "#show or GET /notification_subscriptions/:notifiable_type/:notifiable_id" do
    context "when signed in" do
      before { sign_in user }

      it "returns a JSON response" do
        get "/notification_subscriptions/Article/#{article.id}",
            headers: headers
        expect(response.media_type).to eq "application/json"
      end

      it "returns the correct subscription boolean as JSON" do
        get "/notification_subscriptions/Article/#{article.id}",
            headers: headers
        expect(response.parsed_body["config"]).to eq "all_comments"
      end

      it "returns the correct subscription boolean as JSON if unsubscribed" do
        article.notification_subscriptions.first.delete
        get "/notification_subscriptions/Article/#{article.id}",
            headers: headers
        expect(response.parsed_body["config"]).to eq "not_subscribed"
      end

      it "returns not found for unsupported notifiable types" do
        expect do
          get "/notification_subscriptions/User/#{other_user.id}", headers: headers
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    it "returns a JSON response 'null' if there is no logged in user" do
      get "/notification_subscriptions/Article/#{article.id}", headers: headers
      expect(response.body).to eq "null"
      expect(response.media_type).to eq "application/json"
    end
  end

  describe "#upsert or POST /notification_subscriptions/:notifiable_type/:notifiable_id" do
    it "returns 404 if there is no logged in user" do
      expect do
        post "/notification_subscriptions/Article/#{article.id}",
             headers: headers,
             params: { config: "all_comments" }
      end.to raise_error ActiveRecord::RecordNotFound
    end

    context "when sent as a JSON request with the correct params" do
      before { sign_in user }

      it "completes a proper subscription" do
        post "/notification_subscriptions/Article/#{other_article.id}",
             headers: headers,
             params: { currently_subscribed: "false" }
        subscription = NotificationSubscription.last
        expect(subscription.user_id).to eq user.id
        expect(subscription.notifiable_id).to eq other_article.id
        expect(subscription.notifiable_type).to eq "Article"
      end

      it "removes a previous subscription" do
        subscription = article.notification_subscriptions.first
        post "/notification_subscriptions/Article/#{article.id}",
             headers: headers,
             params: { config: "not_subscribed" }

        expect { subscription.reload }.to raise_error ActiveRecord::RecordNotFound
      end

      it "updates the article.receive_notifications column correctly if the current_user is the author" do
        post "/notification_subscriptions/Article/#{article.id}",
             headers: headers,
             params: { config: "not_subscribed" }
        expect(article.reload.receive_notifications).to be false
      end

      it "updates the comment.receive_notifications column correctly if the current_user is the commenter" do
        post "/notification_subscriptions/Comment/#{comment.id}",
             headers: headers,
             params: { config: "not_subscribed" }
        expect(comment.reload.receive_notifications).to be false
      end

      it "updates the existing subscription when a concurrent upsert inserted it first" do
        existing = create(:notification_subscription, user: user, notifiable: other_article,
                                                      config: "top_level_comments")
        stale = NotificationSubscription.new(user_id: user.id, notifiable_id: other_article.id,
                                             notifiable_type: "Article")
        # Simulate both requests passing the uniqueness validation before either INSERT lands
        allow(stale).to receive(:valid?).and_return(true)
        allow(NotificationSubscription).to receive(:find_or_initialize_by).and_return(stale)

        post "/notification_subscriptions/Article/#{other_article.id}",
             headers: headers,
             params: { config: "all_comments" }

        expect(response.parsed_body).to be true
        expect(existing.reload.config).to eq "all_comments"
        expect(NotificationSubscription.where(user: user, notifiable: other_article).count).to eq 1
      end

      it "updates the existing subscription when a concurrent upsert inserted it before validation" do
        existing = create(:notification_subscription, user: user, notifiable: other_article,
                                                      config: "top_level_comments")
        stale = NotificationSubscription.new(user_id: user.id, notifiable_id: other_article.id,
                                             notifiable_type: "Article")
        allow(NotificationSubscription).to receive(:find_or_initialize_by).and_return(stale)

        post "/notification_subscriptions/Article/#{other_article.id}",
             headers: headers,
             params: { config: "all_comments" }

        expect(response.parsed_body).to be true
        expect(existing.reload.config).to eq "all_comments"
        expect(NotificationSubscription.where(user: user, notifiable: other_article).count).to eq 1
      end

      it "returns not found when subscribing to another user's unpublished article" do
        draft = create(:article, user: other_user, published: false)

        expect do
          post "/notification_subscriptions/Article/#{draft.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)

        expect(NotificationSubscription.where(user: user, notifiable: draft)).to be_empty
      end

      it "allows the author to subscribe to their own unpublished article" do
        draft = create(:article, user: user, published: false)

        expect do
          post "/notification_subscriptions/Article/#{draft.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to change(NotificationSubscription, :count).by(1)
      end

      it "allows a co-author to subscribe to an unpublished article" do
        draft = create(:article, user: other_user, published: false, co_author_ids: [user.id])

        expect do
          post "/notification_subscriptions/Article/#{draft.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to change(NotificationSubscription, :count).by(1)
      end

      it "allows an organization admin to subscribe to an unpublished organization article" do
        organization = create(:organization)
        create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
        draft = create(:article, user: other_user, organization: organization, published: false)

        expect do
          post "/notification_subscriptions/Article/#{draft.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to change(NotificationSubscription, :count).by(1)
      end

      it "returns not found when subscribing to a deleted comment from another user" do
        deleted_comment = create(:comment, commentable: other_article, user: other_user, deleted: true)

        expect do
          post "/notification_subscriptions/Comment/#{deleted_comment.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)

        expect(NotificationSubscription.where(user: user, notifiable: deleted_comment)).to be_empty
      end

      it "returns not found when subscribing to a hidden comment from another user" do
        hidden_comment = create(:comment, commentable: other_article, user: other_user,
                                          hidden_by_commentable_user: true)

        expect do
          post "/notification_subscriptions/Comment/#{hidden_comment.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)

        expect(NotificationSubscription.where(user: user, notifiable: hidden_comment)).to be_empty
      end

      it "returns not found when subscribing to another user's scheduled article" do
        scheduled = create(:article, user: other_user, published: true, published_at: 1.hour.from_now)

        expect do
          post "/notification_subscriptions/Article/#{scheduled.id}",
               headers: headers, params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "returns not found when subscribing to an article by a spam author" do
        other_user.add_role(:spam)

        expect do
          post "/notification_subscriptions/Article/#{other_article.id}",
               headers: headers, params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "returns not found when subscribing to a low-score leaf comment from another user" do
        low_score = create(:comment, commentable: other_article, user: other_user, score: Comment::HIDE_THRESHOLD - 1)

        expect do
          post "/notification_subscriptions/Comment/#{low_score.id}",
               headers: headers, params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "returns not found for unsupported notifiable types" do
        expect do
          post "/notification_subscriptions/User/#{other_user.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "forbids suspended users from creating a subscription" do
        user.add_role(:suspended)

        expect do
          post "/notification_subscriptions/Article/#{other_article.id}",
               headers: headers,
               params: { config: "all_comments" }
        end.to raise_error(Pundit::NotAuthorizedError)

        expect(NotificationSubscription.where(user: user, notifiable: other_article)).to be_empty
      end

      it "allows suspended users to unsubscribe from an existing subscription" do
        subscription = article.notification_subscriptions.first
        user.add_role(:suspended)

        post "/notification_subscriptions/Article/#{article.id}",
             headers: headers,
             params: { config: "not_subscribed" }

        expect { subscription.reload }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "does not error when unsubscribing from a missing notifiable" do
        post "/notification_subscriptions/Article/999999999",
             headers: headers,
             params: { config: "not_subscribed" }

        expect(response.parsed_body).to be false
      end
    end

    context "when an article has two parent comments by two different people" do
      before do
        sign_in user
        parent_comment_by_og
        parent_comment_by_other
      end

      it "mutes the parent comment" do
        params = { config: "not_subscribed" }
        post "/notification_subscriptions/Comment/#{parent_comment_by_og.id}", headers: headers, params: params

        expect(parent_comment_by_og.reload.receive_notifications).to be(false)
      end

      it "does not mute the someone else's parent comment" do
        params = { config: "all_comments" }
        post "/notification_subscriptions/Comment/#{parent_comment_by_og.id}", headers: headers, params: params

        expect(parent_comment_by_other.reload.receive_notifications).to be(true)
      end

      it "unmutes the parent comment if already muted" do
        parent_comment_by_og.update(receive_notifications: false)

        params = { config: "all_comments" }
        post "/notification_subscriptions/Comment/#{parent_comment_by_og.id}", headers: headers, params: params

        expect(parent_comment_by_og.reload.receive_notifications).to be(true)
      end
    end

    context "when an article has a single comment thread with multiple commenters" do
      before do
        child_of_child_of_child_by_og
        child_of_child_of_child_by_other
        child2_of_child_of_child_by_og
        parent_comment_by_other
        sign_in user

        params = { config: "not_subscribed" }
        post "/notification_subscriptions/Comment/#{parent_comment_by_og.id}", headers: headers, params: params
      end

      it "mutes all of the original commenter's comments in a single thread" do
        user_ids_of_muted_comments = Comment.where(receive_notifications: false).pluck(:user_id)
        expect(user_ids_of_muted_comments.uniq).to eq [user.id]
      end

      it "does not mute someone else's comment of a different thread" do
        expect(parent_comment_by_other.receive_notifications).to be true
      end

      it "does not mute the other commenter's comments in the same thread" do
        results = parent_comment_by_og.subtree.where(user: other_user).pluck(:receive_notifications)
        expect(results.uniq).to eq [true]
      end
    end
  end

  describe "POST /comments/subscribe" do
    let(:subscribe_service_result) { { updated: true } }
    let(:request_params) { { comment_id: 1, article_id: 2 } }

    before do
      sign_in user

      allow(NotificationSubscriptions::Subscribe).to receive(:call)
        .and_return(subscribe_service_result)

      post "/comments/subscribe", params: request_params
    end

    it "calls the Subscribe service object with the correct parameters" do
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(subscribe_service_result.to_json)
      expect(NotificationSubscriptions::Subscribe).to \
        have_received(:call)
        .with(user, comment_id: "1", article_id: "2", config: "all_comments")
    end

    context "when setting subscription config in the request parameters" do
      let(:request_params) do
        { article_id: 3, subscription_config: "top_level_comments" }
      end

      it "calls the Subscribe service object with the correct parameters" do
        expect(NotificationSubscriptions::Subscribe).to \
          have_received(:call)
          .with(user, a_hash_including(article_id: "3", config: "top_level_comments"))
      end
    end
  end

  describe "POST /subscription/unsubscribe" do
    before do
      sign_in user

      allow(NotificationSubscriptions::Unsubscribe).to receive(:call)
        .and_return({ destroyed: true })

      post "/subscription/unsubscribe", params: { subscription_id: 1 }
    end

    it "calls the Unsubscribe service object with the correct parameters" do
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq("{\"destroyed\":true}")
      expect(NotificationSubscriptions::Unsubscribe).to \
        have_received(:call).with(user, "1")
    end
  end
end
