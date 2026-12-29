require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/content_manager/organizations org features" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:other_organization) { create(:organization) }

  before do
    sign_in(admin)
    FeatureFlag.add(:org_readme)
    FeatureFlag.add(:org_lead_forms)
    FeatureFlag.add(:org_verification)
    FeatureFlag.add(:org_related_articles)
    FeatureFlag.add(:org_article_analytics)
  end

  after do
    FeatureFlag.disable(:org_readme)
    FeatureFlag.disable(:org_lead_forms)
    FeatureFlag.disable(:org_verification)
    FeatureFlag.disable(:org_related_articles)
    FeatureFlag.disable(:org_article_analytics)
  end

  describe "PATCH /admin/organizations/:id/update_org_feature" do
    it "enables org_readme for an organization" do
      patch update_org_feature_admin_organization_path(organization),
            params: { feature: "org_readme", enabled: "true" }

      expect(FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[organization])).to be(true)
      expect(response).to redirect_to(admin_organization_path(organization))
      expect(flash[:notice]).to include("enabled")
    end

    it "disables org_readme for an organization and busts org and embed caches", :aggregate_failures do
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
      embed_page = create(
        :page,
        organization: organization,
        slug: "#{organization.slug}/embed/widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<p>Widget</p>",
      )
      allow(Organizations::BustCacheWorker).to receive(:perform_async)
      allow(Pages::BustCacheWorker).to receive(:perform_async)

      patch update_org_feature_admin_organization_path(organization),
            params: { feature: "org_readme", enabled: "false" }

      expect(FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[organization])).to be(false)
      expect(Organizations::BustCacheWorker).to have_received(:perform_async).with(organization.id, organization.slug)
      expect(Pages::BustCacheWorker).to have_received(:perform_async).with(embed_page.slug, organization.id)
      expect(response).to redirect_to(admin_organization_path(organization))
      expect(flash[:notice]).to include("disabled")
    end

    it "creates a note when toggling a feature" do
      expect do
        patch update_org_feature_admin_organization_path(organization),
              params: { feature: "org_readme", enabled: "true" }
      end.to change(Note, :count).by(1)

      note = Note.last
      expect(note.noteable).to eq(organization)
      expect(note.author).to eq(admin)
      expect(note.content).to include("org_readme")
    end

    it "enables and disables standard org features per organization without affecting other orgs",
       :aggregate_failures do
      actor = FeatureFlag::Actor[organization]
      other_actor = FeatureFlag::Actor[other_organization]

      %w[org_lead_forms org_verification org_related_articles org_article_analytics].each do |feature|
        patch update_org_feature_admin_organization_path(organization),
              params: { feature: feature, enabled: "true" }

        expect(FeatureFlag.enabled?(feature.to_sym, actor)).to be(true)
        expect(FeatureFlag.enabled?(feature.to_sym, other_actor)).to be(false)
        expect(response).to redirect_to(admin_organization_path(organization))
        expect(flash[:notice]).to include("enabled")

        patch update_org_feature_admin_organization_path(organization),
              params: { feature: feature, enabled: "false" }

        expect(FeatureFlag.enabled?(feature.to_sym, actor)).to be(false)
        expect(response).to redirect_to(admin_organization_path(organization))
        expect(flash[:notice]).to include("disabled")
      end
    end

    it "rejects unknown feature names" do
      patch update_org_feature_admin_organization_path(organization),
            params: { feature: "org_evil_feature", enabled: "true" }

      expect(response).to redirect_to(admin_organization_path(organization))
      expect(flash[:error]).to be_present
    end

    context "with audit logging" do
      before { Audit::Subscribe.listen :moderator }

      after { Audit::Subscribe.forget :moderator }

      it "creates an audit log record" do
        expect do
          patch update_org_feature_admin_organization_path(organization),
                params: { feature: "org_readme", enabled: "true" }
        end.to change(AuditLog, :count).by(1)

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::MODERATOR_AUDIT_LOG_CATEGORY)
        expect(log.user_id).to eq(admin.id)
        expect(log.data["action"]).to eq("update_org_feature")
        expect(log.data["target_organization_id"]).to eq(organization.id)
        expect(log.data["feature"]).to eq("org_readme")
      end
    end
  end

  # With CACHE_FEATURE_FLAGS_SECONDS set, each Puma worker caches flags in its own
  # in-memory store (config/initializers/flipper.rb). A toggle expires only the cache
  # of the worker that handled the PATCH, so the redirected GET can land on a worker
  # that still holds the old value.
  describe "GET /admin/organizations/:id after a toggle served by a worker with a stale flag cache" do
    let(:stale_worker) do
      cache = ActiveSupport::Cache::MemoryStore.new(expires_in: 1.hour)
      Flipper.new(Flipper::Adapters::ActiveSupportCacheStore.new(Flipper.configuration.adapter, cache))
    end

    def as_stale_worker
      Flipper.instance = stale_worker
      yield
    ensure
      Flipper.instance = nil
    end

    def toggle_org_features(states)
      states.each do |feature, enabled|
        patch update_org_feature_admin_organization_path(organization),
              params: { feature: feature, enabled: enabled.to_s }
      end
      as_stale_worker { follow_redirect! }
    end

    # Checks each feature's own form, so a view block reading another block's flag fails.
    def expect_saved_feature_states(states)
      forms = Nokogiri::HTML(response.body).css("form")

      states.each do |feature, enabled|
        key = "views.admin.organizations.org_features.#{feature.delete_prefix('org_')}"
        form = forms.detect { |f| f.at_css("input[name='feature']")&.[]("value") == feature }

        expect(form.at_css("input[name='enabled']")["value"]).to eq((!enabled).to_s), feature
        expect(form.at_css("input[type='submit']")["value"]).to eq(I18n.t("#{key}.#{enabled ? 'disable' : 'enable'}"))
        expect(response.body.include?(I18n.t("#{key}.enabled_notice"))).to eq(enabled), feature
      end
    end

    # Each feature gets a distinct state vector across the three renders
    # (readme TFF, related_articles TTF, article_analytics FTT, lead_forms FFT),
    # so a cross-wired flag read in show.html.erb cannot pass.
    it "shows the saved states and inverted toggle form values instead of stale cached flags", :aggregate_failures do
      as_stale_worker { get admin_organization_path(organization) }

      toggle_org_features("org_readme" => true, "org_related_articles" => true)
      expect_saved_feature_states(
        "org_readme" => true, "org_related_articles" => true,
        "org_article_analytics" => false, "org_lead_forms" => false
      )

      toggle_org_features("org_readme" => false, "org_article_analytics" => true)
      expect_saved_feature_states(
        "org_readme" => false, "org_related_articles" => true,
        "org_article_analytics" => true, "org_lead_forms" => false
      )

      toggle_org_features("org_related_articles" => false, "org_lead_forms" => true)
      expect_saved_feature_states(
        "org_readme" => false, "org_related_articles" => false,
        "org_article_analytics" => true, "org_lead_forms" => true
      )
    end
  end
end
