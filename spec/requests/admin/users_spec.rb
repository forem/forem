require "rails_helper"

RSpec.describe "/admin/member_manager/users" do
  let(:user) { create(:user) }
  let(:github_user) do
    omniauth_mock_github_payload
    create(:user, :with_identity, identities: ["github"])
  end
  let(:admin) { create(:user, :super_admin) }

  def create(name, *traits, **options)
    opts = traits.last.is_a?(Hash) ? traits.pop.merge(options) : options
    return super(:user, :without_profile, *traits, profile_image: nil, **opts) if name == :user

    if name == :article
      opts[:user] = user unless opts.key?(:user) || opts.key?(:user_id)
      opts[:with_tags] = false unless opts.key?(:tag_list) || opts.key?(:tags) || opts.key?(:with_tags)
      opts[:with_main_image] = false unless opts.key?(:with_main_image)
    end
    super(name, *traits, **opts)
  end

  before do
    sign_in(admin)
  end

  describe "GET /admin/member_manager/users" do
    it "renders the users index without per-user role queries and filters by GitHub username and role",
       :aggregate_failures do
      username = user.username
      gh_user = github_user
      scoped_role_queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        sql = payload[:sql]
        scoped_role_queries << sql if sql.match?(/FROM "roles".*"users_roles".*"users_roles"\."user_id" =/)
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get admin_users_path }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(username)
      expect(scoped_role_queries).to be_empty

      get "#{admin_users_path}?search=#{gh_user.github_username}"
      expect(response.body).to include(CGI.escapeHTML(gh_user.github_username))

      get "#{admin_users_path}?search&role=super_admin"
      expect(response.body).to include(CGI.escapeHTML(admin.name))
    end

    context "when filters are applied" do
      def filter_indicator
        Nokogiri::HTML(response.body).at_css(".js-open-filter-modal-btn .c-indicator")
      end

      it "displays a filter count badge matching the number of applied filters", :aggregate_failures do
        org = create(:organization)
        expected_counts = {
          "roles[]=Super%20Admin" => "1",
          "roles[]=Super%20Admin&roles[]=Admin" => "2",
          "statuses[]=Suspended&statuses[]=Spam" => "2",
          "roles[]=Super%20Admin&statuses[]=Suspended&organizations[]=#{org.id}" => "3",
          "joining_start=01/01/2024&joining_end=31/12/2024&date_format=DD/MM/YYYY" => "1",
          "role=super_admin" => "1"
        }

        expected_counts.each do |query, count|
          get "#{admin_users_path}?#{query}"
          expect(response.body).to include("c-indicator c-indicator--info fs-xs")
          expect(filter_indicator).to be_present, "expected a filter badge for ?#{query}"
          expect(filter_indicator&.text&.strip).to eq(count), "expected badge #{count} for ?#{query}"
        end

        get admin_users_path
        expect(filter_indicator).to be_nil
      end

      it "preloads user organizations, bounds filter modal organizations, and avoids DISTINCT/N+1 queries",
         :aggregate_failures do
        stub_const("Admin::UsersController::ORGANIZATIONS_FILTER_LIMIT", 1)
        stub_const("Admin::UsersController::USERS_PER_PAGE", 1)
        org_a = create(:organization, name: "Alpha Org")
        org_z = create(:organization, name: "Zulu Org")
        create(:organization_membership, user: user, organization: org_a)
        create(:organization_membership, user: admin, organization: org_z)

        queries = []
        subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
          next if payload[:name] == "SCHEMA"

          queries << payload[:sql]
        end

        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          get admin_users_path, params: { organizations: [org_a.id.to_s, org_z.id.to_s] }
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(org_a.name), CGI.escapeHTML(org_z.name))

        per_user_org_queries = queries.select do |sql|
          sql.include?('FROM "organizations" INNER JOIN "organization_memberships"')
        end
        expect(per_user_org_queries).to be_empty

        distinct_user_queries = queries.grep(/SELECT DISTINCT "users"|COUNT\(DISTINCT "users"\."id"\)/)
        expect(distinct_user_queries).to be_empty

        bounded_count_queries = queries.grep(/SELECT COUNT\(\*\) FROM \(SELECT 1 AS one FROM "users".*LIMIT/)
        expect(bounded_count_queries.size).to eq(1)

        user_list_queries = queries.select do |sql|
          sql.include?('FROM "users"') &&
            sql.include?('FROM "organization_memberships"') &&
            sql.include?('ORDER BY "users"."created_at" DESC')
        end
        expect(user_list_queries).not_to be_empty
        expect(user_list_queries.join(" ")).not_to include('"users".*', "encrypted_password", "secret")

        org_filter_queries = queries.select { |sql| sql.include?('ORDER BY "organizations"."name" DESC') }
        expect(org_filter_queries).to all(include('SELECT "organizations"."id", "organizations"."name"'))
      end

      it "caches earliest_join_date and top filter organizations across Member Manager index loads",
         :aggregate_failures do
        memory_store = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_store)
        create(:organization, name: "Cached Filter Org")

        get admin_users_path
        expect(response).to have_http_status(:ok)

        queries = []
        subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
          next if payload[:name] == "SCHEMA"

          queries << payload[:sql]
        end

        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          get admin_users_path
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Cached Filter Org")
        expect(queries.grep(/ORDER BY "organizations"\."name" DESC/)).to be_empty
        expect(queries.grep(/SELECT "users"\."registered_at" FROM "users" ORDER BY "users"\."id" ASC/)).to be_empty
      end

      it "resolves role IDs and drives status and role index filters from users_roles without joining roles",
         :aggregate_failures do
        regular_user = user
        spam_user = create(:user, :spam)
        queries = []
        subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          get admin_users_path, params: { statuses: ["Spam"] }
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(spam_user.username))
        expect(response.body).not_to include(CGI.escapeHTML(regular_user.username))

        users_queries = queries.select { |sql| sql.include?('FROM "users"') && sql.include?("matched_roles") }
        expect(users_queries).not_to be_empty
        expect(users_queries.join(" ")).to include('FROM "users_roles"', 'ORDER BY "users"."id" DESC')
        expect(users_queries.join(" ")).not_to include('JOIN "roles"')
        expect(users_queries.join(" ")).not_to include('SELECT DISTINCT "users"')

        queries.clear
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          get admin_users_path, params: { role: "super_admin" }
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(admin.username))
        role_users_queries = queries.select { |sql| sql.include?('FROM "users"') && sql.include?("matched_roles") }
        expect(role_users_queries).not_to be_empty
        expect(role_users_queries.join(" ")).not_to include('JOIN "roles"')
      end
    end
  end

  describe "GET /admin/member_manager/users/:id" do
    it "renders the overview tab with contact links, roles, banish button, flags, and reports", :aggregate_failures do
      user = github_user
      vomit = build(:reaction, category: "vomit", user_id: user.id, reactable_type: "Article", status: "valid")
      report = build(:feedback_message, category: "spam", affected_id: user.id, feedback_type: "spam", status: "Open")

      get admin_user_path(user.id)

      expect(response.body).to include(user.username)
      expect(response.body).to include("Banish user")
      expect(response.body).to include("Roles")
      expect(response.body).to include(vomit.reactable_type)
      expect(response.body).to include(report.feedback_type)

      doc = Nokogiri::HTML(response.body)

      # The primary email is rendered once, without leading whitespace, and is
      # not duplicated in the OAuth emails list.
      email_links = doc.css("a.c-link[href='mailto:#{user.email}']")
      expect(email_links.size).to eq(1)
      expect(email_links.first&.text&.strip).to eq(user.email)

      if user.github_username.present?
        github_link = doc.at_css("a.c-link--icon-left.inline-block[href='https://github.com/#{user.github_username}']")
        expect(github_link).to be_present
        expect(github_link.xpath("./text()[last()]").text.lstrip).to eq(user.github_username)
      end

      if user.twitter_username.present?
        twitter_link = doc.at_css("a.c-link--icon-left.inline-block[href='https://twitter.com/#{user.twitter_username}']")
        expect(twitter_link).to be_present
        expect(twitter_link.xpath("./text()[last()]").text.lstrip).to eq(user.twitter_username)
      end

      oauth_email = "github-oauth@example.com"
      omniauth_mock_github_payload
      auth = OmniAuth.config.mock_auth[:github].dup
      auth[:info][:email] = oauth_email
      user.identities.first.update!(auth_data_dump: auth)
      get admin_user_path(user)
      expect(response.body).to include(oauth_email, "GitHub email")

      get "/#{user.username}/moderate"
      expect(response).to redirect_to(admin_user_path(user.id))

      sign_out(admin)
      expect { get admin_user_path(user.id) }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "renders subforem moderator domain (without colliding tag name) and podcast admin roles", :aggregate_failures do
      tag = create(:tag)
      subforem = create(:subforem, id: tag.id)
      podcast = create(:podcast)
      user.add_role(:subforem_moderator, subforem)
      user.add_role(:podcast_admin, podcast)

      get admin_user_path(user.id)

      expect(response).to be_successful
      expect(response.body).to include(subforem.domain, "Podcast Admin")
      expect(response.body).not_to include(tag.name)
    end

    it "displays empty-state content across emails, security, flags, and reports tabs", :aggregate_failures do
      get "#{admin_user_path(user.id)}?tab=emails"
      expect(response.body).to include("Previous emails")

      get "#{admin_user_path(user.id)}?tab=security"
      expect(response.body).to include("Password access")
      expect(response.body).to include("Send password reset email")

      get "#{admin_user_path(user.id)}?tab=flags"
      expect(response.body).to include("Flags received")
      expect(response.body).to include("No flags received against")
      expect(response.body).to include("No flags received against this user&#39;s posts or comments yet.")

      get "#{admin_user_path(user.id)}?tab=reports"
      expect(response.body).to include("Reports submitted by")
      expect(response.body).to include("No comment or post has been reported yet.")
    end

    it "lists flags on the user's comment and article once, with mark-as-invalid action, in the 'Flags' tab",
       :aggregate_failures do
      article = create(:article, user: user, with_tags: false, with_main_image: false)
      comment = create(:comment, user: user, commentable: article)
      reaction = create(:reaction, category: "vomit", reactable: comment, user: admin, status: "valid")
      non_vomit_reaction = create(:reaction, category: "like", reactable: comment, user: user)
      article_vomit = create(:reaction, category: "vomit", reactable: article, user: admin, status: "valid")
      article_like = create(:reaction, category: "like", reactable: article, user: user)

      get "#{admin_user_path(user.id)}?tab=flags"

      expect(response.body).to include("Flags on posts and comments")
      expect(response.body).to include(CGI.escapeHTML("Comment on \"#{article.title}\""))
      expect(response.body).to include(comment.path)
      expect(response.body).to include(admin_reaction_path(reaction.id))
      expect(response.body).not_to include(admin_reaction_path(non_vomit_reaction.id))
      expect(response.body).to include(CGI.escapeHTML("Post \"#{article.title}\""))
      expect(response.body).to include(article.path)
      expect(response.body).to include(admin_reaction_path(article_vomit.id))
      expect(response.body).not_to include(admin_reaction_path(article_like.id))
      expect(response.body).to include("Mark as Invalid")
      # The flag dropdown script is included only once when both flag lists render
      expect(response.body.scan("flagReactionItemDropdownButton").size).to eq(1)
      # Content flags are not listed in the account flags section
      expect(response.body).to include("No flags received against this user yet.")
    end

    it "renders empty state and displays unpublished and republished posts on unpublish_alls tab",
       :aggregate_failures do
      get "#{admin_user_path(user.id)}?tab=unpublish_logs"
      expect(response).to be_successful
      expect(response.body).not_to include("Unpublished by")

      unpublished_article = create(:article, user: user, published: false, with_tags: false, with_main_image: false)
      republished_article = create(:article, user: user, published: true, with_tags: false, with_main_image: false)
      create(:audit_log, user: admin, slug: "unpublish_all_articles",
                         data: { target_article_ids: [unpublished_article.id, republished_article.id],
                                 target_user_id: user.id })

      get "#{admin_user_path(user.id)}?tab=unpublish_logs"
      expect(response.body).to include("Unpublished by")
      expect(response.body).to include(CGI.escapeHTML(unpublished_article.title))
      expect(response.body).to include(CGI.escapeHTML(republished_article.title))
      expect(response.body).to include("(was republished)")
    end

    it "does not execute queries for inactive tabs when rendering the overview tab", :aggregate_failures do
      user.id
      inactive_tab_queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        next if payload[:name] == "SCHEMA"

        sql = payload[:sql]
        if sql.match?(/FROM "(?:feedback_messages|reactions|notes|email_authorizations)"/) ||
            sql.match?(/SELECT "articles"|SELECT "comments"/)
          inactive_tab_queries << sql
        end
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_user_path(user.id)
      end

      expect(response).to have_http_status(:ok)
      expect(inactive_tab_queries).to be_empty
    end

    it "bounds and trims columns when rendering the 'Articles' and 'Comments' tabs", :aggregate_failures do
      article = create(:article, user: user, published: true, title: "Scoped Admin Post")
      comment = create(:comment, user: user, commentable: article, body_markdown: "Scoped Admin Comment")

      article_queries = []
      ActiveSupport::Notifications.subscribed(
        lambda { |*, payload|
          sql = payload[:sql]
          article_queries << sql if sql.include?('FROM "articles"') && sql.exclude?("COUNT(*)")
        },
        "sql.active_record",
      ) do
        get "#{admin_user_path(user.id)}?tab=articles"
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Scoped Admin Post")
      expect(article_queries).not_to be_empty
      expect(article_queries).to all(include("LIMIT"))
      expected_article_select =
        'SELECT "articles"."id", "articles"."title", "articles"."path", ' \
        '"articles"."published_at", "articles"."created_at"'
      expect(article_queries).to include(a_string_including(expected_article_select))
      expect(article_queries.join(" ")).not_to include('"articles".*')
      expect(article_queries.join(" ")).not_to include("body_markdown")

      comment_queries = []
      ActiveSupport::Notifications.subscribed(
        lambda { |*, payload|
          sql = payload[:sql]
          comment_queries << sql if sql.include?('FROM "comments"') && sql.exclude?("COUNT(*)")
        },
        "sql.active_record",
      ) do
        get "#{admin_user_path(user.id)}?tab=comments"
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Scoped Admin Comment")
      expect(response.body).to include(comment.path)
      expect(comment_queries).not_to be_empty
      expect(comment_queries).to all(include("LIMIT"))
      expect(comment_queries).to include(
        a_string_including(
          'SELECT "comments"."id", "comments"."user_id", "comments"."body_markdown", "comments"."created_at"',
        ),
      )
      expect(comment_queries.join(" ")).not_to include('"comments".*')
      expect(comment_queries.join(" ")).not_to include("processed_html")
    end
  end

  describe "POST /admin/member_manager/users/:id/banish" do
    it "bans user for spam" do
      allow(Moderator::BanishUserWorker).to receive(:perform_async)
      post banish_admin_user_path(user.id)
      expect(Moderator::BanishUserWorker).to have_received(:perform_async).with(admin.id, user.id)
      expect(request.flash[:success]).to include("This user is being banished in the background")
    end
  end

  describe "POST /admin/member_manager/users/:id/send_email" do
    let(:params) do
      {
        email_body: "Body",
        email_subject: "subject",
        user_id: user.id.to_s
      }
    end
    let(:mailer) { double }
    let(:message_delivery) { double }

    before do
      allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    end

    context "when interacting via a browser" do
      it "handles missing users, delivery errors, and sends an email", :aggregate_failures do
        expect { post send_email_admin_user_path(9999), params: params }.to raise_error(ActiveRecord::RecordNotFound)

        allow(NotifyMailer).to receive(:with).with(params).and_return(mailer)
        allow(mailer).to receive(:user_contact_email).and_return(message_delivery)
        allow(message_delivery).to receive(:deliver_now).and_return(false)

        assert_no_emails do
          post send_email_admin_user_path(user.id), params: params
        end

        expect(response).to redirect_to(admin_user_path)
        expect(flash[:danger]).to include("failed")

        allow(NotifyMailer).to receive(:with).and_call_original

        assert_emails(1) do
          post send_email_admin_user_path(user.id), params: params
        end

        expect(response).to redirect_to(admin_user_path)
        expect(flash[:success]).to include("sent")

        email = ActionMailer::Base.deliveries.last
        expect(email.subject).to eq(params[:email_subject])
        expect(email.text_part.body).to include(params[:email_body])
      end
    end

    context "when interacting via ajax" do
      it "handles missing users, delivery errors, and sends an email", :aggregate_failures do
        expect do
          post send_email_admin_user_path(9999), params: params, xhr: true
        end.to raise_error(ActiveRecord::RecordNotFound)

        allow(NotifyMailer).to receive(:with).with(params).and_return(mailer)
        allow(mailer).to receive(:user_contact_email).and_return(message_delivery)
        allow(message_delivery).to receive(:deliver_now).and_return(false)

        assert_no_emails do
          post send_email_admin_user_path(user.id), params: params, xhr: true
        end

        expect(response).to have_http_status(:service_unavailable)
        expect(response.parsed_body["error"]).to include("failed")

        allow(NotifyMailer).to receive(:with).and_call_original

        assert_emails(1) do
          post send_email_admin_user_path(user.id), params: params, xhr: true
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to include("sent")

        email = ActionMailer::Base.deliveries.last
        expect(email.subject).to eq(params[:email_subject])
        expect(email.text_part.body).to include(params[:email_body])
      end
    end
  end

  describe "POST /admin/member_manager/users/:id/send_email_confirmation" do
    let(:user) { create(:user) }
    let(:message_delivery) { instance_double(ActionMailer::MessageDelivery) }

    before do
      allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    end

    context "when interacting via a browser" do
      it "handles missing users, delivery errors, and successful confirmation emails", :aggregate_failures do
        expect do
          post send_email_confirmation_admin_user_path(9999)
        end.to raise_error(ActiveRecord::RecordNotFound)

        allow(User).to receive(:find).with(user.id.to_s).and_return(user)
        allow(user).to receive(:send_confirmation_instructions).and_return(false)
        post send_email_confirmation_admin_user_path(user)
        expect(response).to redirect_to(admin_user_path(user))
        expect(flash[:danger]).to include("failed")

        allow(user).to receive(:send_confirmation_instructions).and_return(true)
        post send_email_confirmation_admin_user_path(user)
        expect(response).to redirect_to(admin_user_path(user))
        expect(flash[:success]).to include("sent")
      end
    end

    context "when interacting via AJAX" do
      it "handles missing users, delivery errors, and successful confirmation emails", :aggregate_failures do
        expect do
          post send_email_confirmation_admin_user_path(9999), xhr: true
        end.to raise_error(ActiveRecord::RecordNotFound)

        allow(User).to receive(:find).with(user.id.to_s).and_return(user)
        allow(user).to receive(:send_confirmation_instructions).and_return(false)
        post send_email_confirmation_admin_user_path(user), xhr: true
        expect(response).to have_http_status(:service_unavailable)
        expect(response.parsed_body["error"]).to include("failed")

        allow(user).to receive(:send_confirmation_instructions).and_return(true)
        post send_email_confirmation_admin_user_path(user), xhr: true
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to include("sent")
      end
    end
  end

  describe "POST /admin/member_manager/users/:id/verify_email_ownership" do
    let(:mailer) { double }
    let(:message_delivery) { double }

    before do
      allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    end

    context "when interacting via a browser" do
      it "handles missing users, delivery errors, and sends a verification email", :aggregate_failures do
        expect do
          post verify_email_ownership_admin_user_path(9999)
        end.to raise_error(ActiveRecord::RecordNotFound)

        allow(VerificationMailer).to receive(:with).with(user_id: user.id.to_s).and_return(mailer)
        allow(mailer).to receive(:account_ownership_verification_email).and_return(message_delivery)
        allow(message_delivery).to receive(:deliver_now).and_return(false)

        assert_no_emails do
          post verify_email_ownership_admin_user_path(user), params: { user_id: user.id }
        end

        expect(response).to redirect_to(admin_user_path)
        expect(flash[:danger]).to include("failed")

        allow(VerificationMailer).to receive(:with).and_call_original

        assert_emails(1) do
          post verify_email_ownership_admin_user_path(user), params: { user_id: user.id }
        end

        expect(response).to redirect_to(admin_user_path)
        expect(flash[:success]).to include("sent")

        path = verify_email_authorizations_path(
          confirmation_token: user.email_authorizations.first.confirmation_token,
          username: user.username,
        )
        verification_link = app_url(path)

        email = ActionMailer::Base.deliveries.last
        expect(email.subject).to eq("Verify Your #{Settings::Community.community_name} Account Ownership")
        expect(email.text_part.body).to include(verification_link)

        sign_in(user)
        get verification_link
        expect(user.email_authorizations.last.verified_at)
          .to be_within(1.minute)
          .of Time.current
      end
    end

    context "when interacting via ajax" do
      it "handles missing users, delivery errors, and sends a verification email", :aggregate_failures do
        expect do
          post verify_email_ownership_admin_user_path(9999), xhr: true
        end.to raise_error(ActiveRecord::RecordNotFound)

        allow(VerificationMailer).to receive(:with).with(user_id: user.id.to_s).and_return(mailer)
        allow(mailer).to receive(:account_ownership_verification_email).and_return(message_delivery)
        allow(message_delivery).to receive(:deliver_now).and_return(false)

        assert_no_emails do
          post verify_email_ownership_admin_user_path(user), params: { user_id: user.id }, xhr: true
        end

        expect(response).to have_http_status(:service_unavailable)
        expect(response.parsed_body["error"]).to include("failed")

        allow(VerificationMailer).to receive(:with).and_call_original

        assert_emails(1) do
          post verify_email_ownership_admin_user_path(user), params: { user_id: user.id }, xhr: true
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to include("sent")

        path = verify_email_authorizations_path(
          confirmation_token: user.email_authorizations.first.confirmation_token,
          username: user.username,
        )
        verification_link = app_url(path)

        email = ActionMailer::Base.deliveries.last
        expect(email.subject).to eq("Verify Your #{Settings::Community.community_name} Account Ownership")
        expect(email.text_part.body).to include(verification_link)

        sign_in(user)
        get verification_link
        expect(user.email_authorizations.last.verified_at)
          .to be_within(1.minute)
          .of Time.current
      end
    end
  end

  describe "POST /admin/member_manager/users/:id/unpublish_all_articles" do
    let(:target_user) { create(:user) }
    let(:target_articles) { create_list(:article, 2, user: target_user, published: true, with_tags: false) }
    let(:other_article) { create(:article, user: admin, published: true, with_tags: false) }
    let(:target_comments) do
      [*target_articles, other_article].map do |article|
        create(:comment, user: target_user, commentable: article)
      end
    end

    it "enqueues UnpublishAllArticlesWorker and creates a corresponding note when content is passed",
       :aggregate_failures do
      allow(Moderator::UnpublishAllArticlesWorker).to receive(:perform_async)
      text = "The articles were not interesting"

      expect do
        post unpublish_all_articles_admin_user_path(target_user.id, note: { content: text })
      end.to change(Note, :count).by(1)

      expect(Moderator::UnpublishAllArticlesWorker).to have_received(:perform_async).with(
        target_user.id, admin.id, "moderator"
      )
      note = target_user.notes.last
      expect(note.content).to eq(text)
      expect(note.reason).to eq("unpublish_all_articles")
      expect(note.author_id).to eq(admin.id)
    end

    it "unpublishes user's comments and posts and creates an audit log record", :aggregate_failures do
      Audit::Subscribe.listen :moderator

      expect(target_articles.map(&:published?)).to contain_exactly(true, true)
      expect(target_comments.map(&:deleted)).to contain_exactly(false, false, false)
      create(:article, user: target_user, published: false, with_tags: false)
      create(:comment, user: target_user, commentable: target_articles.first, deleted: true)

      expect do
        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker) do
          post unpublish_all_articles_admin_user_path(target_user.id)
        end
      end.to change(AuditLog, :count).by(1)

      expect(target_articles.map { |a| a.reload.published? }).to contain_exactly(false, false)
      expect(target_comments.map { |c| c.reload.deleted? }).to contain_exactly(true, true, true)

      log = AuditLog.last
      expect(log.category).to eq(AuditLog::MODERATOR_AUDIT_LOG_CATEGORY)
      expect(log.data["action"]).to eq("unpublish_all_articles")
      expect(log.user_id).to eq(admin.id)
      expect(log.data["target_article_ids"]).to match_array(target_articles.map(&:id))
      expect(log.data["target_comment_ids"]).to match_array(target_comments.map(&:id))
    ensure
      Audit::Subscribe.forget :moderator
    end
  end

  describe "PATCH /admin/member_manager/users/:id/update_email" do
    # update_columns bypasses the Trackable after_commit, so the controller
    # must emit explicitly or Core never learns the new address.
    it "handles missing users, updates email bypassing reconfirmation with an audit note, and emits user_updated",
       :aggregate_failures do
      expect do
        patch update_email_admin_user_path(9999), params: { user: { email: "new@example.com" } }
      end.to raise_error(ActiveRecord::RecordNotFound)

      old_email = user.email
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
      Settings::General.customerio_cdp_enabled = true
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user])

      expect do
        with_trackable_events do
          patch update_email_admin_user_path(user), params: { user: { email: "updated@example.com" } }
        end
      end.to change(Note, :count).by(1)

      expect(response).to redirect_to(admin_user_path(user))
      expect(flash[:success]).to be_present

      user.reload
      expect(user.email).to eq("updated@example.com")
      expect(user.unconfirmed_email).to be_nil

      note = user.notes.last
      expect(note.reason).to eq("Update Email")
      expect(note.content).to include(old_email, "updated@example.com")
      expect(note.author_id).to eq(admin.id)
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", [user.id], hash_including("email" => "updated@example.com"), anything)
    ensure
      FeatureFlag.remove(:dev_core_user_sync)
    end
  end

  describe "DELETE /admin/member_manager/users/:id/remove_identity" do
    let(:provider) { Authentication::Providers.available.first }
    let(:user) do
      omniauth_mock_providers_payload
      create(:user, :with_identity)
    end

    before do
      omniauth_mock_providers_payload
      allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
    end

    it "removes identities, clears social usernames, and deletes GitHub repos only for GitHub", :aggregate_failures do
      repo = create(:github_repo, user: user)

      twitter_identity = user.identities.twitter.first
      expect do
        delete remove_identity_admin_user_path(user.id), params: { user: { identity_id: twitter_identity.id } }
      end.not_to change(user.github_repos, :count)
      expect { twitter_identity.reload }.to raise_error(ActiveRecord::RecordNotFound)
      expect(user.reload.twitter_username).to be_nil

      github_identity = user.identities.github.first
      expect do
        delete remove_identity_admin_user_path(user.id), params: { user: { identity_id: github_identity.id } }
      end.to change(user.github_repos, :count).by(-1)
      expect { github_identity.reload }.to raise_error(ActiveRecord::RecordNotFound)
      expect(user.reload.github_username).to be_nil
      expect(GithubRepo.exists?(id: repo.id)).to be(false)
      expect(flash[:success]).to include("GitHub")

      mlh_identity = user.identities.mlh.first || create(:identity, user: user, provider: "mlh", uid: "mlh-remove-uid")
      delete remove_identity_admin_user_path(user.id), params: { user: { identity_id: mlh_identity.id } }
      expect(Identity.exists?(mlh_identity.id)).to be(false)
      expect(flash[:success]).to include("MLH")

      other_user = create(:user)
      other_identity = create(:identity, user: other_user, provider: "google_oauth2", uid: "other-google-uid")
      expect do
        delete remove_identity_admin_user_path(user.id), params: { user: { identity_id: other_identity.id } }
      end.to raise_error(ActiveRecord::RecordNotFound)
      expect(Identity.exists?(other_identity.id)).to be(true)
    end
  end

  describe "POST /admin/member_manager/users/:id/confirm_email" do
    let(:unconfirmed_user) { create(:user, confirmed_at: nil) }

    context "when interacting via a browser" do
      it "handles missing users, confirms unconfirmed users with an audit note, and handles already confirmed users",
         :aggregate_failures do
        expect do
          post confirm_email_admin_user_path(9999)
        end.to raise_error(ActiveRecord::RecordNotFound)

        expect(unconfirmed_user.confirmed?).to be(false)

        expect do
          post confirm_email_admin_user_path(unconfirmed_user)
        end.to change(Note, :count).by(1)

        expect(unconfirmed_user.reload.confirmed?).to be(true)
        expect(response).to redirect_to(admin_user_path(unconfirmed_user))
        expect(flash[:success]).to be_present

        note = unconfirmed_user.notes.last
        expect(note.reason).to eq("email_confirmed")
        expect(note.content).to include("manually confirmed by #{admin.username}")
        expect(note.author_id).to eq(admin.id)

        post confirm_email_admin_user_path(unconfirmed_user)
        expect(response).to redirect_to(admin_user_path(unconfirmed_user))
      end
    end

    context "when interacting via AJAX" do
      it "handles missing users and confirms unconfirmed users with an audit note via AJAX", :aggregate_failures do
        expect do
          post confirm_email_admin_user_path(9999), xhr: true
        end.to raise_error(ActiveRecord::RecordNotFound)

        expect(unconfirmed_user.confirmed?).to be(false)

        expect do
          post confirm_email_admin_user_path(unconfirmed_user), xhr: true
        end.to change(Note, :count).by(1)

        expect(unconfirmed_user.reload.confirmed?).to be(true)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to be_present

        note = unconfirmed_user.notes.last
        expect(note.reason).to eq("email_confirmed")
        expect(note.content).to include("manually confirmed by #{admin.username}")
      end
    end
  end

  describe "POST /admin/member_manager/users/:id/confirm_pending_email" do
    let(:user_with_pending_email) do
      u = create(:user, confirmed_at: Time.current)
      u.update_columns(unconfirmed_email: "newemail@example.com")
      u
    end

    context "when interacting via a browser or AJAX" do
      it "handles missing users, confirms pending email with audit note and sync, and fails when none is pending",
         :aggregate_failures do
        expect do
          post confirm_pending_email_admin_user_path(9999)
        end.to raise_error(ActiveRecord::RecordNotFound)

        old_email = user_with_pending_email.email
        allow(Trackable::Registry).to receive(:active_names).and_return([:any])
        allow(Trackable::DispatchWorker).to receive(:perform_async)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user_with_pending_email])

        expect do
          with_trackable_events do
            post confirm_pending_email_admin_user_path(user_with_pending_email)
          end
        end.to change(Note, :count).by(1)

        user_with_pending_email.reload
        expect(user_with_pending_email.email).to eq("newemail@example.com")
        expect(user_with_pending_email.unconfirmed_email).to be_nil
        expect(user_with_pending_email.confirmed_at).to be_present
        expect(response).to redirect_to(admin_user_path(user_with_pending_email))
        expect(flash[:success]).to be_present

        note = user_with_pending_email.notes.last
        expect(note.reason).to eq("pending_email_confirmed")
        expect(note.content).to include(old_email)
        expect(note.content).to include("newemail@example.com")
        expect(note.author_id).to eq(admin.id)

        # update_columns bypasses the Trackable after_commit, so the controller
        # must emit explicitly or Core never learns the swapped address.
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_updated", [user_with_pending_email.id],
                hash_including("email" => "newemail@example.com"), anything)

        post confirm_pending_email_admin_user_path(user_with_pending_email)
        expect(flash[:danger]).to be_present

        user_with_pending_email.update_columns(unconfirmed_email: "ajaxemail@example.com")
        post confirm_pending_email_admin_user_path(user_with_pending_email), xhr: true
        user_with_pending_email.reload
        expect(user_with_pending_email.email).to eq("ajaxemail@example.com")
        expect(user_with_pending_email.unconfirmed_email).to be_nil
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to be_present
      ensure
        FeatureFlag.remove(:dev_core_user_sync)
      end
    end

    it "does not apply an address cleared after the row was loaded", :aggregate_failures do
      original_email = user_with_pending_email.email

      allow(User).to receive(:find).and_wrap_original do |method, *args|
        record = method.call(*args)
        next record unless record.id == user_with_pending_email.id

        allow(record).to receive(:lock!).and_wrap_original do |lock, *lock_args|
          lock.call(*lock_args)
          record.update_columns(unconfirmed_email: nil, confirmation_token: nil)
          record.reload
        end
        record
      end

      post confirm_pending_email_admin_user_path(user_with_pending_email)

      expect(user_with_pending_email.reload.email).to eq(original_email)
      expect(user_with_pending_email.unconfirmed_email).to be_nil
      expect(flash[:danger]).to be_present
    end
  end

  describe "POST /admin/member_manager/users/:id/cancel_pending_email" do
    before { Audit::Subscribe.listen(:moderator) }
    after { Audit::Subscribe.forget(:moderator) }

    let(:user_with_pending_email) do
      u = create(:user, confirmed_at: Time.current)
      u.update_columns(
        unconfirmed_email: "newemail@example.com",
        confirmation_token: "pending-token",
        confirmation_sent_at: Time.current,
      )
      u
    end

    it "cancels the pending change, keeps the current email, and invalidates the link", :aggregate_failures do
      original_email = user_with_pending_email.email

      expect do
        post cancel_pending_email_admin_user_path(9999)
      end.to raise_error(ActiveRecord::RecordNotFound)

      expect do
        post cancel_pending_email_admin_user_path(user_with_pending_email)
      end.to change(Note, :count).by(1)

      user_with_pending_email.reload
      expect(user_with_pending_email.email).to eq(original_email)
      expect(user_with_pending_email.unconfirmed_email).to be_nil
      expect(user_with_pending_email.confirmation_token).to be_nil
      expect(user_with_pending_email.confirmed_at).to be_present
      expect(response).to redirect_to(admin_user_path(user_with_pending_email))
      expect(flash[:success]).to be_present

      note = user_with_pending_email.notes.last
      expect(note.reason).to eq("pending_email_cancelled")
      expect(note.content).to include("newemail@example.com")
      expect(note.content).to include(original_email)
      expect(note.author_id).to eq(admin.id)

      log = AuditLog.last
      expect(log.user_id).to eq(admin.id)
      expect(log.data).to include(
        "action" => "cancel_pending_email",
        "target_user_id" => user_with_pending_email.id,
        "cancelled_email" => "newemail@example.com",
      )

      expect(User.confirm_by_token("pending-token").errors[:confirmation_token]).to be_present
      expect(user_with_pending_email.reload.email).to eq(original_email)

      post cancel_pending_email_admin_user_path(user_with_pending_email)
      expect(flash[:danger]).to be_present
    end

    it "cancels via AJAX" do
      post cancel_pending_email_admin_user_path(user_with_pending_email), xhr: true

      user_with_pending_email.reload
      expect(user_with_pending_email.email).not_to eq("newemail@example.com")
      expect(user_with_pending_email.unconfirmed_email).to be_nil
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["result"]).to be_present
    end
  end

  describe "PATCH admin/users/:id/unlock_access" do
    it "unlocks a locked user account" do
      user.lock_access!
      expect do
        patch unlock_access_admin_user_path(user)
      end.to change { user.reload.access_locked? }.from(true).to(false)
    end
  end

  describe "POST /admin/member_manager/users/:id/export_data" do
    it "renders an unchecked include-images checkbox and enqueues ExportContentWorker with or without images",
       :aggregate_failures do
      get admin_user_path(user)

      expect(response).to have_http_status(:ok)
      checkbox = Nokogiri::HTML(response.body).at_css('input#admin_export_include_images[type="checkbox"]')
      expect(checkbox).to be_present
      expect(checkbox["name"]).to eq("include_images")
      expect(checkbox["checked"]).to be_nil

      allow(ExportContentWorker).to receive(:perform_async)

      post export_data_admin_user_path(user), params: { send_to_admin: "true" }
      expect(response).to redirect_to admin_user_path(user)
      expect(ExportContentWorker).to have_received(:perform_async).with(user.id, ForemInstance.contact_email)

      post export_data_admin_user_path(user), params: { send_to_admin: "false", include_images: "1" }
      expect(response).to redirect_to admin_user_path(user)
      expect(ExportContentWorker).to have_received(:perform_async).with(user.id, user.email, true)
    end
  end

  describe "PATCH /admin/member_manager/users/:id/update_profile" do
    let(:upload) { fixture_file_upload("800x600.png", "image/png") }

    before { user.update!(profile_image: upload) }

    it "preserves images when unchanged, forbids admin uploads, and allows admin image removal",
       :aggregate_failures do
      expect do
        patch update_profile_admin_user_path(user), params: {
          user: { profile_image: "", remove_profile_image: "0" }
        }
      end.not_to change { user.reload[:profile_image] }

      sign_in create(:user, :admin)
      previous_image = user[:profile_image]

      get admin_user_path(user)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('name="user[profile_image]"')
      expect(response.body).to include('name="user[remove_profile_image]"')

      patch update_profile_admin_user_path(user), params: { user: { name: "Updated Name" } }
      expect(user.reload.name).to eq("Updated Name")
      expect(user[:profile_image]).to eq(previous_image)

      replacement = fixture_file_upload("podcast.png", "image/png")
      expect do
        patch update_profile_admin_user_path(user), params: { user: { profile_image: replacement } }
      end.to raise_error(Pundit::NotAuthorizedError)
      expect(user.reload[:profile_image]).to eq(previous_image)

      patch update_profile_admin_user_path(user), params: { user: { remove_profile_image: "1" } }
      expect(user.reload[:profile_image]).to be_blank
    end
  end

  describe "audit log creation" do
    before { Audit::Subscribe.listen :moderator }

    after { Audit::Subscribe.forget :moderator }

    def expect_moderator_log(action, **expected_data)
      log = AuditLog.last
      expect(log.category).to eq(AuditLog::MODERATOR_AUDIT_LOG_CATEGORY)
      expect(log.user_id).to eq(admin.id)
      expect(log.data).to include("action" => action, "target_user_id" => user.id, **expected_data.stringify_keys)
    end

    it "audits image replacement and reset for a super admin and ignores rejected uploads", :aggregate_failures do
      user.update!(profile_image: fixture_file_upload("800x600.png", "image/png"))
      previous_image = user[:profile_image]

      patch update_profile_admin_user_path(user), params: {
        user: { profile_image: fixture_file_upload("podcast.png", "image/png") }
      }

      expect(response).to redirect_to(admin_user_path(user))
      current_image = user.reload[:profile_image]
      expect(current_image).to be_present
      expect(current_image).not_to eq(previous_image)
      changes = "profile_image: '#{previous_image}' -> '#{current_image}'"
      expect_moderator_log("update_profile", changes: include(changes))
      expect(user.notes.last.content).to include(changes)

      expect do
        patch update_profile_admin_user_path(user), params: {
          user: { profile_image: fixture_file_upload("article_published.txt", "text/plain") }
        }
      end.not_to change(AuditLog, :count)

      patch update_profile_admin_user_path(user), params: { user: { remove_profile_image: "1" } }

      expect(response).to redirect_to(admin_user_path(user))
      expect(user.reload[:profile_image]).to be_blank
      changes = "profile_image: '#{current_image}' -> (blank)"
      expect_moderator_log("update_profile", changes: include(changes))
      expect(user.notes.last.content).to include(changes)
    end

    it "creates audit log records for email, profile, reputation, and max_score actions", :aggregate_failures do
      expect do
        patch update_email_admin_user_path(user), params: { user: { email: "audit@example.com" } }
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("update_email", new_email: "audit@example.com")

      expect do
        patch update_profile_admin_user_path(user), params: { user: { name: "New Name" } }
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("update_profile", changes: be_present)

      user.update_columns(unconfirmed_email: "pending@example.com")
      expect do
        post confirm_pending_email_admin_user_path(user)
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("confirm_pending_email", new_email: "pending@example.com")

      expect do
        patch reputation_modifier_admin_user_path(user), params: { user: { reputation_modifier: 2.0 } }
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("reputation_modifier")

      expect do
        patch max_score_admin_user_path(user), params: { user: { max_score: 50 } }
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("max_score")

      user.update_columns(confirmed_at: nil)
      expect do
        post confirm_email_admin_user_path(user)
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("confirm_email")

      omniauth_mock_github_payload
      identity = create(:identity, user: user, provider: "github", uid: "audit-gh-uid")
      expect do
        delete remove_identity_admin_user_path(user.id), params: { user: { identity_id: identity.id } }
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("remove_identity", provider: identity.provider)

      expect do
        patch update_password_admin_user_path(user.id), params: {
          user: { password: "new-password-123", password_confirmation: "new-password-123" }
        }
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("update_password")
      expect(AuditLog.last.data.to_s).not_to include("new-password-123")

      expect do
        post send_password_reset_admin_user_path(user.id)
      end.to change(AuditLog, :count).by(1)
      expect_moderator_log("send_password_reset")
    end
  end

  describe "GET /admin/member_manager/users/:id?tab=audit_log" do
    it "displays the empty state and filters audit logs by default (by_user), filter=by_user, and filter=on_user",
       :aggregate_failures do
      get "#{admin_user_path(user.id)}?tab=audit_log"
      expect(response).to be_successful
      expect(response.body).to include("Audit Log")
      expect(response.body).to include("No audit log entries found")

      create(:audit_log, user: user, category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY,
                         slug: "test_actor_action", data: { "action" => "test_actor_action" })
      create(:audit_log, user: admin, category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY,
                         slug: "user_status",
                         data: { "action" => "user_status", "target_user_id" => user.id })

      get "#{admin_user_path(user.id)}?tab=audit_log"
      expect(response.body).to include("Test actor action")
      expect(response.body).not_to include("User status")

      get "#{admin_user_path(user.id)}?tab=audit_log&filter=by_user"
      expect(response.body).to include("Test actor action")
      expect(response.body).not_to include("User status")

      get "#{admin_user_path(user.id)}?tab=audit_log&filter=on_user"
      expect(response.body).to include("User status")
      expect(response.body).not_to include("Test actor action")
    end

    it "paginates audit logs" do
      stub_const("Admin::UsersController::TAB_PER_PAGE", 1)
      now = Time.current
      AuditLog.insert_all(
        Array.new(2) do
          { user_id: user.id, category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY,
            slug: "test", data: { "action" => "test" }, created_at: now, updated_at: now }
        end,
      )
      get "#{admin_user_path(user.id)}?tab=audit_log"
      expect(response.body).to include("Next")
    end
  end

  describe "GET /admin/member_manager/users/:id?tab=identities" do
    it "displays the identities tab with user's identities and an empty message when none exist",
       :aggregate_failures do
      user = github_user
      identity = user.identities.first
      get "#{admin_user_path(user.id)}?tab=identities"
      expect(response).to be_successful
      expect(response.body).to include("Connected Auth Identities")
      expect(response.body).to include(identity.uid)
      expect(response.body).to include("GitHub")

      user.identities.destroy_all
      get "#{admin_user_path(user.id)}?tab=identities"
      expect(response).to be_successful
      expect(response.body).to include("No auth identities associated with this user.")
    end
  end

  describe "GET /admin/member_manager/users/:id activity tabs" do
    it "displays empty and populated states for badges, reactions, agent sessions, collections, follows, and blocks",
       :aggregate_failures do
      get "#{admin_user_path(user.id)}?tab=badges"
      expect(response).to be_successful
      expect(response.body).to include("No badges earned or awarded yet.")

      badge = create(:badge, title: "Super Contributor", description: "Awarded for amazing work")
      create(:badge_achievement, user: user, badge: badge, rewarder: admin)
      get "#{admin_user_path(user.id)}?tab=badges"
      expect(response).to be_successful
      expect(response.body).to include("Badges &amp; Achievements")
      expect(response.body).to include("Super Contributor")
      expect(response.body).to include("Awarded for amazing work")
      expect(response.body).to include(CGI.escapeHTML(admin.name))

      get "#{admin_user_path(user.id)}?tab=reactions"
      expect(response).to be_successful
      expect(response.body).to include("No reactions found for this user.")

      article = create(:article, title: "Fascinating Post", with_tags: false)
      create(:reaction, user: user, reactable: article, category: "like", status: "valid")
      get "#{admin_user_path(user.id)}?tab=reactions"
      expect(response).to be_successful
      expect(response.body).to include("User Reactions")
      expect(response.body).to include("Like")
      expect(response.body).to include("Fascinating Post")

      get "#{admin_user_path(user.id)}?tab=agent_sessions"
      expect(response).to be_successful
      expect(response.body).to include("No agent sessions found for this user.")

      create(:agent_session, user: user, title: "Refactoring Auth Module", tool_name: "claude_code", published: true)
      get "#{admin_user_path(user.id)}?tab=agent_sessions"
      expect(response).to be_successful
      expect(response.body).to include("Agent Sessions")
      expect(response.body).to include("Refactoring Auth Module")
      expect(response.body).to include("Claude Code")
      expect(response.body).to include("Published")

      get "#{admin_user_path(user.id)}?tab=collections"
      expect(response).to be_successful
      expect(response.body).to include("No series or collections found for this user.")

      create(:collection, user: user, title: "Complete Rails Guide", description: "All parts of the guide")
      get "#{admin_user_path(user.id)}?tab=collections"
      expect(response).to be_successful
      expect(response.body).to include("Series &amp; Collections")
      expect(response.body).to include("Complete Rails Guide")
      expect(response.body).to include("All parts of the guide")

      other_user = create(:user, name: "Followed Friend")
      get "#{admin_user_path(user.id)}?tab=follows"
      expect(response).to be_successful
      expect(response.body).to include("No follows found.")

      create(:follow, follower: other_user, followable: user)
      get "#{admin_user_path(user.id)}?tab=follows"
      expect(response).to be_successful
      expect(response.body).to include("Follows &amp; Followers")
      expect(response.body).to include("Followed Friend")

      create(:follow, follower: user, followable: other_user)
      get "#{admin_user_path(user.id)}?tab=follows&filter=following"
      expect(response).to be_successful
      expect(response.body).to include("Followed Friend")

      blocked_user = create(:user, name: "Blocked Spammer")
      get "#{admin_user_path(user.id)}?tab=blocks"
      expect(response).to be_successful
      expect(response.body).to include("No user blocks found.")

      UserBlock.create!(blocker: user, blocked: blocked_user, config: "default")
      get "#{admin_user_path(user.id)}?tab=blocks"
      expect(response).to be_successful
      expect(response.body).to include("User Blocks")
      expect(response.body).to include("Blocked Spammer")

      get "#{admin_user_path(blocked_user.id)}?tab=blocks&filter=blocked_by"
      expect(response).to be_successful
      expect(response.body).to include(CGI.escapeHTML(user.name))
    end
  end

  describe "Admin::UsersController#show query bounds and tab scoping" do
    let(:capture_sql) do
      lambda do |&block|
        queries = []
        subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
          next if payload[:name] == "SCHEMA"

          queries << payload[:sql]
        end
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record", &block)
        queries
      end
    end

    it "bounds and memoizes admin delete activity limit checks on show", :aggregate_failures do
      # A non-super admin evaluates the activity limit in both admin_delete? and the delete form.
      user.id
      sign_in create(:user, :admin)
      queries = capture_sql.call { get admin_user_path(user.id) }

      expect(response).to be_successful
      article_count_queries = queries.select { |sql| sql.include?('FROM "articles"') && sql.include?("COUNT(*)") }
      comment_count_queries = queries.select { |sql| sql.include?('FROM "comments"') && sql.include?("COUNT(*)") }
      expect(article_count_queries.size).to eq(1)
      expect(article_count_queries.first).to include("LIMIT")
      expect(comment_count_queries.size).to eq(1)
      expect(comment_count_queries.first).to include("LIMIT")
    end

    it "counts valid flags beyond the displayed flag rows on the flags tab", :aggregate_failures do
      stub_const("Admin::UsersController::TAB_RECORDS_LIMIT", 1)
      create(:reaction, category: "vomit", reactable: user, user: admin, status: "valid",
                        created_at: 2.days.ago)
      create(:reaction, category: "vomit", reactable: user, user: create(:user, :admin), status: "invalid")

      get "#{admin_user_path(user.id)}?tab=flags"

      expect(response).to be_successful
      flag_card = Nokogiri::HTML(response.body).css("span[title]")
        .detect { |node| node["title"] == I18n.t("views.moderations.actions.vomit") }
      expect(flag_card&.at_css(".fs-s")&.text&.strip).to eq("1")
    end

    it "loads content flags via indexed joins with trimmed preloads and no comment N+1s on the flags tab",
       :aggregate_failures do
      flagged_article = create(:article, user: user, title: "Flagged Post", with_tags: false, with_main_image: false)
      target_a = create(:article, title: "Target Post A", with_tags: false, with_main_image: false)
      target_b = create(:article, title: "Target Post B", with_tags: false, with_main_image: false)
      comment_a = create(:comment, user: user, commentable: target_a)
      comment_b = create(:comment, user: user, commentable: target_b)

      create(:reaction, category: "vomit", reactable: flagged_article, user: admin, status: "valid",
                        created_at: 2.hours.ago)
      create(:reaction, category: "vomit", reactable: comment_a, user: admin, status: "valid",
                        created_at: 1.hour.ago)
      create(:reaction, category: "vomit", reactable: comment_b, user: admin, status: "valid",
                        created_at: 3.hours.ago)
      create(:reaction, category: "vomit", reactable: user, user: admin, status: "valid")

      queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=flags" }

      expect(response).to be_successful
      expect(response.body).to include("Flagged Post", "Target Post A", "Target Post B")
      expect(response.body.index("Target Post A")).to be < response.body.index("Flagged Post")
      expect(response.body.index("Flagged Post")).to be < response.body.index("Target Post B")

      reaction_queries = queries.select { |sql| sql.include?('FROM "reactions"') }
      expect(reaction_queries).to all(satisfy { |sql| sql.exclude?("category ||") })
      expect(reaction_queries.select { |sql| sql.include?("COUNT(*)") }).to be_empty

      article_selects = queries.select { |sql| sql.include?('FROM "articles"') && sql.exclude?("COUNT(*)") }
      expect(article_selects.size).to eq(2)
      expect(article_selects).to all(satisfy { |sql| sql.exclude?('"articles".*') })

      comment_selects = queries.select { |sql| sql.include?('FROM "comments"') && sql.exclude?("COUNT(*)") }
      expect(comment_selects.size).to eq(1)
      expect(comment_selects.first).not_to include('"comments".*')
    end

    it "loads published articles in one published_at-ordered query on the articles tab", :aggregate_failures do
      published_article = create(:article, user: user, title: "Published Post", published: true, with_tags: false)
      draft_article = create(:article, user: user, title: "Draft Post", published: false, with_tags: false)

      queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=articles" }

      expect(response).to be_successful
      expect(response.body).to include(published_article.title)
      expect(response.body).not_to include(draft_article.title)
      article_selects = queries.select { |sql| sql.include?('FROM "articles"') && sql.include?("ORDER BY") }
      expect(article_selects.size).to eq(1)
      expect(article_selects.first).to include('"articles"."published_at" DESC')
    end

    it "loads recent email messages in one column-trimmed query without COUNT(*) on the emails tab",
       :aggregate_failures do
      email = create(:email_message, user: user, subject: "Welcome Email", sent_at: 1.day.ago)

      queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=emails" }

      expect(response).to be_successful
      expect(response.body).to include(email.subject)
      email_queries = queries.select { |sql| sql.include?('FROM "ahoy_messages"') }
      expect(email_queries.size).to eq(1)
      expect(email_queries.first).not_to include("COUNT(*)")
      expect(email_queries.first).not_to include('"ahoy_messages".*')
    end

    it "skips exact COUNT(*) queries on single-page and lookahead-paginated reactions tabs", :aggregate_failures do
      oldest_article = create(:article, title: "Oldest Bounded Reaction")
      create(:reaction, user: user, reactable: oldest_article, category: "like", status: "valid",
                        created_at: 3.hours.ago)

      queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=reactions" }
      expect(response).to be_successful
      expect(response.body).to include("Oldest Bounded Reaction")
      expect(queries.select { |sql| sql.include?('FROM "reactions"') && sql.include?("COUNT(*)") }).to be_empty

      stub_const("Admin::UsersController::TAB_PER_PAGE", 2)
      stub_const("Admin::UsersController::MAX_TAB_PAGINATED_RECORDS", 4)
      base_time = 2.hours.ago
      rows = Array.new(4) do |i|
        {
          user_id: user.id, reactable_id: oldest_article.id + i + 1, reactable_type: "Article",
          category: "like", status: "valid", created_at: base_time + i.seconds, updated_at: base_time + i.seconds
        }
      end
      Reaction.insert_all!(rows)

      queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=reactions&page=2" }
      expect(response).to be_successful
      expect(response.body).to include("page=3")
      expect(queries.select { |sql| sql.include?('FROM "reactions"') && sql.include?("COUNT(*)") }).to be_empty

      get "#{admin_user_path(user.id)}?tab=reactions&page=3"
      expect(response).to be_successful
      expect(response.body).to include("Oldest Bounded Reaction")
      expect(response.body).not_to include("page=4")
    end

    it "preloads current_user roles once and eliminates overview N+1s, banishable COUNT(*), and trusted cache reads",
       :aggregate_failures do
      sign_in(User.find(create(:user, :admin).id))
      old_user = create(:user, created_at: 200.days.ago)
      article = create(:article, user: old_user)
      create(:comment, user: old_user, commentable: article, created_at: 150.days.ago)
      tag_a, tag_b = create_list(:tag, 2)
      subforem = create(:subforem)
      [tag_a, tag_b].each { |tag| old_user.add_role(:tag_moderator, tag) }
      old_user.add_role(:subforem_moderator, subforem)
      %w[Alpha Beta].each do |label|
        create(:organization_membership, user: old_user, organization: create(:organization, name: "Org #{label}"))
      end

      allow(Rails.cache).to receive(:fetch).and_call_original
      queries = capture_sql.call { get admin_user_path(old_user.id) }

      expect(response).to be_successful
      expect(response.body).to include("##{tag_a.name}", "##{tag_b.name}", subforem.domain, "Org Alpha", "Org Beta")
      expect(Rails.cache).not_to have_received(:fetch).with("user-#{old_user.id}/has_trusted_role", anything)

      role_join_queries = queries.select { |sql| sql.include?('FROM "roles"') && sql.include?('"users_roles"') }
      expect(role_join_queries.size).to eq(1)
      expect(role_join_queries.first).not_to include("COUNT(*)")
      expect(queries.count { |sql| sql.include?('FROM "tags"') }).to eq(1)
      expect(queries.count { |sql| sql.include?('FROM "users"') && sql.exclude?('"remember_token"') }).to eq(1)

      banishable_queries = queries.select { |sql| sql.include?('FROM "comments"') && sql.include?("created_at <") }
      expect(banishable_queries.size).to eq(1)
      expect(banishable_queries.first).to include("SELECT 1 AS one", "LIMIT")
      expect(banishable_queries.first).not_to include("COUNT(*)")
    end

    it "avoids per-row N+1s on comments, identities, collections, and reactions tabs", :aggregate_failures do
      user_sql = ->(qs) { qs.select { |sql| sql.include?('FROM "users"') && sql.exclude?('"remember_token"') } }
      user_with_identity = github_user
      article = create(:article, user: user_with_identity, title: "Linked Post")
      comment_a, comment_b = create_list(:comment, 2, user: user_with_identity, commentable: article)

      comment_queries = capture_sql.call { get "#{admin_user_path(user_with_identity.id)}?tab=comments" }
      expect(response).to be_successful
      expect(response.body).to include(comment_a.path, comment_b.path)
      expect(user_sql.call(comment_queries).size).to eq(1)

      identity_queries = capture_sql.call { get "#{admin_user_path(user_with_identity.id)}?tab=identities" }
      expect(response).to be_successful
      expect(identity_queries.count { |sql| sql.include?('FROM "identities"') }).to eq(1)

      series_with_posts = create(:collection, user: user_with_identity, title: "Two Post Series")
      empty_series = create(:collection, user: user_with_identity, title: "Empty Series")
      create_list(:article, 2, user: user_with_identity, collection: series_with_posts)

      collection_queries = capture_sql.call { get "#{admin_user_path(user_with_identity.id)}?tab=collections" }
      expect(response).to be_successful
      expect(response.body).to include(series_with_posts.path, empty_series.path)
      expect(user_sql.call(collection_queries).size).to eq(1)
      counts = collection_queries.select { |sql| sql.include?('FROM "articles"') && sql.include?('"collection_id"') }
      expect(counts.size).to eq(1)
      expect(counts.first).to include("GROUP BY")

      author_a = create(:user, name: "Commenter One")
      author_b = create(:user, name: "Commenter Two")
      comment_one = create(:comment, user: author_a, commentable: article, body_markdown: "Nice writeup")
      comment_two = create(:comment, user: author_b, commentable: article, body_markdown: "Helpful tips")
      [article, comment_one, comment_two].each do |reactable|
        create(:reaction, user: user_with_identity, reactable: reactable, category: "like", status: "valid")
      end
      user_with_identity.add_role(:trusted)
      create(:reaction, user: user_with_identity, reactable: author_a, category: "vomit", status: "valid")

      reaction_queries = capture_sql.call { get "#{admin_user_path(user_with_identity.id)}?tab=reactions" }
      expect(response).to be_successful
      expect(response.body).to include("Linked Post", comment_one.path, comment_two.path, "Commenter One")

      article_selects = reaction_queries.select { |sql| sql.include?('FROM "articles"') && sql.exclude?("COUNT(*)") }
      expect(article_selects).not_to be_empty
      expect(article_selects).to all(satisfy { |sql| sql.exclude?('"articles".*') })
      reaction_user_queries = user_sql.call(reaction_queries)
      expect(reaction_user_queries.count { |sql| sql.include?('SELECT "users".*') }).to eq(1)
      expect(reaction_user_queries.count { |sql| sql.exclude?('"users".*') }).to eq(2)
    end

    it "reloads current_user roles before authorizing full_delete", :aggregate_failures do
      actor = create(:user, :admin)
      actor.add_role(:super_admin)
      actor.roles.load
      sign_in(actor)
      User.find(actor.id).remove_role(:super_admin)

      expect { post full_delete_admin_user_path(admin.id) }.to raise_error(Pundit::NotAuthorizedError)
      expect(Users::DeleteWorker.jobs).to be_empty
    end

    it "uses index-aligned follower UNION pagination and trims user preloads on follows and blocks tabs",
       :aggregate_failures do
      stub_const("Admin::UsersController::TAB_PER_PAGE", 2)
      user_sql = ->(qs) { qs.select { |sql| sql.include?('FROM "users"') && sql.exclude?('"remember_token"') } }
      follower_old = create(:user, name: "Follower Oldest")
      follower_mid = create(:user, name: "Follower Blocked Mid")
      follower_new = create(:user, name: "Follower Newest")
      create(:follow, follower: follower_old, followable: user, created_at: 3.hours.ago)
      create(:follow, follower: follower_mid, followable: user, blocked: true, created_at: 2.hours.ago)
      create(:follow, follower: follower_new, followable: user, created_at: 1.hour.ago)
      create(:follow, follower: user, followable: follower_new, created_at: 1.hour.ago)
      UserBlock.create!(blocker: user, blocked: follower_old, config: "default")
      UserBlock.create!(blocker: follower_mid, blocked: user, config: "default")

      followers_queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=follows" }
      expect(response).to be_successful
      expect(response.body).to include("Follower Newest", "Follower Blocked Mid", "page=2")
      expect(response.body).not_to include("Follower Oldest")
      expect(response.body.index("Follower Newest")).to be < response.body.index("Follower Blocked Mid")

      union_query = followers_queries.detect { |sql| sql.include?("UNION ALL") }
      expect(union_query).to include('"follows"."blocked" = FALSE', '"follows"."blocked" = TRUE')
      count_query = followers_queries.detect { |sql| sql.include?('FROM "follows"') && sql.include?("COUNT(*)") }
      expect(count_query).to include("LIMIT").and(satisfy { |sql| sql.exclude?("UNION ALL") })
      expect(user_sql.call(followers_queries).count { |sql| sql.include?('SELECT "users".*') }).to eq(1)
      expect(user_sql.call(followers_queries).count { |sql| sql.exclude?('"users".*') }).to eq(1)

      get "#{admin_user_path(user.id)}?tab=follows&page=2"
      expect(response).to be_successful
      expect(response.body).to include("Follower Oldest")
      expect(response.body).not_to include("Follower Newest")

      get "#{admin_user_path(user.id)}?tab=follows&page[]=2"
      expect(response).to be_successful
      expect(response.body).to include("Follower Newest", "Follower Blocked Mid")

      following_queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=follows&filter=following" }
      expect(response).to be_successful
      expect(response.body).to include("Follower Newest")
      following_select = following_queries.detect { |sql| sql.include?('FROM "follows"') && sql.include?("ORDER BY") }
      expect(following_select).to include("(follows.created_at + interval '0 seconds') DESC")
      expect(following_select).not_to include('"follows".*')
      expect(user_sql.call(following_queries).count { |sql| sql.include?('SELECT "users".*') }).to eq(1)
      expect(user_sql.call(following_queries).count { |sql| sql.exclude?('"users".*') }).to eq(1)

      [["", "Follower Oldest"], ["&filter=blocked_by", "Follower Blocked Mid"]].each do |filter_param, expected_name|
        blocks_queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=blocks#{filter_param}" }
        expect(response).to be_successful
        expect(response.body).to include(expected_name)
        block_select = blocks_queries.detect { |sql| sql.include?('FROM "user_blocks"') }
        expect(block_select).not_to include('"user_blocks".*')
        expect(user_sql.call(blocks_queries).count { |sql| sql.include?('SELECT "users".*') }).to eq(1)
        expect(user_sql.call(blocks_queries).count { |sql| sql.exclude?('"users".*') }).to eq(1)
      end

      stub_const("Admin::UsersController::MAX_TAB_PAGE", 1)
      clamped_queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=follows&page=999999999999999999999" }
      expect(response).to be_successful
      expect(response.body).to include("Follower Newest", "Follower Blocked Mid")
      expect(response.body).not_to include("Follower Oldest", "page=2")
      expect(clamped_queries.detect { |sql| sql.include?("UNION ALL") }).to include("LIMIT 2")
    end

    it "uses planner-fenced created_at ordering on reactions and comments tabs", :aggregate_failures do
      article = create(:article, user: user, with_tags: false, with_main_image: false)
      create(:reaction, user: user, reactable: article, category: "like", status: "valid")
      create(:comment, user: user, commentable: article, body_markdown: "Sample comment")

      reaction_queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=reactions" }
      expect(response).to be_successful
      reaction_select = reaction_queries.detect { |sql| sql.include?('FROM "reactions"') && sql.include?("ORDER BY") }
      expect(reaction_select).to include("(reactions.created_at + interval '0 seconds') DESC")

      comment_queries = capture_sql.call { get "#{admin_user_path(user.id)}?tab=comments" }
      expect(response).to be_successful
      comment_select = comment_queries.detect { |sql| sql.include?('FROM "comments"') && sql.include?("ORDER BY") }
      expect(comment_select).to include("(comments.created_at + interval '0 seconds') DESC")
    end
  end
end
