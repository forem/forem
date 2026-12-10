require "rails_helper"

RSpec.describe "Onboardings" do
  let(:user) { create(:user, :without_profile, profile_image: nil, saw_onboarding: false) }

  describe "GET /onboarding" do
    it "redirects user if unauthenticated" do
      get onboarding_url
      expect(response).to redirect_to("/magic_links/new")
    end

    it "renders the onboarding container and community data attributes when authenticated", :aggregate_failures do
      sign_in user
      get onboarding_url

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(
        "onboarding-container",
        "Onboarding",
        "data-community-description",
        "data-community-logo",
        "data-community-background-color",
        "data-community-name",
        Settings::Community.community_description,
      )
    end
  end

  describe "GET /users_and_organizations" do
    it "returns empty, user-only, organization-only, and ordered combined follow suggestions", :aggregate_failures do
      sign_in user

      get users_and_organizations_onboarding_path
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])

      tag = create(:tag)
      other_user = create(:user)
      user.follow(tag)
      create(:article, user: other_user, tags: [tag.name], with_main_image: false)

      get users_and_organizations_onboarding_path
      expect(response.parsed_body.first).to include(
        "id" => other_user.id,
        "profile_image_url" => other_user.profile_image_url,
      )

      suggested_orgs = create_list(:organization, 2)
      allow(FeatureFlag).to receive(:enabled?).and_return(true)
      allow(Organizations::SuggestProminent).to receive(:call).and_return(suggested_orgs)
      allow(Users::SuggestProminent).to receive(:call).and_return([])

      get users_and_organizations_onboarding_path
      expect(response.parsed_body.pluck("id")).to match_array(suggested_orgs.map(&:id))
      expect(response.parsed_body.first.keys).to match_array(
        %w[id name username profile_image_url following summary type_identifier],
      )
      expect(response.parsed_body.first["profile_image_url"]).to eq(suggested_orgs.first.profile_image_url)

      suggested_users = [other_user, create(:user, profile_image: nil)]
      allow(Users::SuggestProminent).to receive(:call).and_return(suggested_users)

      get users_and_organizations_onboarding_path
      expect(response.parsed_body.pluck("id")).to eq(suggested_users.map(&:id) + suggested_orgs.map(&:id))
    end
  end

  describe "GET /onboarding/tags" do
    let(:headers) do
      {
        Accept: "application/json",
        "Content-Type": "application/json"
      }
    end

    before do
      sign_in user
      allow(Settings::General).to receive(:suggested_tags).and_return(%w[beginners javascript career])
    end

    it "returns tags with the correct json representation and edge caching surrogate key", :aggregate_failures do
      tag = create(:tag, name: Settings::General.suggested_tags.first)

      get tags_onboarding_path, headers: headers

      expect(response.parsed_body.size).to eq(1)
      response_tag = response.parsed_body.first
      expect(response_tag.keys).to match_array(OnboardingsController::TAG_ONBOARDING_ATTRIBUTES.map(&:to_s))
      expect(response_tag["id"]).to eq(tag.id)
      expect(response_tag["name"]).to eq(tag.name)
      expect(response_tag["taggings_count"]).to eq(tag.taggings_count)
      expect(response.headers["surrogate-key"].split.to_set).to eq(["tags", tag.record_key].to_set)
    end

    it "returns suggested and supported tags" do
      not_suggested_but_supported = create(:tag, name: "notsuggestedbutsupported", supported: true, suggested: false)
      neither_suggested_nor_supported = create(:tag, name: "definitelynotasuggestedtag", supported: false)

      get tags_onboarding_path, headers: headers

      expect(response.parsed_body.filter { |t| t["name"] == not_suggested_but_supported.name }).not_to be_empty
      expect(response.parsed_body.filter { |t| t["name"] == neither_suggested_nor_supported.name }).to be_empty
    end
  end

  describe "PATCH /onboarding" do
    context "when signed in" do
      let(:user) { create(:user, profile_image: nil, saw_onboarding: false) }

      before { sign_in user }

      it "updates user and profile onboarding attributes and validates blank username", :aggregate_failures do
        expect { patch "/onboarding", params: { user: { last_onboarding_page: "" } } }
          .not_to change { user.reload.last_onboarding_page }

        params = { user: { last_onboarding_page: "v2: personal info form", username: "test" } }
        expect { patch "/onboarding", params: params }.to change { user.reload.last_onboarding_page }

        expect { patch "/onboarding", params: { user: { username: "WilhuffTarkin" } } }
          .to change { user.reload.username }.to("wilhufftarkin")

        patch "/onboarding", params: { user: { username: "" } }
        expect(response).to have_http_status(:unprocessable_entity)

        expect { patch "/onboarding", params: { profile: { location: "Galactic Empire" } } }
          .to change { user.profile.reload.location }.to("Galactic Empire")

        patch "/onboarding", params: { user: { name: "Wilhuff Tarkin", summary: "Grand Moff" } }
        expect(response).to have_http_status(:ok)
        expect(user.reload.name).to eq("Wilhuff Tarkin")

        expect { patch "/onboarding", params: { profile: { summary: "Grand Moff" } } }
          .to change { user.profile.reload.summary }.to("Grand Moff")
      end
    end

    context "when signed out" do
      it "returns a not found error if user is not signed in" do
        patch "/onboarding.json", params: {}
        expect(response.parsed_body["error"]).to include("Please sign in")
      end
    end
  end

  describe "PATCH /onboarding/checkbox" do
    context "when signed in" do
      before { sign_in user }

      it "updates saw_onboarding boolean" do
        patch "/onboarding/checkbox.json", params: {}
        expect(user.saw_onboarding).to be(true)
      end

      it "updates checked_code_of_conduct and checked_terms_and_conditions" do
        patch "/onboarding/checkbox.json",
              params: {
                checked_code_of_conduct: "1",
                checked_terms_and_conditions: "1"
              }

        expect(user.checked_code_of_conduct).to be(true)
        expect(user.checked_terms_and_conditions).to be(true)
      end
    end

    context "when signed out" do
      it "returns a not found error if user is not signed in" do
        patch "/onboarding/checkbox.json", params: {}
        expect(response.parsed_body["error"]).to include("Please sign in")
      end
    end
  end

  describe "PATCH /onboarding/notifications" do
    before { sign_in user }

    it "updates onboarding checkbox" do
      user.update_column(:saw_onboarding, false)

      expect do
        patch notifications_onboarding_path(format: :json),
              params: { notifications: { tab: "notifications", email_newsletter: 1 } }
      end.to change { user.notification_setting.reload.email_newsletter }.from(false).to(true)
      expect(user.saw_onboarding).to be(true)
    end

    it "can toggle email_newsletter" do
      expect do
        patch notifications_onboarding_path(format: :json),
              params: { notifications: { tab: "notifications", email_newsletter: 1 } }
      end.to change { user.notification_setting.reload.email_newsletter }.from(false).to(true)

      expect do
        patch notifications_onboarding_path(format: :json),
              params: { notifications: { tab: "notifications", email_newsletter: 0 } }
      end.to change { user.notification_setting.reload.email_newsletter }.from(true).to(false)
    end

    it "can toggle email_digest_periodic" do
      expect do
        patch notifications_onboarding_path(format: :json),
              params: { notifications: { tab: "notifications", email_digest_periodic: 1 } }
      end.to change { user.notification_setting.reload.email_digest_periodic }.from(false).to(true)

      expect do
        patch notifications_onboarding_path(format: :json),
              params: { notifications: { tab: "notifications", email_digest_periodic: 0 } }
      end.to change { user.notification_setting.reload.email_digest_periodic }.from(true).to(false)
    end
  end

  describe "PATCH /onboarding/custom_actions" do
    let(:challenge_tag) { create(:tag, name: "devchallenge") }
    let(:education_tag) { create(:tag, name: "deved") }
    let(:featured_org) { create(:organization, username: "googleai") }

    before do
      sign_in user
      allow(FeatureFlag).to receive(:enabled?).with(:onboarding_custom_actions).and_return(true)
    end

    it "follows selected tags and organizations individually, together, and skips when false", :aggregate_failures do
      challenge_tag
      education_tag
      featured_org

      patch "/onboarding/custom_actions",
            params: { follow_challenges: false, follow_education_tracks: false, follow_featured_accounts: false },
            as: :json
      expect(response).to have_http_status(:ok)
      expect(user.following_tags).to be_empty
      expect(user.following_organizations).to be_empty

      [
        [{ follow_challenges: true }, challenge_tag, "ActsAsTaggableOn::Tag"],
        [{ follow_education_tracks: true }, education_tag, "ActsAsTaggableOn::Tag"],
        [{ follow_featured_accounts: true }, featured_org, "Organization"],
      ].each do |params, target, type|
        patch "/onboarding/custom_actions", params: params, as: :json
        expect(response).to have_http_status(:ok)
        expect(Follow.where(followable_id: target.id, followable_type: type, follower_id: user.id).size).to eq(1)
      end

      user.follows.delete_all
      patch "/onboarding/custom_actions",
            params: { follow_challenges: true, follow_education_tracks: true, follow_featured_accounts: true },
            as: :json
      expect(response).to have_http_status(:ok)
      expect(Follow.where(followable_type: "ActsAsTaggableOn::Tag", follower_id: user.id).count).to eq(2)
      expect(Follow.where(followable_type: "Organization", follower_id: user.id).count).to eq(1)
    end
  end
end
