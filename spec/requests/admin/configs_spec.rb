require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/customization/config" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  describe "POST /admin/customization/config as a user" do
    before do
      sign_in(user)
    end

    it "bars the regular user to access" do
      expect { post admin_settings_general_settings_path, params: {} }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  # rubocop:disable RSpec/NestedGroups
  describe "POST /admin/customization/config" do
    context "when admin has typical admin permissions but not super admin" do
      before do
        sign_in(admin)
      end

      it "does not allow user to update config" do
        expected_image_url = "https://dummyimage.com/300x300.png"
        expect do
          post admin_settings_general_settings_path, params: {
            settings_general: { favicon_url: expected_image_url }
          }
        end.to raise_error Pundit::NotAuthorizedError
      end
    end

    context "when admin has full permissions including super" do
      before do
        sign_in(super_admin)
      end

      it "purges robots when a privacy update persists alongside an invalid setting" do
        allow(Settings::UserExperience).to receive(:public).and_call_original
        allow(EdgeCache::PurgeByKey).to receive(:call)
        post admin_settings_user_experiences_path, params: {
          settings_user_experience: { public: "false", feed_style: "invalid" }
        }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(Settings::UserExperience.public).to be(false)
        expect(EdgeCache::PurgeByKey).to have_received(:call).with("robots_page", fallback_paths: "/robots.txt")
      end

      it "updates settings admin action taken and expires cached agent guidance", :aggregate_failures do
        allow(EdgeCache::PurgeByKey).to receive(:call)

        expect do
          post admin_settings_general_settings_path, params: {
            settings_general: { health_check_token: "token" }
          }
        end.to change(Settings::General, :admin_action_taken_at)

        expect(EdgeCache::PurgeByKey).to have_received(:call).with("llms_page", fallback_paths: "/llms.txt")
      end

      describe "API tokens" do
        it "updates health_check_token and video_encoder_key", :aggregate_failures do
          token = rand(20).to_s
          post admin_settings_general_settings_path, params: {
            settings_general: { health_check_token: token, video_encoder_key: "123abc" }
          }
          expect(Settings::General.health_check_token).to eq(token)
          expect(Settings::General.video_encoder_key).to eq("123abc")
        end
      end

      describe "Authentication" do
        let(:provider) { "twitter" }

        before do
          allow(Authentication::Providers).to receive(:available).and_return([provider])
        end

        it "updates authentication providers, domain allow-list, email auth, and invite-only settings",
           :aggregate_failures do
          post admin_settings_authentications_path, params: {
            settings_authentication: {
              "#{provider}_key": "someKey",
              "#{provider}_secret": "someSecret",
              auth_providers_to_enable: provider,
              allowed_registration_email_domains: "dev.to, forem.com, forem.dev",
              display_email_domain_allow_list_publicly: true,
              allow_email_password_registration: true,
              invite_only_mode: true
            }
          }
          expect(Settings::Authentication.providers).to eq([provider])
          expect(Settings::Authentication.allowed_registration_email_domains).to eq(%w[dev.to forem.com forem.dev])
          expect(Settings::Authentication.display_email_domain_allow_list_publicly).to be(true)
          expect(Settings::Authentication.allow_email_password_registration).to be(true)
          expect(Settings::Authentication.allow_email_password_login).to be(true)
          expect(Settings::Authentication.invite_only_mode).to be(true)

          Settings::Authentication.providers = []
          post admin_settings_authentications_path, params: {
            settings_authentication: {
              "#{provider}_key": "someKey",
              "#{provider}_secret": "someSecret",
              auth_providers_to_enable: "#{provider}, '', nil",
              allowed_registration_email_domains: "dev.to, foremcom, forem.dev",
              allow_email_password_registration: false,
              invite_only_mode: false
            }
          }
          expect(Settings::Authentication.providers).to eq([provider])
          expect(Settings::Authentication.allowed_registration_email_domains).not_to eq(%w[dev.to foremcom forem.dev])
          expect(Settings::Authentication.allow_email_password_registration).to be(false)
          expect(Settings::Authentication.allow_email_password_login).to be(true)
          expect(Settings::Authentication.invite_only_mode).to be(false)

          allow(Settings::Authentication).to receive(:"#{provider}_secret").and_return(nil)
          post admin_settings_authentications_path, params: {
            settings_authentication: {
              "#{provider}_key": "someKey",
              "#{provider}_secret": "",
              auth_providers_to_enable: provider
            }
          }
          expect(Settings::Authentication.providers).to eq([])
        end
      end

      describe "Campaigns" do
        it "sets articles_expiry_time" do
          post admin_settings_campaigns_path, params: {
            settings_campaign: { articles_expiry_time: 4 }
          }
          expect(Settings::Campaign.articles_expiry_time).to eq(4)
        end
      end

      describe "Community Content" do
        it "updates community settings and expires cached agent guidance", :aggregate_failures do
          allow(EdgeCache::PurgeByKey).to receive(:call)
          allow(Settings::Community).to receive(:community_description).and_call_original
          description = "Hey hey #{rand(100)}"
          name_magoo = "Hey hey #{rand(100)}"
          tagline = "Hey hey #{rand(100)}"

          post admin_settings_communities_path, params: {
            settings_community: {
              community_description: description,
              community_name: name_magoo,
              member_label: "developer",
              copyright_start_year: "2018",
              tagline: tagline,
              staff_user_id: 22
            }
          }

          expect(EdgeCache::PurgeByKey).to have_received(:call).with("llms_page", fallback_paths: "/llms.txt")
          expect(Settings::Community.community_description).to eq(description)
          expect(Settings::Community.community_name).to eq(name_magoo)
          expect(Settings::Community.member_label).to eq("developer")
          expect(Settings::Community.copyright_start_year).to eq(2018)
          expect(Settings::Community.tagline).to eq(tagline)
          expect(Settings::Community.staff_user_id).to eq(22)
        end
      end

      describe "Emails" do
        it "does not update the default email address" do
          post admin_settings_general_settings_path, params: {
            settings_general: { email_addresses: { default: "random@example.com" } }
          }

          expect(ForemInstance.email).not_to eq("random@example.com")
        end
      end

      describe "Email digest frequency" do
        it "updates periodic_email_digest" do
          post admin_settings_general_settings_path, params: {
            settings_general: { periodic_email_digest: 1 }
          }
          expect(Settings::General.periodic_email_digest).to eq(1)
        end
      end

      describe "Google Analytics Reporting" do
        it "updates ga_analytics_4_id" do
          post admin_settings_general_settings_path, params: {
            settings_general: { ga_analytics_4_id: "G-TEST1234" }
          }
          expect(Settings::General.ga_analytics_4_id).to eq("G-TEST1234")
        end
      end

      describe "Images" do
        it "updates valid image URLs and rejects invalid ones", :aggregate_failures do
          expect(Settings::General.main_social_image).to eq(URL.local_image("social-media-cover.png"))
          default_logo = Settings::General.get_default(:logo_png)

          png_url = "https://dummyimage.com/300x300.png"
          expect do
            post admin_settings_general_settings_path, params: {
              settings_general: { main_social_image: png_url, favicon_url: png_url, logo_png: png_url }
            }
          end.to change(Settings::General, :logo_png).from(default_logo).to(png_url)
          expect(Settings::General.main_social_image).to eq(png_url)
          expect(Settings::General.favicon_url).to eq(png_url)

          extensionless_url = "https://dummyimage.com/300x300"
          post admin_settings_general_settings_path, params: {
            settings_general: { main_social_image: extensionless_url, logo_png: extensionless_url }
          }
          expect(Settings::General.main_social_image).to eq(extensionless_url)
          expect(Settings::General.logo_png).to eq(extensionless_url)

          expect do
            post admin_settings_general_settings_path, params: {
              settings_general: { main_social_image: "![logo_lowres]https://dummyimage.com/300x300" }
            }
          end.not_to change(Settings::General, :main_social_image)

          expect do
            post admin_settings_general_settings_path, params: {
              settings_general: { logo_png: "![logo_lowres]https://dummyimage.com/300x300.png" }
            }
          end.not_to change(Settings::General, :logo_png)
        end
      end

      describe "Data Exports" do
        it "updates export_images_max_size_mb and rejects invalid values", :aggregate_failures do
          post admin_settings_general_settings_path, params: {
            settings_general: { export_images_max_size_mb: "250" }
          }
          expect(response).to have_http_status(:ok)
          expect(Settings::General.export_images_max_size_mb).to eq(250)

          post admin_settings_general_settings_path, params: {
            settings_general: { export_images_max_size_mb: "0" }
          }
          expect(response).to have_http_status(:unprocessable_entity)
          expect(Settings::General.export_images_max_size_mb).to eq(250)

          post admin_settings_general_settings_path, params: {
            settings_general: { export_images_max_size_mb: (Settings::General::MAX_EXPORT_IMAGES_MAX_SIZE_MB + 1).to_s }
          }
          expect(response).to have_http_status(:unprocessable_entity)
          expect(Settings::General.export_images_max_size_mb).to eq(250)
        end
      end

      describe "Mascot" do
        it "updates mascot_user_id and mascot_image_url", :aggregate_failures do
          default_image_url = Settings::General.get_default(:mascot_image_url)
          expected_image_url = "https://dummyimage.com/300x300.png"
          expect do
            post admin_settings_general_settings_path, params: {
              settings_general: { mascot_user_id: 2, mascot_image_url: expected_image_url }
            }
          end.to change(Settings::General, :mascot_image_url).from(default_image_url).to(expected_image_url)
          expect(Settings::General.mascot_user_id).to eq(2)
        end
      end

      describe "Meta Keywords" do
        it "updates meta keywords" do
          expected_keywords = { "default" => "software, people", "article" => "user, experience", "tag" => "bye" }
          post admin_settings_general_settings_path, params: {
            settings_general: { meta_keywords: expected_keywords }
          }
          expect(Settings::General.meta_keywords[:default]).to eq("software, people")
          expect(Settings::General.meta_keywords[:article]).to eq("user, experience")
          expect(Settings::General.meta_keywords[:tag]).to eq("bye")
        end
      end

      describe "Monetization" do
        it "updates stripe configs" do
          post admin_settings_general_settings_path, params: {
            settings_general: {
              stripe_api_key: "sk_live_yo",
              stripe_publishable_key: "pk_live_haha"
            }
          }
          expect(Settings::General.stripe_api_key).to eq("sk_live_yo")
          expect(Settings::General.stripe_publishable_key).to eq("pk_live_haha")
        end

        it "updates the regions that allow anonymous tracking and purges cached billboard responses" do
          allow(EdgeCache::PurgeByKey).to receive(:call)
          expect(Settings::General.geos_with_allowed_anonymous_tracking).to eq([])

          post admin_settings_general_settings_path, params: {
            settings_general: { geos_with_allowed_anonymous_tracking: "US, CA-ON" }
          }
          expect(Settings::General.geos_with_allowed_anonymous_tracking).to eq(%w[US CA-ON])
          expect(EdgeCache::PurgeByKey).to have_received(:call).with("billboard_responses").once

          post admin_settings_general_settings_path, params: {
            settings_general: { geos_with_allowed_anonymous_tracking: "US, CA-ON", stripe_api_key: "sk_live_yo" }
          }
          expect(EdgeCache::PurgeByKey).to have_received(:call).with("billboard_responses").once
        end
      end

      describe "Newsletter" do
        it "updates mailchimp settings", :aggregate_failures do
          post admin_settings_general_settings_path, params: {
            settings_general: {
              mailchimp_api_key: "api-key",
              mailchimp_newsletter_id: "news-id",
              mailchimp_tag_moderators_id: "tag-mod-id",
              mailchimp_community_moderators_id: "comm-mod-id"
            }
          }
          expect(Settings::General.mailchimp_api_key).to eq("api-key")
          expect(Settings::General.mailchimp_newsletter_id).to eq("news-id")
          expect(Settings::General.mailchimp_tag_moderators_id).to eq("tag-mod-id")
          expect(Settings::General.mailchimp_community_moderators_id).to eq("comm-mod-id")
        end
      end

      describe "Onboarding" do
        it "removes spaces and downcases suggested_tags" do
          post admin_settings_general_settings_path, params: {
            settings_general: { suggested_tags: "hey, haha,hoHo, Bobo Fofo" }
          }
          expect(Settings::General.suggested_tags).to eq(%w[hey haha hoho bobofofo])
        end

        it "enables and disables display_sidebar_onboarding_checklist", :aggregate_failures do
          post admin_settings_general_settings_path, params: {
            settings_general: { display_sidebar_onboarding_checklist: "1" }
          }
          expect(Settings::General.display_sidebar_onboarding_checklist).to be(true)

          post admin_settings_general_settings_path, params: {
            settings_general: { display_sidebar_onboarding_checklist: "0" }
          }
          expect(Settings::General.display_sidebar_onboarding_checklist).to be(false)
        end
      end

      describe "Rate Limits and spam" do
        it "updates rate limits and spam_trigger_terms", :aggregate_failures do
          updates = {
            follow_count_daily: 3, comment_creation: 3, mention_creation: 10,
            published_article_creation: 3, published_article_antispam_creation: 3,
            organization_creation: 3, image_upload: 3, email_recipient: 3,
            user_subscription_creation: 1, article_update: 3, user_update: 3,
            feedback_message_creation: 3, listing_creation: 3, reaction_creation: 3,
            send_email_confirmation: 3
          }
          (updates.keys - [:user_update]).each do |key|
            expect(Settings::RateLimit.public_send(key)).to eq(Settings::RateLimit.get_default(key))
          end

          post admin_settings_rate_limits_path, params: {
            settings_rate_limit: updates.merge(spam_trigger_terms: "hey, pokemon go hack")
          }

          updates.each { |key, value| expect(Settings::RateLimit.public_send(key)).to eq(value) }
          expect(Settings::RateLimit.spam_trigger_terms).to eq(["hey", "pokemon go hack"])
        end

        it "updates recaptcha_site_key and recaptcha_secret_key" do
          site_key = "hi-ho"
          secret_key = "lets-go"
          post admin_settings_authentications_path, params: {
            settings_authentication: { recaptcha_site_key: site_key, recaptcha_secret_key: secret_key }
          }
          expect(Settings::Authentication.recaptcha_site_key).to eq site_key
          expect(Settings::Authentication.recaptcha_secret_key).to eq secret_key
        end
      end

      describe "Social Media" do
        it "updates social_media_handles" do
          expected_handle = { "facebook" => "tpd", "github" => "", "instagram" => "", "twitch" => "", "twitter" => "" }
          post admin_settings_general_settings_path, params: {
            settings_general: { social_media_handles: expected_handle }
          }
          expect(Settings::General.social_media_handles[:facebook]).to eq("tpd")
          expect(Settings::General.social_media_handles[:github]).to eq("")
        end

        describe "twitter_hashtag" do
          twitter_hashtag = "#DEVCommunity"
          params = {
            settings_general: { twitter_hashtag: twitter_hashtag }
          }

          it "updates the twitter hashtag" do
            post admin_settings_general_settings_path, params: params
            expect(Settings::General.twitter_hashtag.to_s).to eq twitter_hashtag
          end
        end
      end

      describe "SMTP configs" do
        after { Settings::SMTP.clear_cache }

        it "updates and unsets SMTP configs back to defaults", :aggregate_failures do
          post admin_settings_smtp_settings_path, params: {
            settings_smtp: { "address" => "smtp.example.com", "port" => "1234" }
          }
          expect(Settings::SMTP.address).to eq("smtp.example.com")
          expect(Settings::SMTP.port).to eq(1234)

          default_address = ApplicationConfig["SMTP_ADDRESS"].presence
          default_port = (ApplicationConfig["SMTP_PORT"].presence || 25).to_i
          post admin_settings_smtp_settings_path, params: {
            settings_smtp: { "address" => "", "port" => "" }
          }
          expect(Settings::SMTP.address).to eq(default_address)
          expect(Settings::SMTP.port).to eq(default_port)
        end
      end

      describe "Tags" do
        it "removes spaces, downcases, and creates missing sidebar_tags", :aggregate_failures do
          post admin_settings_general_settings_path, params: {
            settings_general: { sidebar_tags: "hey, haha,hoHo, Bobo Fofo" }
          }
          expect(Settings::General.sidebar_tags).to eq(%w[hey haha hoho bobofofo])
          expect(Tag.find_by(name: "bobofofo")).to be_valid
        end

        it "clears sidebar_tags to an empty array even when a legacy global setting exists", :aggregate_failures do
          subforem = create(:subforem, domain: "dev-sidebar.example.com")
          Settings::General.set_sidebar_tags(%w[discuss watercooler], subforem_id: nil)

          host! subforem.domain
          post admin_settings_general_settings_path, params: {
            settings_general: { sidebar_tags: "" }
          }

          expect(response).to have_http_status(:ok)
          expect(Settings::General.sidebar_tags(subforem_id: subforem.id)).to eq([])

          get admin_config_path
          expect(response).to have_http_status(:ok)
          expect(response.body).to include('name="settings_general[sidebar_tags]"')
          expect(response.body).not_to include('value="discuss,watercooler"')
        end
      end

      describe "User Experience" do
        it "updates sticky feed, score, visibility, directory, and brand color settings and rejects invalid hex values",
           :aggregate_failures do
          allow(Settings::UserExperience).to receive(:public).and_call_original
          default_directory = Settings::UserExperience.get_default(:display_in_directory)
          default_award_score = Settings::UserExperience.get_default(:award_tag_minimum_score)

          expect do
            post admin_settings_user_experiences_path, params: {
              settings_user_experience: {
                feed_config_sticky_hours: 24, feed_config_sticky_percentage: 75,
                feed_config_repeat_visit_minutes: 45,
                feed_style: "basic", feed_strategy: "large_forem_experimental",
                tag_feed_minimum_score: 3, home_feed_minimum_score: 5,
                primary_brand_color_hex: "#0a0a0a", public: true,
                display_in_directory: false, award_tag_minimum_score: 200
              }
            }
          end.to change(Settings::UserExperience, :display_in_directory).from(default_directory).to(false)
            .and change(Settings::UserExperience, :award_tag_minimum_score).from(default_award_score).to(200)

          expect(response).to have_http_status(:ok)
          expect(Settings::UserExperience.feed_config_sticky_hours).to eq(24)
          expect(Settings::UserExperience.feed_config_sticky_percentage).to eq(75)
          expect(Settings::UserExperience.feed_config_repeat_visit_minutes).to eq(45)
          expect(Settings::UserExperience.feed_style).to eq("basic")
          expect(Settings::UserExperience.feed_strategy).to eq("large_forem_experimental")
          expect(Settings::UserExperience.tag_feed_minimum_score).to eq(3)
          expect(Settings::UserExperience.home_feed_minimum_score).to eq(5)
          expect(Settings::UserExperience.primary_brand_color_hex).to eq("#0a0a0a")
          expect(Settings::UserExperience.public).to be(true)

          post admin_settings_user_experiences_path, params: { settings_user_experience: { public: false } }
          expect(Settings::UserExperience.public).to be(false)

          ["#bd746f", "0a0a0a"].each do |invalid_hex|
            post admin_settings_user_experiences_path, params: {
              settings_user_experience: { primary_brand_color_hex: invalid_hex }
            }
            expect(Settings::UserExperience.primary_brand_color_hex).not_to eq(invalid_hex)
          end
        end
      end

      describe "Credits" do
        it "updates the credit prices", :aggregate_failures do
          original_prices = Settings::General.get_default(:credit_prices_in_cents)
          Settings::General.credit_prices_in_cents = original_prices

          Settings::General.credit_prices_in_cents.each_key do |size|
            new_prices = original_prices.merge(size => 123)
            expect do
              post admin_settings_general_settings_path, params: {
                settings_general: { credit_prices_in_cents: new_prices }
              }
            end.to change { Settings::General.credit_prices_in_cents[size] }.from(original_prices[size.to_sym]).to(123)
          end
        end
      end

      describe "AI Disclosure" do
        it "defaults enable_ai_disclosure to false and updates it to true", :aggregate_failures do
          expect(Settings::General.enable_ai_disclosure).to be(false)

          post admin_settings_general_settings_path, params: {
            settings_general: { enable_ai_disclosure: "1" }
          }
          expect(Settings::General.enable_ai_disclosure).to be(true)
        end
      end

      describe "Post and Comment Permissions" do
        it "renders data export and post/comment creation settings on the config page", :aggregate_failures do
          get admin_config_path

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("settings_general[export_images_max_size_mb]")
          expect(response.body).to include("Post and Comment Permissions")
          expect(response.body).to include("settings_general_limit_post_creation_to_admins")
          expect(response.body).to include("settings_general_limit_comment_creation_to_admins")
        end

        it "defaults both limits to false and updates them to true", :aggregate_failures do
          expect(Settings::General.limit_post_creation_to_admins).to be(false)
          expect(Settings::General.limit_comment_creation_to_admins).to be(false)

          post admin_settings_general_settings_path, params: {
            settings_general: {
              limit_post_creation_to_admins: "1",
              limit_comment_creation_to_admins: "1"
            }
          }
          expect(Settings::General.limit_post_creation_to_admins).to be(true)
          expect(FeatureFlag.enabled?(:limit_post_creation_to_admins)).to be(true)
          expect(Settings::General.limit_comment_creation_to_admins).to be(true)
        end

        it "redirects legacy /admin/content_manager/spaces path to /admin/customization/config" do
          get "/admin/content_manager/spaces"
          expect(response).to redirect_to("/admin/customization/config")
        end
      end
    end
  end
  # rubocop:enable RSpec/NestedGroups
end
