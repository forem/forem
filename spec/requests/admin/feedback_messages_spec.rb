require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/moderation/reports" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:trusted_user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:single_resource_admin, refind: true) do
    create(:user, :single_resource_admin, :without_profile, profile_image: nil, resource: FeedbackMessage)
  end
  let(:feedback_message) { create(:feedback_message, :abuse_report) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  def collect_sql_queries(&block)
    queries = []
    callback = lambda do |*, payload|
      queries << payload[:sql] unless payload[:name] == "SCHEMA"
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    queries
  end

  describe "GET /admin/moderation/reports" do
    context "when the user is a single resource admin" do
      it "renders with status 200 and zero open flag reactions when none exist", :aggregate_failures do
        sign_in single_resource_admin
        get admin_reports_path
        expect(response).to have_http_status :ok
        expect(response.body).to include("(0)")
      end
    end

    context "when filtering vomit reactions by recency and reactable score" do
      it "counts and renders only recent reactions on users with score > -125", :aggregate_failures do
        user.update!(score: -100)
        stale_user = create(:user, score: -100)
        low_score_user = create(:user, score: -200)

        create(:reaction, category: "vomit", reactable: user, user: trusted_user, created_at: 1.week.ago)
        create(:reaction, category: "vomit", reactable: stale_user, user: trusted_user, created_at: 3.weeks.ago)
        create(:reaction, category: "vomit", reactable: low_score_user, user: trusted_user, created_at: 1.week.ago)

        sign_in admin
        get admin_reports_path
        expect(response).to have_http_status :ok
        expect(response.body).to include("(1)")

        get flag_reactions_admin_reports_path, params: { status: "Open" }
        expect(response).to have_http_status :ok
        expect(response.body).to include(user.username)
        expect(response.body).not_to include(stale_user.username)
        expect(response.body).not_to include(low_score_user.username)
      end
    end

    context "when there are more than 25 reports" do
      it "paginates the reports without running a COUNT(*) query", :aggregate_failures do
        now = Time.current
        FeedbackMessage.insert_all!(Array.new(26) do
          {
            feedback_type: "abuse-reports",
            message: "this is spam",
            category: "spam",
            reported_url: "https://dev.to",
            status: "Open",
            created_at: now,
            updated_at: now
          }
        end)
        sign_in admin

        queries = collect_sql_queries { get admin_reports_path }

        expect(response).to have_http_status :ok
        expect(response.body.scan(/id="accordion-\d+/).length).to eq(25)
        expect(response.body).to include('rel="next"')
        expect(queries.grep(/SELECT COUNT\(\*\) FROM "feedback_messages"/)).to be_empty

        get admin_reports_path, params: { page: 2 }

        expect(response).to have_http_status :ok
        expect(response.body.scan(/id="accordion-\d+/).length).to eq(1)
        expect(response.body).to include('rel="prev"')
      end
    end

    it "caches the open flag reactions count across requests", :aggregate_failures do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)
      user.update!(score: 0)
      create(:reaction, category: "vomit", reactable: user, user: trusted_user, created_at: 1.week.ago)
      sign_in admin

      first_queries = collect_sql_queries { get admin_reports_path }
      expect(response.body).to include("(1)")
      expect(first_queries.grep(/reactable_articles/).size).to eq(1)

      second_queries = collect_sql_queries { get admin_reports_path }
      expect(response.body).to include("(1)")
      expect(second_queries.grep(/reactable_articles/)).to be_empty
    end

    it "skips email, note, and open flag reactions count queries when no reports match on non-Open tabs",
       :aggregate_failures do
      sign_in admin
      queries = collect_sql_queries { get admin_reports_path, params: { status: "Resolved" } }

      expect(response).to have_http_status :ok
      expect(queries.grep(/FROM "ahoy_messages"/)).to be_empty
      expect(queries.grep(/FROM "notes"/)).to be_empty
      expect(queries.grep(/reactable_articles/)).to be_empty
    end

    it "escapes offender messages, trims reported article columns, and preloads roles/comment authors",
       :aggregate_failures do
      offender = create(:user)
      reported_user = create(:user, :warned)
      article = create(:article, user: offender)
      comment = create(:comment, user: offender, commentable: article)
      payload = %(<img src=x onerror="alert('xss-proof')">)

      create(:feedback_message, :abuse_report,
             reporter: trusted_user, offender: offender, reported: article,
             reported_url: article.path, message: payload, status: "Open")
      create(:feedback_message, :abuse_report,
             reporter: user, offender: offender, reported: reported_user,
             reported_url: "/#{reported_user.username}", status: "Open")
      create(:feedback_message, :abuse_report,
             reporter: trusted_user, offender: offender, reported: comment,
             reported_url: comment.path, status: "Open")

      sign_in admin
      queries = collect_sql_queries { get admin_reports_path }
      article_preload_queries = queries.grep(/FROM "articles" WHERE "articles"\."id"/)

      expect(response).to have_http_status :ok
      expect(response.body).to include(CGI.escapeHTML(payload))
      expect(response.body).not_to include(payload)
      expect(response.body).to include(article.title)
      expect(response.body).to include("Warned")
      expect(response.body).to include(comment.path)
      expect(article_preload_queries).not_to be_empty
      expect(article_preload_queries.grep(/body_markdown|processed_html|\*/)).to be_empty
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "roles"/)).to be_empty
    end

    it "maps legacy _cont search keys onto _i_cont and prefers explicit _i_cont values", :aggregate_failures do
      legacy = create(:feedback_message, :abuse_report, reported_url: "https://example.com/Legacy-Match",
                                                        status: "Open")
      newer = create(:feedback_message, :abuse_report, reported_url: "https://example.com/newer", status: "Open")
      sign_in admin

      get admin_reports_path, params: { q: { reported_url_cont: "legacy-match" } }

      html = Nokogiri::HTML(response.body)
      expect(html.at_css('input[name="q[reported_url_i_cont]"]')["value"]).to eq("legacy-match")
      expect(html.at_css("#edit_feedback_message_#{legacy.id}")).to be_present
      expect(html.at_css("#edit_feedback_message_#{newer.id}")).to be_nil

      get admin_reports_path, params: { q: { reported_url_cont: "legacy", reported_url_i_cont: "NEWER" } }

      html = Nokogiri::HTML(response.body)
      expect(html.at_css('input[name="q[reported_url_i_cont]"]')["value"]).to eq("NEWER")
      expect(html.css("form[id^='edit_feedback_message_']").pluck("id"))
        .to contain_exactly("edit_feedback_message_#{newer.id}")
    end
  end

  describe "GET /admin/moderation/reports/:id" do
    it "preloads user roles on the individual report view without per-role count queries" do
      offender = create(:user, :suspended)
      report = create(:feedback_message, :abuse_report, reporter: user, offender: offender, status: "Open")

      sign_in admin
      queries = collect_sql_queries { get admin_report_path(report.id) }

      expect(response).to have_http_status :ok
      expect(response.body).to include("Suspended")
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "roles"/)).to be_empty
    end
  end

  describe "GET /admin/moderation/reports/flag_reactions" do
    before do
      sign_in single_resource_admin
    end

    it "renders the partial with user, comment, and trimmed article reactions without N+1 queries",
       :aggregate_failures do
      flagged_user = create(:user, score: 0)
      comment_author = create(:user, score: 0)
      article = create(:article, user: comment_author, score: 0)
      comment = create(:comment, user: comment_author, commentable: article, score: 0)

      create(:reaction, category: "vomit", status: "valid", reactable: flagged_user,
                        user: trusted_user, created_at: 1.week.ago)
      create(:reaction, category: "vomit", status: "confirmed", reactable: flagged_user,
                        user: admin, created_at: 2.days.ago)
      create(:reaction, category: "vomit", status: "valid", reactable: comment,
                        user: trusted_user, created_at: 1.week.ago)
      create(:reaction, category: "vomit", status: "valid", reactable: article,
                        user: trusted_user, created_at: 1.week.ago)

      queries = collect_sql_queries { get flag_reactions_admin_reports_path }
      article_preload_queries = queries.grep(/FROM "articles" WHERE "articles"\."id"/)

      expect(response).to have_http_status :ok
      expect(response).to render_template(partial: "admin/feedback_messages/_flag_reactions_list")
      expect(response.body).to include(flagged_user.username)
      expect(response.body).to include("Flagged")
      expect(response.body).to include(comment.path)
      expect(response.body).to include(article.title)
      expect(article_preload_queries).not_to be_empty
      expect(article_preload_queries.grep(/body_markdown|processed_html|\*/)).to be_empty
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "roles"/)).to be_empty
      expect(queries.grep(/SELECT 1 AS one FROM "reactions"/)).to be_empty
    end
  end

  describe "POST /admin/moderation/reports/save_status" do
    context "when a valid request is made" do
      let(:save_status_params) do
        {
          status: "Resolved",
          id: feedback_message.id
        }
      end

      before do
        sign_in admin
      end

      it "updates the status of the feedback message and returns Success", :aggregate_failures do
        post save_status_admin_reports_path, params: save_status_params

        expect(response.parsed_body).to eq("outcome" => "Success")
        expect(FeedbackMessage.last.status).to eq("Resolved")
      end
    end
  end

  describe "POST /send_email" do
    context "when a valid request is made" do
      let(:send_email_params) do
        {
          feedback_message_id: feedback_message.id,
          email_subject: "Thank you for your report",
          email_body: "Thanks for your report and being an awesome member!",
          email_type: "reporter",
          email_to: user.email
        }
      end

      let(:email_message_attributes) do
        {
          feedback_message_id: send_email_params[:feedback_message_id],
          subject: send_email_params[:email_subject],
          to: send_email_params[:email_to]
        }.stringify_keys
      end

      before do
        sign_in admin
      end

      it "creates a new email message and returns Success", :aggregate_failures do
        allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
        post send_email_admin_reports_path, params: send_email_params

        expect(response.parsed_body).to eq("outcome" => "Success")
        expect(EmailMessage.last.attributes).to include(email_message_attributes)
      end
    end
  end

  describe "POST /admin/moderation/reports/create_note" do
    context "when a valid request is made" do
      let(:note_params) do
        {
          author_id: admin.id,
          content: "test note",
          reason: "abuse-reports",
          noteable_id: feedback_message.id,
          noteable_type: "FeedbackMessage"
        }.stringify_keys
      end

      before do
        sign_in admin
      end

      it "creates a note, queues a slack message, and renders the JSON response", :aggregate_failures do
        sidekiq_assert_enqueued_with(job: Slack::Messengers::Worker) do
          post create_note_admin_reports_path, params: note_params
        end

        expected_response = {
          outcome: "Success",
          content: "test note",
          author_name: admin.name
        }.stringify_keys
        expect(response.parsed_body).to eq(expected_response)
        expect(Note.last.attributes).to include(note_params)
      end
    end
  end

  describe "restricted FeedbackMessage sub-permission parity" do
    let_it_be(:restricted_bot, refind: true) do
      create(:user, :without_profile, profile_image: nil).tap do |u|
        u.add_role(:single_resource_admin, FeedbackMessage)
        SubPermissions.update_grant(
          user: u,
          resource_type: "FeedbackMessage",
          sub_permissions: SubPermissions.build(allow: %w[resolve]),
        )
      end
    end

    before { sign_in restricted_bot }

    it "blocks browsing, show, flag_reactions, send_email, and create_note for resolve-only grants",
       :aggregate_failures do
      expect { get admin_reports_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { get admin_report_path(feedback_message) }.to raise_error(Pundit::NotAuthorizedError)
      expect { get flag_reactions_admin_reports_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { post send_email_admin_reports_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { post create_note_admin_reports_path }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "allows save_status on abuse reports, audits with admin slug, rate-limits, and refuses invalid/self targets",
       :aggregate_failures do
      ordinary = create(:user)
      report = create(:feedback_message, :abuse_report, reported: ordinary, offender: ordinary, status: "Open")
      second_report = create(:feedback_message, :abuse_report, reported: ordinary, offender: ordinary, status: "Open")
      self_report = create(:feedback_message, :abuse_report, reported: restricted_bot, offender: restricted_bot,
                                                             status: "Open")
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Settings::RateLimit).to receive(:api_feedback_message_resolution).and_return(1)

      Audit::Subscribe.listen(:moderator)
      begin
        expect do
          post save_status_admin_reports_path, params: { id: report.id, status: "Resolved" }
        end.to change { AuditLog.where(user_id: restricted_bot.id, slug: "admin_feedback_message_resolve").count }.by(1)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq("outcome" => "Success")
        expect(report.reload.status).to eq("Resolved")

        bug_report = create(:feedback_message, feedback_type: "bug-reports", category: "bug", status: "Open")
        post save_status_admin_reports_path, params: { id: bug_report.id, status: "Resolved" }
        expect(response.parsed_body).not_to eq("outcome" => "Success")
        expect(bug_report.reload.status).to eq("Open")

        post save_status_admin_reports_path, params: { id: self_report.id, status: "Invalid" }
        expect(response.parsed_body).not_to eq("outcome" => "Success")
        expect(self_report.reload.status).to eq("Open")

        expect do
          post save_status_admin_reports_path, params: { id: [report.id, second_report.id], status: "Resolved" }
        end.to raise_error(ActiveRecord::RecordNotFound)

        post save_status_admin_reports_path, params: { id: second_report.id, status: "Resolved" }
        expect(response).to have_http_status(:too_many_requests)
        expect(second_report.reload.status).to eq("Open")
      ensure
        Audit::Subscribe.forget(:moderator)
      end
    end
  end
end
