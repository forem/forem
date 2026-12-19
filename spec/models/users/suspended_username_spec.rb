require "rails_helper"

RSpec.describe Users::SuspendedUsername do
  describe "validations" do
    subject { create(:suspended_username) }

    it { is_expected.to validate_presence_of(:username_hash) }
    it { is_expected.to validate_uniqueness_of(:username_hash) }
  end

  describe ".previously_suspended?" do
    it "returns true if the user has been previously suspended" do
      user = create(:user, :suspended)
      described_class.create_from_user(user)

      expect(described_class.previously_suspended?(user.username)).to be true
    end

    it "returns true if the user has been previously assigned a spam roles" do
      user = create(:user, :spam)
      described_class.create_from_user(user)

      expect(described_class.previously_suspended?(user.username)).to be true
    end

    it "returns false if the user has not been previously_suspended" do
      user = create(:user)

      expect(described_class.previously_suspended?(user.username)).to be false
    end
  end

  describe ".create_from_user" do
    it "records a hash of the username in the database" do
      expect do
        described_class.create_from_user(create(:user, :suspended))
      end.to change(described_class, :count).by(1)
    end

    it "does not raise an error if the user was already in the database" do
      user = create(:user, :suspended)
      described_class.create_from_user(user)

      expect do
        described_class.create_from_user(user)
      end.not_to raise_error
    end

    it "also records google_oauth2_username and synthetic apple_username hashes", :aggregate_failures do
      google_nickname = "Ada_Lovelace_a1b2c3d4e5f6"
      apple_nickname = "ada_lovelace_a1b2c3d4e5f6"
      user = create(
        :user,
        :suspended,
        username: "ada_lovelace",
        google_oauth2_username: google_nickname,
        apple_username: apple_nickname,
      )

      expect { described_class.create_from_user(user) }.to change(described_class, :count).by(3)
      expect(described_class.previously_suspended?(user.username)).to be(true)
      expect(described_class.previously_suspended?(google_nickname)).to be(true)
      expect(described_class.previously_suspended?(apple_nickname)).to be(true)
    end

    it "records omitted-name synthetic apple_username hashes", :aggregate_failures do
      apple_nickname = "user_a1b2c3d4e5"
      user = create(:user, :suspended, username: "abcdefghijkl", apple_username: apple_nickname)

      expect { described_class.create_from_user(user) }.to change(described_class, :count).by(2)
      expect(described_class.previously_suspended?(apple_nickname)).to be(true)
    end

    it "does not record a bare first-name apple_username written on returning logins", :aggregate_failures do
      user = create(:user, :suspended, username: "ada_lovelace", apple_username: "ada")

      expect { described_class.create_from_user(user) }.to change(described_class, :count).by(1)
      expect(described_class.previously_suspended?(user.username)).to be(true)
      expect(described_class.previously_suspended?("ada")).to be(false)
    end
  end
end
