require "rails_helper"

RSpec.describe UserBlock do
  let(:blocker) { create(:user) }
  let(:blocked_user) { create(:user) }

  describe "validations" do
    it { is_expected.to validate_inclusion_of(:config).in_array(%w[default]) }

    it "prevents the blocker from blocking itself" do
      user_block = build(:user_block, blocker: blocker, blocked: blocker, config: "default")
      expect(user_block).not_to be_valid
      expect(user_block.errors.full_messages).to include("Blocker can't be the same as the blocked_id")
    end

    it "returns ids blocked by user" do
      create(:user_block, blocker: blocker, blocked: blocked_user, config: "default")
      expect(described_class.cached_blocked_ids_for_blocker(blocker)).to eq([blocked_user.id])
    end

    it "busts user block cache" do
      allow(Rails.cache).to receive(:delete).and_call_original
      block = create(:user_block, blocker: blocker, blocked: blocked_user, config: "default")
      expect(Rails.cache).to have_received(:delete).with("blocked_ids_for_blocker/#{blocker.id}").once
      block.destroy
      expect(Rails.cache).to have_received(:delete).with("blocked_ids_for_blocker/#{blocker.id}").twice
    end
  end

  describe "database indexes" do
    it "has a covering index on blocker_id and blocked_id for blocker lookups" do
      index = described_class.connection.indexes(:user_blocks)
        .detect { |idx| idx.name == "index_user_blocks_on_blocker_id_and_blocked_id" }

      expect(index).to have_attributes(columns: %w[blocker_id blocked_id])
    end
  end
end
