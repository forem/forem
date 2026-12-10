require "rails_helper"

RSpec.describe Admin::BadgeAutomationsController do
  let(:admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let(:badge) { create(:badge, slug: "first-org-post", title: "First Org Post") }
  let(:organization) { create(:organization) }
  let(:automation) do
    create(:scheduled_automation,
           user: admin,
           action: "award_first_org_post_badge",
           service_name: "first_org_post_badge",
           action_config: {
             "badge_slug" => badge.slug,
             "organization_id" => organization.id
           },
           frequency: "daily",
           frequency_config: { "hour" => 9, "minute" => 0 })
  end

  before do
    sign_in admin
  end

  describe "GET #index" do
    it "lists only automations for the badge and batch-loads organization names in a single query",
       :aggregate_failures do
      other_badge = create(:badge, slug: "other-badge")
      other_automation = create(:scheduled_automation,
                                user: admin,
                                action: "award_first_org_post_badge",
                                action_config: {
                                  "badge_slug" => other_badge.slug,
                                  "organization_id" => organization.id
                                })
      second_org = create(:organization, name: "Second Org")
      automation
      create(:scheduled_automation,
             user: admin,
             action: "award_first_org_post_badge",
             service_name: "first_org_post_badge",
             action_config: {
               "badge_slug" => badge.slug,
               "organization_id" => second_org.id
             })
      create(:scheduled_automation,
             user: admin,
             action: "award_first_org_post_badge",
             service_name: "first_org_post_badge",
             action_config: {
               "badge_slug" => badge.slug,
               "organization_id" => 999_999
             })

      org_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:cached] || payload[:name] == "SCHEMA"
        next if payload[:sql].include?('"organization_memberships"') || payload[:sql].include?('"custom_domain"')

        org_queries << payload[:sql] if payload[:sql].start_with?('SELECT "organizations"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_badge_badge_automations_path(badge)
      end

      expect(response).to have_http_status(:success)
      expect(assigns(:badge)).to eq(badge)
      expect(assigns(:automations)).to include(automation)
      expect(assigns(:automations)).not_to include(other_automation)
      expect(assigns(:organizations)).to be_nil
      expect(org_queries.size).to eq(1)
      expect(response.body).to include(organization.name, second_org.name, "Unknown (ID: 999999)")
    end
  end

  describe "GET #new" do
    it "renders the form with the badge, default automation attributes, and organizations", :aggregate_failures do
      org1 = create(:organization, name: "Org 1")
      org2 = create(:organization, name: "Org 2")

      get new_admin_badge_badge_automation_path(badge)

      expect(response).to have_http_status(:success)
      expect(assigns(:badge)).to eq(badge)
      expect(assigns(:organizations)).to include(org1, org2)

      new_automation = assigns(:automation)
      expect(new_automation).to be_a_new(ScheduledAutomation)
      expect(new_automation.action).to eq("award_first_org_post_badge")
      expect(new_automation.service_name).to eq("first_org_post_badge")
      expect(new_automation.action_config["badge_slug"]).to eq(badge.slug)
      expect(new_automation.frequency).to eq("daily")
      expect(new_automation.enabled).to be(true)
    end
  end

  describe "POST #create" do
    let(:valid_params) do
      {
        scheduled_automation: {
          frequency: "daily",
          frequency_config: { "hour" => 10, "minute" => 30 },
          enabled: true
        },
        organization_id: organization.id
      }
    end

    context "with valid parameters" do
      it "creates the automation with expected attributes, redirects to index, and sets flash", :aggregate_failures do
        expect do
          post admin_badge_badge_automations_path(badge), params: valid_params
        end.to change(ScheduledAutomation, :count).by(1)

        created_automation = ScheduledAutomation.last
        expect(created_automation.user).to eq(admin)
        expect(created_automation.action).to eq("award_first_org_post_badge")
        expect(created_automation.service_name).to eq("first_org_post_badge")
        expect(created_automation.action_config["badge_slug"]).to eq(badge.slug)
        expect(created_automation.action_config["organization_id"]).to eq(organization.id.to_s)
        expect(created_automation.next_run_at).to be_present
        expect(response).to redirect_to(admin_badge_badge_automations_path(badge))
        expect(flash[:success]).to be_present
      end
    end

    context "with invalid parameters" do
      it "rejects missing organization or frequency and renders the new template with errors", :aggregate_failures do
        invalid_params = valid_params.deep_dup
        invalid_params[:organization_id] = nil

        expect do
          post admin_badge_badge_automations_path(badge), params: invalid_params
        end.not_to change(ScheduledAutomation, :count)

        invalid_params = valid_params.deep_dup
        invalid_params[:scheduled_automation][:frequency] = nil

        post admin_badge_badge_automations_path(badge), params: invalid_params
        expect(response).to render_template(:new)
        expect(assigns(:automation).errors).to be_present
      end
    end

    context "with different frequency types" do
      it "creates hourly and weekly automations with their frequency configs", :aggregate_failures do
        params = valid_params.deep_dup
        params[:scheduled_automation][:frequency] = "hourly"
        params[:scheduled_automation][:frequency_config] = { "minute" => 15 }

        post admin_badge_badge_automations_path(badge), params: params
        created_automation = ScheduledAutomation.last
        expect(created_automation.frequency).to eq("hourly")
        expect(created_automation.frequency_config["minute"]).to eq(15)

        params = valid_params.deep_dup
        params[:scheduled_automation][:frequency] = "weekly"
        params[:scheduled_automation][:frequency_config] = { "day_of_week" => 5, "hour" => 9, "minute" => 0 }

        post admin_badge_badge_automations_path(badge), params: params
        created_automation = ScheduledAutomation.last
        expect(created_automation.frequency).to eq("weekly")
        expect(created_automation.frequency_config["day_of_week"]).to eq(5)
      end
    end
  end

  describe "GET #edit" do
    it "returns success and assigns the automation", :aggregate_failures do
      get edit_admin_badge_badge_automation_path(badge, automation)
      expect(response).to have_http_status(:success)
      expect(assigns(:automation)).to eq(automation)
    end

    it "raises error if automation doesn't belong to badge" do
      other_badge = create(:badge)
      other_automation = create(:scheduled_automation,
                                user: admin,
                                action: "award_first_org_post_badge",
                                action_config: {
                                  "badge_slug" => other_badge.slug
                                })

      expect do
        get edit_admin_badge_badge_automation_path(badge, other_automation)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "skips loading organizations when editing an article_content automation", :aggregate_failures do
      article_automation = create(:scheduled_automation,
                                  user: admin,
                                  action: "award_article_content_badge",
                                  service_name: "article_content_badge",
                                  action_config: {
                                    "badge_slug" => badge.slug,
                                    "criteria" => "Detailed technical posts"
                                  })

      get edit_admin_badge_badge_automation_path(badge, article_automation)
      expect(response).to have_http_status(:success)
      expect(assigns(:organizations)).to be_nil
    end
  end

  describe "PATCH #update" do
    let(:update_params) do
      {
        scheduled_automation: {
          frequency: "weekly",
          frequency_config: { "day_of_week" => 1, "hour" => 14, "minute" => 0 },
          enabled: false
        },
        organization_id: organization.id
      }
    end

    context "with valid parameters" do
      it "updates attributes and schedule in one query, redirects to index, and sets flash", :aggregate_failures do
        new_org = create(:organization)
        params = update_params.merge(organization_id: new_org.id)
        original_user = automation.user
        original_next_run = automation.next_run_at

        update_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          next if payload[:cached] || payload[:name] == "SCHEMA"

          update_queries << payload[:sql] if payload[:sql].start_with?('UPDATE "scheduled_automations"')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          patch admin_badge_badge_automation_path(badge, automation), params: params
        end

        automation.reload
        expect(automation.frequency).to eq("weekly")
        expect(automation.enabled).to be(false)
        expect(automation.action_config["organization_id"]).to eq(new_org.id.to_s)
        expect(automation.action_config["badge_slug"]).to eq(badge.slug)
        expect(automation.user).to eq(original_user)
        expect(automation.next_run_at).not_to eq(original_next_run)
        expect(response).to redirect_to(admin_badge_badge_automations_path(badge))
        expect(flash[:success]).to be_present
        expect(update_queries.size).to eq(1)
        expect(assigns(:organizations)).to be_nil
      end
    end

    context "with invalid parameters" do
      it "renders the edit template with errors", :aggregate_failures do
        invalid_params = update_params.deep_dup
        invalid_params[:scheduled_automation][:frequency] = nil

        patch admin_badge_badge_automation_path(badge, automation), params: invalid_params
        expect(response).to render_template(:edit)
        expect(assigns(:automation).errors).to be_present
      end
    end
  end

  describe "DELETE #destroy" do
    it "deletes the automation, redirects to index, and shows a success message", :aggregate_failures do
      automation
      expect do
        delete admin_badge_badge_automation_path(badge, automation)
      end.to change(ScheduledAutomation, :count).by(-1)
      expect(response).to redirect_to(admin_badge_badge_automations_path(badge))
      expect(flash[:success]).to be_present
    end
  end

  describe "PATCH #toggle_enabled" do
    it "toggles enabled status, redirects to index, and shows a success message", :aggregate_failures do
      automation.update!(enabled: true)
      patch toggle_enabled_admin_badge_badge_automation_path(badge, automation)
      automation.reload
      expect(automation.enabled).to be(false)
      expect(response).to redirect_to(admin_badge_badge_automations_path(badge))
      expect(flash[:success]).to be_present
    end
  end

  describe "authorization" do
    context "when user is not an admin" do
      let(:regular_user) { create(:user, :without_profile, profile_image: nil) }

      before do
        sign_in regular_user
      end

      it "denies access to index" do
        expect do
          get admin_badge_badge_automations_path(badge)
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end
end
