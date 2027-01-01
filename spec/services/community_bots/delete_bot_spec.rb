require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe CommunityBots::DeleteBot do
  let_it_be(:subforem) do
    RequestStore.clear!
    create(:subforem)
  end
  let_it_be(:bot_user, refind: true) do
    create(:user, type_of: :community_bot, onboarding_subforem_id: subforem.id)
  end
  let_it_be(:admin_user) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:moderator_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:regular_user) { create(:user, :without_profile, type_of: :member, profile_image: nil) }

  describe "#call" do
    context "when user is authorized" do
      it "deletes a community bot successfully" do
        bot_id = bot_user.id

        result = described_class.call(
          bot_user: bot_user,
          deleted_by: admin_user,
        )

        expect(result.success?).to be true
        expect(User.find_by(id: bot_id)).to be_nil
      end

      it "works for subforem moderators" do
        allow(moderator_user).to receive(:subforem_moderator?).with(subforem: subforem).and_return(true)
        bot_id = bot_user.id

        result = described_class.call(
          bot_user: bot_user,
          deleted_by: moderator_user,
        )

        expect(result.success?).to be true
        expect(User.find_by(id: bot_id)).to be_nil
      end
    end

    context "when user is not authorized" do
      it "returns failure for regular users" do
        result = described_class.call(
          bot_user: bot_user,
          deleted_by: regular_user,
        )

        expect(result.success?).to be false
        expect(result.error_message).to include("Unauthorized")
        expect(bot_user.reload).to be_present
      end
    end

    context "when user is not a community bot" do
      it "returns failure" do
        result = described_class.call(
          bot_user: regular_user,
          deleted_by: admin_user,
        )

        expect(result.success?).to be false
        expect(result.error_message).to include("User is not a community bot")
        expect(regular_user.reload).to be_present
      end
    end

    context "when bot deletion fails" do
      before do
        allow(bot_user).to receive(:destroy!).and_raise(StandardError.new("Database error"))
      end

      it "returns failure with error message" do
        result = described_class.call(
          bot_user: bot_user,
          deleted_by: admin_user,
        )

        expect(result.success?).to be false
        expect(result.error_message).to include("Failed to delete bot")
        expect(result.error_message).to include("Database error")
      end
    end
  end
end
