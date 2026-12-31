require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/settings/ai_functions" do
  before_all { RequestStore.clear! }

  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }

  before do
    stub_const("Ai::Base::DEFAULT_KEY", "gemini-key")
  end

  describe "POST /admin/settings/ai_functions" do
    it "saves per-function model selections globally" do
      sign_in super_admin

      post admin_settings_ai_functions_path, params: {
        settings_ai_functions: {
          function_models: {
            article_spam_check: "jev",
            phishing_signup_check: "gemini_decision",
            comment_spam_check: "default",
            article_summary: "gemini_lite"
          }
        }
      }

      expect(response).to have_http_status(:ok)
      expect(Settings::AiFunctions.global_function_models)
        .to eq(
          "article_spam_check" => "jev",
          "phishing_signup_check" => "gemini_decision",
          "article_summary" => "gemini_lite",
        )
      expect(Ai::FunctionConfig.jev?(:article_spam_check)).to be(true)
      expect(Ai::FunctionConfig.decision?(:phishing_signup_check)).to be(true)
    end

    it "drops options a function does not support" do
      sign_in super_admin

      post admin_settings_ai_functions_path, params: {
        settings_ai_functions: {
          function_models: {
            article_summary: "jev",
            context_note: "gemini_decision",
            article_spam_check: "bogus"
          }
        }
      }

      expect(response).to have_http_status(:ok)
      expect(Settings::AiFunctions.global_function_models).to eq({})
    end

    it "saves the spam escalation threshold alongside the selections" do
      sign_in super_admin

      post admin_settings_ai_functions_path, params: {
        settings_ai_functions: {
          spam_escalation_threshold: "0.5",
          function_models: { spam_escalation: "gemini_decision" }
        }
      }

      expect(response).to have_http_status(:ok)
      expect(Settings::AiFunctions.global_spam_escalation_threshold).to eq(0.5)
      expect(Ai::FunctionConfig.decision?(:spam_escalation)).to be(true)
    end

    it "saves the appeal auto-unflag threshold globally even when subforem_id is set" do
      sign_in super_admin
      RequestStore.store[:subforem_id] = 42

      post admin_settings_ai_functions_path, params: {
        settings_ai_functions: {
          appeal_auto_unflag_threshold: "0.84",
          function_models: { appeal_assessment: "gemini_pro" }
        }
      }

      expect(response).to have_http_status(:ok)
      RequestStore.store[:subforem_id] = nil
      expect(Settings::General.appeal_auto_unflag_threshold).to eq(0.84)
      expect(Settings::AiFunctions.global_function_models).to eq("appeal_assessment" => "gemini_pro")
    ensure
      RequestStore.store[:subforem_id] = nil
    end

    it "rejects an invalid threshold without saving the selections" do
      sign_in super_admin

      post admin_settings_ai_functions_path, params: {
        settings_ai_functions: { spam_escalation_threshold: "2", function_models: { spam_escalation: "jev" } }
      }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(Settings::AiFunctions.global_function_models).to eq({})
      expect(Settings::AiFunctions.global_spam_escalation_threshold).to eq(0.3)
    end

    it "rejects an invalid appeal auto-unflag threshold without saving the selections" do
      sign_in super_admin

      post admin_settings_ai_functions_path, params: {
        settings_ai_functions: {
          appeal_auto_unflag_threshold: "2.0",
          function_models: { appeal_assessment: "gemini_pro" }
        }
      }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(Settings::AiFunctions.global_function_models).to eq({})
      expect(Settings::General.appeal_auto_unflag_threshold).to eq(1.01)
    end

    it "is only available to super admins" do
      sign_in admin

      expect do
        post admin_settings_ai_functions_path, params: {
          settings_ai_functions: { function_models: { article_spam_check: "jev" } }
        }
      end.to raise_error(Pundit::NotAuthorizedError)
      expect(Settings::AiFunctions.global_function_models).to eq({})
    end
  end

  describe "GET /admin/customization/config" do
    it "renders a model picker for each configurable function, threshold, and flag appeal rate limit fields",
       :aggregate_failures do
      Settings::AiFunctions.set_global_function_models("content_moderation" => "jev")
      sign_in super_admin

      get admin_config_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("AI Models")
      expect(response.body).to include("settings_ai_functions[function_models][content_moderation]")
      expect(response.body).to include("Gemini Decision: #{Ai::GeminiDecision::Client::DEFAULT_MODEL}")
      expect(response.body).to include("TypeSafe Jev: #{Ai::TypeSafe::Client::DEFAULT_MODEL}")
      expect(response.body).to include("settings_ai_functions[function_models][spam_escalation]")
      expect(response.body).to include("settings_ai_functions[spam_escalation_threshold]")
      expect(response.body).to include("settings_ai_functions[appeal_auto_unflag_threshold]")
      expect(response.body).to include("settings_rate_limit[flag_appeal_creation]")
      expect(response.body).not_to include("settings_ai_functions[function_models][embeddings]")
    end
  end
end
