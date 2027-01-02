require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ProfilePin do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "validations" do
    let_it_be(:organization, refind: true) { create(:organization) }
    let_it_be(:org_articles) do
      Array.new(6) do
        create(:article, organization: organization, user: user, with_tags: false, with_main_image: false)
      end
    end

    describe "number of pins" do
      let_it_be(:articles) do
        Array.new(6) { create(:article, user: user, with_tags: false, with_main_image: false) }
      end
      let(:fifth_article) { articles[4] }
      let(:sixth_article) { articles[5] }

      before_all do
        articles.first(4).each { |article| create(:profile_pin, pinnable: article, profile: user) }
      end

      it "allows up to five pins per user" do
        pin = build(:profile_pin, pinnable: fifth_article, profile: user)
        expect(pin).to be_valid
      end

      it "disallows the sixth pin" do
        create(:profile_pin, pinnable: fifth_article, profile: user)
        user.reload
        expect do
          create(:profile_pin, pinnable: sixth_article, profile: user)
        end.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "checks the current pin count even when the association was already loaded" do
        user.profile_pins.load
        create(:profile_pin, pinnable: fifth_article, profile: User.find(user.id))

        pin = build(:profile_pin, pinnable: sixth_article, profile: user)
        expect(pin).not_to be_valid
        expect(pin.errors[:base]).to include(I18n.t("models.profile_pin.only_five"))
      end

      it "rechecks the limit at insertion after a previously valid pin was built" do
        pin = build(:profile_pin, pinnable: sixth_article, profile: user)
        expect(pin).to be_valid
        create(:profile_pin, pinnable: fifth_article, profile: User.find(user.id))

        expect(pin.save(validate: false)).to be(false)
        expect(pin).not_to be_persisted
        expect(pin.errors[:base]).to include(I18n.t("models.profile_pin.only_five"))
      end
    end

    describe "#profile" do
      let_it_be(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }
      let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }

      it "ensures pinnable belongs to the same profile" do
        pin = build(:profile_pin, pinnable: article, profile: other_user)
        expect(pin).not_to be_valid
      end

      it "ensures one pin per pinnable per profile" do
        create(:profile_pin, pinnable: article, profile: user)
        other_pin = build(:profile_pin, pinnable: article, profile: user)
        expect(other_pin).not_to be_valid
      end
    end

    describe "organization profiles" do
      let_it_be(:other_article) { create(:article, user: user, with_tags: false, with_main_image: false) }

      it "allows an organization to pin an article it owns" do
        pin = build(:profile_pin, pinnable: org_articles.first, profile: organization, profile_type: "Organization")
        expect(pin).to be_valid
      end

      it "disallows pinning an article that does not belong to the organization" do
        pin = build(:profile_pin, pinnable: other_article, profile: organization, profile_type: "Organization")
        expect(pin).not_to be_valid
      end
    end

    describe "organization pin limits" do
      before_all do
        org_articles.first(4).each do |article|
          create(:profile_pin, pinnable: article, profile: organization, profile_type: "Organization")
        end
      end

      it "allows up to five pins per organization" do
        organization.reload
        pin = build(:profile_pin, pinnable: org_articles[4], profile: organization, profile_type: "Organization")
        expect(pin).to be_valid
      end

      it "disallows the sixth pin for an organization" do
        create(:profile_pin, pinnable: org_articles[4], profile: organization, profile_type: "Organization")
        organization.reload
        expect do
          create(:profile_pin, pinnable: org_articles[5], profile: organization, profile_type: "Organization")
        end.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "checks the current pin count even when the organization association was loaded" do
        articles = create_list(:article, 6, organization: organization, user: user)
        articles.first(4).each do |article|
          create(:profile_pin, pinnable: article, profile: organization)
        end
        organization.profile_pins.load
        create(:profile_pin, pinnable: articles[4], profile: Organization.find(organization.id))

        pin = build(:profile_pin, pinnable: articles.last, profile: organization)
        expect(pin).not_to be_valid
        expect(pin.errors[:base]).to include(I18n.t("models.profile_pin.only_five"))
      end
    end
  end
end
