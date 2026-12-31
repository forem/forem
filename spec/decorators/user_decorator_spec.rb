require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe UserDecorator, type: :decorator do
  let_it_be(:saved_user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let(:user) { saved_user }

  context "with serialization" do
    it "serializes both the decorated object IDs and decorated methods" do
      user = saved_user.decorate
      expected_result = { "id" => user.id }
      expect(user.as_json(only: [:id])).to eq(expected_result)
    end

    it "serializes collections of decorated objects" do
      user = saved_user.decorate
      decorated_collection = User.decorate
      expected_result = [{ "id" => user.id }]
      expect(decorated_collection.as_json(only: [:id])).to eq(expected_result)
    end
  end

  describe "#cached_followed_tags" do
    let(:tag1) { create(:tag) }
    let(:tag2) { create(:tag) }

    it "returns array of tags if user follows them" do
      _tag3 = create(:tag)
      saved_user.follow(tag1)
      saved_user.follow(tag2)

      results = saved_user.decorate.cached_followed_tags
      expect(results.size).to eq(2)
      expect(results.map(&:id).sort).to eq([tag1.id, tag2.id])
      expect(results.first.points).to eq(1)
    end
  end

  describe "#darker_color" do
    it "returns a darker version of the assigned color if colors are blank" do
      saved_user.setting.update(brand_color1: "")
      expect(saved_user.decorate.darker_color).to be_present
    end

    it "returns a darker version of the color if brand_color1 is present" do
      saved_user.setting.update(brand_color1: "#dddddd")
      expect(saved_user.decorate.darker_color).to eq("#c2c2c2")
    end

    it "returns an adjusted darker version of the color" do
      saved_user.setting.update(brand_color1: "#dddddd")
      expect(saved_user.decorate.darker_color(0.3)).to eq("#424242")
    end

    it "returns an adjusted lighter version of the color if adjustment is over 1.0" do
      saved_user.setting.update(brand_color1: "#dddddd")
      expect(saved_user.decorate.darker_color(1.1)).to eq("#f3f3f3")
    end
  end

  describe "#enriched_colors" do
    it "returns assigned colors if brand_color1 is blank" do
      saved_user.setting.update(brand_color1: "")
      expect(saved_user.decorate.enriched_colors[:bg]).to be_present
      expect(saved_user.decorate.enriched_colors[:text]).to be_present
    end

    it "returns brand_color1 if present" do
      saved_user.setting.update(brand_color1: "#dddddd")
      expect(saved_user.decorate.enriched_colors[:bg]).to be_present
      expect(saved_user.decorate.enriched_colors[:text]).to be_present
    end
  end

  describe "#assigned_color" do
    it "maps each user id onto the same ten-color palette as before" do
      legacy_palette = [
        { bg: "#19063A", text: "#dce9f3" }, { bg: "#0D4D4B", text: "#fdf9f3" },
        { bg: "#010C1F", text: "#aebcd5" }, { bg: "#d7dee2", text: "#022235" },
        { bg: "#161616", text: "#66e2d5" }, { bg: "#1c0bba", text: "#c9d2dd" },
        { bg: "#093656", text: "#ffffff" }, { bg: "#61122f", text: "#ffffff" },
        { bg: "#2e0338", text: "#ffffff" }, { bg: "#080E3B", text: "#ffffff" }
      ]

      (0..25).each do |id|
        expect(build(:user, id: id).decorate.assigned_color).to eq(legacy_palette[id % 10])
      end
    end

    it "falls back to a palette color for users without an id" do
      expect(described_class::ASSIGNED_COLORS).to include(build(:user, id: nil).decorate.assigned_color)
    end
  end

  describe "#config_body_class" do
    it "creates proper body class with defaults" do
      expected_result = %W[
        light-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(expected_result)
    end

    it "includes user role names in body class" do
      user.add_role(:tag_moderator)
      expected_result = %W[
        light-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
        user-role--tag_moderator
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(expected_result)
    end

    it "creates proper body class with sans serif config" do
      user.setting.config_font = "sans_serif"
      expected_result = %W[
        light-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(expected_result)
    end

    it "creates proper body class with dark theme" do
      user.setting.config_theme = "dark_theme"
      expected_result = %W[
        dark-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
        ten-x-hacker-theme
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(expected_result)
    end

    it "creates proper body class with system theme" do
      user.setting.config_theme = "system_theme"
      expected_result = %W[
        system-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        #{user.setting.config_navbar}-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(expected_result)
      expect(user.decorate.config_body_class).not_to include("ten-x-hacker-theme")
    end

    it "works with static navbar" do
      user.setting.config_navbar = "static"
      expected_result = %W[
        light-theme sans-serif-article-body
        mod-status-#{user.admin? || !user.moderator_for_tags.empty?}
        trusted-status-#{user.trusted?} community-leader-status-#{user.community_leader?}
        static-header
      ].join(" ")
      expect(user.decorate.config_body_class).to eq(expected_result)
    end

    context "when user with roles" do
      it "creates proper body class with trusted user" do
        user.add_role(:trusted)

        expected_result = %w[
          light-theme sans-serif-article-body mod-status-false
          trusted-status-true community-leader-status-false default-header user-role--trusted
        ].join(" ")
        expect(user.decorate.config_body_class).to eq(expected_result)
      end
    end
  end

  describe "#fully_banished?" do
    it "returns not fully banished if in good standing" do
      expect(user.decorate.fully_banished?).to be(false)
    end

    it "returns fully banished if user has been banished" do
      Moderator::BanishUser.call(admin: user, user: user)
      expect(user.decorate.fully_banished?).to be(true)
    end
  end

  describe "#considered_new?" do
    let(:decorated_user) { build_stubbed(:user, profile_image: nil).decorate }

    it "delegates to Settings::RateLimit.considered_new?" do
      allow(Settings::RateLimit).to receive(:user_considered_new?).with(user: decorated_user).and_return(true)
      expect(decorated_user.considered_new?).to be(true)
      expect(Settings::RateLimit).to have_received(:user_considered_new?).with(user: decorated_user)
    end
  end

  # START: Added tests for ordered_subforems
  describe "#ordered_subforems" do
    let(:decorated_user) { build_stubbed(:user, profile_image: nil).decorate }
    let(:activity_store) { instance_double(UserActivity) }

    # Stubbed subforem IDs avoid unnecessary DB rows since Subforem.cached_discoverable_ids is mocked.
    let(:sf1) { build_stubbed(:subforem) }
    let(:sf2) { build_stubbed(:subforem) }
    let(:sf3) { build_stubbed(:subforem) }
    let(:sf4) { build_stubbed(:subforem) }
    let(:sf5) { build_stubbed(:subforem) }

    before do
      # Mock the user_activity call to return our test double
      allow(decorated_user).to receive(:user_activity).and_return(activity_store)

      # Mock the class method to get all discoverable subforems
      all_ids = [sf1.id, sf2.id, sf3.id, sf4.id, sf5.id]
      allow(Subforem).to receive(:cached_discoverable_ids).and_return(all_ids)
    end

    context "when user has recent and followed activity" do
      it "returns a properly weighted and sorted list of subforem IDs" do
        # sf1 score: 2 (recent) + 10 (followed) = 12
        # sf3 score: 1 (recent) = 1
        # sf2 score: 10 (followed) = 10
        # Expected user order: sf1, sf2, sf3
        # Expected final order: sf1, sf2, sf3, sf4, sf5
        allow(activity_store).to receive_messages(
          recent_subforems: [sf1.id, sf1.id, sf3.id],
          alltime_subforems: [sf1.id, sf2.id],
        )

        expected_order = [sf1.id, sf2.id, sf3.id, sf4.id, sf5.id]
        expect(decorated_user.ordered_subforems).to eq(expected_order)
      end
    end

    context "when user has only recent activity" do
      it "sorts by recent activity and appends the rest" do
        # sf2 score: 2
        # sf1 score: 1
        # Expected user order: sf2, sf1
        # Expected final order: sf2, sf1, sf3, sf4, sf5
        allow(activity_store).to receive_messages(recent_subforems: [sf2.id, sf1.id, sf2.id], alltime_subforems: [])

        expected_order = [sf2.id, sf1.id, sf3.id, sf4.id, sf5.id]
        expect(decorated_user.ordered_subforems).to eq(expected_order)
      end
    end

    context "when user has no activity" do
      it "returns the default list of discoverable subforems" do
        allow(activity_store).to receive_messages(recent_subforems: [], alltime_subforems: [])

        expected_order = [sf1.id, sf2.id, sf3.id, sf4.id, sf5.id]
        expect(decorated_user.ordered_subforems).to eq(expected_order)
      end
    end

    context "when activity store returns nil values" do
      it "compacts the arrays and calculates scores correctly" do
        # sf1 score: 1 (recent) + 10 (followed) = 11
        # sf2 score: 10 (followed) = 10
        # Expected user order: sf1, sf2
        # Expected final order: sf1, sf2, sf3, sf4, sf5
        allow(activity_store).to receive_messages(
          recent_subforems: [sf1.id, nil],
          alltime_subforems: [sf2.id, nil, sf1.id],
        )

        expected_order = [sf1.id, sf2.id, sf3.id, sf4.id, sf5.id]
        expect(decorated_user.ordered_subforems).to eq(expected_order)
      end
    end

    context "when there is no activity store" do
      it "returns an empty array" do
        allow(decorated_user).to receive(:user_activity).and_return(nil)
        expect(decorated_user.ordered_subforems).to eq([])
      end
    end

    context "when Subforem.disabled_by_env? is true" do
      it "returns an empty array without loading user_activity" do
        allow(Subforem).to receive(:disabled_by_env?).and_return(true)

        expect(decorated_user.ordered_subforems).to eq([])
        expect(decorated_user).not_to have_received(:user_activity)
      end
    end

    context "when no discoverable subforems exist" do
      it "returns an empty array without loading user_activity" do
        allow(Subforem).to receive(:cached_discoverable_ids).and_return([])

        expect(decorated_user.ordered_subforems).to eq([])
        expect(decorated_user).not_to have_received(:user_activity)
      end
    end
  end
  # END: Added tests
end
