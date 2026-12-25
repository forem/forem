require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "OrganizationProfilePins" do
  before_all { RequestStore.clear! }

  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:admin, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:member, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:outsider, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:articles) do
    Array.new(6) do
      create(:article, organization: organization, user: admin, with_tags: false, with_main_image: false)
    end
  end

  before_all do
    create(:organization_membership, organization: organization, user: admin, type_of_user: "admin")
    create(:organization_membership, organization: organization, user: member, type_of_user: "member")
  end

  let(:article) { articles.first }

  describe "POST /:slug/profile_pins" do
    context "when signed in as an organization admin" do
      before { sign_in admin }

      it "creates an organization pin for an article belonging to the organization" do
        article
        allow(EdgeCache::PurgeByKey).to receive(:call)
        post "/#{organization.slug}/profile_pins", params: { profile_pin: { pinnable_id: article.id } }
        pin = ProfilePin.last
        expect(pin.pinnable_id).to eq(article.id)
        expect(pin.profile_type).to eq("Organization")
        expect(pin.profile_id).to eq(organization.id)
        expect(EdgeCache::PurgeByKey).to have_received(:call)
          .with(organization.record_key, fallback_paths: organization.path)
      end

      it "allows only five pins per organization" do
        articles.each do |a|
          post "/#{organization.slug}/profile_pins", params: { profile_pin: { pinnable_id: a.id } }
        end
        expect(organization.reload.profile_pins.size).to eq(5)
      end

      it "does not pin an article that belongs to a different organization" do
        other_org_article = create(
          :article, organization: create(:organization), user: admin, with_tags: false, with_main_image: false
        )
        post "/#{organization.slug}/profile_pins", params: { profile_pin: { pinnable_id: other_org_article.id } }
        expect(organization.reload.profile_pins.size).to eq(0)
      end
    end

    context "when signed in as a regular organization member (not admin)" do
      before { sign_in member }

      it "is not authorized" do
        expect do
          post "/#{organization.slug}/profile_pins", params: { profile_pin: { pinnable_id: article.id } }
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when signed in as a user unaffiliated with the organization" do
      before { sign_in outsider }

      it "is not authorized" do
        expect do
          post "/#{organization.slug}/profile_pins", params: { profile_pin: { pinnable_id: article.id } }
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when not signed in" do
      it "does not create a pin and redirects away" do
        post "/#{organization.slug}/profile_pins", params: { profile_pin: { pinnable_id: article.id } }
        expect(response).to have_http_status(:redirect)
        expect(ProfilePin.count).to eq(0)
      end
    end
  end

  describe "DELETE /:slug/profile_pins/:id" do
    it "removes the organization's pin" do
      sign_in admin
      pin = create(:profile_pin, :for_organization, pinnable: article, profile: organization)
      delete "/#{organization.slug}/profile_pins/#{pin.id}"
      expect(ProfilePin.exists?(pin.id)).to be false
    end
  end
end
