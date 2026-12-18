require "rails_helper"

RSpec.describe "NotificationsIndex" do
  include ActionView::Helpers::DateHelper

  let(:staff_account) { create(:user) }
  let(:mascot_account) { create(:user) }
  let(:user) { create(:user, last_reacted_at: 2.days.ago) }
  let(:organization) { create(:organization) }

  def create(name, *traits, **options)
    if name == :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    elsif name == :article
      options = { with_tags: false, with_main_image: false }.merge(options)
    end

    super
  end

  before do
    allow(User).to receive(:staff_account) { staff_account }
    allow(User).to receive(:mascot_account) { mascot_account }
  end

  def has_both_names(response_body)
    response_body.include?(CGI.escapeHTML(User.last.name)) &&
      response_body.include?(CGI.escapeHTML(User.second_to_last.name))
  end

  def renders_article_path(article)
    expect(response.body).to include article.path
  end

  def renders_authors_name(article)
    expect(response.body).to include CGI.escapeHTML(article.user.name)
  end

  def renders_article_published_at(article)
    expect(response.body).to include time_ago_in_words(article.published_at)
  end

  def renders_comments_html(comment)
    expect(response.body).to include comment.processed_html
  end

  describe "GET /notifications" do
    context "when signed out" do
      it "redirects to the signin page" do
        get "/notifications"

        expect(response.body).to redirect_to(new_magic_link_path)
      end

      it "ignores malformed X-Forwarded-Host headers when redirecting" do
        get "/notifications", headers: { "X-Forwarded-Host" => "'\"efx" }

        expect(response).to redirect_to(new_magic_link_path)
        expect(response.location).to eq("http://www.example.com#{new_magic_link_path}")
      end
    end

    context "when signed in" do
      it "loads only organization navigation columns and preserves membership filtering", :aggregate_failures do
        organizations = %w[admin member guest pending].map do |role|
          org = create(:organization, name: "Navigation #{role}")
          create(:organization_membership, user: user, organization: org, type_of_user: role)
          org
        end
        sign_in user

        get "/notifications"

        navigation_organizations = controller.instance_variable_get(:@organizations)
        expect(navigation_organizations.map(&:id)).to match_array(organizations.first(2).map(&:id))
        navigation_organizations.each do |org|
          expect(org.attributes.keys).to match_array(%w[id name])
          expect(response.body).to include(CGI.escapeHTML(org.name))
          expect(response.body).to include(notifications_filter_org_path(filter: :org, org_id: org.id))
        end
        menu = Nokogiri::HTML(response.body).at_css("#notifications-filter__select")
        organizations.last(2).each { |org| expect(menu.text).not_to include(org.name) }
      end

      it "assigns the ids of the user's latest reaction and comment", :aggregate_failures do
        article = create(:article)
        create(:reaction, user: user, reactable: article, category: "like")
        latest_reaction = create(:reaction, user: user, reactable: article, category: "unicorn")
        create(:comment, user: user, commentable: article)
        latest_comment = create(:comment, user: user, commentable: article)
        create(:comment, commentable: article)
        sign_in user

        get "/notifications"
        expect(controller.instance_variable_get(:@last_user_reaction)).to eq(latest_reaction.id)
        expect(controller.instance_variable_get(:@last_user_comment)).to eq(latest_comment.id)
      end

      it "fetches both activity ids in one query when only the reaction exists", :aggregate_failures do
        reaction = create(:reaction, user: user, reactable: create(:comment))
        sign_in user

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/notifications"
        end

        activity_queries = queries.grep(/FROM "(?:reactions|comments)"/)
        expect(activity_queries.size).to eq(1)
        expect(activity_queries.first).to include("MAX(reactions.id + 0)", "MAX(comments.id + 0)")
        expect(controller.instance_variable_get(:@last_user_reaction)).to eq(reaction.id)
        expect(controller.instance_variable_get(:@last_user_comment)).to be_nil
      end

      it "does not render the signup cue and assigns nil ids when the user has no reactions or comments",
         :aggregate_failures do
        sign_in user

        get "/notifications"
        expect(response.body).not_to include("By signing in")
        expect(controller.instance_variable_get(:@last_user_reaction)).to be_nil
        expect(controller.instance_variable_get(:@last_user_comment)).to be_nil
      end
    end

    context "when a user has new follow notifications" do
      before { sign_in user }

      def mock_follow_notifications(amount)
        Array.new(amount) { create(:user) }
        follow_instances = User.last(amount).map { |follower| follower.follow(user) }
        follow_instances.each { |follow| Notification.send_new_follower_notification_without_delay(follow) }
      end

      it "renders messages for 1, 2, and 3+ followers and groups notifications across days", :aggregate_failures do
        mock_follow_notifications(1)
        get "/notifications"
        expect(response.body).to include CGI.escapeHTML(User.last.name)

        Notification.last.update(created_at: Notification.last.created_at - 1.day)
        mock_follow_notifications(1)
        get "/notifications"
        expect(has_both_names(response.body)).to be true
        expect(controller.instance_variable_get(:@notifications).count).to eq 1

        mock_follow_notifications(1)
        get "/notifications"
        expect(response.body).to include "others followed you!"
      end
    end

    context "when a user's organization has new follow notifications" do
      let(:other_org) { create(:organization) }

      before do
        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
        sign_in user
      end

      def mock_follow_notifications(followers_amount, organization)
        users = Array.new(followers_amount) { create(:user) }
        follow_instances = users.map { |follower| follower.follow(organization) }
        follow_instances.each { |follow| Notification.send_new_follower_notification_without_delay(follow) }
        users
      end

      it "renders 1, 2, and 3+ followers for matching :org filter, groups across days, " \
         "and renders other orgs' notifications only when admin", :aggregate_failures do
        users = mock_follow_notifications(1, organization)

        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).to include(CGI.escapeHTML(users.last.name))

        get notifications_path(filter: :org)
        expect(response.body).not_to include(CGI.escapeHTML(users.last.name))

        get notifications_path(filter: :comments, org_id: organization.id)
        expect(response.body).not_to include(CGI.escapeHTML(users.last.name))

        Notification.last.update(created_at: Notification.last.created_at - 1.day)
        mock_follow_notifications(1, organization)
        get notifications_path(filter: :org, org_id: organization.id)
        expect(has_both_names(response.body)).to be(true)
        expect(controller.instance_variable_get(:@notifications).count).to eq(1)

        mock_follow_notifications(1, organization)
        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).to include("others followed you!")

        other_org_users = mock_follow_notifications(1, other_org)

        get notifications_path(filter: :org, org_id: other_org.id)
        expect(response.body).not_to include(CGI.escapeHTML(other_org_users.last.name))

        user.add_role(:super_admin)
        get notifications_path(filter: :org, org_id: other_org.id)
        expect(response.body).to include(CGI.escapeHTML(other_org_users.last.name))
      end
    end

    context "when a user has new reaction notifications" do
      let(:first_article) { create(:article, user_id: user.id) }
      let(:second_article) { create(:article, user_id: user.id) }
      let(:special_characters_article) { create(:article, user_id: user.id, title: "What's Become of Waring") }

      before { sign_in user }

      def mock_heart_reaction_notifications(amount, categories, reactable = first_article)
        Array.new(amount) { create(:user) }
        reactions = User.last(amount).map do |user|
          create(
            :reaction,
            user_id: user.id,
            reactable_id: reactable.id,
            reactable_type: reactable.class.name,
            category: categories.sample,
          )
        end
        reactions.each do |reaction|
          Notification.send_reaction_notification_without_delay(reaction, reaction.reactable.user)
        end
      end

      it "renders 1, 2, and 3+ reactions and groups only matching reactables", :aggregate_failures do
        mock_heart_reaction_notifications(1, %w[like unicorn], special_characters_article)
        get "/notifications"
        expect(response.body).to include CGI.escapeHTML(User.last.name)
        expect(response.body).to include ERB::Util.html_escape(special_characters_article.title)

        Notification.last.update(created_at: Notification.last.created_at - 1.day)
        mock_heart_reaction_notifications(1, %w[like unicorn], special_characters_article)
        get "/notifications"
        expect(has_both_names(response.body)).to be true
        expect(controller.instance_variable_get(:@notifications).count).to eq 1

        mock_heart_reaction_notifications(1, %w[unicorn like], special_characters_article)
        get "/notifications"
        expect(response.body).to include CGI.escapeHTML("and 2 others")
        expect(response.body).to include ERB::Util.html_escape(special_characters_article.title)

        mock_heart_reaction_notifications(1, %w[unicorn like], second_article)
        get "/notifications"
        expect(controller.instance_variable_get(:@notifications).count).to eq 2
      end
    end

    context "when a user's organization has new reaction notifications" do
      let(:first_article) { create(:article, user: user, organization: organization) }
      let(:second_article) { create(:article, user: user, organization: organization) }
      let(:special_characters_article) do
        create(:article, user: user, organization: organization, title: "What's Become of Waring")
      end
      let(:other_org) { create(:organization) }
      let(:other_org_article) { create(:article, user: user, organization: other_org) }

      before do
        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
        sign_in user
      end

      def mock_heart_reaction_notifications(followers_amount, categories, reactable = first_article)
        users = Array.new(followers_amount) { create(:user) }

        reactions = users.map do |user|
          create(:reaction, user: user, reactable: reactable, category: categories.sample)
        end
        reactions.each do |reaction|
          Notification.send_reaction_notification_without_delay(reaction, reaction.reactable.organization)
        end

        users
      end

      it "renders 1, 2, and 3+ reactions for matching :org filter, groups by reactable, " \
         "and renders other orgs' notifications only when admin", :aggregate_failures do
        users = mock_heart_reaction_notifications(1, %w[like unicorn], special_characters_article)

        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).to include CGI.escapeHTML(users.last.name)
        expect(response.body).to include(ERB::Util.html_escape(special_characters_article.title))

        get notifications_path(filter: :org)
        expect(response.body).not_to include(CGI.escapeHTML(users.last.name))

        get notifications_path(filter: :comments, org_id: organization.id)
        expect(response.body).not_to include(CGI.escapeHTML(users.last.name))

        Notification.last.update(created_at: Notification.last.created_at - 1.day)
        mock_heart_reaction_notifications(1, %w[like unicorn], special_characters_article)
        get notifications_path(filter: :org, org_id: organization.id)
        expect(has_both_names(response.body)).to be(true)
        expect(controller.instance_variable_get(:@notifications).count).to eq(1)

        mock_heart_reaction_notifications(1, %w[unicorn like], special_characters_article)
        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).to include(CGI.escapeHTML("and 2 others"))
        expect(response.body).to include(ERB::Util.html_escape(special_characters_article.title))

        mock_heart_reaction_notifications(1, %w[unicorn like], second_article)
        get notifications_path(filter: :org, org_id: organization.id)
        expect(controller.instance_variable_get(:@notifications).count).to eq(2)

        other_org_users = mock_heart_reaction_notifications(1, %w[like unicorn], other_org_article)

        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).not_to include(CGI.escapeHTML(other_org_users.last.name))

        user.add_role(:super_admin)
        get notifications_path(filter: :org, org_id: other_org_article.organization_id)
        expect(response.body).to include(CGI.escapeHTML(other_org_users.last.name))
      end
    end

    context "when a user has a new comment notification" do
      let(:user2)    { create(:user) }
      let(:subforem) { create(:subforem) }
      let(:article)  { create(:article, :with_notification_subscription, user_id: user.id, subforem_id: subforem.id) }
      let(:second_subforem) { create(:subforem, domain: "seconds.domain") }
      let(:second_article) { create(:article, :with_notification_subscription, user: user, subforem: second_subforem) }
      let(:comment) { create(:comment, user: user2, commentable: article) }
      let(:second_comment) { create(:comment, user: user2, commentable: second_article) }

      before do
        sign_in user
        Notification.send_new_comment_notifications_without_delay(comment)
      end

      it "renders the correct message data and the reaction once it was reacted on", :aggregate_failures do
        get "/notifications"
        expect(response.body).to include "commented on"
        expect(response.body).not_to include "replied to a thread in"
        expect(response.body).not_to include "As a trusted member"
        renders_article_path(article)
        renders_comments_html(comment)
        expect(response.body).not_to include "reaction-button reacted"

        Reaction.create(user: user, reactable: comment, category: "like")
        get "/notifications"
        expect(response.body).to include "reaction-button reacted"
      end

      it "renders the second article if second subforem is current" do
        Notification.send_new_comment_notifications_without_delay(second_comment)
        headers = { "Host" => second_subforem.domain }
        get "/notifications", headers: headers

        expect(response.body).not_to include article.path
        expect(response.body).to include second_article.path
        renders_comments_html(second_comment)
      end
    end

    context "when a user's organization has a new comment notification" do
      let(:user2)    { create(:user) }
      let(:article)  { create(:article, :with_notification_subscription, user: user, organization: organization) }
      let(:comment)  { create(:comment, user: user2, commentable: article) }
      let(:other_org) { create(:organization) }
      let(:other_org_article) { create(:article, :with_notification_subscription, user: user, organization: other_org) }
      let(:other_org_comment) { create(:comment, user: user2, commentable: other_org_article) }

      before do
        sign_in user
      end

      it "renders the correct message data across filters, the reaction once it was reacted on, " \
         "and other orgs' notifications only when admin", :aggregate_failures do
        Notification.send_new_comment_notifications_without_delay(comment)

        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).to include("commented on")
        expect(response.body).not_to include("replied to a thread in")
        expect(response.body).not_to include("As a trusted member")
        expect(response.body).not_to include("reaction-button reacted")
        renders_article_path(article)
        renders_comments_html(comment)

        get notifications_path(filter: :comments, org_id: organization.id)
        expect(response.body).to include("commented on")

        get notifications_path(filter: :org)
        notifications = controller.instance_variable_get(:@notifications)
        expect(notifications.filter_map(&:organization_id).size).to eq(0)

        Reaction.create(user: user, reactable: comment, category: "like")
        get notifications_path(filter: :org, org_id: organization.id)
        expect(response.body).to include("reaction-button reacted")

        Notification.send_new_comment_notifications_without_delay(other_org_comment)

        get notifications_path(filter: :org, org_id: other_org.id)
        notifications = controller.instance_variable_get(:@notifications)
        expect(notifications.filter_map(&:organization_id).size).to eq(0)

        user.add_role(:super_admin)
        get notifications_path(filter: :org, org_id: other_org.id)
        expect(response.body).to include("commented on")
      end
    end

    context "when a user has a new second level comment notification" do
      let(:user2)    { create(:user) }
      let(:article)  { create(:article, :with_notification_subscription, user_id: user.id) }
      let(:comment)  { create(:comment, user_id: user2.id, commentable_id: article.id, commentable_type: "Article") }
      let(:second_comment) do
        create(:comment, user_id: user2.id, commentable_id: article.id, commentable_type: "Article",
                         parent_id: comment.id)
      end
      let(:third_comment) do
        create(:comment, user_id: user2.id, commentable_id: article.id, commentable_type: "Article",
                         parent_id: second_comment.id)
      end

      before do
        sign_in user
        Notification.send_new_comment_notifications_without_delay(comment)
        Notification.send_new_comment_notifications_without_delay(second_comment)
        Notification.send_new_comment_notifications_without_delay(third_comment)
        get "/notifications"
      end

      it "renders comment notification text properly", :aggregate_failures do
        expect(response.body).to include "replied to a thread in"
        expect(response.body).to include CGI.escapeHTML("Re")
        expect(response.body).to include CGI.escapeHTML(comment.title.to_s)
      end
    end

    context "when a user has a new comment moderation notification" do
      let(:moderator)  { create(:user, name: "Alice", last_reacted_at: 2.days.ago) }
      let(:user2)      { create(:user, name: "Bob") }
      let(:article)  { create(:article, user_id: user.id) }
      let(:comment)  { create(:comment, user_id: user2.id, commentable_id: article.id, commentable_type: "Article") }

      before do
        moderator.add_role(:trusted)
        sign_in moderator
        sidekiq_perform_enqueued_jobs(only: Notifications::CreateRoundRobinModerationNotificationsWorker) do
          Notification.send_moderation_notification(comment)
        end
        get "/notifications"
      end

      it "renders a round robin notification with the option to opt out", :aggregate_failures do
        expect(response.body).to include "Hey Alice 👋"
        expect(response.body).to include(
          "Bob is new to the community. Please drop a nice reply to make them feel welcome",
        )
        renders_article_path(article)
        renders_comments_html(comment)
        expect(response.body).to include CGI.escapeHTML("Don't want to receive these notifications?")
        expect(response.body).to include <<~HTML
          <a href="/settings/notifications">Change settings</a>
        HTML
      end
    end

    context "when a user has a new article moderation notification" do
      let(:moderator) { create(:user, name: "Alice", last_reacted_at: 2.days.ago) }
      let(:user2) { create(:user, name: "Jesse") }
      let(:article) { create(:article, user_id: user2.id) }

      before do
        moderator.add_role(:trusted)
        sign_in moderator
        sidekiq_perform_enqueued_jobs(only: Notifications::CreateRoundRobinModerationNotificationsWorker) do
          Notification.send_moderation_notification(article)
        end
        get "/notifications"
      end

      it "renders a round robin notification with the option to opt out", :aggregate_failures do
        expect(response.body).to include "Hey Alice 👋"
        expect(response.body).to include(
          "Jesse is new to the community. Please check out their post and drop a nice reply to make them feel welcome!",
        )
        renders_article_path(article)
        expect(response.body).to include CGI.escapeHTML("Don't want to receive these notifications?")
        expect(response.body).to include <<~HTML
          <a href="/settings/notifications">Change settings</a>
        HTML
      end
    end

    context "when a user should not receive moderation notification on a comment" do
      let(:user2)    { create(:user) }
      let(:article)  { create(:article, user_id: user.id) }
      let(:comment)  { create(:comment, user_id: user2.id, commentable_id: article.id, commentable_type: "Article") }

      it "does not render the notification when untrusted or unsubscribed from mod roundrobin", :aggregate_failures do
        sign_in user
        sidekiq_perform_enqueued_jobs(only: Notifications::CreateRoundRobinModerationNotificationsWorker) do
          Notification.send_moderation_notification(comment)
        end
        get "/notifications"
        expect(response.body).not_to include "Please drop a nice reply to make them feel welcome"
        expect(response.body).not_to include article.path
        expect(response.body).not_to include comment.processed_html

        user.add_role(:trusted)
        user.notification_setting.update(mod_roundrobin_notifications: false)
        sidekiq_perform_enqueued_jobs(only: Notifications::CreateRoundRobinModerationNotificationsWorker) do
          Notification.send_moderation_notification(comment)
        end
        get "/notifications"
        expect(response.body).not_to include "Please drop a nice reply to make them feel welcome"
        expect(response.body).not_to include article.path
        expect(response.body).not_to include comment.processed_html
      end
    end

    context "when user is trusted" do
      let(:user) { create(:user, :trusted) }
      let(:reaction) { create(:thumbsdown_reaction, user: user) }
      let(:like_reaction) { create(:reaction, user: user) }

      it "renders for the trusted user receiving a thumbsdown but hides thumbsdown from other users",
         :aggregate_failures do
        sign_in user
        Notification.send_reaction_notification_without_delay(reaction, user)
        get "/notifications"
        expect(response.body).to include("Notifications")

        other_user = create(:user)
        sign_in other_user
        Notification.send_reaction_notification_without_delay(reaction, other_user)
        Notification.send_reaction_notification_without_delay(like_reaction, other_user)
        get "/notifications"
        expect(response.body).to include("Like")
        expect(response.body).not_to include("Thumbsdown")
      end
    end

    context "when a user has a new welcome notification" do
      let(:broadcast) { create(:set_up_profile_broadcast, active: false) }

      before { sign_in user }

      it "renders a welcome notification only when the broadcast is active", :aggregate_failures do
        sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
          Notification.send_welcome_notification(user.id, broadcast.id)
        end
        get "/notifications"
        expect(response.body).not_to include broadcast.processed_html

        broadcast.update!(active: true)
        sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
          Notification.send_welcome_notification(user.id, broadcast.id)
        end
        get "/notifications"
        expect(response.body).to include broadcast.processed_html
      end
    end

    context "when a user has new badge notifications" do
      before { sign_in user }

      def award_badge(credits_awarded)
        badge = create(:badge, credits_awarded: credits_awarded)
        badge_achievement = create(:badge_achievement, user: user, badge: badge)
        sidekiq_perform_enqueued_jobs(only: Notifications::NewBadgeAchievementWorker) do
          Notification.send_new_badge_achievement_notification(badge_achievement)
        end
        badge_achievement
      end

      it "renders the badge's notification without credits, then information about credits", :aggregate_failures do
        badge_achievement = award_badge(0)
        get "/notifications"

        expect(response.body).to include badge_achievement.badge.title
        expect(response.body).to include badge_achievement.rewarding_context_message
        expect(response.body).to include CGI.escapeHTML(badge_achievement.badge.description)
        expect(response.body).to include "Visit your profile"
        expect(response.body).not_to include "new credits"

        award_badge(11)
        get "/notifications"

        expect(response.body).to include "11 new credits"
      end
    end

    context "when a user has new comment and article mention notifications" do
      let(:user2) { create(:user) }
      let(:own_article) { create(:article, user_id: user.id) }
      let(:comment) do
        create(
          :comment,
          user_id: user2.id,
          commentable_id: own_article.id,
          commentable_type: "Article",
          body_markdown: "@#{user.username}",
        )
      end
      let(:comment_mention) { create(:mention, mentionable: comment, user: user) }
      # A distinct author keeps the post mention's author-name assertion independent of the comment mention.
      let(:article) { create(:article, user: create(:user)) }
      let(:article_mention) { create(:mention, mentionable: article, user: user) }

      before do
        article.update!(body_markdown: "Hello, @#{user.username}!")
        Notification.send_mention_notification_without_delay(comment_mention)
        Notification.send_mention_notification_without_delay(article_mention)
        sign_in user
        get "/notifications"
      end

      it "renders the proper message for each mention", :aggregate_failures do
        expect(response.body).to include "mentioned you in a comment"
        renders_comments_html(comment)

        expect(response.body).to include "mentioned you in a post"
        renders_article_path(article)
        renders_authors_name(article)
        renders_article_published_at(article)
      end
    end

    context "when a user has a new article created notification" do
      let(:user2)    { create(:user) }
      let(:article)  { create(:article, user_id: user.id) }

      before do
        user2.follow(user)
        sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) do
          Notification.send_to_mentioned_users_and_followers(article)
        end
        sign_in user2
      end

      it "renders the proper message and the reaction once it was reacted on", :aggregate_failures do
        get "/notifications"
        expect(response.body).to include "made a new post"
        expect(response.body).not_to include "reaction-button reacted"
        renders_article_path(article)
        renders_authors_name(article)
        renders_article_published_at(article)

        Reaction.create(user: user2, reactable: article, category: "like")
        get "/notifications"
        expect(response.body).to include "reaction-button reacted"
      end

      it "links to the internal article path even when the organization has a custom domain", :aggregate_failures do
        org_with_domain = create(:organization, custom_domain: "blog.mlh.com")
        FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org_with_domain))
        org_article = create(:article, user_id: user.id, organization: org_with_domain)

        sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) do
          Notification.send_to_mentioned_users_and_followers(org_article)
        end

        get "/notifications"
        expect(response.body).to include(%(href="#{org_article.path}"))
        expect(response.body).not_to include("blog.mlh.com")
      end
    end

    context "when a user has a new co-author notification" do
      let(:co_author) { create(:user) }
      let(:article) { create(:article, user_id: user.id, co_author_ids: [co_author.id]) }

      before do
        sidekiq_perform_enqueued_jobs(only: Notifications::CoAuthorWorker) do
          Notification.send_to_co_authors(article)
        end
        sign_in co_author
      end

      it "renders the proper message in GET /notifications and the /notifications/posts filter", :aggregate_failures do
        get "/notifications"

        expect(response.body).to include "published a post you are credited on"
        renders_article_path(article)
        renders_authors_name(article)
        renders_article_published_at(article)

        get "/notifications/posts"

        expect(response.body).to include "published a post you are credited on"
        renders_article_path(article)
        renders_authors_name(article)
      end
    end

    context "when a user has a co-author invitation" do
      let(:invitee) { create(:user) }
      let(:article) { create(:article, user: user) }
      let(:invitation) { create(:co_author_invitation, article: article, user: invitee) }

      before do
        Notifications::CoAuthorInvitations::Send.call(invitation)
        sign_in invitee
      end

      it "renders the invitation, offers to remove credit once accepted, and notifies the author",
         :aggregate_failures do
        get "/notifications"

        expect(response.body).to include("invited you to co-author")
        renders_authors_name(article)
        expect(response.body).to include(CGI.escapeHTML(article.title))
        expect(response.body).to include(accept_co_author_invitation_path(invitation))
        expect(response.body).to include(decline_co_author_invitation_path(invitation))

        CoAuthorInvitations::Accept.call(invitation)

        get "/notifications"

        expect(response.body).to include("You&#39;re credited as a co-author on this post.")
        expect(response.body).not_to include(accept_co_author_invitation_path(invitation))
        expect(response.body).to include(decline_co_author_invitation_path(invitation))

        sign_in user
        get "/notifications"

        expect(response.body).to include("accepted your invitation to co-author")
      end

      it "shows that the invitation was declined", :aggregate_failures do
        CoAuthorInvitations::Decline.call(invitation)

        get "/notifications"

        expect(response.body).to include("You declined this invitation.")
        expect(response.body).not_to include(decline_co_author_invitation_path(invitation))
      end
    end

    context "when a user has a new co-author notification with an organization" do
      let(:co_author) { create(:user) }
      let(:article) do
        create(:organization_membership, user: co_author, organization: organization)
        create(:article, user_id: user.id, organization_id: organization.id, co_author_ids: [co_author.id])
      end

      it "renders the organization credit", :aggregate_failures do
        sidekiq_perform_enqueued_jobs(only: Notifications::CoAuthorWorker) { Notification.send_to_co_authors(article) }
        sign_in co_author

        get "/notifications"

        expect(response.body).to include(
          "under <a class=\"crayons-link fw-bold\" href=\"#{organization.path}\">" \
          "#{CGI.escapeHTML(organization.name)}</a>",
        )
      end
    end

    context "when a user is an admin" do
      let(:admin) { create(:user, :super_admin) }
      let(:user2)    { create(:user) }
      let(:article)  { create(:article, user_id: user.id) }

      before do
        user2.follow(user)
        sidekiq_perform_enqueued_jobs(only: Notifications::NotifiableActionWorker) do
          Notification.send_to_mentioned_users_and_followers(article)
        end
        sign_in admin
      end

      it "can view other people's notifications" do
        get "/notifications?username=#{user2.username}"
        expect(response.body).to include "made a new post"
      end
    end

    context "when filter is unknown" do
      it "does not raise an error" do
        sign_in user
        expect { get "/notifications/feed" }.not_to raise_error
      end
    end

    context "when filtering by comments and paginating with offset" do
      let(:user2) { create(:user) }
      let(:article) { create(:article, :with_notification_subscription, user: user) }
      let(:comment) { create(:comment, user: user2, commentable: article) }
      let(:mention_article) { create(:article, user: user2) }
      let(:mention) { create(:mention, mentionable: mention_article, user: user) }

      before do
        mention_article.update!(body_markdown: "Hello, @#{user.username}!")
        sign_in user
        Notification.send_new_comment_notifications_without_delay(comment)
        Notification.send_mention_notification_without_delay(mention)
      end

      it "returns comment and mention notifications with action IS NULL and paginates by offset",
         :aggregate_failures do
        queries = []
        callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/notifications/comments"
        end

        expect(response.body).to include("commented on")
        expect(response.body).to include("mentioned you in a post")
        notification_sql = queries.detect { |sql| sql.include?('FROM "notifications"') && sql.include?("ORDER BY") }
        expect(notification_sql).to include('"notifications"."action" IS NULL')
        expect(notification_sql).to include("(notifications.notified_at + INTERVAL '0 seconds') DESC")

        older = user.notifications.order(:notified_at).first
        newer = user.notifications.order(:notified_at).last
        older.update_column(:notified_at, 2.hours.ago)
        newer.update_column(:notified_at, 1.hour.ago)

        get "/notifications", params: { offset: newer.id }

        notifications = controller.instance_variable_get(:@notifications)
        expect(notifications.map(&:id)).to eq([older.id])
      end
    end

    context "when filtering by mentions, reactions, and followers" do
      let(:other_user) { create(:user) }
      let(:article) { create(:article, :with_notification_subscription, user: user) }
      let(:mention_article) { create(:article, user: other_user) }

      before do
        mention_article.update!(body_markdown: "Hello, @#{user.username}!")
        sign_in user
        Notification.send_new_comment_notifications_without_delay(create(:comment, user: other_user,
                                                                                   commentable: article))
        Notification.send_mention_notification_without_delay(create(:mention, mentionable: mention_article, user: user))
        reaction = create(:reaction, user: other_user, reactable: article, category: "like")
        Notification.send_reaction_notification_without_delay(reaction, user)
        Notification.send_new_follower_notification_without_delay(other_user.follow(user))
      end

      def active_nav_link(path)
        Nokogiri::HTML(response.body).at_css(%(a[href="#{path}"][aria-current="page"]))
      end

      it "filters personal notifications by mentions, reactions, and followers with active nav state",
         :aggregate_failures do
        queries = []
        ActiveSupport::Notifications.subscribed(->(*, payload) { queries << payload[:sql] }, "sql.active_record") do
          get "/notifications/mentions"
        end
        expect(response.body).to include("mentioned you in a post")
        expect(response.body).not_to match(/commented on|reacted to|followed you!/)
        expect(active_nav_link("/notifications/mentions")).to be_present
        mention_sql = queries.detect { |sql| sql.include?('FROM "notifications"') && sql.include?("ORDER BY") }
        expect(mention_sql).to include('"notifications"."action" IS NULL', "(notifications.notifiable_type || '') =")
        expect(mention_sql).not_to include('"notifications"."notifiable_type" =')

        get "/notifications/REACTIONS"
        expect(response.body).to include("reacted to")
        expect(response.body).not_to match(/commented on|mentioned you in a post|followed you!/)
        expect(active_nav_link("/notifications/reactions")).to be_present

        reaction_notification = user.notifications.find_by!(action: "Reaction")
        get "/notifications/reactions", params: { offset: reaction_notification.id }
        expect(response.body.strip).to eq("")

        get "/notifications/followers"
        expect(response.body).to include("followed you!")
        expect(response.body).not_to match(/commented on|mentioned you in a post|reacted to/)
        expect(active_nav_link("/notifications/followers")).to be_present
      end

      it "filters organization notifications by reactions and followers only for authorized members",
         :aggregate_failures do
        org_article = create(:article, :with_notification_subscription, user: user, organization: organization)
        Notification.send_new_comment_notifications_without_delay(create(:comment, user: other_user,
                                                                                   commentable: org_article))
        org_reaction = create(:reaction, user: other_user, reactable: org_article, category: "like")
        Notification.send_reaction_notification_without_delay(org_reaction, organization)
        Notification.send_new_follower_notification_without_delay(other_user.follow(organization))

        get "/notifications/reactions/#{organization.id}"
        expect(controller.instance_variable_get(:@notifications).filter_map(&:organization_id)).to be_empty

        create(:organization_membership, user: user, organization: organization, type_of_user: "member")

        get "/notifications/reactions/#{organization.id}"
        expect(response.body).to include("reacted to")
        expect(response.body).not_to match(/commented on|followed you!/)
        expect(active_nav_link("/notifications/reactions/#{organization.id}")).to be_present

        get "/notifications/followers/#{organization.id}"
        expect(response.body).to include("followed you!")
        expect(response.body).not_to match(/commented on|reacted to/)
        expect(active_nav_link("/notifications/followers/#{organization.id}")).to be_present

        other_org = create(:organization)
        Notification.send_new_follower_notification_without_delay(other_user.follow(other_org))
        org_follow = Notification.for_organization(organization.id).find_by!(action: "Follow")
        Notification.for_organization(other_org.id).find_by!(action: "Follow")
          .update_column(:notified_at, org_follow.notified_at - 1.minute)

        [nil, org_follow.id].each do |offset|
          get "/notifications/followers", params: { org_id: [organization.id, other_org.id], offset: offset }.compact
          expect(response).to have_http_status(:ok)
          expect(controller.instance_variable_get(:@notifications).filter_map(&:organization_id)).to be_empty
        end
      end
    end

    context "when a notifications view has no matching items" do
      before { sign_in user }

      it "renders contextual empty states for personal and organization filters", :aggregate_failures do
        get "/notifications"
        expect(response.body).to include("No notifications yet")
        expect(response.body).not_to include("View all notifications")

        get "/notifications/mentions"
        expect(response.body).to include("No mentions yet", "View all notifications")
        expect(Nokogiri::HTML(response.body).at_css('[data-testid="notifications-empty-state"] a')["href"])
          .to eq("/notifications")

        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
        get "/notifications/reactions/#{organization.id}"
        expect(response.body).to include("No reaction notifications yet", "View all notifications")
        expect(Nokogiri::HTML(response.body).at_css('[data-testid="notifications-empty-state"] a')["href"])
          .to eq("/notifications/org/#{organization.id}")
      end
    end

    context "with fragment caching enabled" do
      let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

      around do |example|
        original_caching = ActionController::Base.perform_caching
        original_store = ActionController::Base.cache_store
        ActionController::Base.perform_caching = true
        ActionController::Base.cache_store = memory_store
        example.run
      ensure
        ActionController::Base.perform_caching = original_caching
        ActionController::Base.cache_store = original_store
      end

      it "scopes article preview and comment box fragment caches per viewer", :aggregate_failures do
        author = create(:user)
        super_admin = create(:user, :super_admin, :trusted)
        regular_viewer = create(:user)

        published_article = create(:article, user: author)
        commenter = create(:user)
        comment = create(:comment, user: commenter, commentable: published_article)

        create(:notification, user: regular_viewer, notifiable: published_article, action: "Published",
                              json_data: {
                                "user" => Notifications.user_data(author),
                                "article" => Notifications.article_data(published_article)
                              })
        create(:notification, user: regular_viewer, notifiable: comment, action: nil,
                              json_data: {
                                "user" => Notifications.user_data(commenter),
                                "comment" => Notifications.comment_data(comment)
                              })

        # super_admin has reacted to the article and replied to the comment, whereas regular_viewer has not.
        # Viewing /notifications?username=regular_viewer sets @user = regular_viewer so @last_user_reaction
        # and @last_user_comment are identical across both requests; only current_user differs.
        create(:reaction, user: super_admin, reactable: published_article, category: "like")
        admin_reply = create(:comment, user: super_admin, commentable: published_article, parent: comment)

        sign_in super_admin
        get "/notifications", params: { username: regular_viewer.username }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("reaction-button reacted")
        expect(response.body).to include(admin_reply.path)
        sign_out super_admin

        sign_in regular_viewer
        get "/notifications"
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("reaction-button reacted")
        expect(response.body).not_to include(admin_reply.path)
      end

      it "omits inline reply controls for non-admins and renders them directly for admins when comments are restricted",
         :aggregate_failures do
        allow(Settings::General).to receive(:limit_comment_creation_to_admins).and_return(true)

        author = create(:user)
        admin_viewer = create(:user, :admin)
        regular_viewer = create(:user)
        published_article = create(:article, user: author)
        commenter = create(:user)
        comment = create(:comment, user: commenter, commentable: published_article)

        [regular_viewer, admin_viewer].each do |recipient|
          create(:notification, user: recipient, notifiable: comment, action: nil,
                                json_data: {
                                  "user" => Notifications.user_data(commenter),
                                  "comment" => Notifications.comment_data(comment)
                                })
        end

        sign_in regular_viewer
        get "/notifications"
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("toggle-reply-form")
        expect(response.body).not_to include("comment-form-for-#{comment.id}")
        sign_out regular_viewer

        sign_in admin_viewer
        get "/notifications"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("toggle-reply-form")
        expect(response.body).to include("comment-form-for-#{comment.id}")
        expect(response.body).not_to include("js-policy-comment-create")
      end
    end
  end
end
