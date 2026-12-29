require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Notifications::NotifiableAction::Send, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:subforem, refind: true) { create(:subforem) }
  let_it_be(:article, refind: true) do
    create(:article, user: user, organization: organization, subforem: subforem,
                     with_tags: false, with_main_image: false)
  end

  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user3, refind: true) { create(:user, :without_profile, profile_image: nil) }

  context "when a follower is also a co-author" do
    before do
      user2.follow(user)
      article.update_columns(organization_id: nil, co_author_ids: [user2.id])
    end

    it "excludes co-authors from follower notifications and handles nil co_author_ids safely", :aggregate_failures do
      expect do
        described_class.call(article.reload, "Published")
      end.not_to change {
        Notification.where(user_id: user2.id, notifiable_id: article.id, action: "Published").count
      }

      article.update_columns(co_author_ids: nil)

      expect { described_class.call(article.reload, "Published") }.not_to raise_error
    end
  end

  context "when following a user or organization" do
    before do
      user2.follow(user)
      user3.follow(organization)
    end

    it "creates user, organization, and context notifications with expected payloads", :aggregate_failures do
      expect do
        described_class.call(article, "Published")
      end.to change(Notification, :count).by(2).and change(ContextNotification, :count).by(1)

      notifications = Notification.where(user_id: user2.id, notifiable_id: article.id, notifiable_type: "Article")
      expect(notifications.size).to eq(1)
      notification = notifications.first
      expect(notification.subforem_id).to eq(subforem.id)
      expect(notification.action).to eq("Published")
      expect(notification.json_data["article"]["id"]).to eq(article.id)
      expect(notification.json_data["user"]["id"]).to eq(user.id)
      expect(notification.json_data["user"]["username"]).to eq(user.username)

      notifications = Notification.where(user_id: user3.id, notifiable_id: article.id, notifiable_type: "Article")
      expect(notifications.size).to eq(1)
      notification = notifications.first
      expect(notification.action).to eq("Published")
      expect(notification.json_data["article"]["id"]).to eq(article.id)
      expect(notification.json_data["user"]["id"]).to eq(user.id)
      expect(notification.json_data["organization"]["id"]).to eq(organization.id)
      expect(notification.json_data["organization"]["name"]).to eq(organization.name)

      context_notifications = article.context_notifications
      expect(context_notifications.pluck(:action)).to eq(["Published"])
    end

    it "does not create a notification if the follower has muted the user" do
      user2.follows.first.update(subscription_status: "none")
      user3.stop_following(organization)
      described_class.call(article, "Published")
      expect(Notification.count).to eq(0)
      expect(ContextNotification.count).to eq(0)
    end

    it "upserts existing notification and context notification without failing", :aggregate_failures do
      time = Date.yesterday
      notification = create(:notification, user: user2, action: "Published", notifiable: article)
      notification.update_columns(updated_at: time, created_at: time)
      create(:context_notification, action: "Published", context: article)

      expect { described_class.call(article, "Published") }.not_to raise_error
      expect(notification.reload.created_at).to be > time
    end

    it "loads only follower ids and orders by an updated_at expression to avoid a bare updated_at index scan" do
      article
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("JOIN follows") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.call(article, "Published")
      end

      expect(queries).to be_present
      expect(queries).to all(
        include('SELECT DISTINCT "users"."id", (users.updated_at + INTERVAL \'0 seconds\') AS updated_at'),
      )
      expect(queries).to all(include("ORDER BY (users.updated_at + INTERVAL '0 seconds') DESC"))
      expect(queries).to all(exclude('"users".*'))
    end

    it "deduplicates author+org followers and still caps at FOLLOWER_SEND_LIMIT" do
      stub_const("Notifications::NotifiableAction::FOLLOWER_SEND_LIMIT", 2)
      user2.follow(organization)
      older_follower = create(:user, :without_profile, profile_image: nil)
      older_follower.follow(user)
      older_follower.update_column(:updated_at, 1.day.ago)

      described_class.call(article, "Published")

      notified_user_ids = Notification.where(notifiable: article, action: "Published").pluck(:user_id)
      expect(notified_user_ids).to contain_exactly(user2.id, user3.id)
    end
  end

  context "when following a user or organization and being mentioned in an article" do
    it "suppresses article notifications for mentioned followers and non-followers while keeping mention notifications",
       :aggregate_failures do
      non_follower = create(:user, :without_profile, profile_image: nil)
      user2.follow(user)
      user3.follow(organization)
      mention = create(:mention, mentionable: article, user: user2)
      Notification.send_mention_notification_without_delay(mention)
      create(:mention, mentionable: article, user: user3)
      create(:mention, mentionable: article, user: non_follower)

      expect { described_class.call(article, "Published") }
        .not_to change(Notification, :count)

      expect(ContextNotification.count).to eq(0)
      expect(user2.notifications.pluck(:notifiable_type)).to contain_exactly("Mention")
      expect(Notification.where(notifiable_type: "Article")).to be_empty
    end

    it "notifies unmentioned followers but not mentioned followers", :aggregate_failures do
      user2.follow(user)
      user3.follow(user)
      create(:mention, mentionable: article, user: user2)

      described_class.call(article, "Published")

      expect(user2.notifications.where(notifiable_type: "Article")).to be_empty
      expect(user3.notifications.where(notifiable_type: "Article", action: "Published").count).to eq(1)
    end
  end

  context "when publishing an article under an organization" do
    it "doesn't create a notification for the article author" do
      user.follow(organization)

      expect do
        described_class.call(article, "Published")
      end.not_to change(Notification, :count)
    end
  end

  context "when publishing multiple articles in a day" do
    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:followers, refind: true) { create_list(:user, 3, :without_profile, profile_image: nil) }

    before do
      followers.each { |follower| follower.follow(user) }
    end

    def create_past_article(**attrs)
      create(:article, :past, user: user, with_tags: false, with_main_image: false, **attrs)
    end

    it "does not throttle the 2nd non-status article in a day while ignoring status posts and later articles" do
      create_past_article(past_published_at: 3.hours.ago, page_views_count: 0)
      create_past_article(
        past_published_at: 150.minutes.ago,
        type_of: "status",
        body_markdown: "",
        main_image: nil,
        page_views_count: 0,
      )
      second_article = create_past_article(past_published_at: 2.hours.ago, page_views_count: 0)
      create_past_article(past_published_at: 1.hour.ago, page_views_count: 0)

      expect do
        described_class.call(second_article, "Published")
      end.to change(Notification, :count).by(3)
    end

    it "throttles the 3rd+ non-status article by past-week views, zero views, org baseline_score, and send cap",
       :aggregate_failures do
      followers[0].update_column(:updated_at, 4.days.ago)
      followers[1].update_column(:updated_at, 1.hour.ago)
      followers[2].update_column(:updated_at, 30.minutes.ago)

      create_past_article(past_published_at: 2.weeks.ago, page_views_count: 500)
      week_article = create_past_article(past_published_at: 3.days.ago, page_views_count: 1)
      first_article = create_past_article(past_published_at: 3.hours.ago, page_views_count: 1)
      second_article = create_past_article(past_published_at: 2.hours.ago, page_views_count: 0)
      third_article = create_past_article(past_published_at: 1.hour.ago, page_views_count: 0)

      expect { described_class.call(third_article, "Published") }.to change(Notification, :count).by(2)
      notified_user_ids = Notification.where(notifiable: third_article, action: "Published").pluck(:user_id)
      expect(notified_user_ids).to contain_exactly(followers[1].id, followers[2].id)
      expect(ContextNotification.where(context: third_article, action: "Published")).to exist

      Notification.where(notifiable: third_article).delete_all
      ContextNotification.where(context: third_article).delete_all
      week_article.update_columns(page_views_count: 0)
      first_article.update_columns(page_views_count: 0)
      expect do
        described_class.call(third_article, "Published")
      end.to not_change(Notification, :count).and change(ContextNotification, :count).by(1)

      organization.update!(baseline_score: 5)
      third_article.update_columns(organization_id: organization.id)
      expect { described_class.call(third_article.reload, "Published") }.to change(Notification, :count).by(3)

      Notification.where(notifiable: third_article).delete_all
      third_article.update_columns(organization_id: nil)
      first_article.update_columns(page_views_count: 500)
      second_article.update_columns(page_views_count: 500)
      stub_const("Notifications::NotifiableAction::FOLLOWER_SEND_LIMIT", 2)
      expect { described_class.call(third_article.reload, "Published") }.to change(Notification, :count).by(2)
    end
  end

  context "with ForemNative bulk upsert SQL fast path and legacy fallback" do
    before do
      user2.follow(user)
      user3.follow(organization)
    end

    def capture_native_sql
      generated = []
      allow(Notifications).to receive(:article_bulk_upsert_sql).and_wrap_original do |original, **kwargs|
        sql = original.call(**kwargs)
        generated << sql
        sql
      end
      generated
    end

    it "persists identical rows and preserves untouched columns vs legacy upsert_all for both action branches",
       :aggregate_failures do
      Time.use_zone("UTC") do
        frozen_initial = Time.utc(2026, 11, 25, 12, 0, 0)
        frozen_update = Time.utc(2026, 11, 25, 13, 0, 0)
        read_timestamp = Time.utc(2026, 11, 25, 12, 30, 0)
        special_title = "O'Reilly's <fast> & \"clean\" 🚀 guide"
        article.update_columns(title: special_title, cached_tag_list: "rust, ruby")

        ["Published", nil].each do |action_value|
          snapshot = lambda do |use_native:|
            Notification.where(notifiable: article).delete_all
            ContextNotification.where(context: article).delete_all

            if use_native
              allow(ForemNative).to receive(:build_article_notification_bulk_upsert_sql).and_call_original
              generated = capture_native_sql
            else
              allow(ForemNative).to receive(:build_article_notification_bulk_upsert_sql).and_return(nil)
            end

            allow(Time).to receive(:current).and_return(frozen_initial)
            expect { described_class.call(article.reload, action_value) }.to change(Notification, :count).by(2)
            Notification.where(user_id: user2.id, notifiable: article).update_all(read: true, read_at: read_timestamp)

            allow(Time).to receive(:current).and_return(frozen_update)
            expect { described_class.call(article.reload, action_value) }.not_to change(Notification, :count)

            if use_native
              expect(generated.size).to eq(2)
              expect(generated).to all(be_a(String))
            end

            Notification.where(notifiable: article).order(:user_id).map do |row|
              row.attributes.except("id")
            end
          end

          native_rows = snapshot.call(use_native: true)
          legacy_rows = snapshot.call(use_native: false)

          expect(native_rows).to eq(legacy_rows)
          expect(native_rows.first["read"]).to be(true)
          expect(native_rows.first["read_at"]).to eq(read_timestamp)
          expect(native_rows.first["organization_id"]).to be_nil
          expect(native_rows.first["json_data"]["article"]["title"]).to eq(special_title)
          expect(native_rows.first["json_data"]["article"]["cached_tag_list_array"]).to eq(%w[rust ruby])
          expect(native_rows.first["json_data"]["article"]["id"]).to eq(article.id)
          expect(native_rows.first["json_data"]["user"]["id"]).to eq(user.id)
        end
      end
    end
  end
end
