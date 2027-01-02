require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::PublishWorker, type: :worker do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, published: true, with_tags: false, with_main_image: false)
  end

  let(:worker) { subject }

  include_examples "#enqueues_on_correct_queue", "medium_priority"

  it "calls Slack::Messengers::ArticlePublished to send slack notifications" do
    allow(Slack::Messengers::ArticlePublished).to receive(:call)
    worker.perform
    expect(Slack::Messengers::ArticlePublished).to have_received(:call).with(article: article)
  end

  it "sends notifications to mentioned users and followers" do
    allow(Notification).to receive(:send_to_mentioned_users_and_followers)
    worker.perform
    expect(Notification).to have_received(:send_to_mentioned_users_and_followers).with(article)
  end

  it "schedules Notifications::NotifiableActionWorker" do
    args = [article.id, "Article", "Published"]
    sidekiq_assert_enqueued_with(job: Notifications::NotifiableActionWorker, args: args) do
      worker.perform
    end
  end

  it "processes an article only once when its author has no followers" do
    allow(Slack::Messengers::ArticlePublished).to receive(:call)

    2.times do
      sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) { worker.perform }
    end

    expect(Slack::Messengers::ArticlePublished).to have_received(:call).with(article: article).once
  end

  it "processes a status post only once" do
    status = create(:published_article, user: user2, type_of: "status", body_markdown: "", tag_list: "")
    allow(Slack::Messengers::ArticlePublished).to receive(:call)

    2.times { worker.perform }

    expect(Slack::Messengers::ArticlePublished).to have_received(:call).with(article: status).once
  end

  it "doesn't send notifications for an old article" do
    old_article = create(:article, :past, user: user2, published: true, past_published_at: 1.year.ago,
                                          with_tags: false, with_main_image: false)
    allow(Notification).to receive(:send_to_mentioned_users_and_followers)
    worker.perform
    expect(Notification).not_to have_received(:send_to_mentioned_users_and_followers).with(old_article)
  end

  it "doesn't send notifications for a scheduled article" do
    scheduled_article = create(:article, user: user2, published: true, published_at: 1.day.from_now,
                                         with_tags: false, with_main_image: false)
    allow(Notification).to receive(:send_to_mentioned_users_and_followers)
    worker.perform
    expect(Notification).not_to have_received(:send_to_mentioned_users_and_followers).with(scheduled_article)
  end

  context "with 2 articles" do
    let_it_be(:article2, refind: true) do
      create(:article, user: user2, published: true, with_tags: false, with_main_image: false)
    end

    it "schedules Notifications::NotifiableActionWorker twice for 2 articles" do
      sidekiq_assert_enqueued_jobs(2, only: Notifications::NotifiableActionWorker) do
        worker.perform
      end
    end

    it "sends notifications to mentioned users and followers for 2 articles" do
      allow(Notification).to receive(:send_to_mentioned_users_and_followers)
      worker.perform
      expect(Notification).to have_received(:send_to_mentioned_users_and_followers).with(article2)
    end
  end

  describe "creating notifications" do
    let(:article2) { create(:article, user: user2, published: true, with_tags: false, with_main_image: false) }

    before_all { user2.follow(article.user) }

    it "creates a notification and context notification", :aggregate_failures do
      expect do
        sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) do
          worker.perform
        end
      end.to change(Notification, :count).by(1)
        .and change(ContextNotification, :count).by(1)
    end

    it "creates a notification and ContextNotification for each article", :aggregate_failures do
      article2
      article.user.follow(article2.user)
      expect do
        sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) do
          worker.perform
        end
      end.to change(Notification, :count).by(2)
        .and change(ContextNotification, :count).by(2)
    end
  end
end
