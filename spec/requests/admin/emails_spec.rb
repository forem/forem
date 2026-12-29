# spec/requests/admin/emails_controller_spec.rb

require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/emails" do
  let_it_be(:admin_user, refind: true) do
    RequestStore.clear!
    create(:user, :admin, :without_profile, profile_image: nil)
  end
  let_it_be(:audience_segment, refind: true) { create(:audience_segment) }

  before do
    # Match the :admin factory's loaded roles so authorization adds no extra queries.
    admin_user.roles.load
    # Sign in as admin user
    sign_in admin_user
  end

  describe "GET /admin/emails" do
    it "renders the index template and displays emails" do
      email1 = create(:email, subject: "First Email")
      email2 = create(:email, subject: "Second Email")
      get admin_emails_path
      expect(response.body).to include("First Email", "Second Email")
    end

    it "preloads event, user_query, and audience_segment with trimmed columns" do
      event = create(:event, title: "Launch Event")
      user_query = create(:user_query, name: "Active Devs", created_by: admin_user)
      create(:email, subject: "Event Mail", event: event)
      create(:email, subject: "Query Mail", user_query: user_query)
      create(:segmented_user, audience_segment: audience_segment, user: admin_user)
      create(:email, subject: "Segment Mail", audience_segment: audience_segment)

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_emails_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Event: Launch Event", "Active Devs")
      expect(queries.none? { |sql| sql.include?('"events".*') }).to be(true)
      expect(queries.none? { |sql| sql.include?('"user_queries".*') }).to be(true)
    end
  end

  describe "GET /admin/emails/new" do
    it "renders the new template with a form" do
      get new_admin_email_path
      expect(response.body).to include(
        'name="email[subject]"',
        'name="email[body]"',
        'name="email[audience_segment_id]"',
        'name="email[user_query_id]"',
        'name="email[event_id]"',
        'name="email[override_footer_html]"',
        'name="email[custom_footer_html]"',
      )
    end

    it "pre-populates event_id when event_id param is provided" do
      event = create(:event)
      get new_admin_email_path(event_id: event.id)
      doc = Nokogiri::HTML(response.body)
      selected_option = doc.at_css("select#event_select option[selected][value='#{event.id}']")
      expect(selected_option&.text).to eq(event.title)
    end

    it "pre-populates audience_segment_id when audience_segment_id param is provided" do
      segment = create(:audience_segment, name: "Early Adopters")
      get new_admin_email_path(audience_segment_id: segment.id)
      doc = Nokogiri::HTML(response.body)
      selected_option = doc.at_css("select#audience_segment_select option[selected][value='#{segment.id}']")
      expect(selected_option&.text).to include("Early Adopters")
    end

    it "includes automatic audience segments using display_name in the options" do
      auto_segment = create(:audience_segment, type_of: :trusted, name: nil)
      get new_admin_email_path
      doc = Nokogiri::HTML(response.body)
      option = doc.at_css("select#audience_segment_select option[value='#{auto_segment.id}']")
      expect(option&.text).to include(auto_segment.display_name)
    end

    it "offers reviewed manual audiences but not drafts, including by direct link" do
      draft = create(:audience_segment, review_state: :draft)
      approved = create(:audience_segment, review_state: :draft)
      approved.segmented_users.create!(user: admin_user)
      approved.approve!(review_token: approved.reload.review_token)

      get new_admin_email_path
      options = Nokogiri::HTML(response.body).css("#audience_segment_select option").pluck("value")
      expect(options).to include(approved.id.to_s)
      expect(options).not_to include(draft.id.to_s)

      get new_admin_email_path(audience_segment_id: draft.id)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).not_to include("audience_segment_select")
    end

    it "does not open or submit a broadcast form for a deleted audience draft" do
      deleted_id = create(:audience_segment, review_state: :draft).destroy!.id

      get new_admin_email_path(audience_segment_id: deleted_id)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).not_to include("audience_segment_select")

      expect do
        post admin_emails_path, params: { email: { subject: "Audience", body: "Body", status: "active",
                                                   audience_segment_id: deleted_id } }
      end.not_to change(Email, :count)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects negative, malformed, and out-of-range audience_segment_id values", :aggregate_failures do
      ["-1", "invalid", "0", (2**63).to_s].each do |invalid_id|
        get new_admin_email_path(audience_segment_id: invalid_id)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.body).not_to include("audience_segment_select")
      end
    end

    it "uses cached system segment counts and trimmed event/user_query columns" do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)

      auto_segment = create(:audience_segment, type_of: :trusted, name: nil)
      auto_segment.segmented_users.create!(user: admin_user)
      create(:event, title: "Summit Event")
      create(:user_query, name: "Power Users", created_by: admin_user)

      # Warm the system segment counts cache
      get new_admin_email_path
      expect(response).to have_http_status(:ok)
      expect(memory_store.read(AudienceSegment::SYSTEM_USER_COUNTS_CACHE_KEY)).to include(auto_segment.id => 1)

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get new_admin_email_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("#{auto_segment.display_name} (1 user)")
      expect(queries.none? { |sql| sql.include?('"events".*') }).to be(true)
      expect(queries.none? { |sql| sql.include?('"user_queries".*') }).to be(true)
      expect(queries.none? { |sql| sql.include?("segmented_users") && sql.include?("GROUP BY") }).to be(true)
    end
  end

  describe "POST /admin/emails" do
    context "with valid parameters" do
      it "creates a new email and redirects to its page" do
        valid_attributes = {
          email: {
            subject: "Test Subject",
            body: "Test Body",
            audience_segment_id: audience_segment.id
          }
        }
        expect do
          post admin_emails_path, params: valid_attributes
        end.to change(Email, :count).by(1)
        expect(response).to redirect_to(admin_email_path(Email.last))
        expect(Email.last.audience_segment_id).to eq(audience_segment.id)
        follow_redirect!
        expect(flash[:success]).to eq(I18n.t("admin.emails_controller.drafted"))
      end

      it "creates a new email targeting an event" do
        event = create(:event)
        valid_attributes = {
          email: {
            subject: "Event Email Subject",
            body: "Event Email Body",
            event_id: event.id
          }
        }
        expect do
          post admin_emails_path, params: valid_attributes
        end.to change(Email, :count).by(1)
        expect(Email.last.event_id).to eq(event.id)
      end

      it "creates a new email with custom footer override" do
        valid_attributes = {
          email: {
            subject: "Custom Footer Email",
            body: "Email body",
            override_footer_html: true,
            custom_footer_html: "<p>Special footer</p>"
          }
        }
        expect do
          post admin_emails_path, params: valid_attributes
        end.to change(Email, :count).by(1)
        created_email = Email.last
        expect(created_email.override_footer_html).to be(true)
        expect(created_email.custom_footer_html).to eq("<p>Special footer</p>")
      end
    end

    context "with invalid parameters" do
      it "does not create a broadcast when given a draft audience" do
        draft = create(:audience_segment, review_state: :draft)
        draft.segmented_users.create!(user: admin_user)

        expect do
          post admin_emails_path, params: { email: { subject: "Draft", body: "Body", status: "active",
                                                     audience_segment_id: draft.id } }
        end.not_to change(Email, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "does not create a new email and re-renders the new template" do
        invalid_attributes = {
          email: {
            subject: "",
            body: "",
            audience_segment_id: nil
          }
        }
        expect do
          post admin_emails_path, params: invalid_attributes
        end.not_to change(Email, :count)
        expect(response.body).to include(">Subject can&#39;t be blank")
        expect(flash[:danger]).to be_present
      end

      it "rejects custom footer with unsafe script tags" do
        invalid_attributes = {
          email: {
            subject: "Bad Email",
            body: "Email body",
            override_footer_html: true,
            custom_footer_html: "<script>alert('xss')</script>"
          }
        }
        expect do
          post admin_emails_path, params: invalid_attributes
        end.not_to change(Email, :count)
        expect(flash[:danger]).to include("JavaScript")
      end

      it "rejects creating an email with conflicting targets" do
        user_query = create(:user_query, created_by: admin_user)
        invalid_attributes = {
          email: {
            subject: "Conflicting Email",
            body: "Body",
            audience_segment_id: audience_segment.id,
            user_query_id: user_query.id
          }
        }
        expect do
          post admin_emails_path, params: invalid_attributes
        end.not_to change(Email, :count)
        expect(response.body).to include("Please select only one recipient target")
      end
    end
  end

  describe "GET /admin/emails/:id" do
    it "renders the show template for the email and replaces merge tags" do
      admin_user.update_column(:name, "Simple Admin Name")
      email = create(
        :email,
        subject: "Hello *|name|*",
        body: "<p>Dear *|name|*, welcome to our service.</p>",
      )

      get admin_email_path(email)

      # Ensure the response is successful
      expect(response).to have_http_status(:ok)

      # Check that the merge tags in the subject are replaced
      expect(response.body).to include("Hello #{admin_user.name}")

      # Check that the merge tags in the body are replaced
      expect(response.body).to include("<p>Dear #{admin_user.name}, welcome to our service.</p>")

      # Optionally, check that the raw subject and body still contain the merge tags
      expect(response.body).to include CGI.escapeHTML(email.subject)
      expect(response.body).to include CGI.escapeHTML(email.body)
    end

    it "displays custom footer override details when enabled" do
      email = create(
        :email,
        subject: "Footer Test",
        body: "Body",
        override_footer_html: true,
        custom_footer_html: "<p>Unique footer for *|name|*</p>",
      )
      get admin_email_path(email)
      expect(response.body).to include("Override Footer: Yes")
      expect(response.body).to include("Unique footer for #{admin_user.name}")
    end

    it "displays audience segment display_name" do
      auto_segment = create(:audience_segment, type_of: :trusted, name: nil)
      email = create(:email, audience_segment: auto_segment)
      get admin_email_path(email)
      expect(response.body).to include(auto_segment.display_name)
    end

    it "reuses cached system segment user counts when showing an email targeting a system segment" do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(memory_store)

      auto_segment = create(:audience_segment, type_of: :trusted, name: nil)
      email = create(:email, audience_segment: auto_segment)

      # Warm the cache
      get admin_email_path(email)
      expect(response).to have_http_status(:ok)

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("segmented_users") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_email_path(email)
      end

      expect(response).to have_http_status(:ok)
      expect(queries).to be_empty
    end
  end

  describe "PATCH /admin/emails/:id" do
    let_it_be(:email, refind: true) { create(:email, subject: "Old Subject", body: "Old Body") }

    context "with valid parameters" do
      let(:valid_attributes) do
        {
          email: {
            subject: "Updated Subject",
            body: "Updated Body"
          }
        }
      end

      it "updates the email and redirects to its page" do
        patch admin_email_path(email), params: valid_attributes
        expect(response).to redirect_to(admin_email_path(email))
        follow_redirect!
        expect(response.body).to include("Updated Subject", "Updated Body")
        expect(flash[:success]).to eq(I18n.t("admin.emails_controller.updated"))
        email.reload
        expect(email.subject).to eq("Updated Subject")
        expect(email.body).to eq("Updated Body")
      end

      it "updates the footer override settings" do
        patch admin_email_path(email), params: {
          email: {
            override_footer_html: true,
            custom_footer_html: "<p>Updated footer</p>"
          }
        }
        expect(response).to redirect_to(admin_email_path(email))
        email.reload
        expect(email.override_footer_html).to be(true)
        expect(email.custom_footer_html).to eq("<p>Updated footer</p>")
      end
    end

    context "with invalid parameters" do
      let(:invalid_attributes) do
        {
          email: {
            subject: "",
            body: ""
          }
        }
      end

      it "does not update the email and re-renders the edit template" do
        patch admin_email_path(email), params: invalid_attributes
        expect(response.body).to include(">Subject can&#39;t be blank")
        expect(flash[:danger]).to be_present
        email.reload
        expect(email.subject).to eq("Old Subject")
        expect(email.body).to eq("Old Body")
      end

      it "safely handles invalid custom footer HTML without rendering raw script in preview" do
        patch admin_email_path(email), params: {
          email: {
            override_footer_html: true,
            custom_footer_html: "<script>alert('xss')</script>"
          }
        }
        expect(response.body).not_to include("<script>alert('xss')</script>")
        expect(response.body).to include(I18n.t("admin.emails.invalid_footer_preview"))
      end
    end

    context "with test_email_addresses provided" do
      let(:valid_attributes_with_test) do
        {
          email: {
            subject: "New Subject",
            body: "New Body",
            test_email_addresses: "test@example.com,another@example.com"
          }
        }
      end

      it "calls deliver_to_test_emails" do
        expect_any_instance_of(Email).to receive(:deliver_to_test_emails).with("test@example.com,another@example.com")
        patch admin_email_path(email), params: valid_attributes_with_test
        expect(response).to redirect_to(admin_email_path(email))
        follow_redirect!
        expect(flash[:success]).to eq("Test email delivering to test@example.com,another@example.com")
      end
    end
  end

  describe "when Customer.io email cutover is active" do
    let_it_be(:email, refind: true) { create(:email, subject: "Original") }

    before do
      allow(ForemInstance).to receive(:customerio_email_cutover?).and_return(true)
    end

    it "redirects GET /admin/emails/new to the index page" do
      get new_admin_email_path
      expect(response).to redirect_to(admin_emails_path)
      expect(flash[:danger]).to eq(I18n.t("admin.emails.customerio_cutover_notice"))
    end

    it "redirects GET /admin/emails/:id/edit to the index page" do
      get edit_admin_email_path(email)
      expect(response).to redirect_to(admin_emails_path)
      expect(flash[:danger]).to eq(I18n.t("admin.emails.customerio_cutover_notice"))
    end

    it "redirects POST /admin/emails to the index page without creating one" do
      expect do
        post admin_emails_path, params: { email: { subject: "Test", body: "Test" } }
      end.not_to change(Email, :count)
      expect(response).to redirect_to(admin_emails_path)
      expect(flash[:danger]).to eq(I18n.t("admin.emails.customerio_cutover_notice"))
    end

    it "redirects PATCH /admin/emails/:id to the index page without updating one" do
      patch admin_email_path(email), params: { email: { subject: "Changed" } }
      expect(response).to redirect_to(admin_emails_path)
      expect(flash[:danger]).to eq(I18n.t("admin.emails.customerio_cutover_notice"))
      expect(email.reload.subject).to eq("Original")
    end
  end
end
