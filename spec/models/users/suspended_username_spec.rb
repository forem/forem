require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::SuspendedUsername do
  let(:suspended_user) { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:spam_user) { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:regular_user) { build_stubbed(:user, :without_profile, profile_image: nil) }

  describe "validations" do
    let_it_be(:suspended_username) { create(:suspended_username) }

    subject { suspended_username }

    it { is_expected.to validate_presence_of(:username_hash) }
    it { is_expected.to validate_uniqueness_of(:username_hash) }
  end

  describe ".previously_suspended?" do
    it "returns true if the user has been previously suspended" do
      described_class.create_from_user(suspended_user)

      expect(described_class.previously_suspended?(suspended_user.username)).to be true
    end

    it "returns true if the user has been previously assigned a spam roles" do
      described_class.create_from_user(spam_user)

      expect(described_class.previously_suspended?(spam_user.username)).to be true
    end

    it "returns false if the user has not been previously_suspended" do
      expect(described_class.previously_suspended?(regular_user.username)).to be false
    end
  end

  describe ".create_from_user" do
    it "records a hash of the username in the database" do
      expect do
        described_class.create_from_user(suspended_user)
      end.to change(described_class, :count).by(1)
    end

    it "does not raise an error if the user was already in the database" do
      described_class.create_from_user(suspended_user)

      expect do
        described_class.create_from_user(suspended_user)
      end.not_to raise_error
    end

    it "also records google_oauth2_username and synthetic apple_username hashes", :aggregate_failures do
      google_nickname = "Ada_Lovelace_a1b2c3d4e5f6"
      apple_nickname = "ada_lovelace_a1b2c3d4e5f6"
      suspended_user.assign_attributes(
        username: "ada_lovelace",
        google_oauth2_username: google_nickname,
        apple_username: apple_nickname,
      )

      expect { described_class.create_from_user(suspended_user) }.to change(described_class, :count).by(3)
      expect(described_class.previously_suspended?(suspended_user.username)).to be(true)
      expect(described_class.previously_suspended?(google_nickname)).to be(true)
      expect(described_class.previously_suspended?(apple_nickname)).to be(true)
    end

    it "records omitted-name synthetic apple_username hashes", :aggregate_failures do
      apple_nickname = "user_a1b2c3d4e5"
      suspended_user.assign_attributes(username: "abcdefghijkl", apple_username: apple_nickname)

      expect { described_class.create_from_user(suspended_user) }.to change(described_class, :count).by(2)
      expect(described_class.previously_suspended?(suspended_user.username)).to be(true)
      expect(described_class.previously_suspended?(apple_nickname)).to be(true)
    end

    it "does not record a bare first-name apple_username written on returning logins", :aggregate_failures do
      suspended_user.assign_attributes(username: "ada_lovelace", apple_username: "ada")

      expect { described_class.create_from_user(suspended_user) }.to change(described_class, :count).by(1)
      expect(described_class.previously_suspended?(suspended_user.username)).to be(true)
      expect(described_class.previously_suspended?("ada")).to be(false)
    end
  end
end
