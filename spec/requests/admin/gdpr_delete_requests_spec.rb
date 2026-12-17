require "rails_helper"

RSpec.describe "/admin/member_manager/gdpr_delete_requests" do
  let(:admin) { create(:user, :super_admin) }

  before do
    sign_in(admin)
  end

  context "with gdpr request" do
    let!(:gdr) { create(:gdpr_delete_request, email: "user@dev.to", name: "Test User") }

    it "renders successfully" do
      get admin_gdpr_delete_requests_path
      expect(response).to be_successful
    end

    it "displays the gdpr delete requests" do
      get admin_gdpr_delete_requests_path
      expect(response.body).to include("user@dev.to")
    end

    it "displays the user's name when present" do
      get admin_gdpr_delete_requests_path
      expect(response.body).to include("Test User")
    end

    it "displays the number of existing requests" do
      get admin_gdpr_delete_requests_path
      expect(response.body).to include("<span class=\"c-indicator c-indicator--info fs-xs\">1</span>")
    end

    it "destroys the gdpr delete request on confirmation" do
      expect do
        delete admin_gdpr_delete_request_path(gdr.id)
      end.to change(GDPRDeleteRequest, :count).by(-1)
    end

    it "creates a corresponding audit_log on confirmation" do
      expect do
        delete admin_gdpr_delete_request_path(gdr.id)
      end.to change(AuditLog, :count).by(1)
    end

    it "keeps the request open when the audit log is invalid after the request is destroyed" do
      allow(AuditLog).to receive(:new).and_wrap_original do |original, *args|
        original.call(*args).tap do |audit_log|
          if audit_log.slug == "gdpr_delete_confirm"
            expect(GDPRDeleteRequest.exists?(gdr.id)).to be(false)
            audit_log.data = nil
          end
        end
      end

      expect do
        delete admin_gdpr_delete_request_path(gdr.id)
      end.not_to change(AuditLog, :count)

      expect(GDPRDeleteRequest.exists?(gdr.id)).to be(true)
      expect(response).to redirect_to(admin_gdpr_delete_requests_path)
      expect(flash[:danger]).to be_present
      expect(flash[:success]).to be_nil
    end

    it "does not log confirmation when the request cannot be destroyed" do
      allow(GDPRDeleteRequest).to receive(:find).with(gdr.id.to_s).and_return(gdr)
      allow(gdr).to receive(:destroy).and_return(false)

      expect do
        delete admin_gdpr_delete_request_path(gdr.id)
      end.not_to change(AuditLog, :count)

      expect(GDPRDeleteRequest.exists?(gdr.id)).to be(true)
      expect(response).to redirect_to(admin_gdpr_delete_requests_path)
      expect(flash[:danger]).to be_present
      expect(flash[:success]).to be_nil
    end
  end

  context "with gdpr request missing name (legacy)" do
    before do
      create(:gdpr_delete_request, email: "legacy@dev.to", username: "legacyuser", name: nil)
    end

    it "renders successfully without name" do
      get admin_gdpr_delete_requests_path
      expect(response).to be_successful
    end

    it "displays the username when name is missing" do
      get admin_gdpr_delete_requests_path
      expect(response.body).to include("@legacyuser")
    end
  end

  context "without gdpr request" do
    it "doesn't display the number of existing requests" do
      get admin_gdpr_delete_requests_path
      expect(response.body).not_to include("<span class=\"c-indicator c-indicator--info fs-xs\">0</span>")
    end
  end

  describe "sidebar count caching, invalidation, and query efficiency" do
    let(:memory_cache) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(memory_cache)
    end

    def collect_gdpr_queries(&block)
      queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql] if payload[:sql].include?("users_gdpr_delete_requests")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
      queries
    end

    it "caches the sidebar badge count across admin requests" do
      create(:gdpr_delete_request, email: "cached@example.com", name: "Cached User")

      first_queries = collect_gdpr_queries { get admin_path }
      expect(response).to be_successful
      expect(response.body).to include("<span class=\"c-indicator c-indicator--info fs-xs\">1</span>")
      expect(first_queries.size).to eq(1)
      expect(first_queries.first).to include("COUNT(*)")

      second_queries = collect_gdpr_queries { get admin_path }
      expect(response).to be_successful
      expect(response.body).to include("<span class=\"c-indicator c-indicator--info fs-xs\">1</span>")
      expect(second_queries).to be_empty
    end

    it "invalidates the cached sidebar badge count on create and destroy" do
      gdr = create(:gdpr_delete_request, email: "cached@example.com", name: "Cached User")
      get admin_path
      expect(response.body).to include("<span class=\"c-indicator c-indicator--info fs-xs\">1</span>")

      create(:gdpr_delete_request, email: "second@example.com", name: "Second User")
      get admin_path
      expect(response.body).to include("<span class=\"c-indicator c-indicator--info fs-xs\">2</span>")

      delete admin_gdpr_delete_request_path(gdr.id)
      get admin_path
      expect(response.body).to include("<span class=\"c-indicator c-indicator--info fs-xs\">1</span>")
    end

    it "does not let a delayed cold-cache fill overwrite a post-commit invalidation" do
      created = false
      allow(GDPRDeleteRequest).to receive(:count).and_wrap_original do |original|
        value = original.call
        unless created
          created = true
          create(:gdpr_delete_request, email: "concurrent@example.com", name: "Concurrent User")
        end
        value
      end

      expect(GDPRDeleteRequest.cached_count).to eq(0)
      expect(GDPRDeleteRequest.cached_count).to eq(1)
    end

    it "bypasses the ActiveRecord query cache when populating a cache miss", :aggregate_failures do
      GDPRDeleteRequest.cache do
        expect(GDPRDeleteRequest.count).to eq(0)

        events = []
        callback = lambda do |*, payload|
          next unless payload[:sql].include?("users_gdpr_delete_requests")

          events << { sql: payload[:sql], cached: payload[:cached] }
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          expect(GDPRDeleteRequest.count).to eq(0)
          expect(GDPRDeleteRequest.cached_count).to eq(0)
        end

        expect(events.size).to eq(2)
        expect(events.first[:cached]).to be(true)
        expect(events.last[:cached]).to be_falsey
      end
    end

    it "falls back to deleting the generation key when every rotation write fails" do
      expect(GDPRDeleteRequest.cached_count).to eq(0)
      allow(Rails.cache).to receive(:write).and_call_original
      allow(Rails.cache).to receive(:write)
        .with(GDPRDeleteRequest::COUNT_CACHE_GENERATION_KEY, anything).and_return(false)
      allow(Rails.cache).to receive(:delete).and_call_original

      create(:gdpr_delete_request)

      expect(Rails.cache).to have_received(:write)
        .with(GDPRDeleteRequest::COUNT_CACHE_GENERATION_KEY, anything)
        .exactly(GDPRDeleteRequest::COUNT_CACHE_BUST_ATTEMPTS).times
      expect(Rails.cache).to have_received(:delete).with(GDPRDeleteRequest::COUNT_CACHE_GENERATION_KEY)
      expect(GDPRDeleteRequest.cached_count).to eq(1)
    end

    it "reuses the cached total count on multi-page index requests without extra COUNT queries" do
      stub_const("Admin::GDPRDeleteRequestsController::PER_PAGE", 1)
      create_list(:gdpr_delete_request, 2)
      GDPRDeleteRequest.cached_count

      queries = collect_gdpr_queries { get admin_gdpr_delete_requests_path }
      expect(response).to be_successful
      expect(queries.none? { |sql| sql.include?("COUNT(*)") }).to be(true)
    end

    it "computes sidebar active-item menu lookup once per sidebar render" do
      allow(AdminMenu).to receive(:nested_menu_items).and_call_original

      get admin_gdpr_delete_requests_path

      expect(response).to be_successful
      # Once for _nested_sidebar active item + once for layout tabbed_navbar (down from 77 calls).
      expect(AdminMenu).to have_received(:nested_menu_items).twice
    end
  end
end
