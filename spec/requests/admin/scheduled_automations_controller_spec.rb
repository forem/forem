require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Admin::ScheduledAutomationsController do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:subforem, refind: true) { create(:subforem) }
  let_it_be(:bot, refind: true) { create(:user, :without_profile, profile_image: nil, type_of: :community_bot) }
  let(:automation) { create(:scheduled_automation, user: bot) }

  before do
    sign_in admin
  end

  describe "GET #index" do
    it "returns success and assigns automations", :aggregate_failures do
      automation
      get admin_subforem_community_bot_scheduled_automations_path(subforem, bot)
      expect(response).to have_http_status(:success)
      expect(assigns(:automations)).to include(automation)
    end
  end

  describe "GET #new" do
    it "returns success and builds a new automation", :aggregate_failures do
      get new_admin_subforem_community_bot_scheduled_automation_path(subforem, bot)
      expect(response).to have_http_status(:success)
      expect(assigns(:automation)).to be_a_new(ScheduledAutomation)
    end
  end

  describe "POST #create" do
    let(:valid_params) do
      {
        scheduled_automation: {
          frequency: "daily",
          frequency_config: { hour: "9", minute: "0" },
          action: "create_draft",
          action_config: { repo_name: "forem/forem", days_ago: "7" },
          service_name: "github_repo_recap",
          additional_instructions: "Test instructions"
        }
      }
    end

    # Per-frequency schedule calculation (hourly/daily/weekly/custom_interval)
    # is covered in spec/models/scheduled_automation_spec.rb.
    context "with valid parameters" do
      it "creates the automation, normalizes frequency_config, sets next_run_at, and redirects", :aggregate_failures do
        expect do
          post admin_subforem_community_bot_scheduled_automations_path(subforem, bot),
               params: valid_params
        end.to change(ScheduledAutomation, :count).by(1)

        created_automation = ScheduledAutomation.last
        expect(created_automation.frequency_config["hour"]).to eq(9)
        expect(created_automation.frequency_config["minute"]).to eq(0)
        expect(created_automation.next_run_at).to be_present
        expect(response).to redirect_to(
          admin_subforem_community_bot_scheduled_automations_path(subforem, bot),
        )
        expect(flash[:success]).to eq("Scheduled automation created successfully!")
      end
    end

    context "with invalid parameters" do
      let(:invalid_params) do
        {
          scheduled_automation: {
            frequency: "daily",
            frequency_config: {}, # Missing required hour and minute
            action: "create_draft",
            service_name: "github_repo_recap"
          }
        }
      end

      it "does not create an automation, renders new, and sets an error flash", :aggregate_failures do
        expect do
          post admin_subforem_community_bot_scheduled_automations_path(subforem, bot),
               params: invalid_params
        end.not_to change(ScheduledAutomation, :count)

        expect(response).to render_template(:new)
        expect(flash.now[:error]).to be_present
      end
    end
  end

  describe "GET #edit" do
    it "returns success" do
      get edit_admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation)
      expect(response).to have_http_status(:success)
    end
  end

  describe "PATCH #update" do
    let(:update_params) do
      {
        scheduled_automation: {
          frequency: "hourly",
          frequency_config: { minute: "30" },
          additional_instructions: "Updated instructions"
        }
      }
    end

    context "with valid parameters" do
      it "updates the automation, recalculates next_run_at, redirects, and sets flash", :aggregate_failures do
        original_next_run = automation.next_run_at
        patch admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation),
              params: update_params

        automation.reload
        expect(automation.frequency).to eq("hourly")
        expect(automation.additional_instructions).to eq("Updated instructions")
        expect(automation.next_run_at).not_to eq(original_next_run)
        expect(response).to redirect_to(
          admin_subforem_community_bot_scheduled_automations_path(subforem, bot),
        )
        expect(flash[:success]).to eq("Scheduled automation updated successfully!")
      end
    end

    context "when only additional_instructions change" do
      let(:non_frequency_params) do
        {
          scheduled_automation: {
            additional_instructions: "Different instructions"
          }
        }
      end

      it "does not recalculate next_run_at" do
        original_next_run_at = 3.days.from_now.change(usec: 0)
        automation.update_column(:next_run_at, original_next_run_at)

        patch admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation),
              params: non_frequency_params

        expect(automation.reload.additional_instructions).to eq("Different instructions")
        expect(automation.next_run_at).to eq(original_next_run_at)
      end

      it "does not postpone an overdue run when the form resubmits the unchanged schedule as strings" do
        overdue_next_run_at = 5.minutes.ago.change(usec: 0)
        automation.update_column(:next_run_at, overdue_next_run_at)

        patch admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation),
              params: {
                scheduled_automation: {
                  frequency: "daily",
                  frequency_config: { hour: "9", minute: "0" },
                  additional_instructions: "Different instructions"
                }
              }

        expect(automation.reload.additional_instructions).to eq("Different instructions")
        expect(automation.next_run_at).to eq(overdue_next_run_at)
      end
    end

    context "with invalid parameters" do
      let(:invalid_params) do
        {
          scheduled_automation: {
            frequency: "hourly",
            frequency_config: { minute: "999" } # Invalid minute
          }
        }
      end

      it "does not update the automation and renders edit", :aggregate_failures do
        original_frequency = automation.frequency
        patch admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation),
              params: invalid_params
        automation.reload
        expect(automation.frequency).to eq(original_frequency)
        expect(response).to render_template(:edit)
      end
    end
  end

  describe "DELETE #destroy" do
    it "destroys the automation, redirects to index, and sets a success flash", :aggregate_failures do
      automation
      expect do
        delete admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation)
      end.to change(ScheduledAutomation, :count).by(-1)

      expect(response).to redirect_to(
        admin_subforem_community_bot_scheduled_automations_path(subforem, bot),
      )
      expect(flash[:success]).to eq("Scheduled automation deleted successfully!")
    end
  end

  describe "PATCH #toggle_enabled" do
    let(:toggle_path) do
      toggle_enabled_admin_subforem_community_bot_scheduled_automation_path(subforem, bot, automation)
    end

    it "disables and enables the automation and redirects to index", :aggregate_failures do
      automation.update_column(:enabled, true)
      patch toggle_path
      expect(automation.reload.enabled).to be(false)
      expect(flash[:success]).to eq("Automation disabled successfully!")
      expect(response).to redirect_to(admin_subforem_community_bot_scheduled_automations_path(subforem, bot))

      patch toggle_path
      expect(automation.reload.enabled).to be(true)
      expect(flash[:success]).to eq("Automation enabled successfully!")
      expect(response).to redirect_to(admin_subforem_community_bot_scheduled_automations_path(subforem, bot))
    end
  end
end
