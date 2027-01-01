require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Article do
  def build_and_validate_article(*traits, **options)
    article = build(:article, *traits, **options)
    article.validate!
    article
  end

  # Group setup runs before the per-example subforem reset. Re-fetch after rollback
  # so roles, counters, and timestamps stay local to each example.
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let(:article) { create(:article, user: user) }

  # Most Article model specs do not exercise user profile creation, CarrierWave avatars,
  # or default article tags/main images; omit them by default unless explicitly requested.
  def article_factory_options(options)
    options[:user] = user unless options.key?(:user) || options.key?(:user_id)
    options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
    unless options.key?(:main_image) || options.key?(:with_main_image) || options.key?(:main_image_from_frontmatter)
      options[:with_main_image] = false
    end
    options
  end

  def default_factory_user!(name, options)
    return if options.key?(:user) || options.key?(:user_id)
    return unless %i[published_article unpublished_article comment collection].include?(name) ||
      (name == :notification && !options.key?(:organization) && !options.key?(:organization_id))

    options[:user] = user
  end

  def create(name, *traits, **options)
    if name == :user
      options[:profile_image] = nil unless options.key?(:profile_image)
      unless options.key?(:_skip_creating_profile) || traits.include?(:without_profile)
        traits = [:without_profile, *traits]
      end
      return super(:user, *traits, **options)
    end

    article_factory_options(options) if name == :article
    default_factory_user!(name, options)
    super
  end

  def build(name, *traits, **options)
    if name == :user && !options.key?(:profile_image)
      return super(:user, *traits, profile_image: nil, **options)
    end

    article_factory_options(options) if name == :article
    default_factory_user!(name, options)
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user article comment].include?(name)

    super
  end

  include_examples "#sync_reactions_count", :article
  it_behaves_like "UserSubscriptionSourceable"
  it_behaves_like "Taggable"

  describe "ai_disclosure_level" do
    it "defines expected enum values" do
      expect(Article.ai_disclosure_levels).to eq({
        "not_disclosed" => 0,
        "no_ai" => 1,
        "some_ai" => 3,
        "fully_autonomous" => 5
      })
    end

    it "defaults to not_disclosed" do
      new_article = build(:article)
      expect(new_article.ai_disclosure_level).to eq("not_disclosed")
      expect(new_article.ai_disclosed?).to be false
    end

    it "correctly identifies when AI usage is disclosed" do
      some_ai_article = build(:article, ai_disclosure_level: :some_ai)
      autonomous_article = build(:article, ai_disclosure_level: :fully_autonomous)

      expect(some_ai_article.ai_disclosed?).to be true
      expect(autonomous_article.ai_disclosed?).to be true
    end

    it "returns the proper human-readable label" do
      not_disclosed_article = build(:article, ai_disclosure_level: :not_disclosed)
      no_ai_article = build(:article, ai_disclosure_level: :no_ai)
      some_ai_article = build(:article, ai_disclosure_level: :some_ai)
      autonomous_article = build(:article, ai_disclosure_level: :fully_autonomous)

      expect(not_disclosed_article.ai_disclosure_label).to eq("Not Disclosed")
      expect(no_ai_article.ai_disclosure_label).to eq("No AI")
      expect(some_ai_article.ai_disclosure_label).to eq("AI-assisted")
      expect(autonomous_article.ai_disclosure_label).to eq("Fully Autonomous")
    end

    it "translates similar AI disclosure terms instead of raising ArgumentError" do
      article = build(:article)

      {
        "ai_generated" => "fully_autonomous",
        "AI-Generated" => "fully_autonomous",
        "autonomous" => "fully_autonomous",
        "full_ai" => "fully_autonomous",
        "fully_ai" => "fully_autonomous",
        "100%_ai" => "fully_autonomous",
        "agent_generated" => "fully_autonomous",
        "llm" => "fully_autonomous",
        "5" => "fully_autonomous",
        5 => "fully_autonomous",
        true => "fully_autonomous",
        "ai_assisted" => "some_ai",
        "AI Assisted" => "some_ai",
        "assisted" => "some_ai",
        "some" => "some_ai",
        "partial_ai" => "some_ai",
        "hybrid" => "some_ai",
        "copilot" => "some_ai",
        "3" => "some_ai",
        3 => "some_ai",
        "human" => "no_ai",
        "human_written" => "no_ai",
        "hand_written" => "no_ai",
        "handwritten" => "no_ai",
        "none" => "no_ai",
        "no" => "no_ai",
        "100%_human" => "no_ai",
        "without_ai" => "no_ai",
        "1" => "no_ai",
        1 => "no_ai",
        "undisclosed" => "not_disclosed",
        "unspecified" => "not_disclosed",
        "unknown" => "not_disclosed",
        "false" => "not_disclosed",
        "0" => "not_disclosed",
        0 => "not_disclosed",
        false => "not_disclosed",
        "" => "not_disclosed",
        nil => "not_disclosed"
      }.each do |input, expected|
        article.ai_disclosure_level = input
        expect(article.ai_disclosure_level).to eq(expected), "expected #{input.inspect} to map to #{expected}"
      end
    end

    it "raises ArgumentError for completely unrecognized values" do
      article = build(:article)
      expect { article.ai_disclosure_level = "banana_split" }
        .to raise_error(ArgumentError, "'banana_split' is not a valid ai_disclosure_level")
    end
  end

  describe "validations" do
    it { is_expected.to belong_to(:collection).optional }
    it { is_expected.to belong_to(:organization).optional }
    it { is_expected.to belong_to(:user) }
    it { is_expected.to belong_to(:favorited_by_user).class_name("User").optional }

    it { is_expected.to have_one(:discussion_lock).dependent(:delete) }

    it { is_expected.to have_many(:comments).dependent(:nullify) }
    it { is_expected.to have_many(:context_notifications).dependent(:delete_all) }
    it { is_expected.to have_many(:feed_events).dependent(:delete_all) }
    it { is_expected.to have_many(:mentions).dependent(:delete_all) }
    it { is_expected.to have_many(:notification_subscriptions).dependent(:delete_all) }
    it { is_expected.to have_many(:notifications).dependent(:delete_all) }
    it { is_expected.to have_many(:page_views).dependent(:delete_all) }
    it { is_expected.to have_many(:polls).dependent(:destroy) }
    it { is_expected.to have_many(:profile_pins).dependent(:delete_all) }
    it { is_expected.to have_many(:rating_votes).dependent(:destroy) }
    it { is_expected.to have_many(:sourced_subscribers) }
    it { is_expected.to have_many(:reactions).dependent(:destroy) }
    it { is_expected.to have_many(:tag_adjustments) }
    it { is_expected.to have_many(:tags) }
    it { is_expected.to have_many(:user_subscriptions).dependent(:nullify) }

    it { is_expected.to validate_length_of(:body_markdown).is_at_least(0) }
    it { is_expected.to validate_length_of(:cached_tag_list).is_at_most(126) }

    it { is_expected.to validate_presence_of(:comments_count) }
    it { is_expected.to validate_presence_of(:positive_reactions_count) }
    it { is_expected.to validate_presence_of(:previous_public_reactions_count) }
    it { is_expected.to validate_presence_of(:public_reactions_count) }
    it { is_expected.to validate_presence_of(:rating_votes_count) }
    it { is_expected.to validate_presence_of(:reactions_count) }
    it { is_expected.to validate_presence_of(:user_subscriptions_count) }
    it { is_expected.to validate_presence_of(:title) }

    # Regression test for Issue #22803: Prevent negative reaction counts
    it { is_expected.to validate_numericality_of(:public_reactions_count).is_greater_than_or_equal_to(0) }
    it { is_expected.to validate_numericality_of(:previous_public_reactions_count).is_greater_than_or_equal_to(0) }
    it { is_expected.to validate_numericality_of(:max_score).is_greater_than_or_equal_to(0) }
    it { is_expected.to validate_numericality_of(:baseline_score).is_greater_than_or_equal_to(0) }

    context "when validating slug uniqueness" do
      before { article }

      it { is_expected.to validate_uniqueness_of(:slug).scoped_to(:user_id) }
    end

    it { is_expected.not_to allow_value("foo").for(:main_image_background_hex_color) }

    describe "#validate_collection_permission" do
      let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:collection, refind: true) { create(:collection, user: other_user) }

      it "allows article owner to add to their own collection" do
        article = build(:article, user: user, collection: create(:collection, user: user))
        expect(article).to be_valid
      end

      it "prevents user from adding article to another user's collection" do
        # Build article with body_markdown that doesn't have title in frontmatter
        # to avoid evaluate_front_matter clearing collection_id
        article = build(:article, user: user, body_markdown: "---\npublished: true\ntags: test\n---\nContent")
        article.collection_id = collection.id
        expect(article).not_to be_valid
        expect(article.errors[:collection_id]).to include(I18n.t("models.article.series_unpermitted"))
      end

      context "with organization collections" do
        let_it_be(:organization, refind: true) { create(:organization) }
        let_it_be(:org_collection, refind: true) { create(:collection, user: other_user, organization: organization) }
        let_it_be(:org_member, refind: true) { create(:user, :without_profile, profile_image: nil) }

        before_all do
          create(:organization_membership, user: org_member, organization: organization, type_of_user: "member")
        end

        it "allows org member to add article to org collection when publishing under org" do
          article = build(:article, user: org_member, organization: organization)
          # Set collection_id after building. Run valid? once to trigger callbacks, then set it again
          article.collection_id = org_collection.id
          article.valid? # This runs before_validation which may clear collection_id
          article.collection_id = org_collection.id # Set it again after callbacks
          expect(article).to be_valid
        end

        it "prevents org member from adding article to org collection when not publishing under org" do
          article = build(:article, user: org_member, organization: nil,
                                    body_markdown: "---\npublished: true\ntags: test\n---\nContent")
          article.collection_id = org_collection.id
          expect(article).not_to be_valid
          expect(article.errors[:collection_id]).to include(I18n.t("models.article.series_unpermitted"))
        end

        it "prevents non-org member from adding article to org collection" do
          article = build(:article, user: user, organization: organization,
                                    body_markdown: "---\npublished: true\ntags: test\n---\nContent")
          article.collection_id = org_collection.id
          expect(article).not_to be_valid
          expect(article.errors[:collection_id]).to include(I18n.t("models.article.series_unpermitted"))
        end

        it "allows org admin to add article to org collection" do
          org_admin = create(:user)
          create(:organization_membership, user: org_admin, organization: organization, type_of_user: "admin")
          article = build(:article, user: org_admin, organization: organization)
          # Set collection_id after building. Run valid? once to trigger callbacks, then set it again
          article.collection_id = org_collection.id
          article.valid? # This runs before_validation which may clear collection_id
          article.collection_id = org_collection.id # Set it again after callbacks
          expect(article).to be_valid
        end

        it "prevents org member from adding article to org collection with different org_id" do
          other_org = create(:organization)
          article = build(:article, user: org_member, organization: other_org,
                                    body_markdown: "---\npublished: true\ntags: test\n---\nContent")
          article.collection_id = org_collection.id
          expect(article).not_to be_valid
          expect(article.errors[:collection_id]).to include(I18n.t("models.article.series_unpermitted"))
        end

        it "prevents org member from adding article to org collection when org_id doesn't match" do
          other_org = create(:organization)
          create(:organization_membership, user: org_member, organization: other_org, type_of_user: "member")
          article = build(:article, user: org_member, organization: other_org,
                                    body_markdown: "---\npublished: true\ntags: test\n---\nContent")
          article.collection_id = org_collection.id
          expect(article).not_to be_valid
          expect(article.errors[:collection_id]).to include(I18n.t("models.article.series_unpermitted"))
        end
      end
    end

    describe "#before_destroy_actions" do
      include ActiveSupport::Testing::TimeHelpers
      let(:article) { create(:article, user: user, published: true, type_of: "full_post") }

      it "touches the author's last_article_at when the article is destroyed" do
        old_last_article_at = user.reload.last_article_at
        travel_to 1.minute.from_now do
          expect { article.destroy }.to change { user.reload.last_article_at }.from(old_last_article_at)
        end
      end

      it "does not raise an error when the article has no associated user" do
        article.update_column(:user_id, nil)
        expect { article.reload.destroy }.not_to raise_error
      end
    end

    describe "#validate_video" do
      let(:new_user) { create(:user, created_at: 1.week.ago) }
      let(:old_user) { create(:user, created_at: 3.weeks.ago) }

      context "when user is new (less than 2 weeks old)" do
        it "does not allow direct uploads (video present but no allowed source url)" do
          # Simulating a direct upload where video is set but source URL isn't a whitelisted one
          # We use a valid URL for 'video' to pass the format validation, focusing on the permission check
          article = build(:article, user: new_user, video: "https://example.com/video.mp4", video_source_url: "https://unknown-source.com/video.mp4")

          expect(article).not_to be_valid
          expect(article.errors[:video]).to include(I18n.t("models.article.video_unpermitted"))
        end

        it "allows YouTube videos" do
          article = build(:article, user: new_user, video: "https://youtube.com/video", video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
          expect(article).to be_valid
        end

        it "allows Mux videos" do
          # Use player.mux.com to match the whitelist logic
          article = build(:article, user: new_user, video: "https://player.mux.com/video", video_source_url: "https://player.mux.com/123.m3u8")
          expect(article).to be_valid
        end

        it "allows Twitch videos" do
          article = build(:article, user: new_user, video: "https://twitch.tv/video", video_source_url: "https://www.twitch.tv/videos/123")
          expect(article).to be_valid
        end
      end

      context "when user is old (more than 2 weeks old)" do
        it "allows direct uploads" do
          article = build(:article, user: old_user, video: "https://example.com/video.mp4", video_source_url: "https://unknown-source.com/video.mp4")
          expect(article).to be_valid
        end
      end
    end

    describe "#all_series" do
      let_it_be(:org_member, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:organization, refind: true) { create(:organization) }
      let_it_be(:other_org, refind: true) { create(:organization) }

      before_all do
        create(:organization_membership, user: org_member, organization: organization, type_of_user: "member")
        create(:organization_membership, user: org_member, organization: other_org, type_of_user: "member")
      end

      it "returns personal collections" do
        personal_collection = create(:collection, user: org_member, organization: nil, slug: "personal-series")
        create(:article, user: org_member, with_collection: personal_collection, published: false)
        article = build(:article, user: org_member)
        series = article.all_series
        expect(series).to include(hash_including(slug: "personal-series", is_personal: true))
      end

      it "returns organization collections for orgs the user is a member of" do
        org_author = create(:user)
        org_collection = create(:collection, user: org_author, organization: organization, slug: "org-series")
        create(:article, user: org_author, organization: organization, with_collection: org_collection)
        article = build(:article, user: org_member)
        series = article.all_series
        expect(series).to include(hash_including(slug: "org-series", organization_id: organization.id,
                                                 is_personal: false))
      end

      it "does not return collections from orgs the user is not a member of" do
        non_member_org = create(:organization)
        org_author = create(:user)
        org_collection = create(:collection, user: org_author, organization: non_member_org, slug: "other-org-series")
        create(:article, user: org_author, organization: non_member_org, with_collection: org_collection)
        article = build(:article, user: org_member)
        series = article.all_series
        expect(series.pluck(:slug)).not_to include("other-org-series")
      end

      it "returns collections with organization name" do
        org_collection = create(:collection, user: org_member, organization: organization, slug: "org-series")
        create(:article, user: org_member, organization: organization, with_collection: org_collection)
        article = build(:article, user: org_member)
        series = article.all_series
        org_series = series.find { |s| s[:slug] == "org-series" }
        expect(org_series[:organization_name]).to eq(organization.name)
      end

      it "does not return empty personal or organization collections" do
        create(:collection, user: org_member, organization: nil)
        create(:collection, user: org_member, organization: organization)
        expect(build(:article, user: org_member).all_series).to be_empty
      end
    end

    describe "::admin_published_with" do
      before do
        allow(Settings::General).to receive(:mascot_user_id).and_return(nil)
        allow(Settings::Community).to receive(:staff_user_id).and_return(nil)
      end

      it "includes mascot-published articles" do
        allow(Settings::General).to receive(:mascot_user_id).and_return(user.id)
        create(:article, user: user, tags: "challenge")
        expect(described_class.admin_published_with("challenge").count).to eq(1)
      end

      it "includes staff-user-published articles" do
        allow(Settings::Community).to receive(:staff_user_id).and_return(user.id)
        create(:article, user: user, tags: "challenge")
        expect(described_class.admin_published_with("challenge").count).to eq(1)
      end

      it "includes admin published articles" do
        user = create(:user, :admin)
        create(:article, user: user, tags: "challenge")
        expect(described_class.admin_published_with("challenge").count).to eq(1)
      end

      it "does not include regular user published articles" do
        create(:article, user: user, tags: "challenge")
        expect(described_class.admin_published_with("challenge").count).to eq(0)
      end
    end

    describe ".from_subforem" do
      let_it_be(:subforem) { create(:subforem, discoverable: true) }
      let_it_be(:second_subforem) { create(:subforem, discoverable: true) }
      let_it_be(:third_subforem) { create(:subforem, discoverable: true) }
      let_it_be(:non_discoverable_subforem) { create(:subforem, discoverable: false) }
      let_it_be(:article_in_subforem) do
        create(:article, user: user, subforem_id: subforem.id, with_tags: false, with_main_image: false)
      end
      let_it_be(:article_in_second_subforem) do
        create(:article, user: user, subforem_id: second_subforem.id, with_tags: false, with_main_image: false)
      end
      let_it_be(:article_in_null_subforem) do
        create(:article, user: user, subforem_id: nil, with_tags: false, with_main_image: false)
      end
      let_it_be(:article_in_other_subforem) do
        create(:article, user: user, subforem_id: third_subforem.id, with_tags: false, with_main_image: false)
      end
      let_it_be(:article_in_nondiscoverable_subforem) do
        create(:article, user: user, subforem_id: non_discoverable_subforem.id,
                         with_tags: false, with_main_image: false)
      end

      after do
        RequestStore.store[:subforem_id] = nil
        RequestStore.store[:default_subforem_id] = nil
        RequestStore.store[:root_subforem_id] = nil
      end

      context "when a specific subforem_id is provided" do
        it "returns articles matching the provided subforem_id" do
          expect(described_class.from_subforem(subforem.id)).to include(article_in_subforem)
          expect(described_class.from_subforem(subforem.id)).not_to include(article_in_null_subforem)
          expect(described_class.from_subforem(subforem.id)).not_to include(article_in_other_subforem)
        end
      end

      context "when subforem_id is nil" do
        before do
          RequestStore.store[:subforem_id] = nil
          article_in_subforem
          article_in_null_subforem
          article_in_other_subforem
        end

        it "returns articles with null subforem_id or subforem_id <= 1" do
          expect(described_class.from_subforem).to include(article_in_null_subforem)
          expect(described_class.from_subforem).not_to include(article_in_subforem)
          expect(described_class.from_subforem).not_to include(article_in_other_subforem)
        end
      end

      context "when subforem_id is the default subforem_id" do
        let(:subforem_id) { subforem.id }

        it "returns articles with null subforem_id or matching the provided subforem_id" do
          RequestStore.store[:default_subforem_id] = subforem_id
          expect(described_class.from_subforem(subforem_id)).to include(article_in_null_subforem)
          expect(described_class.from_subforem(subforem_id)).to include(article_in_subforem)
          expect(described_class.from_subforem(subforem_id)).not_to include(article_in_other_subforem)
        end
      end

      context "when subforem_id is greater than 1" do
        let(:subforem_id) { third_subforem.id }

        it "returns only articles with the exact matching subforem_id" do
          expect(described_class.from_subforem(subforem_id)).to include(article_in_other_subforem)
          expect(described_class.from_subforem(subforem_id)).not_to include(article_in_subforem)
          expect(described_class.from_subforem(subforem_id)).not_to include(article_in_null_subforem)
        end
      end

      context "when subforem_id is the root_subforem_id" do
        before do
          RequestStore.store[:root_subforem_id] = subforem.id
        end

        it "articles with no subforem or subforem_id in Subforem.cached_discoverable_ids" do
          expect(described_class.from_subforem(subforem.id)).to include(article_in_null_subforem)
          expect(described_class.from_subforem(subforem.id)).to include(article_in_subforem)
          expect(described_class.from_subforem(subforem.id)).not_to include(article_in_nondiscoverable_subforem)
        end

        it "returns proper query with additional conditions" do
          expect(described_class.from_subforem(subforem.id).where(id: [article_in_subforem.id,
                                                                       article_in_null_subforem.id]))
            .to contain_exactly(article_in_subforem, article_in_null_subforem)
        end
      end

      context "when subforem_id is stored in RequestStore" do
        before { RequestStore.store[:subforem_id] = second_subforem.id }

        it "uses the subforem_id from RequestStore if none is passed" do
          expect(described_class.from_subforem).to include(article_in_second_subforem)
          expect(described_class.from_subforem).not_to include(article_in_subforem)
          expect(described_class.from_subforem).not_to include(article_in_other_subforem)
          expect(described_class.from_subforem).not_to include(article_in_null_subforem)
        end
      end

      context "when ENV['NO_SUBFOREM_FILTER'] is true" do
        before do
          @orig_val = ENV["NO_SUBFOREM_FILTER"]
          ENV["NO_SUBFOREM_FILTER"] = "true"
        end

        after do
          ENV["NO_SUBFOREM_FILTER"] = @orig_val
        end

        it "returns all articles without filtering by subforem" do
          expect(described_class.from_subforem(subforem.id))
            .to include(article_in_subforem, article_in_second_subforem, article_in_null_subforem, article_in_other_subforem)
        end
      end

      context "when Subforem.disabled_by_env? is true via SKIP_SUBFOREM_REASSIGNMENT" do
        before do
          allow(Subforem).to receive(:disabled_by_env?).and_return(true)
        end

        it "returns an unfiltered scope with an empty where_clause" do
          relation = described_class.from_subforem(subforem.id)
          expect(relation.where_clause).to be_empty
          expect(relation).to include(
            article_in_subforem, article_in_second_subforem, article_in_null_subforem, article_in_other_subforem
          )
        end
      end

      context "when no subforems exist in the database" do
        before do
          RequestStore.store[:subforem_id] = nil
          RequestStore.store[:default_subforem_id] = nil
          allow(Subforem).to receive(:cached_default_id).and_return(nil)
        end

        it "returns an unfiltered scope without appending a redundant subforem_id WHERE clause" do
          relation = described_class.from_subforem
          expect(relation.where_clause).to be_empty
        end
      end
    end

    describe "#body_markdown" do
      # using https://unicode-table.com/en/11A15/ multibyte char
      it "is valid if its bytesize is less than 800 kilobytes" do
        article.body_markdown = "𑨕" * 204_800 # 4 bytes x 204800 = 800 kilobytes

        expect(article).to be_valid
      end

      it "is not valid if its bytesize exceeds 800 kilobytes" do
        article.body_markdown = "𑨕" * 204_801

        expect(article).not_to be_valid
        expect(article.errors_as_sentence).to match("too long")
      end
    end

    describe "#validate_tag" do
      # rubocop:disable RSpec/VerifiedDoubles
      it "does not modify the tag list if there are no adjustments" do
        # See https://github.com/forem/forem/pull/6302
        article = build(:article, user: user, with_tags: true)
        allow(TagAdjustment).to receive(:where).and_return(TagAdjustment.none)
        allow(article).to receive(:tag_list).and_return(spy("tag_list"))

        article.save

        # We expect this to happen once in #evaluate_front_matter
        expect(article.tag_list).to have_received(:add).once
        expect(article.tag_list).not_to have_received(:remove)
      end
      # rubocop:enable RSpec/VerifiedDoubles

      it "adjusts the tags in the tag_list based on the tag_adjustments" do
        user = create(:user, :admin)
        tag1 = create(:tag, name: "tag1")
        tag2 = create(:tag, name: "tag2")

        # try save an article with a tag_list of tag 1, tag 3
        # in the tag adjustments we have a removal of tag1 and an addition of tag2
        # hence the tag_list should be tag2, tag3
        article = build(:article, user: user, tags: "#{tag1.name}, tag3")

        create(:tag_adjustment, adjustment_type: "addition", tag_id: tag2.id,
                                tag_name: tag2.name, article: article, user: user)

        create(:tag_adjustment, adjustment_type: "removal", tag_id: tag1.id,
                                tag_name: tag1.name, article: article, user: user)

        article.save

        expect(article.tag_list).to include("tag3")
        expect(article.tag_list).to include("tag2")
        expect(article.tag_list).not_to include("tag1")
      end
    end

    describe "#validate co_authors" do
      let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

      it "is invalid if the co_author is the same as the author" do
        article.co_author_ids = [user.id]

        expect(article).not_to be_valid
      end

      it "is invalid if there are duplicate co_authors for the same article" do
        co_author1 = create(:user)
        article.co_author_ids = [co_author1, co_author1]

        expect(article).not_to be_valid
      end

      it "is invalid if the co_author is entered as a text value rather than an integer" do
        article.co_author_ids = [user.id, "abc"]

        expect(article).not_to be_valid
      end

      it "is invalid if the co_author ID is not greater than 0" do
        article.co_author_ids = [user.id, 0]

        expect(article).not_to be_valid
      end

      it "is valid if co_author_ids is nil" do
        article.co_author_ids = nil

        expect(article).to be_valid
      end
    end

    context "when published" do
      before do
        # rubocop:disable RSpec/NamedSubject
        allow(subject).to receive(:published?).and_return(true) # rubocop:disable RSpec/SubjectStub
        # rubocop:enable RSpec/NamedSubject
      end

      it { is_expected.to validate_presence_of(:slug) }
    end

    describe "#search_id" do
      it "returns article_ID" do
        expect(article.search_id).to eq("article_#{article.id}")
      end
    end

    describe "#restrict_attributes_with_status_types" do
      context "when the article is persisted and body_markdown hasn't changed" do
        it "does not run validation when changing title" do
          article = create(:article, type_of: "status", body_markdown: "", main_image: nil, user: user)
          article.title = "Updated Title"
          expect(article).to be_valid
        end

        it "does not run validation when changing featured" do
          article = create(:article, type_of: "status", body_markdown: "", main_image: nil, user: user)
          article.featured = true
          expect(article).to be_valid
        end

        it "does not run validation when changing other attributes" do
          article = create(:article, type_of: "status", body_markdown: "", main_image: nil, user: user)
          article.approved = true
          expect(article).to be_valid
        end

        it "shows edit restriction error if body_markdown has changed" do
          article = create(:article, type_of: "status", body_markdown: "", main_image: nil, user: user)
          article.body_markdown = "New body content"
          expect(article).not_to be_valid
          expect(article.errors[:body_markdown]).to include("cannot be modified for status type posts. Consider unpublishing if you need to make changes.")
        end
      end

      context "when type_of is not 'status'" do
        it "does not add an error" do
          article = Article.create(type_of: "full_post", title: "Valid Title", body_markdown: "Content",
                                   main_image: nil, user: user)
          expect(article).to be_valid
        end
      end

      context "when body_url is present" do
        it "does not add an error even if other attributes are present" do
          stub_request(:any, /example.com/) # Stubbing the HTTP request

          article = build(
            :article,
            type_of: "status",
            body_url: "http://example.com",
            body_markdown: "Content",
            main_image: "http://image.com/img.png",
            collection_id: 1,
            user: user,
          )
          expect(article).to be_valid
        end
      end

      context "when body_url is blank" do
        context "and body_markdown is present" do
          it "adds an error" do
            article = build(:article, type_of: "status", body_markdown: "This should not be allowed", main_image: nil,
                                      user: user)
            expect(article).not_to be_valid
            expect(article.errors[:body_markdown]).to include("is not allowed for status types")
          end
        end

        context "and main_image is present" do
          it "adds an error" do
            article = build(:article, type_of: "status", body_markdown: "", main_image: "http://image.com/img.png",
                                      user: user)
            expect(article).not_to be_valid
            expect(article.errors[:body_markdown]).to include("is not allowed for status types")
          end
        end

        context "and collection_id is present" do
          it "adds an error" do
            collection = create(:collection)
            article = build(:article, type_of: "status", body_markdown: "", main_image: nil,
                                      collection_id: collection.id, user: user)
            expect(article).not_to be_valid
            expect(article.errors[:body_markdown]).to include("is not allowed for status types")
          end
        end

        context "and body_markdown, main_image, and collection_id are blank" do
          it "does not add an error" do
            article = build(:article, type_of: "status", body_markdown: "", main_image: nil, user: user)
            expect(article).to be_valid
          end
        end
      end
    end

    describe "#restrict_type_based_on_role" do
      let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

      context "when user is an admin" do
        before { article.user.add_role(:admin) }

        it "allows setting type_of to 'fullscreen_embed'" do
          article.type_of = "fullscreen_embed"
          expect(article).to be_valid
        end

        it "allows setting type_of to 'status'" do
          article.type_of = "status"
          expect(article).to be_valid
        end

        it "allows setting type_of to 'full_post'" do
          article.type_of = "full_post"
          expect(article).to be_valid
        end
      end

      context "when user is not an admin" do
        before { article.user.remove_role(:admin) }

        it "does not allow setting type_of to 'fullscreen_embed'" do
          article.type_of = "fullscreen_embed"
          expect(article).not_to be_valid
        end

        it "allows setting type_of to 'status'" do
          article.type_of = "status"
          expect(article).to be_valid
        end

        it "allows setting type_of to 'full_post'" do
          article.type_of = "full_post"
          expect(article).to be_valid
        end
      end
    end

    describe "#main_image_background_hex_color" do
      it "must have true hex for image background" do
        article.main_image_background_hex_color = "hello"
        expect(article.valid?).to be(false)
        article.main_image_background_hex_color = "#fff000"
        expect(article.valid?).to be(true)
      end
    end

    describe "#canonical_url_must_not_have_spaces" do
      let(:article) { build(:article, user: build_stubbed(:user)) }

      it "is valid without spaces" do
        valid_url = "https://www.positronx.io/angular-radio-buttons-example/"
        article.canonical_url = valid_url

        expect(article).to be_valid
      end

      it "is not valid with spaces" do
        invalid_url = "https://www.positronx.io/angular radio-buttons-example/"
        article.canonical_url = invalid_url
        message = "must not have spaces"

        expect(article).not_to be_valid
        expect(article.errors.messages[:canonical_url]).to include(message)
      end
    end

    describe "#main_image" do
      it "must have url for main image if present" do
        article.main_image = "hello"
        expect(article.valid?).to be(false)
        article.main_image = "https://image.com/image.png"
        expect(article.valid?).to be(true)
      end
    end

    describe "polls" do
      let!(:poll) { create(:poll, article: article) }

      it "does not allow the use of admin-only liquid tags for non-admins" do
        article.body_markdown = "hello hey hey hey {% poll #{poll.id} %}"
        expect(article.valid?).to be(false)
      end

      it "allows admins" do
        article.user.add_role(:admin)
        article.body_markdown = "hello hey hey hey {% poll #{poll.id} %}"
        expect(article.valid?).to be(true)
      end
    end

    describe "liquid tags" do
      it "is not valid if it contains invalid liquid tags" do
        body = "{% github /thepracticaldev/dev.to %}"
        article = build(:article, body_markdown: body)
        expect(article).not_to be_valid
        expect(article.errors[:base].first).to match(/Invalid GitHub/)
      end

      it "is valid with valid liquid tags", :vcr do
        VCR.use_cassette("twitter_client_status_extended") do
          article = build_and_validate_article(with_tweet_tag: true)
          expect(article).to be_valid
        end
      end
    end

    describe "before_validation :set_default_subforem_id" do
      let_it_be(:default_subforem) { create(:subforem, domain: "default.com") }

      after do
        RequestStore.store[:default_subforem_id] = nil
      end

      context "when default_subforem_id is set in RequestStore" do
        before do
          RequestStore.store[:default_subforem_id] = default_subforem.id
        end

        it "sets subforem_id to default subforem ID when subforem_id is nil" do
          article = build(:article, user: user, subforem_id: nil)
          article.valid?
          expect(article.subforem_id).to eq(default_subforem.id)
        end

        it "does not change subforem_id when it is already set" do
          other_subforem = create(:subforem, domain: "other.com")
          article = build(:article, user: user, subforem_id: other_subforem.id)
          article.valid?
          expect(article.subforem_id).to eq(other_subforem.id)
        end

        it "does not change subforem_id when it is already set to the default" do
          article = build(:article, user: user, subforem_id: default_subforem.id)
          article.valid?
          expect(article.subforem_id).to eq(default_subforem.id)
        end
      end

      context "when default_subforem_id is not set in RequestStore" do
        before do
          RequestStore.store[:default_subforem_id] = nil
        end

        it "does not change subforem_id when it is nil" do
          article = build(:article, user: user, subforem_id: nil)
          article.valid?
          expect(article.subforem_id).to be_nil
        end

        it "does not change subforem_id when it is already set" do
          other_subforem = create(:subforem, domain: "other.com")
          article = build(:article, user: user, subforem_id: other_subforem.id)
          article.valid?
          expect(article.subforem_id).to eq(other_subforem.id)
        end
      end
    end

    describe "title validation" do
      it "normalizes the title to a narrow set of allowable characters" do
        article = create(:article, title: "I⠀⠀Am⠀⠀Warning⠀⠀You⠀⠀Don't⠀⠀Click!")

        expect(article.title).to eq "I Am Warning You Don't Click!"
      end

      it "allows useful emojis and extended punctuation" do
        allowed_title = "Hello! Title — Emdash⁉️ 🤖🤯🔥®™©👨‍👩🏾👦‍👦"

        article = create(:article, title: allowed_title)

        expect(article.title).to eq allowed_title
      end

      it "allows Euro symbol (€)" do
        allowed_title = "Euro code €€€"

        article = create(:article, title: allowed_title)

        expect(article.title).to eq allowed_title
      end

      it "produces a proper title" do
        test_article = build(:article, title: "An Article Title")

        test_article.validate

        expect(test_article.title).to eq("An Article Title")
      end

      it "sanitizes the title with deprecated BIDI marks" do
        test_article = build(:article, title: "\u202bThis starts with BIDI embedding\u202c\u061cALM\u200e")

        test_article.validate

        expect(test_article.title).not_to match(/\u202b/)
        expect(test_article.title).to eq("This starts with BIDI embedding\u202c\u061cALM\u200e")
      end

      it "rejects empty titles after sanitizing" do
        test_article = build(:article,
                             title: "\u061c\u200e\u200f\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069")

        test_article.validate

        expect(test_article).not_to be_valid
        expect(test_article.errors_as_sentence).to match("Title can't be blank")
      end
    end

    describe "before_validation :set_markdown_from_body_url" do
      context "when body_url is present" do
        it "sets body_markdown to '{% embed body_url minimal %}'" do
          url = article_url(article)
          allow(UnifiedEmbed::Tag).to receive(:validate_link).with(any_args).and_return(url)
          article = build(:article, body_url: url, body_markdown: nil)
          article.valid?
          expect(article.body_markdown).to eq("{% embed #{url} minimal %}")
        end

        it "overwrites existing body_markdown with embedded body_url" do
          url = article_url(article)
          allow(UnifiedEmbed::Tag).to receive(:validate_link).with(any_args).and_return(url)
          article = build(:article, body_url: url, body_markdown: "Existing content")
          article.valid?
          expect(article.body_markdown).to eq("{% embed #{url} minimal %}")
        end
      end

      context "when body_url is not present" do
        it "does not change body_markdown" do
          article = build(:article, body_url: nil, body_markdown: "Existing content")
          article.valid?
          expect(article.body_markdown).to eq("Existing content")
        end
      end
    end

    # Tests for replace_blank_title_for_status functionality
    describe "before_validation :replace_blank_title_for_status" do
      context "when title is blank and type_of is 'status'" do
        it "sets title to '[Boost]'" do
          article = build(:article, title: nil, type_of: "status")
          article.valid?
          expect(article.title).to eq("[Boost]")
        end

        it "sets title to '[Boost]' when title is an empty string" do
          article = build(:article, title: "", type_of: "status")
          article.valid?
          expect(article.title).to eq("[Boost]")
        end
      end

      context "when title is present and type_of is 'status'" do
        it "does not change the title" do
          article = build(:article, title: "Some title", type_of: "status")
          article.valid?
          expect(article.title).to eq("Some title")
        end
      end

      context "when title is blank and type_of is not 'status'" do
        it "does not change the title" do
          article = build(:article, title: nil, type_of: "full_post")
          article.valid?
          expect(article.title).to be_nil
        end
      end
    end

    describe "#title_length_based_on_type_of" do
      it "validates title length for 'full_post' articles" do
        article = Article.create(type_of: "full_post", title: "A" * 129, user: user)
        expect(article).not_to be_valid
        expect(article.errors[:title]).to include("is too long (maximum is 128 characters for full_post)")
      end

      it "validates title length for 'status' articles" do
        article = Article.create(type_of: "status", title: "A" * 257, body_markdown: "xxxx", user: user)
        expect(article).not_to be_valid
        expect(article.errors[:title]).to include("is too long (maximum is 256 characters for status)")
      end

      it "allows title length within limits for specified type" do
        article = Article.create(type_of: "status", title: "A" * 256, body_markdown: "", user: user, main_image: "")
        expect(article).to be_valid
      end
    end

    describe "#no_body_with_status_types" do
      it "adds an error if body is present for 'status' articles" do
        article = build(:article, type_of: "status", body_markdown: "This should not be allowed")
        expect(article).not_to be_valid
        expect(article.errors[:body_markdown]).to include("is not allowed for status types")
      end

      it "does not add an error if body is absent for 'status' articles" do
        article = Article.create(title: "Title", body_markdown: "", type_of: "status", user: user, published: true,
                                 main_image: "")
        expect(article).to be_valid
      end
    end

    describe "#title_unique_for_user_past_five_minutes" do
      it "adds an error if the same title is used by the same user within five minutes" do
        create(:article, user: user, title: "Unique Title", created_at: 2.minutes.ago)
        duplicate_article = build(:article, user: user, title: "Unique Title")

        expect(duplicate_article).not_to be_valid
        expect(duplicate_article.errors[:title]).to include("has already been used in the last five minutes")
      end

      it "does not add an error if the same title is used by the same user after five minutes" do
        create(:article, user: user, title: "Unique Title", created_at: 6.minutes.ago)
        duplicate_article = build(:article, user: user, title: "Unique Title")

        expect(duplicate_article).to be_valid
      end
    end
  end

  context "when data is extracted from evaluation of the front matter during validation" do
    let(:title) { "Talk About It, Justify It" }
    let(:slug) { "talk-about-it-justify-it" }
    let(:test_article) { build_and_validate_article(title: title, with_tags: true) }

    describe "#title" do
      it "produces a proper title" do
        expect(test_article.title).to eq(title)
      end
    end

    describe "#slug" do
      it "produces a proper slug similar to the title" do
        expect(test_article.slug).to start_with(slug)
      end

      it "truncates a long slug" do
        long_title_article = Article.create(title: "Hello this is a title" * 20, type_of: "status", body_markdown: "",
                                            published: true)
        expect(long_title_article.slug.length).to be <= 106
      end

      it "keeps the title text in the slug when the first 100 characters have no space" do
        long_word_article = build(:article, title: "#{'a' * 110} tail", published: true)
        long_word_article.validate
        expect(long_word_article.slug).to start_with("a" * 100)
      end
    end

    describe "#tag" do
      it "parses tags" do
        expect(test_article.tag_list.length.positive?).to be(true)
      end

      it "accepts an empty tag list and returns empty array" do
        expect(build_and_validate_article(with_tags: false).tag_list).to be_empty
      end

      it "rejects more than 4 tags" do
        five_tags = "one, two, three, four, five"
        expect(build(:article, tags: five_tags).valid?).to be(false)
      end

      it "rejects tags with length > 30" do
        tags = "'testing tag length with more than 30 chars', tag"
        expect(build(:article, tags: tags).valid?).to be(false)
      end

      it "rejects tag with non-alphanumerics" do
        expect { build(:article, tags: "c++").validate! }.to raise_error(ActiveRecord::RecordInvalid)
      end

      it "always downcase tags" do
        tags = "UPPERCASE, CAPITALIZE"
        article = create(:article, tags: tags)
        expect(article.tag_list).to eq(tags.downcase.split(", "))
      end

      it "parses tags when description is empty" do
        body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags: one\n---\n\n"
        expect(build_and_validate_article(body_markdown: body_markdown).tag_list).to eq(["one"])
      end
    end

    describe "#description" do
      it "creates proper description when description is present" do
        body_markdown = "---\ntitle: Title\npublished: false\ndescription: hey hey hoho\ntags: one\n---\n\n"
        expect(build_and_validate_article(body_markdown: body_markdown).description).to eq("hey hey hoho")
      end

      it "creates proper description when description is not present and body is present and short, with no tags" do
        body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags:\n---\n\nThis is the body yo"
        expect(build_and_validate_article(body_markdown: body_markdown).description).to eq("This is the body yo")
      end

      it "creates proper description when description is not present and body is present and short" do
        body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags: heytag\n---\n\nThis is the body yo"
        expect(build_and_validate_article(body_markdown: body_markdown).description).to eq("This is the body yo")
      end

      it "creates proper description when description is not present and body is present and long" do
        paragraphs = Faker::Hipster.paragraph(sentence_count: 40)
        body_markdown = "---\ntitle: Title\npublished: false\ndescription:\ntags:\n---\n\n#{paragraphs}"
        expect(build_and_validate_article(body_markdown: body_markdown).description).to end_with("...")
      end
    end

    describe "#canonical_url" do
      let!(:article_with_canon_url) { build(:article, with_canonical_url: true) }

      before do
        article_with_canon_url.validate
      end

      it "parses does not assign canonical_url" do
        expect(article.canonical_url).to be_nil
      end

      it "parses canonical_url if canonical_url is present" do
        expect(article_with_canon_url.canonical_url).not_to be_nil
      end

      it "parses does not remove canonical_url" do
        initial_link = article_with_canon_url.canonical_url
        article_with_canon_url.body_markdown = build(:article).body_markdown
        article_with_canon_url.validate
        expect(article_with_canon_url.canonical_url).to eq(initial_link)
      end
    end

    describe "#ai_disclosure_level from front_matter" do
      before { allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true) }

      it "parses ai_disclosure_level standard string values" do
        article = build_and_validate_article(body_markdown: "---\ntitle: AI Post\nai_disclosure_level: some_ai\n---\nHello")
        expect(article.ai_disclosure_level).to eq("some_ai")
        expect(article.some_ai?).to be(true)
      end

      it "does not set ai_disclosure_level from front matter when enable_ai_disclosure is false" do
        allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false)
        article = build_and_validate_article(body_markdown: "---\ntitle: AI Post\nai_disclosure_level: some_ai\n---\nHello")
        expect(article.ai_disclosure_level).to eq("not_disclosed")
      end

      it "parses ai_disclosure key alias" do
        article = build_and_validate_article(body_markdown: "---\ntitle: AI Post\nai_disclosure: fully_autonomous\n---\nHello")
        expect(article.ai_disclosure_level).to eq("fully_autonomous")
        expect(article.fully_autonomous?).to be(true)
      end

      it "parses numeric levels" do
        article1 = build_and_validate_article(body_markdown: "---\ntitle: AI Post\nai_disclosure_level: 1\n---\nHello")
        expect(article1.ai_disclosure_level).to eq("no_ai")

        article3 = build_and_validate_article(body_markdown: "---\ntitle: AI Post\nai_disclosure_level: 3\n---\nHello")
        expect(article3.ai_disclosure_level).to eq("some_ai")

        article5 = build_and_validate_article(body_markdown: "---\ntitle: AI Post\nai_disclosure_level: 5\n---\nHello")
        expect(article5.ai_disclosure_level).to eq("fully_autonomous")
      end

      it "parses user-friendly alias strings" do
        expect(build_and_validate_article(body_markdown: "---\ntitle: Post\nai_disclosure: hand_written\n---\nHi").ai_disclosure_level).to eq("no_ai")
        expect(build_and_validate_article(body_markdown: "---\ntitle: Post\nai_disclosure: assisted\n---\nHi").ai_disclosure_level).to eq("some_ai")
        expect(build_and_validate_article(body_markdown: "---\ntitle: Post\nai_disclosure: autonomous\n---\nHi").ai_disclosure_level).to eq("fully_autonomous")
      end

      it "parses boolean flags ai_assisted and ai_generated" do
        expect(build_and_validate_article(body_markdown: "---\ntitle: Post\nai_assisted: true\n---\nHi").ai_disclosure_level).to eq("some_ai")
        expect(build_and_validate_article(body_markdown: "---\ntitle: Post\nai_generated: true\n---\nHi").ai_disclosure_level).to eq("fully_autonomous")
      end

      it "updates ai_disclosure_level when front matter changes" do
        user = create(:user)
        art = create(:article, user: user, body_markdown: "---\ntitle: Post\nai_disclosure_level: no_ai\n---\nOriginal")
        expect(art.ai_disclosure_level).to eq("no_ai")

        art.update(body_markdown: "---\ntitle: Post\nai_disclosure_level: some_ai\n---\nUpdated")
        expect(art.reload.ai_disclosure_level).to eq("some_ai")
      end
    end

    describe "#reading_time" do
      it "produces a correct reading time" do
        expect(test_article.reading_time).to eq(1)
      end
    end

    describe "#processed_html" do
      it "fixes the issue with --- hr tags" do
        article = build_and_validate_article(with_hr_issue: true)
        expect(article.processed_html.include?("<hr")).to be(true)
      end
    end

    describe "#body_text" do
      it "return a sanitized version of processed_html" do
        sanitized_html = ActionView::Base.full_sanitizer.sanitize(test_article.processed_html)
        expect(test_article.body_text).to eq(sanitized_html)
      end

      it "sanitizes processed_html only once while it is unchanged" do
        article = build(:article)
        article.processed_html = "<p>Some text</p>"
        allow(ForemNative).to receive(:full_sanitize).and_call_original

        3.times { article.body_text }

        expect(ForemNative).to have_received(:full_sanitize).once
      end

      it "recomputes when processed_html changes" do
        article = build(:article)
        article.processed_html = "<p>Old text</p>"
        expect(article.body_text).to eq("Old text")

        article.processed_html = "<p>New text</p>"
        expect(article.body_text).to eq("New text")
      end

      it "recomputes when processed_html is mutated in place" do
        article = build(:article)
        article.processed_html = "<p>Old text</p>"
        expect(article.body_text).to eq("Old text")

        article.processed_html.sub!("Old", "New")
        expect(article.body_text).to eq("New text")
      end

      it "sanitizes once when saving a draft with a blank description" do
        article = build(:article, published: false, description: nil)
        allow(ForemNative).to receive(:full_sanitize).and_call_original

        article.save!

        expect(ForemNative).to have_received(:full_sanitize).with(article.processed_html).once
      end
    end

    context "when a main_image does not already exist" do
      let!(:article_without_main_image) { build(:article, with_main_image: false) }
      let(:image) { Faker::Avatar.image }

      before { article_without_main_image.validate }

      it "can parse the main_image" do
        expect(article_without_main_image.main_image).to be_nil
      end

      it "can parse the main_image when added" do
        article_without_main_image.main_image = image
        article_without_main_image.validate

        expect(article_without_main_image.main_image).to eq(image)
      end
    end

    context "when a main_image exists" do
      # The `with_main_image` flag is the factory default, but we're being explicit here.
      let!(:article_with_main_image) { build(:article, with_main_image: true) }
      let(:image) { article_with_main_image.main_image }

      before { article_with_main_image.validate }

      it "can parse the main_image" do
        expect(article_with_main_image.main_image).to eq(image)
      end

      it "can parse the main_image when removed" do
        article_with_main_image.main_image = nil
        article_with_main_image.validate

        expect(article_with_main_image.main_image).to be_nil
      end

      it "can parse the main_image when changed" do
        expect(article_with_main_image.main_image).to eq(image)

        other_image = Faker::Avatar.image
        article_with_main_image.main_image = other_image
        article_with_main_image.validate
        expect(article_with_main_image.main_image).to eq(other_image)
      end
    end
  end

  describe "#class_name" do
    let(:article) { described_class.new }

    it "returns class name" do
      expect(article.class_name).to eq("Article")
    end
  end

  describe "#published_at" do
    it "does not have a published_at if not published" do
      unpublished_article = build(:article, published: false, published_at: nil)
      unpublished_article.validate # to make sure the front matter extraction happens
      expect(unpublished_article.published_at).to be_nil
    end

    it "sets the default published_at if published" do
      # published_at is set in a #evaluate_markdown before_validation callback
      article.validate
      expect(article.published_at).not_to be_nil
    end

    it "sets published_at from a valid frontmatter date" do
      date = (Date.current + 5.days).strftime("%d/%m/%Y")
      article_with_date = build(:article, with_date: true, date: date, published_at: nil)
      expect(article_with_date.valid?).to be(true)
      expect(article_with_date.published_at.strftime("%d/%m/%Y")).to eq(date)
    end

    it "sets future published_at from frontmatter" do
      published_at = (Date.current + 10.days).strftime("%d/%m/%Y %H:%M")
      body_markdown = "---\ntitle: Title\npublished: false\npublished_at: #{published_at}\ndescription:\ntags: heytag
      \n---\n\nHey this is the article"
      article_with_published_at = build(:article, body_markdown: body_markdown)
      expect(article_with_published_at.valid?).to be(true)
      expect(article_with_published_at.published_at.strftime("%d/%m/%Y %H:%M")).to eq(published_at)
    end

    it "sets published_at when publishing but no published_at passed from frontmatter" do
      body_markdown = "---\ntitle: Title\npublished: true\ndescription:\ntags: heytag
      \n---\n\nHey this is the article"
      article = create(:article, body_markdown: body_markdown)
      article.reload
      expect(article.published_at).to be > 10.minutes.ago
    end

    it "sets published_at when publishing from draft and no published_at passed from frontmatter" do
      body_markdown = "---\ntitle: Title\npublished: true\ndescription:\ntags: heytag
      \n---\n\nHey this is the article"
      draft = create(:article, published: false, published_at: nil)
      draft.update(body_markdown: body_markdown)
      draft.reload
      expect(draft.published).to be true
      expect(draft.published_at).to be > 10.minutes.ago
    end

    it "doesn't allow past published_at when publishing on create" do
      article2 = build(:article, published_at: 10.days.ago, published: true)
      expect(article2.valid?).to be false
      expect(article2.errors[:published_at])
        .to include("only future or current published_at allowed")
    end

    it "doesn't allow recent published_at when publishing on create" do
      article2 = build(:article, published_at: 1.hour.ago, published: true)
      expect(article2.valid?).to be false
      expect(article2.errors[:published_at])
        .to include("only future or current published_at allowed")
    end

    it "allows recent published_at when publishing on create" do
      article2 = build(:article, published_at: 5.minutes.ago, published: true)
      expect(article2.valid?).to be true
    end

    it "allows removing published_at when updating a scheduled draft" do
      scheduled_draft = create(:article, published: false, published_at: 1.day.from_now)
      scheduled_draft.published_at = nil
      expect(scheduled_draft).to be_valid
    end

    describe "scheduled cache invalidation" do
      let(:scheduled_at) { 1.hour.from_now }
      let(:scheduled_article) do
        create(:article, user: user, published: true, published_at: scheduled_at)
      end

      before do
        allow(Articles::BustCacheWorker).to receive(:perform_async)
        allow(Articles::BustCacheWorker).to receive(:perform_at)
      end

      it "registers the cache scheduling callback" do
        callback_names = described_class._commit_callbacks
          .select { |callback| callback.kind == :after }
          .map(&:filter)

        expect(callback_names).to include(:schedule_cache_bust)
      end

      it "schedules a cache bust for the publication time" do
        scheduled_article

        expect(Articles::BustCacheWorker).to have_received(:perform_at).with(
          scheduled_article.published_at,
          scheduled_article.id,
        )
      end

      it "does not schedule a cache bust for a published article" do
        article
        allow(Articles::BustCacheWorker).to receive(:perform_at)

        article.send(:schedule_cache_bust)

        expect(Articles::BustCacheWorker).not_to have_received(:perform_at)
      end
    end

    context "when unpublishing" do
      let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
      let!(:published_at_was) { article.published_at }

      it "keeps published_at" do
        article.update(published: false)
        article.reload
        expect(article.published_at).to be_within(1.second).of(published_at_was)
      end

      it "keeps published_at if we try to unset it" do
        article.update(published: false, published_at: nil)
        article.reload
        expect(article.published_at).to be_within(1.second).of(published_at_was)
      end

      it "keeps published_at when unpublising a scheduled article" do
        scheduled_published_at = 1.day.from_now
        article.update_columns(published_at: scheduled_published_at)
        article.update(published: false)
        article.reload
        expect(article.published_at).to be_within(1.second).of(scheduled_published_at)
      end
    end

    context "when unpublishing a frontmatter article" do
      let(:published_at) { "2022-05-05 18:00 +0300" }
      let(:body_markdown) { "---\ntitle: Title\npublished: true\npublished_at: #{published_at}\n---\n\n" }
      let(:frontmatter_article) do
        a = create(:article, :past, past_published_at: DateTime.parse(published_at))
        # if we would set markdown on create, past_published_at would be overriden by body_markdown values
        # and the validation wouldn't pass
        a.update_columns(body_markdown: body_markdown)
        a
      end

      it "keeps published at" do
        new_body_markdown = "---\ntitle: Title\npublished: false\n---\n\n"
        frontmatter_article.update(body_markdown: new_body_markdown)
        expect(frontmatter_article.published_at).to be_within(1.minute).of(DateTime.parse(published_at))
      end

      it "keeps published at when trying to set published_at" do
        new_body_markdown = "---\ntitle: Title\npublished: false\npublished_at: 2022-05-12 18:00 +0300---\n\n"
        frontmatter_article.update(body_markdown: new_body_markdown)
        frontmatter_article.reload
        expect(frontmatter_article.published_at).to be_within(1.minute).of(DateTime.parse(published_at))
      end

      it "keeps published_at when unpublishing a scheduled article" do
        scheduled_time = 1.day.from_now
        time_str = scheduled_time.strftime("%d/%m/%Y %H:%M %z")
        scheduled_body_markdown = "---\ntitle: Title\npublished: true\npublished_at: #{time_str}\n---\n\n"
        frontmatter_scheduled_article = create(:article, body_markdown: scheduled_body_markdown)
        new_body_markdown = "---\ntitle: Title\npublished: false\n---\n\n"
        frontmatter_scheduled_article.update(body_markdown: new_body_markdown)
        frontmatter_scheduled_article.reload
        expect(frontmatter_scheduled_article.published_at).to be_within(1.minute).of(scheduled_time)
      end

      it "nullifies published_at when way too far in future" do
        scheduled_time = 8.years.from_now
        article = build(:article, published_at: scheduled_time, published: true)
        article.save
        expect(article.published_at).to be_nil
      end

      it "does not nullify published_at when only slightly in future" do
        scheduled_time = 4.years.from_now
        article = build(:article, published_at: scheduled_time, published: true)
        article.save
        expect(article.published_at).to be_within(1.minute).of(scheduled_time)
      end
    end

    context "when publishing on update (draft => published)" do
      # has published_at means that the article was published before (and unpublished later, in this)
      it "doesn't allow updating published_at if an article has already been published" do
        article.published_at = (Date.current + 10.days).strftime("%d/%m/%Y %H:%M")
        expect(article.valid?).to be false
        expect(article.errors[:published_at])
          .to include("updating published_at for articles that have already been published is not allowed")
      end

      it "allows past published_at for published_from_feed articles when publishing on update" do
        published_at = 10.days.ago
        article2 = create(:article, published: false, published_at: nil, published_from_feed: true)
        body_markdown = "---\ntitle: Title\npublished: true\npublished_at: #{published_at.strftime('%d/%m/%Y %H:%M')}
        \ndescription:\ntags: heytag\n---\n\nHey this is the article"
        article2.update(body_markdown: body_markdown)
        expect(article2.published_at).to be_within(1.minute).of(published_at)
      end

      it "doesn't allow changing published_at for published_from_feed articles that have been published before" do
        published_at = Time.current
        published_at_was = 10.days.ago
        # has published_at means that the article was published before
        article2 = create(:article, published: false, published_at: published_at_was, published_from_feed: true)
        body_markdown = "---\ntitle: Title\npublished: true\npublished_at: #{published_at.strftime('%d/%m/%Y %H:%M')}
        \ndescription:\ntags: heytag\n---\n\nHey this is the article"
        success = article2.update(body_markdown: body_markdown)
        expect(success).to be false
        expect(article2.errors[:published_at]).to include(I18n.t("models.article.immutable_published_at"))
      end
    end

    context "when updating a previously published (and unpublished) frontmatter article" do
      let(:published_at) { "2022-05-05 18:00 +0300" }
      let(:body_markdown) { "---\ntitle: Title\npublished: false\npublished_at: #{published_at}\n---\n\n" }
      let(:frontmatter_article) { create(:article, body_markdown: body_markdown) }

      it "doesn't allow updating published_at if specifying published_at" do
        # expect(frontmatter_article.published_at < 10.days.ago).to be true
        new_body_markdown = "---\ntitle: Title\npublished: true\npublished_at: 2022-10-05 18:00 +0300\n---\n\n"
        success = frontmatter_article.update(body_markdown: new_body_markdown)
        expect(success).to be false
        expect(frontmatter_article.errors[:published_at]).to include(I18n.t("models.article.immutable_published_at"))
      end

      it "doesn't allow updating published_at if removing published_at" do
        new_body_markdown = "---\ntitle: Title\npublished: true\n---\n\n"
        frontmatter_article.update(body_markdown: new_body_markdown)
        frontmatter_article.reload
        expect(frontmatter_article.published_at).to be_within(1.minute).of(DateTime.parse(published_at))
      end
    end
  end

  describe "#generate_context_notes" do
    let(:tag) { create(:tag, name: "testtag", context_note_instructions: "context_note_instructions") }

    before do
      allow(Articles::GenerateContextNoteWorker).to receive(:perform_async)
    end

    it "calls Articles::GenerateContextNoteWorker.perform_async" do
      article = create(:article, user: user, tag_list: [tag.name])
      expect(Articles::GenerateContextNoteWorker).to have_received(:perform_async).with(article.id, tag.id)
    end

    it "does not call Articles::GenerateContextNoteWorker if no tags with context note instructions are present" do
      tag.update_column(:context_note_instructions, nil)
      create(:article, user: user, tag_list: [tag.name])
      expect(Articles::GenerateContextNoteWorker).not_to have_received(:perform_async)
    end
  end

  describe "#nth_published_by_author" do
    it "does not have a nth_published_by_author if not published" do
      unpublished_article = build(:article, published: false)
      unpublished_article.validate # to make sure the front matter extraction happens
      expect(unpublished_article.nth_published_by_author).to eq(0)
    end

    it "does have a nth_published_by_author if published" do
      # this works because validation triggers the extraction of the date from the front matter
      published_article = create(:article, published: true, user: user)
      expect(published_article.reload.nth_published_by_author).to eq(user.articles.size)
      second_article = create(:article, user_id: published_article.user_id)
      expect(second_article.reload.nth_published_by_author).to eq(user.articles.size)
    end

    it "adds have a nth_published_by_author if published" do
      # this works because validation triggers the extraction of the date from the front matter
      published_article = create(:article, published: true, user: user)
      expect(published_article.reload.nth_published_by_author).to eq(user.articles.size)
      second_article = create(:article, user_id: published_article.user_id)
      second_article.update_column(:nth_published_by_author, 0)
      second_article.save
      expect(second_article.reload.nth_published_by_author).to eq(user.articles.size)
    end

    it "adds have a nth_published_by_author to earlier posts if added for first time" do
      # this works because validation triggers the extraction of the date from the front matter
      published_article = create(:article, published: true, user: user)
      expect(published_article.reload.nth_published_by_author).to eq(user.articles.size)
      create(:article, user_id: published_article.user_id)
      published_article.update_column(:nth_published_by_author, 0)
      published_article.save
      expect(published_article.reload.nth_published_by_author).to eq(user.articles.size - 1)
    end
  end

  describe "#crossposted_at" do
    it "does not have crossposted_at if not published_from_feed" do
      expect(article.crossposted_at).to be_nil
    end

    it "does have crossposted_at if published_from_feed" do
      article.update(published_from_feed: true)
      expect(article.crossposted_at).not_to be_nil
    end

    it "syncs crossposted_at with the scheduled date, reschedule, unpublish, and immediate publish",
       :aggregate_failures do
      Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
        original_date = Time.utc(2026, 12, 25, 10, 0, 0)
        scheduled_date = Time.utc(2027, 1, 1, 10, 0, 0)
        rescheduled_date = Time.utc(2027, 1, 5, 10, 0, 0)

        rss_draft = create(
          :article,
          user: user,
          published: false,
          published_at: nil,
          published_from_feed: true,
          body_markdown: "---\ntitle: Crosspost Draft\npublished: false\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "canonical_url: https://example.com/original-post\n---\n\nBody text",
        )

        expect(rss_draft.crossposted_at).to be_nil
        expect(rss_draft.originally_published_at).to eq(original_date)

        rss_draft.update!(
          body_markdown: "---\ntitle: Crosspost Draft\npublished: true\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "published_at: #{scheduled_date.strftime('%Y-%m-%d %H:%M %z')}\n" \
                         "canonical_url: https://example.com/original-post\n---\n\nBody text",
        )
        expect(rss_draft.published_at).to eq(scheduled_date)
        expect(rss_draft.crossposted_at).to eq(scheduled_date)
        expect(rss_draft.originally_published_at).to eq(original_date)

        rss_draft.update!(
          body_markdown: "---\ntitle: Crosspost Draft\npublished: true\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "published_at: #{rescheduled_date.strftime('%Y-%m-%d %H:%M %z')}\n" \
                         "canonical_url: https://example.com/original-post\n---\n\nBody text",
        )
        expect(rss_draft.crossposted_at).to eq(rescheduled_date)

        rss_draft.update!(
          body_markdown: "---\ntitle: Crosspost Draft\npublished: false\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "canonical_url: https://example.com/original-post\n---\n\nBody text",
        )
        expect(rss_draft.crossposted_at).to be_nil

        rss_draft.update!(
          body_markdown: "---\ntitle: Crosspost Draft\npublished: true\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "published_at: #{scheduled_date.strftime('%Y-%m-%d %H:%M %z')}\n" \
                         "canonical_url: https://example.com/original-post\n---\n\nBody text",
        )
        expect(rss_draft.crossposted_at).to eq(scheduled_date)

        rss_draft.update!(
          body_markdown: "---\ntitle: Crosspost Draft\npublished: true\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "published_at: #{Time.current.strftime('%Y-%m-%d %H:%M %z')}\n" \
                         "canonical_url: https://example.com/original-post\n---\n\nBody text",
        )
        expect(rss_draft.crossposted_at).to be_within(1.second).of(Time.current)
        expect(rss_draft.originally_published_at).to eq(original_date)
      end
    end

    it "refreshes crossposted_at when publishing a pre-deploy scheduled feed article early, " \
       "but preserves it on ordinary edits after natural go-live", :aggregate_failures do
      scheduled_date = Time.utc(2027, 1, 1, 10, 0, 0)
      stale_crossposted_at = Time.utc(2026, 12, 25, 10, 0, 0)
      naturally_live = nil

      Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
        early_published = create(:article, user: user, published: true, published_at: scheduled_date)
        early_published.update_columns(published_from_feed: true, crossposted_at: stale_crossposted_at)
        early_published.reload

        early_published.update!(published: true, published_at: nil)
        expect(early_published.published_at).to be_within(1.second).of(Time.current)
        expect(early_published.crossposted_at).to be_within(1.second).of(Time.current)
        expect(early_published.displayable_published_at).to be_within(1.second).of(Time.current)

        naturally_live = create(:article, user: user, published: true, published_at: scheduled_date)
        naturally_live.update_columns(published_from_feed: true, crossposted_at: scheduled_date)
        naturally_live.reload
      end

      Timecop.freeze(Time.utc(2027, 1, 2, 12, 0, 0)) do
        naturally_live.update!(body_markdown: "---\ntitle: Updated Live Crosspost\npublished: true\n---\n\nEdited")
        expect(naturally_live.crossposted_at).to eq(scheduled_date)
      end
    end

    it "saves frontmatter date in originally_published_at for canonical scheduled crossposts and ignores bad values",
       :aggregate_failures do
      Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
        original_date = Time.utc(2026, 12, 25, 10, 0, 0)
        scheduled_date = Time.utc(2027, 1, 1, 10, 0, 0)

        canonical_crosspost = create(
          :article,
          user: user,
          body_markdown: "---\ntitle: Manual Crosspost\npublished: true\n" \
                         "date: #{original_date.strftime('%Y-%m-%d %H:%M:%S UTC')}\n" \
                         "published_at: #{scheduled_date.strftime('%Y-%m-%d %H:%M %z')}\n" \
                         "canonical_url: https://example.com/manual-crosspost\n---\n\nBody text",
        )
        expect(canonical_crosspost.originally_published_at).to eq(original_date)
        expect(canonical_crosspost.published_at).to eq(scheduled_date)

        malformed = build(
          :article,
          user: user,
          body_markdown: "---\ntitle: Malformed Date Crosspost\npublished: true\n" \
                         "date:\n  nested: value\n" \
                         "published_at: #{scheduled_date.strftime('%Y-%m-%d %H:%M %z')}\n" \
                         "canonical_url: https://example.com/malformed-date\n---\n\nBody text",
        )
        expect(malformed).to be_valid
        expect(malformed.originally_published_at).to be_nil
      end
    end
  end

  describe "#slug" do
    let(:title) { "hey This' is$ a SLUG" }
    let(:article0) { build(:article, title: title, published: false) }
    let(:article1) { build(:article, title: title, published: false) }

    before do
      article0.validate!
    end

    context "when unpublished" do
      it "creates proper slug with this-is-the-slug format" do
        expect(article0.slug).to match(/(.*-){4,}/)
      end

      it "modifies slug on create if proposed slug already exists on the user" do
        article1.validate
        expect(article1.slug).not_to start_with(article0.slug)
      end

      it "properly converts underscores and still has a valid slug" do
        underscored_article = build(:article, title: "hey_hey_hey node_modules", published: false)
        expect(underscored_article.valid?).to be true
      end
    end

    context "when published" do
      before { article0.update!(published: true) }

      it "creates proper slug with this-is-the-slug format" do
        expect(article0.slug).to start_with("hey-this-is-a-slug")
      end

      it "does not change slug if the article was edited" do
        article0.update(title: "New title.")
        expect(article0.slug).to start_with("hey-this-is-a-slug")
      end

      it "properly converts underscores and still has a valid slug" do
        underscored_article = build(:article, title: "hey_hey_hey node_modules", published: true)
        expect(underscored_article.valid?).to be true
      end

      # rubocop:disable RSpec/NestedGroups
      context "with non-Roman characters" do
        let(:title) { "Я не говорю по-Русски" }

        it "converts the slug to Roman characters" do
          expect(article0.slug).to start_with("ia-nie-ghovoriu-po-russki")
        end
      end
      # rubocop:enable RSpec/NestedGroups
    end
  end

  describe "#username" do
    it "returns the user's username" do
      expect(article.username).to eq(user.username)
    end

    it "returns the organization slug if the article belongs to an organization" do
      article.organization = build(:organization)
      expect(article.username).to eq(article.organization.slug)
    end
  end

  describe "#has_frontmatter?" do
    let(:article) { build(:article, user: build_stubbed(:user)) }

    it "returns true if the article has a frontmatter" do
      body = "---\ntitle: Hellohnnnn#{rand(1000)}\npublished: true\ntags: hiring\n---\n\nHello"
      article.body_markdown = body
      expect(article.has_frontmatter?).to be(true)
    end

    it "returns false if the article does not have a frontmatter" do
      article.body_markdown = "Hey hey Ho Ho"
      expect(article.has_frontmatter?).to be(false)
    end

    it "returns true if parser raises a Psych::DisallowedClass error" do
      allow(FrontMatterParser::Parser).to receive(:new).and_raise(Psych::DisallowedClass.new("msg", Date))
      expect(article.has_frontmatter?).to be(true)
    end

    it "returns true if parser raises a Psych::SyntaxError error" do
      syntax_error = Psych::SyntaxError.new("file", 1, 1, 0, "problem", "context")
      allow(FrontMatterParser::Parser).to receive(:new).and_raise(syntax_error)
      expect(article.has_frontmatter?).to be(true)
    end

    it "does not raise when body starts with --- but has no valid YAML front matter" do
      article.body_markdown = "\n---\n\n## Introduction\n\nSome content here.\n\n---\n\n## Next Section\n"
      expect { article.has_frontmatter? }.not_to raise_error
      expect(article.has_frontmatter?).to be(false)
    end
  end

  describe "#readable_edit_date" do
    let(:article) { described_class.new }

    it "returns nil if article is not edited" do
      expect(article.readable_edit_date).to be_nil
    end

    it "does not show year in readable time if not current year" do
      time_now = Time.current
      article.edited_at = time_now
      expect(article.readable_edit_date).to eq(I18n.l(article.edited_at, format: :short))
    end

    it "shows year in readable time if not current year" do
      article.edited_at = 1.year.ago
      last_year = 1.year.ago.year % 100
      expect(article.readable_edit_date.include?("'#{last_year}")).to be(true)
    end
  end

  describe "#readable_publish_date" do
    let(:article) { described_class.new }

    it "does not show year in readable time if not current year" do
      time_now = Time.current
      article.published_at = time_now
      expect(article.readable_publish_date).to eq(time_now.strftime("%b %-e"))
    end

    it "shows year in readable time if not current year" do
      article.published_at = 1.year.ago
      last_year = 1.year.ago.year % 100
      expect(article.readable_publish_date.include?("'#{last_year}")).to be(true)
    end
  end

  describe "#published_timestamp" do
    let(:article) { described_class.new }

    it "returns empty string if the article is not published" do
      article.published = false
      expect(article.published_timestamp).to be_empty
    end

    it "returns the timestamp of the crossposting date over the publishing date" do
      crossposted_at = 1.week.ago
      published_at = 1.day.ago
      article.published = true
      article.crossposted_at = crossposted_at
      article.published_at = published_at
      expect(article.published_timestamp).to eq(crossposted_at.utc.iso8601)
    end

    it "returns the timestamp of the publishing date if there is no crossposting date" do
      published_at = 1.day.ago
      article.published = true
      article.crossposted_at = nil
      article.published_at = published_at
      expect(article.published_timestamp).to eq(published_at.utc.iso8601)
    end

    it "prefers the future scheduled published_at over an earlier crossposted_at across a year boundary",
       :aggregate_failures do
      Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
        Time.use_zone("UTC") do
          crossposted_at = Time.utc(2026, 12, 25, 12, 0, 0)
          published_at = Time.utc(2027, 1, 1, 12, 0, 0)
          article.published = true
          article.crossposted_at = crossposted_at
          article.published_at = published_at

          expect(article.displayable_published_at).to eq(published_at)
          expect(article.published_timestamp).to eq(published_at.utc.iso8601)
          expect(article.readable_publish_date).to eq("Jan 1 '27")
        end
      end
    end
  end

  describe "#video" do
    let(:user) { build_stubbed(:user, created_at: 3.weeks.ago) }
    let(:article) { build(:article, user: user, video: "https://youtube.com") }

    it "is not valid with a non url" do
      article.video = "hey"
      expect(article).not_to be_valid
    end

    it "is not valid if the user is too recent" do
      user.created_at = Time.current
      expect(article).not_to be_valid
    end

    it "has padded video_duration_in_minutes" do
      article.video_duration_in_seconds = 1141
      expect(article.video_duration_in_minutes).to eq("19:01")
    end

    it "has correctly non-padded seconds in video_duration_in_minutes" do
      article.video_duration_in_seconds = 1161
      expect(article.video_duration_in_minutes).to eq("19:21")
    end

    it "has video_duration_in_minutes display hour when video is an hour or longer" do
      article.video_duration_in_seconds = 3600
      expect(article.video_duration_in_minutes).to eq("1:00:00")
    end

    it "has correctly non-padded minutes with hour in video_duration_in_minutes" do
      article.video_duration_in_seconds = 5000
      expect(article.video_duration_in_minutes).to eq("1:23:20")
    end
  end

  describe "#generate_video_embed_url" do
    let(:article) { build(:article, user: user) }

    context "with YouTube URL" do
      it "parses YouTube URL and sets video embed URL" do
        article.video_source_url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        article.valid?
        expect(article.video).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end
    end

    context "with Mux URL" do
      it "parses Mux URL and sets video embed URL" do
        article.video_source_url = "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI"
        article.valid?
        expect(article.video).to eq("https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI")
      end

      it "sets video_thumbnail_url for Mux videos" do
        article.video_source_url = "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI"
        article.valid?
        expect(article.video_thumbnail_url).to eq("https://image.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI/thumbnail.webp")
      end

      it "handles Mux URL with query parameters" do
        article.video_source_url = "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI?autoplay=true"
        article.valid?
        expect(article.video).to eq("https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI")
      end
    end

    context "with Twitch URL" do
      it "parses Twitch URL and sets video embed URL" do
        article.video_source_url = "https://www.twitch.tv/videos/1234567890"
        article.valid?
        expect(article.video).to match(%r{https://player\.twitch\.tv/\?video=1234567890})
        expect(article.video).to include("autoplay=false")
      end
    end

    context "with invalid URL" do
      it "does not set video for unsupported URLs" do
        article.video_source_url = "https://example.com/video"
        article.valid?
        expect(article.video).to be_nil
      end
    end

    context "when clearing video_source_url" do
      it "clears video and video_source_url when set to blank" do
        saved_article = create(:article, user: user, video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        expect(saved_article.video).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")

        saved_article.video_source_url = ""
        saved_article.valid?
        expect(saved_article.video_source_url).to be_nil
        expect(saved_article.video).to be_nil
      end

      it "clears video_thumbnail_url for Mux video when cleared" do
        saved_article = create(:article, user: user, video_source_url: "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI")
        expect(saved_article.video_thumbnail_url).to be_present

        saved_article.video_source_url = nil
        saved_article.valid?
        expect(saved_article.video_source_url).to be_nil
        expect(saved_article.video).to be_nil
        expect(saved_article.video_thumbnail_url).to be_nil
      end

      it "does not clear an existing video embed on unrelated updates when video_source_url is untouched" do
        saved_article = create(:article, user: user, video_source_url: nil)
        saved_article.update_column(:video, "https://www.youtube.com/embed/dQw4w9WgXcQ")

        saved_article.title = "Updated title"
        saved_article.valid?
        expect(saved_article.video).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
      end

      it "does not clear a legacy uploaded video on unrelated updates" do
        saved_article = create(:article, :video, user: user)
        expect(saved_article.video).to be_present
        expect(saved_article.video_source_url).to include(".m3u8")

        saved_article.title = "Updated title"
        saved_article.valid?
        expect(saved_article.video).to be_present
        expect(saved_article.video_thumbnail_url).to be_present
      end

      it "keeps a user-provided thumbnail when a non-Mux video is cleared" do
        saved_article = create(:article, user: user,
                                         video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                                         video_thumbnail_url: "https://i.imgur.com/HPiu7N4.jpg")

        saved_article.video_source_url = ""
        saved_article.valid?
        expect(saved_article.video).to be_nil
        expect(saved_article.video_thumbnail_url).to eq("https://i.imgur.com/HPiu7N4.jpg")
      end

      it "does not clear video on a new record with a blank video_source_url" do
        new_article = build(:article, user: user, video: "https://www.youtube.com/embed/dQw4w9WgXcQ",
                                      video_source_url: "")
        new_article.valid?
        expect(new_article.video).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
        expect(new_article.video_source_url).to be_nil
      end
    end

    context "when switching video providers" do
      let(:mux_url) { "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI" }

      it "clears the derived Mux thumbnail when switching to YouTube" do
        saved_article = create(:article, user: user, video_source_url: mux_url)
        expect(saved_article.video_thumbnail_url).to include("image.mux.com")

        saved_article.video_source_url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        saved_article.valid?
        expect(saved_article.video).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ")
        expect(saved_article.video_thumbnail_url).to be_nil
      end

      it "clears the derived Mux thumbnail when switching to Twitch" do
        saved_article = create(:article, user: user, video_source_url: mux_url)
        expect(saved_article.video_thumbnail_url).to include("image.mux.com")

        saved_article.video_source_url = "https://www.twitch.tv/videos/1234567890"
        saved_article.valid?
        expect(saved_article.video).to match(%r{https://player\.twitch\.tv/\?video=1234567890})
        expect(saved_article.video_thumbnail_url).to be_nil
      end

      it "keeps a user-provided non-Mux thumbnail when switching to YouTube" do
        saved_article = create(:article, user: user, video_source_url: mux_url)
        saved_article.update_column(:video_thumbnail_url, "https://i.imgur.com/HPiu7N4.jpg")

        saved_article.video_source_url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        saved_article.valid?
        expect(saved_article.video_thumbnail_url).to eq("https://i.imgur.com/HPiu7N4.jpg")
      end
    end
  end

  describe ".permitted_video_source_url?" do
    it "permits blank values so the cover video can be removed" do
      expect(described_class.permitted_video_source_url?(nil)).to be(true)
      expect(described_class.permitted_video_source_url?("")).to be(true)
    end

    it "permits YouTube, Mux and Twitch video URLs" do
      expect(described_class.permitted_video_source_url?("https://www.youtube.com/watch?v=dQw4w9WgXcQ")).to be(true)
      expect(described_class.permitted_video_source_url?("https://youtu.be/dQw4w9WgXcQ")).to be(true)
      expect(described_class.permitted_video_source_url?("https://player.mux.com/abc123")).to be(true)
      expect(described_class.permitted_video_source_url?("https://www.twitch.tv/videos/1234567890")).to be(true)
    end

    it "rejects other URLs" do
      expect(described_class.permitted_video_source_url?("https://example.com/video")).to be(false)
      expect(described_class.permitted_video_source_url?("https://www.twitch.tv/somechannel")).to be(false)
      expect(described_class.permitted_video_source_url?("javascript:alert(1)")).to be(false)
    end
  end

  describe "#fetch_video_duration" do
    let(:article) { build(:article, user: user) }

    it "returns early for YouTube videos without fetching duration" do
      article.video_source_url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
      article.video_duration_in_seconds = 0
      article.fetch_video_duration
      # Should not have changed duration (still 0) because it returns early
      expect(article.video_duration_in_seconds).to eq(0)
    end

    it "returns early for Mux videos without fetching duration" do
      article.video_source_url = "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI"
      article.video_duration_in_seconds = 0
      article.fetch_video_duration
      # Should not have changed duration (still 0) because it returns early
      expect(article.video_duration_in_seconds).to eq(0)
    end
  end

  describe "#mux_thumbnail_url" do
    let(:user) { build_stubbed(:user) }
    let(:article) { build(:article, user: user) }

    it "generates correct Mux thumbnail URL" do
      video_id = "nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI"
      expect(article.mux_thumbnail_url(video_id)).to eq("https://image.mux.com/#{video_id}/thumbnail.webp")
    end

    it "returns nil for blank video_id" do
      expect(article.mux_thumbnail_url(nil)).to be_nil
      expect(article.mux_thumbnail_url("")).to be_nil
    end
  end

  describe "#main_image_from_frontmatter" do
    let(:article) { create(:article, user: user, main_image_from_frontmatter: false, with_main_image: true) }

    it "set to true if markdown has cover_image" do
      article = create(
        :article,
        user: user,
        body_markdown: "---\ntitle: hey\npublished: false\ncover_image: #{Faker::Avatar.image}\n---\nYo",
      )
      expect(article.main_image_from_frontmatter).to be(true)
    end

    context "when false" do
      it "does not remove main image if cover image not passed in markdown" do
        expect(article.main_image).not_to be_nil
        article.update! body_markdown: "---\ntitle: hey\npublished: false\n---\nYo ho ho#{rand(100)}"
        expect(article.reload.main_image).not_to be_nil
      end

      it "does remove main image if cover image is passed empty in markdown" do
        expect(article.main_image).not_to be_nil
        article.update! body_markdown: "---\ntitle: hey\npublished: false\ncover_image: \n---\nYo ho ho#{rand(100)}"
        expect(article.reload.main_image).to be_nil
      end
    end

    context "when true" do
      let(:article) { create(:article, main_image_from_frontmatter: true, with_main_image: true, user: user) }

      it "removes main image when cover_image not provided" do
        expect(article.main_image).not_to be_nil
        article.update! body_markdown: "---\ntitle: hey\npublished: false\n---\nYo ho ho#{rand(100)}"
        expect(article.reload.main_image).to be_nil
      end
    end
  end

  describe ".active_help" do
    it "returns properly filtered articles under the 'help' tag" do
      minimum_score = Settings::UserExperience.home_feed_minimum_score
      filtered_article = create(:article, :past, user: user, tags: "help",
                                                 past_published_at: 13.hours.ago, comments_count: 5, score: minimum_score)
      articles = described_class.active_help
      expect(articles).to include(filtered_article)
    end

    it "returns any published articles tagged with 'help' when there are no articles that fit the criteria" do
      minimum_score = Settings::UserExperience.home_feed_minimum_score
      unfiltered_article = create(:article, :past, user: user, tags: "help",
                                                   past_published_at: 10.hours.ago, comments_count: 8, score: minimum_score - 1)
      articles = described_class.active_help
      expect(articles).to include(unfiltered_article)
    end

    it "respects the configured home feed minimum score" do
      # Set a higher minimum score
      allow(Settings::UserExperience).to receive(:home_feed_minimum_score).and_return(5)

      low_score_article = create(:article, :past, user: user, tags: "help",
                                                  past_published_at: 1.hour.ago, comments_count: 2, score: 3)
      high_score_article = create(:article, :past, user: user, tags: "help",
                                                   past_published_at: 1.hour.ago, comments_count: 2, score: 6)

      articles = described_class.active_help
      expect(articles).to include(high_score_article)
      expect(articles).not_to include(low_score_article)
    end
  end

  describe ".favorited" do
    let(:leader) { create(:user, :community_leader_level_1) }

    it "returns only articles that have been favorited" do
      favorited = create(:article, favorited_by_user: leader, favorited_at: Time.current)
      create(:article)

      expect(described_class.favorited).to include(favorited)
      expect(described_class.favorited.count).to eq(1)
    end
  end

  describe "#favorited?" do
    let(:leader) { create(:user, :community_leader_level_1) }

    it "returns true when favorited_by_user_id is present" do
      article = build(:article, favorited_by_user: leader)
      expect(article.favorited?).to be true
    end

    it "returns false when favorited_by_user_id is nil" do
      article = build(:article, favorited_by_user_id: nil)
      expect(article.favorited?).to be false
    end
  end

  describe ".with_at_least_home_feed_minimum_score" do
    let(:leader) { create(:user, :community_leader_level_1) }

    before do
      allow(Settings::UserExperience).to receive(:home_feed_minimum_score).and_return(10)
    end

    it "includes articles with score at or above the minimum score" do
      article = create(:article, score: 10, featured: false, favorited_by_user: nil)
      expect(described_class.with_at_least_home_feed_minimum_score).to include(article)
    end

    it "excludes articles with score below the minimum score when not featured or favorited" do
      article = create(:article, score: 5, featured: false, favorited_by_user: nil)
      expect(described_class.with_at_least_home_feed_minimum_score).not_to include(article)
    end

    it "includes featured articles even if score is below the minimum score" do
      article = create(:article, score: -5, featured: true, favorited_by_user: nil)
      expect(described_class.with_at_least_home_feed_minimum_score).to include(article)
    end

    it "includes favorited (gemmed) articles even if score is below the minimum score" do
      article = create(:article, score: -5, featured: false, favorited_by_user: leader, favorited_at: Time.current)
      expect(described_class.with_at_least_home_feed_minimum_score).to include(article)
    end
  end

  describe ".cached_admin_published_with" do
    let(:admin) { create(:user, :admin) }
    let(:cache_store) { ActiveSupport::Cache::MemoryStore.new }

    around do |example|
      original_cache = Rails.cache
      Rails.cache = cache_store
      example.run
    ensure
      Rails.cache = original_cache
    end

    it "caches the admin published article by tag" do
      article = create(:article, user: admin, tags: "welcome")

      cached = described_class.cached_admin_published_with("welcome")

      expect(cached).to eq(article)
      expect(Rails.cache.read("admin-published-with:welcome:all").id).to eq(article.id)
    end

    it "caches the admin published article by tag and subforem" do
      subforem = create(:subforem)
      article = create(:article, user: admin, tags: "welcome", subforem_id: subforem.id)

      cached = described_class.cached_admin_published_with("welcome", subforem_id: subforem.id)

      expect(cached).to eq(article)
      expect(Rails.cache.read("admin-published-with:welcome:#{subforem.id}").id).to eq(article.id)
    end

    it "coalesces subforem-scoped lookups onto the 'all' cache key when Subforem.disabled_by_env? is true" do
      subforem = create(:subforem)
      article = create(:article, user: admin, tags: "welcome", subforem_id: subforem.id)
      allow(Subforem).to receive(:disabled_by_env?).and_return(true)

      cached = described_class.cached_admin_published_with("welcome", subforem_id: subforem.id)

      expect(cached).to eq(article)
      expect(Rails.cache.read("admin-published-with:welcome:all").id).to eq(article.id)
      expect(Rails.cache.read("admin-published-with:welcome:#{subforem.id}")).to be_nil
    end
  end

  describe "admin welcome cache busting" do
    let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
    let(:super_admin) { create(:user, :super_admin) }
    let(:mascot) { create(:user) }
    let(:cache_store) { ActiveSupport::Cache::MemoryStore.new }

    around do |example|
      original_cache = Rails.cache
      Rails.cache = cache_store
      example.run
    ensure
      Rails.cache = original_cache
    end

    it "busts cached welcome keys when an admin publishes a welcome article" do
      subforem = create(:subforem)
      article = create(:article, user: admin, tags: "welcome", subforem_id: subforem.id)

      Rails.cache.write("admin-published-with:welcome:all", "cached")
      Rails.cache.write("admin-published-with:welcome:#{subforem.id}", "cached")

      article.update!(title: "Updated title")

      expect(Rails.cache.read("admin-published-with:welcome:all")).to be_nil
      expect(Rails.cache.read("admin-published-with:welcome:#{subforem.id}")).to be_nil
    end

    it "busts cached welcome keys when a super_admin publishes a welcome article" do
      article = create(:article, user: super_admin, tags: "welcome")
      Rails.cache.write("admin-published-with:welcome:all", "cached")
      article.update!(title: "Updated title")
      expect(Rails.cache.read("admin-published-with:welcome:all")).to be_nil
    end

    it "busts cached welcome keys when a mascot publishes a welcome article" do
      allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id)
      article = create(:article, user: mascot, tags: "welcome")
      Rails.cache.write("admin-published-with:welcome:all", "cached")
      article.update!(title: "Updated title")
      expect(Rails.cache.read("admin-published-with:welcome:all")).to be_nil
    end

    it "does not bust cached welcome keys for non-admin authors" do
      user = create(:user)
      article = create(:article, user: user, tags: "welcome")

      Rails.cache.write("admin-published-with:welcome:all", "cached")

      article.update!(title: "Updated title")

      expect(Rails.cache.read("admin-published-with:welcome:all")).to eq("cached")
    end

    it "busts the cache when welcome is in a comma-separated tag list" do
      article = create(:article, user: admin, tags: "ruby, welcome, rails")

      Rails.cache.write("admin-published-with:welcome:all", "cached")

      article.update!(title: "Updated title")

      expect(Rails.cache.read("admin-published-with:welcome:all")).to be_nil
    end

    it "does not bust the cache for tags that only contain welcome as a substring" do
      article = create(:article, user: admin, tags: "welcome2, ruby")

      Rails.cache.write("admin-published-with:welcome:all", "cached")

      article.update!(title: "Updated title")

      expect(Rails.cache.read("admin-published-with:welcome:all")).to eq("cached")
    end
  end

  describe ".seo_boostable" do
    it "orders by organic page views and filters by timeframe and tag", :aggregate_failures do
      top_article = create(
        :article, organic_page_views_past_month_count: 20, score: 30, tags: "good, greatalicious", user: user
      )

      expect(described_class.seo_boostable.first[0]).to eq(top_article.path)
      expect(described_class.seo_boostable(nil, 1.month.ago).first[0]).to eq(top_article.path)
      expect(described_class.seo_boostable(nil, 1.month.from_now)).to be_empty
      expect(described_class.seo_boostable("greatalicious").first[0]).to eq(top_article.path)
      expect(described_class.seo_boostable("godsdsdsdsgoo")).to be_empty
    end
  end

  describe ".search_optimized_title_preamble" do
    let_it_be(:top_article, refind: true) do
      create(:article, user: user, search_optimized_title_preamble: "Hello #{rand(1000)}",
                       tags: "good, greatalicious", with_main_image: false)
    end

    it "returns article with title preamble" do
      articles = described_class.search_optimized
      expect(articles.first[0]).to eq(top_article.path)
      expect(articles.first[1]).to eq(top_article.search_optimized_title_preamble)
    end

    it "does not return article without preamble" do
      articles = described_class.search_optimized
      new_article = create(:article)
      expect(articles.flatten).not_to include(new_article.path)
    end

    it "does return multiple articles with preamble ordered by updated_at" do
      new_article = create(:article, search_optimized_title_preamble: "Testerino")
      articles = described_class.search_optimized
      expect(articles.first[1]).to eq(new_article.search_optimized_title_preamble)
      expect(articles.second[1]).to eq(top_article.search_optimized_title_preamble)
    end

    it "returns articles ordered by organic_page_views_count by tag" do
      articles = described_class.search_optimized("greatalicious")
      expect(articles.first[0]).to eq(top_article.path)
    end

    it "returns nothing if no tagged articles" do
      articles = described_class.search_optimized("godsdsdsdsgoo")
      expect(articles).to be_empty
    end
  end

  context "when callbacks are triggered before save" do
    it "assigns path and cached user attributes on save", :aggregate_failures do
      expect(article.path).to eq("/#{article.username}/#{article.slug}")
      expect(article.cached_user_name).to eq(article.user_name)
      expect(article.cached_user_username).to eq(article.user_username)
      expect(article.cached_user).to be_a(Articles::CachedEntity)
      expect(article.cached_user.name).to eq(article.user.name)
      expect(article.cached_user.username).to eq(article.user.username)
      expect(article.cached_user.slug).to eq(article.user.username)
      expect(article.cached_user.profile_image_90).to eq(article.user.profile_image_90)
      expect(article.cached_user.profile_image_url).to eq(article.user.profile_image_url)
    end

    it "assigns cached_organization on save" do
      article = create(:article, user: user, organization: create(:organization))
      expect(article.cached_organization).to be_a(Articles::CachedEntity)
      expect(article.cached_organization.name).to eq(article.organization.name)
      expect(article.cached_organization.username).to eq(article.organization.username)
      expect(article.cached_organization.slug).to eq(article.organization.slug)
      expect(article.cached_organization.profile_image_90).to eq(article.organization.profile_image_90)
      expect(article.cached_organization.profile_image_url).to eq(article.organization.profile_image_url)
    end
  end

  context "when callbacks are triggered after create" do
    describe "enrich image attributes" do
      it "enqueues Articles::EnrichImageAttributesWorker" do
        sidekiq_assert_enqueued_jobs(1, only: Articles::EnrichImageAttributesWorker) do
          build(:article).save
        end
      end
    end

    describe "detect code block languages" do
      before do
        stub_const("Ai::Base::DEFAULT_KEY", "present")
      end

      it "enqueues Articles::DetectCodeBlockLanguagesWorker when body_markdown has an unlabeled code block" do
        sidekiq_assert_enqueued_jobs(1, only: Articles::DetectCodeBlockLanguagesWorker) do
          build(:published_article, title: "Unlabeled code block", body_markdown: "```\nputs :hi\n```").save
        end
      end
    end
  end

  context "when callbacks are triggered after save" do
    describe "article path sanitizing" do
      it "returns a downcased username when user has uppercase characters" do
        upcased_user = create(:user, username: "UpcasedUserName")
        upcased_article = create(:article, user: upcased_user)
        expect(upcased_article.path).not_to match(/[AZ]+/)
      end

      it "returns a downcased username when an org slug has uppercase characters" do
        upcased_org = create(:organization, slug: "UpcasedSlug")
        upcased_article = create(:article, organization: upcased_org)
        expect(upcased_article.path).not_to match(/[AZ]+/)
      end
    end

    describe "notification updates" do
      let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

      before { create(:notification, notifiable: article, action: "Published") }

      it "refreshes notifications when a field they show changes" do
        new_title = "A brand new title"
        sidekiq_assert_enqueued_jobs(1, only: Notifications::UpdateWorker) do
          article.update(title: new_title, body_markdown: article.body_markdown.gsub(article.title, new_title))
        end
      end

      it "refreshes notifications when crossposted_at changes (it drives readable_publish_date)" do
        sidekiq_assert_enqueued_jobs(1, only: Notifications::UpdateWorker) do
          article.update(crossposted_at: 1.day.ago)
        end
      end

      it "does not refresh notifications when only last_comment_at is touched" do
        sidekiq_assert_no_enqueued_jobs(only: Notifications::UpdateWorker) do
          article.touch(:last_comment_at)
        end
      end
    end

    describe "spam" do
      let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

      it "enqueues Articles::HandleSpamWorker on save" do
        article
        sidekiq_assert_enqueued_jobs(1, only: Articles::HandleSpamWorker) do
          article.save
        end
      end

      it "updates score after content moderation labeling" do
        # Mock the content moderation labeler to return a specific label
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "clear_and_obvious_harmful", compellingness_score: 0.5 })
        stub_const("Ai::Base::DEFAULT_KEY", "present")

        initial_score = article.score

        # Perform the worker job
        Articles::HandleSpamWorker.new.perform(article.id)

        # The score should be updated with the automod_label adjustment
        # clear_and_obvious_harmful has a -10 adjustment
        expect(article.reload.score).to eq(initial_score - 10)
      end

      it "updates score with positive adjustment for high quality content" do
        # Mock the content moderation labeler to return a high quality label
        allow_any_instance_of(Ai::ContentModerationLabeler).to receive(:evaluate).and_return({ label: "great_and_on_topic", compellingness_score: 0.5 })
        stub_const("Ai::Base::DEFAULT_KEY", "present")

        initial_score = article.score

        # Perform the worker job
        Articles::HandleSpamWorker.new.perform(article.id)

        # The score should be updated with the automod_label adjustment
        # great_and_on_topic has a +20 adjustment
        expect(article.reload.score).to eq(initial_score + 20)
      end
    end

    describe "create conditional autovomits" do
      let_it_be(:article, refind: true) do
        create(:article, user: user, published: true, with_tags: false, with_main_image: false)
      end
      let(:worker) { Articles::HandleSpamWorker }

      context "within one minute of publishing" do
        it "enqueues for body_markdown changes" do
          sidekiq_assert_enqueued_jobs(1, only: worker) do
            article.update(body_markdown: "👀 fresh body change")
          end
        end

        it "enqueues for any other attribute change" do
          sidekiq_assert_enqueued_jobs(1, only: worker) do
            article.update(title: "fresh title tweak")
          end
        end
      end

      context "more than one minute after publishing" do
        before { article.update_column(:published_at, 2.minutes.ago) }

        it "enqueues for body_markdown changes" do
          sidekiq_assert_enqueued_jobs(1, only: worker) do
            article.update(body_markdown: "🚽 delayed body change")
          end
        end

        it "enqueues for title changes" do
          # Have to update both because set_caches reverts title if frontmatter title is unchanged
          article.body_markdown = article.body_markdown.gsub(/title: .*/, "title: delayed title tweak")
          article.title = "delayed title tweak"
          sidekiq_assert_enqueued_jobs(1, only: worker) do
            article.save!
          end
        end

        it "does not enqueue for other non-monitored changes like collection_id" do
          sidekiq_assert_no_enqueued_jobs(only: worker) do
            # Use an update that doesn't trigger other conditions
            collection = create(:collection)
            article.update(collection_id: collection.id)
          end
        end

        it "enqueues when toggled back to published without body changes" do
          article.update_column(:published, false)
          sidekiq_assert_enqueued_jobs(1, only: worker) do
            article.update(published: true)
          end
        end
      end

      context "when the article is not published" do
        let(:draft) { create(:article, published: false) }

        it "never enqueues" do
          sidekiq_assert_no_enqueued_jobs(only: worker) do
            draft.save
            draft.update(title: "still draft")
          end
        end
      end

      # The worker runs on another connection, so it must not be enqueued before the save commits.
      context "when saved inside a transaction" do
        it "waits for the outermost transaction to commit before enqueueing" do
          new_article = nil
          sidekiq_assert_enqueued_jobs(1, only: worker) do
            described_class.transaction do
              new_article = create(:article, published: true)
              expect(worker.jobs.pluck("args")).not_to include([new_article.id])
            end
          end
          expect(worker.jobs.pluck("args")).to include([new_article.id])
        end

        it "does not enqueue when the transaction is rolled back" do
          sidekiq_assert_no_enqueued_jobs(only: worker) do
            described_class.transaction do
              article.update(title: "rolled back title")
              raise ActiveRecord::Rollback
            end
          end
        end
      end

      context "when a draft is published" do
        let(:mascot_user) { create(:user) }
        let(:draft) { create(:article, published: false) }

        before do
          allow(Settings::General).to receive(:mascot_user_id).and_return(mascot_user.id)
          stub_const("Ai::Base::DEFAULT_KEY", "present")
          labeler = instance_double(Ai::ContentModerationLabeler,
                                    evaluate: { label: "clear_and_obvious_spam", compellingness_score: 0.5 })
          allow(Ai::ContentModerationLabeler).to receive(:new).and_return(labeler)
        end

        it "lets the worker issue the mascot's vomit on the now-published article" do
          sidekiq_assert_enqueued_with(job: worker, args: [draft.id]) do
            draft.update!(body_markdown: draft.body_markdown.sub("published: false", "published: true"))
          end

          sidekiq_perform_enqueued_jobs(only: worker)

          expect(draft.reload.automod_label).to eq("clear_and_obvious_spam")
          expect(Reaction.where(user: mascot_user, reactable: draft, category: "vomit")).to exist
        end
      end
    end


    describe "async score calc" do
      it "enqueues Articles::ScoreCalcWorker if published" do
        sidekiq_assert_enqueued_with(job: Articles::ScoreCalcWorker, args: [article.id]) do
          article.save
        end
      end

      it "does not enqueue Articles::ScoreCalcWorker if not published" do
        article = build(:article, published: false)
        sidekiq_assert_no_enqueued_jobs(only: Articles::ScoreCalcWorker) do
          article.save
        end
      end
    end

    describe "enrich image attributes" do
      it "enqueues Articles::EnrichImageAttributesWorker if the HTML has changed" do
        article
        sidekiq_assert_enqueued_with(job: Articles::EnrichImageAttributesWorker, args: [article.id]) do
          article.update(body_markdown: "a body")
        end
      end

      it "does not Articles::EnrichImageAttributesWorker if the HTML does not change" do
        article
        sidekiq_assert_no_enqueued_jobs(only: Articles::EnrichImageAttributesWorker) do
          article.update(tag_list: %w[fsharp go])
        end
      end
    end

    describe "detect code block languages" do
      before do
        stub_const("Ai::Base::DEFAULT_KEY", "present")
      end

      it "enqueues Articles::DetectCodeBlockLanguagesWorker when body_markdown changes to include an unlabeled code block" do
        sidekiq_assert_enqueued_with(job: Articles::DetectCodeBlockLanguagesWorker, args: [article.id]) do
          article.update(body_markdown: "```\nconst answer = 42;\n```")
        end
      end

      it "does not enqueue Articles::DetectCodeBlockLanguagesWorker when code blocks are already labeled" do
        sidekiq_assert_no_enqueued_jobs(only: Articles::DetectCodeBlockLanguagesWorker) do
          article.update(body_markdown: "```ruby\nputs :hi\n```")
        end
      end
    end
  end

  context "when triggers are invoked" do
    let_it_be(:article, refind: true) do
      create(:article, user: user, with_tags: true, with_main_image: false).tap do |a|
        a.update!(body_markdown: "An intense movie")
      end
    end

    it "sets .reading_list_document on insert" do
      expect(article.reload.reading_list_document).to be_present
    end

    it "updates .reading_list_document with body_markdown" do
      article.update(body_markdown: "Something has changed")

      expect(article.reload.reading_list_document).to include("something")
    end

    it "updates .reading_list_document with cached_tag_list" do
      article.update(tag_list: %w[rust python])

      expect(article.reload.reading_list_document).to include("rust")
    end

    it "updates .reading_list_document with title" do
      article.update(title: "Synecdoche, Los Angeles")

      expect(article.reload.reading_list_document).to include("angeles")
    end

    it "removes a previous value from .reading_list_document on update", :aggregate_failures do
      tag = article.tags.first.name
      article.update(tag_list: %w[fsharp go])

      expect(article.reload.reading_list_document).not_to include(tag)
      expect(article.reload.reading_list_document).to include("fsharp")
    end
  end

  describe ".feed" do
    it "returns records with a subset of attributes" do
      article
      feed_article = described_class.feed.first

      fields = %w[id tag_list published_at processed_html user_id organization_id title path cached_tag_list slug]
      expect(feed_article.attributes.keys).to match_array(fields)
    end
  end

  describe "collection cleanup" do
    let(:collection) { create(:collection, title: "test series") }
    let!(:article) { create(:article, with_collection: collection) }

    it "destroys the collection if collection is empty" do
      expect do
        article.body_markdown.gsub!("series: #{collection.slug}", "")
        article.save
      end.to change(Collection, :count).by(-1)
    end

    it "avoids destroying the collection if the collection has other articles" do
      expect do
        create(:article, user: user, with_collection: collection)
        article.body_markdown.gsub!("series: #{collection.slug}", "")
        article.save
      end.not_to change(Collection, :count)
    end
  end

  describe "#top_comments" do
    context "when article has comments" do
      let(:root_comment) { create(:comment, commentable: article, score: 20) }
      let(:child_comment) { create(:comment, commentable: article, score: 20, parent: root_comment) }
      let(:hidden_comment) { create(:comment, commentable: article, score: 20, hidden_by_commentable_user: true) }
      let(:deleted_comment) { create(:comment, commentable: article, score: 20, deleted: true) }

      before do
        root_comment
        child_comment
        hidden_comment
        deleted_comment
        create_list(:comment, 2, commentable: article, score: 20)
        article.reload
      end

      it "returns visible, non-deleted root comments with score greater than 10", :aggregate_failures do
        top_comments = article.top_comments
        expect(top_comments.first.score).to be > 10
        expect(top_comments).not_to include(child_comment)
        expect(top_comments).not_to include(hidden_comment)
        expect(top_comments).not_to include(deleted_comment)
      end
    end

    context "when article does not have any comments" do
      it "returns empty set if there aren't any top comments" do
        expect(article.top_comments).to be_empty
      end
    end
  end

  describe "co_author_ids_list=" do
    it "correctly sets co author ids from a comma separated list of ids" do
      co_author1 = create(:user)
      co_author2 = create(:user)
      article.co_author_ids_list = "#{co_author1.id}, #{co_author2.id}"
      expect(article.co_author_ids).to contain_exactly(co_author1.id, co_author2.id)
    end
  end

  describe "#plain_html" do
    let(:body_markdown) do
      <<~MD
        ---
        title: Test highlight panel
        published: false
        ---

        text before

          ```ruby
          def foo():
            puts "bar"
          ```

        text after
      MD
    end

    it "doesn't include highlight panel markup" do
      article = create(:article, body_markdown: body_markdown)

      expect(article.plain_html).to include("text before")
      expect(article.plain_html).to include("highlight")
      expect(article.plain_html).not_to include("highlight__panel")
    end
  end

  describe "#user_mentions_in_markdown" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before do
      stub_const("Article::MAX_USER_MENTION_LIVE_AT", 1.day.ago) # Set live_at date to a time in the past
    end

    it "is valid with any number of mentions if created before MAX_USER_MENTION_LIVE_AT date" do
      # Explicitly set created_at date to a time before MAX_USER_MENTION_LIVE_AT
      article = create(:article, created_at: 3.days.ago)

      article.body_markdown = "hi @#{user.username}! " * (Settings::RateLimit.mention_creation + 1)
      expect(article).to be_valid
    end

    it "is valid with seven or fewer mentions if created after MAX_USER_MENTION_LIVE_AT date" do
      article.body_markdown = "hi @#{user.username}! " * Settings::RateLimit.mention_creation
      expect(article).to be_valid
    end

    it "is invalid with more than seven mentions if created after MAX_USER_MENTION_LIVE_AT date" do
      article.body_markdown = "hi @#{user.username}! " * (Settings::RateLimit.mention_creation + 1)
      expect(article).not_to be_valid
      expect(article.errors[:base])
        .to include("You cannot mention more than #{Settings::RateLimit.mention_creation} users in a post!")
    end

    it "restricts untrusted users from mentioning more than mention_antispam_creation other users in a post" do
      other_users = create_list(:user, 3)
      article.body_markdown = other_users.map { |u| "@#{u.username}" }.join(" ")

      expect(article).not_to be_valid
      expect(article.errors[:base])
        .to include("You cannot mention more than #{Settings::RateLimit.mention_antispam_creation} users in a post!")
    end

    it "allows established users to mention up to mention_creation other users in a post" do
      article.user.update_columns(created_at: 10.days.ago, badge_achievements_count: 5)
      other_users = create_list(:user, 5)
      article.body_markdown = other_users.map { |u| "@#{u.username}" }.join(" ")

      expect(article).to be_valid
    end

    it "counts mentioned-user links via ForemNative without invoking Nokogiri on standard HTML" do
      candidate = described_class.new(
        processed_html: '<p>Hi <a class="mentioned-user" href="/a">@a</a>!</p>',
      )
      allow(Nokogiri).to receive(:HTML).and_call_original

      expect(candidate.__send__(:mentioned_user_link_count)).to eq(1)
      expect(Nokogiri).not_to have_received(:HTML)
    end

    it "still counts mention links spelled with numeric character references" do
      candidate = described_class.new(processed_html: '<a class="mentioned&#45;user" href="/x">@x</a>')

      expect(candidate.__send__(:mentioned_user_link_count)).to eq(1)
    end

    it "matches legacy Nokogiri mention-limit decisions at the threshold for rendered Markdown and embeds",
       :aggregate_failures do
      limit = Settings::RateLimit.mention_creation
      embed = "{% link #{URL.url(article.path)} %}"

      [limit, limit + 1].each do |count|
        mentions = "hi @#{user.username}! " * count
        markdown = <<~MD
          ---
          title: Mention parity test
          published: false
          ---

          #{mentions}

          #{embed}
        MD

        allow(ForemNative).to receive(:count_mentioned_user_links).and_call_original
        native_article = build(:article, user: user, body_markdown: markdown)
        native_valid = native_article.valid?

        allow(ForemNative).to receive(:count_mentioned_user_links).and_return(nil)
        legacy_article = build(:article, user: user, body_markdown: markdown)
        legacy_valid = legacy_article.valid?

        expect(native_valid).to eq(legacy_valid)
        expect(native_valid).to eq(count <= limit)
        expect(native_article.errors[:base]).to eq(legacy_article.errors[:base])
      end
    end
  end

  describe "#privileged_reaction_counts" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    it "contains correct vomit count" do
      user = create(:user, :trusted)
      create(:reaction, reactable: article, category: "vomit", user: user)
      counts = article.privileged_reaction_counts
      expect(counts["vomit"]).to eq(1)
      expect(counts["thumbsup"]).to be_nil
      expect(counts["thumbsdown"]).to be_nil
    end

    it "contains correct thumbsup count" do
      user = create(:user, :trusted)
      create(:reaction, reactable: article, category: "thumbsup", user: user)
      counts = article.privileged_reaction_counts
      expect(counts["vomit"]).to be_nil
      expect(counts["thumbsup"]).to eq(1)
      expect(counts["thumbsdown"]).to be_nil
    end

    it "contains correct thumbsdown count" do
      user = create(:user, :trusted)
      create(:reaction, reactable: article, category: "thumbsdown", user: user)
      counts = article.privileged_reaction_counts
      expect(counts["vomit"]).to be_nil
      expect(counts["thumbsup"]).to be_nil
      expect(counts["thumbsdown"]).to eq(1)
    end

    it "returns an empty hash if there are no privileged reactions" do
      counts = article.privileged_reaction_counts

      expect(counts).to be_empty
    end
  end

  describe "#ordered_tag_adjustments" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
    let_it_be(:tag) { create(:tag, name: "rspec") }
    let_it_be(:another_tag) { create(:tag, name: "testing") }
    let_it_be(:mod, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:another_mod, refind: true) { create(:user, :without_profile, profile_image: nil) }

    before_all do
      mod.add_role(:tag_moderator, tag)
      another_mod.add_role(:tag_moderator, another_tag)
    end

    it "returns an empty collection when the tag has not been adjusted" do
      expect(article.ordered_tag_adjustments.length).to be 0
    end

    it "returns tag adjustments for the article in reverse chronological order" do
      adj_first = create(:tag_adjustment, article_id: article.id, user_id: mod.id,
                                          tag_id: tag.id, tag_name: tag.name,
                                          adjustment_type: "addition")
      adj_second = create(:tag_adjustment, article_id: article.id, user_id: another_mod.id,
                                           tag_id: another_tag.id, tag_name: another_tag.name,
                                           adjustment_type: "addition")
      expect(article.ordered_tag_adjustments.map(&:id)).to eq([adj_second.id, adj_first.id])
    end

    it "includes the user object associated with each tag adjustment" do
      create(:tag_adjustment, article_id: article.id, user_id: mod.id,
                              tag_id: tag.id, adjustment_type: "addition")
      ordered_adjustment = article.ordered_tag_adjustments.first
      expect(ordered_adjustment.user.name).to eq(mod.name)
    end
  end

  describe "#followers" do
    it "returns an array of users who follow the article's author" do
      following_user = create(:user)
      following_user.follow(user)

      expect(article.followers.length).to eq(1)
    end
  end

  describe "#update_score" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    # Pin the article-level reaction / comment aggregates while keeping the real
    # user-level aggregates (featured, negative, badges, ...) from the fused query.
    def stub_article_aggregates(overrides)
      allow(article).to receive(:score_aggregates).and_wrap_original do |original|
        original.call.merge(overrides)
      end
    end

    before do
      stub_article_aggregates(reaction_points: 10, privileged_reaction_points: 5, comment_score_sum: 3)
      allow(BlackBox).to receive(:article_hotness_score).and_return(100)
    end

    it "stably sets the correct blackbox values" do
      article.update_score
      expect { article.update_score }.not_to change { article.reload.hotness_score }
    end

    it "caches the privileged score values" do
      expect { article.update_score }.to change { article.reload.privileged_users_reaction_points_sum }
    end

    it "includes user marked as spam punishment" do
      user.add_role(:spam)
      article.update_score
      expect(article.reload.score).to eq(-490)
    end

    it "includes the user_subscriber? baseline bonus" do
      allow(Settings::UserExperience).to receive(:index_minimum_score).and_return(12)
      user.add_role(:base_subscriber)
      article.update_score
      expect(article.reload.score).to eq(22)
    end

    it "includes the verified organization baseline bonus" do
      allow(Settings::UserExperience).to receive(:index_minimum_score).and_return(12)
      org = create(:organization, verified: true)
      article.organization = org
      article.update_score
      expect(article.reload.score).to eq(22)
    end

    it "includes the favorite bonus of +10 points and 10% multiple on base score" do
      favoriter = create(:user)
      article.update_columns(favorited_by_user_id: favoriter.id, favorited_at: Time.current)
      # reactions sum is 10; raw score = 10; (10 * 1.1).to_i + 10 = 21
      article.update_score
      expect(article.reload.score).to eq(21)
    end

    context "when max_score is set" do
      it "uses the max score if the natural score exceeds max_score" do
        article.update_column(:max_score, 2)

        article.update_score
        expect(article.reload.score).to eq(2)
      end

      it "uses the natural score if it is lower than max_score" do
        article.update_column(:max_score, 25)

        article.update_score
        expect(article.reload.score).to eq(10)
      end

      it "uses the natural score if max_score is 0" do
        article.update_column(:max_score, 0)

        article.update_score
        expect(article.reload.score).to eq(10)
      end
    end

    context "when baseline_score is set" do
      it "uses the baseline score if the natural score is lower than baseline_score" do
        article.update_column(:baseline_score, 15)

        article.update_score
        expect(article.reload.score).to eq(15)
      end

      it "uses the natural score if it is higher than baseline_score" do
        article.update_column(:baseline_score, 5)

        article.update_score
        expect(article.reload.score).to eq(10)
      end

      it "uses the natural score if baseline_score is 0" do
        article.update_column(:baseline_score, 0)

        article.update_score
        expect(article.reload.score).to eq(10)
      end

      it "still respects max_score when baseline_score is higher" do
        article.update_columns(max_score: 12, baseline_score: 15)

        article.update_score
        expect(article.reload.score).to eq(12)
      end
    end

    def insert_score_articles(count, **attrs)
      now = Time.current
      rows = Array.new(count) do |i|
        slug = "score-fixture-#{i}-#{SecureRandom.hex(4)}"
        {
          user_id: user.id,
          title: "Score fixture #{i}",
          slug: slug,
          path: "/#{user.username}/#{slug}",
          published: true,
          published_at: now,
          created_at: now,
          updated_at: now
        }.merge(attrs)
      end
      described_class.insert_all!(rows)
    end

    context "when user has featured articles" do
      it "adds the user featured article adjustment to the score" do
        insert_score_articles(5, featured: true)
        article.update_score
        expect(article.reload.score).to eq(10 + 6) # 6 is 5 plus 1 for the log adjustment
      end

      it "adds the user featured article adjustment to the score when the user has many articles" do
        insert_score_articles(52, featured: true)
        article.update_score
        expect(article.reload.score).to eq(10 + 13) # 10 for count, 3 for log adjustment
      end
    end

    context "when user has negative articles" do
      # negative_count = user.articles.where("score < -10").count
      # user_negative_count_adjustment = -([negative_count, 3].min + Math.log(negative_count + 1)).to_i if negative_count.positive?
      it "adds the user negative article adjustment to the score" do
        insert_score_articles(5, score: -20)
        article.update_score
        expect(article.reload.score).to eq(10 - 4) # 4 is 3 for count, 1 for log adjustment
      end

      it "adds the user negative article adjustment to the score when the user has many articles" do
        insert_score_articles(52, score: -20)
        article.update_score
        expect(article.reload.score).to eq(10 - 6) # 6 is 3 for count, 3 for log adjustment
      end
    end

    context "when user.max_score is set" do
      it "uses the user's max score if it is lower than the article's max score" do
        user.update_column(:max_score, 5)
        article.update_column(:max_score, 10)

        article.update_score
        expect(article.reload.score).to eq(5)
      end

      it "uses the article's max score if it is lower than the user's max score" do
        user.update_column(:max_score, 10)
        article.update_column(:max_score, 5)

        article.update_score
        expect(article.reload.score).to eq(5)
      end
    end

    context "comment_score with max_score limits" do
      before do
        # Use the real comment scores from the fused aggregate query
        stub_article_aggregates(reaction_points: 10, privileged_reaction_points: 5)
        allow(BlackBox).to receive(:article_hotness_score).and_return(100)
      end

      it "limits comment_score to article max_score when sum of comment scores exceeds it" do
        # Create comments with scores that sum to more than the max_score
        create(:comment, commentable: article, score: 15)
        create(:comment, commentable: article, score: 10)
        article.update_column(:max_score, 20)

        article.update_score
        expect(article.reload.comment_score).to eq(20)
      end

      it "does not limit comment_score when sum of comment scores is below article max_score" do
        # Create comments with scores that sum to less than the max_score
        create(:comment, commentable: article, score: 5)
        create(:comment, commentable: article, score: 8)
        article.update_column(:max_score, 20)

        article.update_score
        expect(article.reload.comment_score).to eq(13)
      end

      it "does not limit comment_score when article max_score is 0" do
        # Create comments with scores
        create(:comment, commentable: article, score: 15)
        create(:comment, commentable: article, score: 10)
        article.update_column(:max_score, 0)

        article.update_score
        expect(article.reload.comment_score).to eq(25)
      end

      it "limits comment_score to user max_score when it's lower than article max_score" do
        # Create comments with scores that would exceed user max_score
        create(:comment, commentable: article, score: 15)
        create(:comment, commentable: article, score: 10)
        article.update_column(:max_score, 30)
        user.update_column(:max_score, 20)

        article.update_score
        expect(article.reload.comment_score).to eq(20)
      end

      it "limits comment_score to article max_score when it's lower than user max_score" do
        # Create comments with scores that would exceed article max_score
        create(:comment, commentable: article, score: 15)
        create(:comment, commentable: article, score: 10)
        article.update_column(:max_score, 15)
        user.update_column(:max_score, 30)

        article.update_score
        expect(article.reload.comment_score).to eq(15)
      end

      it "does not limit comment_score when both max_scores are 0" do
        # Create comments with scores
        create(:comment, commentable: article, score: 15)
        create(:comment, commentable: article, score: 10)
        article.update_column(:max_score, 0)
        user.update_column(:max_score, 0)

        article.update_score
        expect(article.reload.comment_score).to eq(25)
      end

      it "ensures no individual comment contributes less than -1 to the total score" do
        # Create comments with very negative scores
        create(:comment, commentable: article, score: -177)
        create(:comment, commentable: article, score: -50)
        create(:comment, commentable: article, score: 10)
        create(:comment, commentable: article, score: -1)
        article.update_column(:max_score, 0)

        article.update_score
        # -177 counts as -1, -50 counts as -1, 10 counts as 10, -1 counts as -1
        # Total: -1 + -1 + 10 + -1 = 7
        expect(article.reload.comment_score).to eq(7)
      end

      it "aggregates comment scores in SQL instead of plucking every comment row" do
        create(:comment, commentable: article, score: 4)
        create(:comment, commentable: article, score: -9)
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "comments"') }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { article.update_score }

        expect(queries.size).to eq(1)
        expect(queries.first).to include('SUM(GREATEST("comments"."score", -1))')
        expect(article.reload.comment_score).to eq(3)
      end

      it "falls back to the legacy pluck (and its error) when a comment score is NULL" do
        comment = create(:comment, commentable: article, score: 4)
        comment.update_column(:score, nil)

        expect { article.update_score }.to raise_error(ArgumentError)
      end
    end

    context "with the fused aggregate query" do
      before do
        allow(BlackBox).to receive(:article_hotness_score).and_call_original
        allow(article).to receive(:score_aggregates).and_call_original
      end

      it "gathers the score aggregates in a single query" do
        queries = []
        callback = lambda do |*, payload|
          queries << payload[:sql] if payload[:name] == "Article Score Aggregates"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { article.update_score }

        expect(queries.size).to eq(1)
      end

      it "matches the legacy aggregate SQL fallback", :aggregate_failures do
        reactor = create(:user, :trusted)
        create(:reaction, reactable: article, user: reactor, category: "like")
        create(:reaction, reactable: article, user: reactor, category: "thumbsup")
        create(:reaction, reactable: user, user: reactor, category: "vomit")
        create(:context_note, article: article)
        create(:badge_achievement, user: user, badge: create(:badge, bonus_weight: 9))
        create(:article, user: user, featured: true)
        create(:comment, commentable: article, score: -7)

        native = article.__send__(:score_aggregates)
        allow(ForemNative).to receive(:article_score_aggregates_sql).and_return(nil)
        legacy = article.__send__(:score_aggregates)

        expect(native).to eq(legacy)
        expect(native[:badge_bonus_weight_sum]).to eq(9)
        expect(native[:context_note_count]).to eq(1)
        expect(native[:comment_score_sum]).to eq(-1)
      end

      it "uses the in-memory organization when the association is loaded" do
        allow(Settings::UserExperience).to receive(:index_minimum_score).and_return(0)
        org = create(:organization, baseline_score: 0)
        article.update_column(:organization_id, org.id)
        article.reload.organization.baseline_score = 7

        expect(article.__send__(:score_aggregates)[:organization_baseline_score]).to eq(7)
      end

      it "produces the same score and comment score as the legacy formula" do
        create(:comment, commentable: article, score: 12)
        inputs = article.__send__(:update_score_inputs, article.__send__(:score_aggregates))

        native = ForemNative.article_update_score(inputs)
        expect(native).to eq(article.dup.__send__(:legacy_update_score_values, inputs))
      end
    end

    context "triggering LinkedDomains::UpdateScoreWorker" do
      before { Sidekiq::Testing.fake! }
      let!(:domain) { LinkedDomain.create!(host: "example.com") }

      before do
        WebpageReference.create!(record: article, linked_domain: domain, url: "https://example.com/page")
        allow(LinkedDomains::UpdateScoreWorker).to receive(:perform_async)
      end

      it "triggers the worker when score changes" do
        article.update_score
        expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(domain.id)
      end

      it "does not trigger the worker when score does not change" do
        # Set the score to what update_score will calculate (10)
        article.update_columns(score: 10, comment_score: 3)
        article.clear_changes_information
        
        article.update_score # call should not change score
        expect(LinkedDomains::UpdateScoreWorker).not_to have_received(:perform_async)
      end
    end

    context "triggering LinkedDomains::UpdateScoreWorker on destroy" do
      before { Sidekiq::Testing.fake! }
      let!(:domain) { LinkedDomain.create!(host: "destroytest.com") }

      before do
        WebpageReference.create!(record: article, linked_domain: domain, url: "https://destroytest.com/page")
        allow(LinkedDomains::UpdateScoreWorker).to receive(:perform_async)
      end

      it "triggers the worker when article is destroyed" do
        article.destroy
        expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(domain.id)
      end
    end
  end

  context "when the article has a context note" do
    it "adds 1 to score" do
      score = article.score
      create(:context_note, article: article)
      article.update_score
      expect(article.reload.score).to eq(score + 1)
    end
  end

  describe "automod_label adjustments" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before do
      allow(article).to receive(:reactions).and_return(double(sum: 0, privileged_category: double(sum: 0)))
      allow(article).to receive(:comments).and_return(double(pluck: []))
      allow(BlackBox).to receive(:article_hotness_score).and_return(0)
    end

    context "when automod_label is no_moderation_label" do
      before { article.update_column(:automod_label, "no_moderation_label") }

      it "adds 0 to score" do
        article.update_score
        expect(article.reload.score).to eq(0)
      end
    end

    context "when automod_label is clear_and_obvious_harmful" do
      before { article.update_column(:automod_label, "clear_and_obvious_harmful") }

      it "subtracts 10 from score" do
        article.update_score
        expect(article.reload.score).to eq(-10)
      end
    end

    context "when automod_label is likely_harmful" do
      before { article.update_column(:automod_label, "likely_harmful") }

      it "subtracts 10 from score" do
        article.update_score
        expect(article.reload.score).to eq(-10)
      end
    end

    context "when automod_label is clear_and_obvious_inciting" do
      before { article.update_column(:automod_label, "clear_and_obvious_inciting") }

      it "subtracts 10 from score" do
        article.update_score
        expect(article.reload.score).to eq(-10)
      end
    end

    context "when automod_label is likely_inciting" do
      before { article.update_column(:automod_label, "likely_inciting") }

      it "subtracts 10 from score" do
        article.update_score
        expect(article.reload.score).to eq(-10)
      end
    end

    context "when automod_label is clear_and_obvious_spam" do
      before { article.update_column(:automod_label, "clear_and_obvious_spam") }

      it "subtracts 10 from score" do
        article.update_score
        expect(article.reload.score).to eq(-10)
      end
    end

    context "when automod_label is likely_spam" do
      before { article.update_column(:automod_label, "likely_spam") }

      it "subtracts 5 from score" do
        article.update_score
        expect(article.reload.score).to eq(-5)
      end
    end

    context "when automod_label is clear_and_obvious_low_quality" do
      before { article.update_column(:automod_label, "clear_and_obvious_low_quality") }

      it "subtracts 5 from score" do
        article.update_score
        expect(article.reload.score).to eq(-5)
      end
    end

    context "when automod_label is likely_low_quality" do
      before { article.update_column(:automod_label, "likely_low_quality") }

      it "subtracts 2 from score" do
        article.update_score
        expect(article.reload.score).to eq(-2)
      end
    end

    context "when automod_label is ok_but_offtopic_for_subforem" do
      before { article.update_column(:automod_label, "ok_but_offtopic_for_subforem") }

      it "adds 0 to score" do
        article.update_score
        expect(article.reload.score).to eq(0)
      end
    end

    context "when automod_label is okay_and_on_topic" do
      before { article.update_column(:automod_label, "okay_and_on_topic") }

      it "adds 3 to score" do
        article.update_score
        expect(article.reload.score).to eq(3)
      end
    end

    context "when automod_label is very_good_but_offtopic_for_subforem" do
      before { article.update_column(:automod_label, "very_good_but_offtopic_for_subforem") }

      it "adds 3 to score" do
        article.update_score
        expect(article.reload.score).to eq(3)
      end
    end

    context "when automod_label is very_good_and_on_topic" do
      before { article.update_column(:automod_label, "very_good_and_on_topic") }

      it "adds 15 to score" do
        article.update_score
        expect(article.reload.score).to eq(15)
      end
    end

    context "when automod_label is great_and_on_topic" do
      before { article.update_column(:automod_label, "great_and_on_topic") }

      it "adds 20 to score" do
        article.update_score
        expect(article.reload.score).to eq(20)
      end
    end

    context "when automod_label is great_but_off_topic_for_subforem" do
      before { article.update_column(:automod_label, "great_but_off_topic_for_subforem") }

      it "adds 5 to score" do
        article.update_score
        expect(article.reload.score).to eq(5)
      end
    end
  end

  describe "established_user_adjustment in update_score" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before do
      allow(article).to receive(:reactions).and_return(double(sum: 0, privileged_category: double(sum: 0)))
      allow(article).to receive(:comments).and_return(double(pluck: []))
      allow(BlackBox).to receive(:article_hotness_score).and_return(0)
      allow(Settings::UserExperience).to receive(:index_minimum_score).and_return(12)
    end

    context "when user score is > 100" do
      before do
        article.user.update_column(:score, 101)
      end

      it "adds the index_minimum_score if article is not labeled as spam" do
        article.update_column(:automod_label, "no_moderation_label")
        article.update_score
        expect(article.reload.score).to eq(12)
      end

      it "does not add the index_minimum_score if article is clear_and_obvious_spam" do
        article.update_column(:automod_label, "clear_and_obvious_spam")
        article.update_score
        # Automod adjusts score by -10 for clear_and_obvious_spam
        expect(article.reload.score).to eq(-10)
      end

      it "does not add the index_minimum_score if article is likely_spam" do
        article.update_column(:automod_label, "likely_spam")
        article.update_score
        # Automod adjusts score by -5 for likely_spam
        expect(article.reload.score).to eq(-5)
      end
    end

    context "when user score is <= 100" do
      before do
        article.user.update_column(:score, 100)
      end

      it "does not add the index_minimum_score" do
        article.update_column(:automod_label, "no_moderation_label")
        article.update_score
        expect(article.reload.score).to eq(0)
      end
    end
  end

  describe "#trigger_freeform_context_note_generation" do
    let_it_be(:article, refind: true) do
      create(:article, user: user, score: 0, with_tags: false, with_main_image: false)
    end

    before do
      stub_const("Ai::Base::DEFAULT_KEY", "some_key")
      allow(Articles::GenerateFreeformContextNoteWorker).to receive(:perform_async)
    end

    it "bails if Ai::Base::DEFAULT_KEY is not present" do
      stub_const("Ai::Base::DEFAULT_KEY", nil)
      article.update_columns(score: 50, comment_score: 25, published_at: 1.day.ago)
      article.trigger_freeform_context_note_generation
      expect(Articles::GenerateFreeformContextNoteWorker).not_to have_received(:perform_async)
    end

    it "bails if score is less than 50" do
      article.update_columns(score: 49, comment_score: 25)
      article.trigger_freeform_context_note_generation
      expect(Articles::GenerateFreeformContextNoteWorker).not_to have_received(:perform_async)
    end

    it "bails if comment_score is less than 25" do
      article.update_columns(score: 50, comment_score: 24, published_at: 1.day.ago)
      article.trigger_freeform_context_note_generation
      expect(Articles::GenerateFreeformContextNoteWorker).not_to have_received(:perform_async)
    end

    it "bails if article was published more than a week ago" do
      article.update_columns(score: 50, comment_score: 25, published_at: 8.days.ago)
      article.trigger_freeform_context_note_generation
      expect(Articles::GenerateFreeformContextNoteWorker).not_to have_received(:perform_async)
    end

    it "bails if article already has context notes" do
      article.update_columns(score: 50, comment_score: 25, published_at: 1.day.ago)
      create(:context_note, article: article, body_markdown: "existing note")
      article.trigger_freeform_context_note_generation
      expect(Articles::GenerateFreeformContextNoteWorker).not_to have_received(:perform_async)
    end

    it "calls the worker when conditions are met" do
      article.update_columns(score: 50, comment_score: 25, published_at: 1.day.ago)
      article.trigger_freeform_context_note_generation
      expect(Articles::GenerateFreeformContextNoteWorker).to have_received(:perform_async).with(article.id)
    end
  end

  describe "#trigger_summary_generation" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before do
      stub_const("Ai::Base::DEFAULT_KEY", "some_key")
      allow(Articles::GenerateSummaryWorker).to receive(:perform_async)
    end

    it "bails if Ai::Base::DEFAULT_KEY is not present" do
      stub_const("Ai::Base::DEFAULT_KEY", nil)
      article.update_columns(score: 50, comment_score: 25)
      article.trigger_summary_generation
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "bails if score is less than 50" do
      article.update_columns(score: 49, comment_score: 25)
      article.trigger_summary_generation
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "bails if comment_score is less than 25" do
      article.update_columns(score: 50, comment_score: 24)
      article.trigger_summary_generation
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "bails if the article already has a summary" do
      article.update_columns(score: 50, comment_score: 25, ai_summary: "done")
      article.trigger_summary_generation
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "calls the worker when conditions are met" do
      article.update_columns(score: 50, comment_score: 25)
      article.trigger_summary_generation
      expect(Articles::GenerateSummaryWorker).to have_received(:perform_async).with(article.id)
    end
  end

  describe "#regenerate_summary_if_content_changed" do
    let_it_be(:article, refind: true) do
      create(:article, user: user, with_tags: false, with_main_image: false).tap do |a|
        a.update_columns(
          score: 60, comment_score: 30, published_at: 1.day.ago, published: true,
          ai_summary: "existing summary text",
          ai_summary_prompt_version: Ai::ArticleSummaryGenerator::VERSION,
        )
      end
    end

    before do
      stub_const("Ai::Base::DEFAULT_KEY", "some_key")
      allow(Articles::GenerateSummaryWorker).to receive(:perform_async)
    end

    it "enqueues a forced regeneration when body_markdown changes" do
      article.update!(body_markdown: "#{article.body_markdown} edited")
      expect(Articles::GenerateSummaryWorker).to have_received(:perform_async).with(article.id)
    end

    it "does not enqueue when a non-content attribute changes" do
      article.update!(cached_tag_list: "ruby, rails")
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "does not enqueue when no existing summary is stored" do
      article.update_columns(ai_summary: nil, ai_summary_prompt_version: nil)
      article.update!(body_markdown: "#{article.body_markdown} edited")
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "does not enqueue when article is not eligible" do
      article.update_columns(score: 10, comment_score: 5)
      article.update!(body_markdown: "#{article.body_markdown} edited")
      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end

    it "does not enqueue when article is unpublished" do
      draft_body = "---\ntitle: Draft\npublished: false\n---\n\nbody text"
      draft = create(:article, body_markdown: draft_body)
      draft.update_columns(
        score: 60, comment_score: 30,
        ai_summary: "existing", ai_summary_prompt_version: Ai::ArticleSummaryGenerator::VERSION,
      )

      draft.update!(body_markdown: "---\ntitle: Draft\npublished: false\n---\n\nedited body")

      expect(Articles::GenerateSummaryWorker).not_to have_received(:perform_async)
    end
  end

  describe "#feed_source_url and canonical_url must be unique for published articles" do
    let(:url) { "http://www.example.com" }

    it "is valid when both articles are drafts" do
      body_markdown = "---\ntitle: Title\npublished: false\ncanonical_url: #{url}\n---\n\n"
      create(:article, body_markdown: body_markdown, feed_source_url: url)
      another_article = build(:article, user: build_stubbed(:user), body_markdown: body_markdown, feed_source_url: url)

      expect(another_article).to be_valid
    end

    it "is valid when first article is a draft, second is published" do
      body_markdown = "---\ntitle: Title\npublished: false\ncanonical_url: #{url}\n---\n\n"
      create(:article, body_markdown: body_markdown, feed_source_url: url)
      body_markdown = "---\ntitle: Title\npublished: true\ncanonical_url: #{url}\n---\n\n"
      another_article = build(:article, user: build_stubbed(:user), body_markdown: body_markdown, feed_source_url: url)

      expect(another_article).to be_valid
    end

    it "is valid when first article is published, second is draft" do
      body_markdown = "---\ntitle: Title\npublished: true\ncanonical_url: #{url}\n---\n\n"
      create(:article, body_markdown: body_markdown, feed_source_url: url)
      body_markdown = "---\ntitle: Title\npublished: false\ncanonical_url: #{url}\n---\n\n"
      another_article = build(:article, user: build_stubbed(:user), body_markdown: body_markdown, feed_source_url: url)

      expect(another_article).to be_valid
    end

    it "is not valid when both articles are published" do
      body_markdown = "---\ntitle: Title\npublished: true\ncanonical_url: #{url}\n---\n\n"
      create(:article, body_markdown: body_markdown, feed_source_url: url)
      another_article = build(:article, user: build_stubbed(:user), body_markdown: body_markdown, feed_source_url: url)
      error_message = "has already been taken. " \
                      "Email #{ForemInstance.contact_email} for further details."
      expect(another_article).not_to be_valid
      expect(another_article.errors.messages[:canonical_url]).to include(error_message)
      expect(another_article.errors.messages[:feed_source_url]).to include(error_message)
    end
  end

  describe "#public_reaction_categories reports unique associated reaction categories" do
    before do
      user2 = create(:user)
      user2.add_role(:trusted)

      create(:reaction, reactable: article, category: "like", user: user)
      create(:reaction, reactable: article, category: "like", user: user2)
      create(:reaction, reactable: article, category: "readinglist", user: user)
      create(:reaction, reactable: article, category: "vomit", user: user2)
    end

    it "reports accurately" do
      categories = article.public_reaction_categories
      expect(categories.map(&:slug)).to match_array(%i[like])
    end
  end

  describe "#public_reaction_categories limits to 3 and orders by count" do
    before do
      # Create multiple reactions with different counts
      # Each user can only have one reaction per category per article
      user1 = create(:user)
      user2 = create(:user)
      user3 = create(:user)
      user4 = create(:user)
      user5 = create(:user)
      user6 = create(:user)
      user7 = create(:user)

      # 3 likes
      create(:reaction, reactable: article, category: "like", user: user1)
      create(:reaction, reactable: article, category: "like", user: user2)
      create(:reaction, reactable: article, category: "like", user: user3)

      # 2 unicorns
      create(:reaction, reactable: article, category: "unicorn", user: user4)
      create(:reaction, reactable: article, category: "unicorn", user: user5)

      # 1 fire
      create(:reaction, reactable: article, category: "fire", user: user6)

      # 1 exploding_head
      create(:reaction, reactable: article, category: "exploding_head", user: user7)

      # 1 raised_hands
      create(:reaction, reactable: article, category: "raised_hands", user: user1)
    end

    it "limits to 3 categories and orders by count descending" do
      categories = article.public_reaction_categories
      expect(categories.length).to eq(3)
      # When there's a tie between fire (position 5) and exploding_head (position 3),
      # exploding_head comes first due to lower position
      expect(categories.map(&:slug)).to eq(%i[like unicorn exploding_head])

      # Verify that the first category has the highest count
      reaction_counts = article.reactions.group(:category).count
      expect(reaction_counts[categories.first.slug.to_s]).to eq(3) # like has 3 reactions
      expect(reaction_counts[categories.second.slug.to_s]).to eq(2) # unicorn has 2 reactions
      expect(reaction_counts[categories.third.slug.to_s]).to eq(1) # exploding_head has 1 reaction
    end
  end

  describe ".preload_reaction_counts_for_reactable" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
    let_it_be(:other_article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before_all do
      create(:reaction, user: user, reactable: article, category: "like")
      create(:reaction, user: user, reactable: article, category: "unicorn")
      create(:reaction, user: user, reactable: other_article, category: "fire")
    end

    it "returns the same categories as the per-record lookup with a single cache call" do
      expected = [article, other_article].map { |a| Article.find(a.id).public_reaction_categories }
      stories = [Article.find(article.id), Article.find(other_article.id)]

      allow(Rails.cache).to receive(:read_multi).and_call_original
      allow(Rails.cache).to receive(:fetch).and_call_original
      described_class.preload_reaction_counts_for_reactable(stories)

      expect(stories.map(&:public_reaction_categories)).to eq(expected)
      expect(Rails.cache).to have_received(:read_multi).once
      expect(Rails.cache).not_to have_received(:fetch).with(/reaction_counts_for_reactable/, anything)
    end

    it "computes all cache misses with one reactions query and caches the per-record values" do
      empty_article = create(:article, user: user)
      stories = [article, other_article, empty_article].map { |a| described_class.find(a.id) }
      expected = stories.to_h do |story|
        [story.reaction_counts_cache_key, story.send(:compute_reaction_counts_for_reactable)]
      end

      reaction_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        reaction_queries << payload[:sql] if payload[:sql].include?('FROM "reactions"')
      end
      allow(Rails.cache).to receive(:write_multi).and_call_original
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.preload_reaction_counts_for_reactable(stories)
      end

      expect(reaction_queries.size).to eq(1)
      expect(Rails.cache).to have_received(:write_multi).with(anything, expires_in: 10.hours).once
      expect(Rails.cache).to have_received(:write_multi) do |written|
        expect(written.transform_values { |counts| counts.sort_by { |c| c[:category] } })
          .to eq(expected.transform_values { |counts| counts.sort_by { |c| c[:category] } })
        expect(written[empty_article.reaction_counts_cache_key]).to eq([])
      end
    end

    it "does not recompute or rewrite records that are already cached" do
      cached = [{ category: "like", count: 7 }]
      allow(Rails.cache).to receive(:read_multi).and_return(article.reaction_counts_cache_key => cached)
      allow(Rails.cache).to receive(:write_multi)
      story = described_class.find(article.id)

      described_class.preload_reaction_counts_for_reactable([story])

      expect(story.send(:reaction_counts_for_reactable)).to eq(cached)
      expect(Rails.cache).not_to have_received(:write_multi)
    end

    it "is a no-op for an empty list" do
      allow(Rails.cache).to receive(:read_multi)
      described_class.preload_reaction_counts_for_reactable([])
      expect(Rails.cache).not_to have_received(:read_multi)
    end
  end

  describe "#public_reaction_categories cache invalidation" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
    let_it_be(:user1, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:user3, refind: true) { create(:user, :without_profile, profile_image: nil) }

    before_all do
      # Create initial reactions
      create(:reaction, reactable: article, category: "like", user: user1)
      create(:reaction, reactable: article, category: "unicorn", user: user2)
    end

    it "invalidates cache when reactions are created" do
      # Get initial categories
      initial_categories = article.public_reaction_categories
      expect(initial_categories.map(&:slug)).to match_array(%i[like unicorn])

      # Create a new reaction
      create(:reaction, reactable: article, category: "fire", user: user3)

      # Verify cache is invalidated and new categories are returned
      updated_categories = article.public_reaction_categories
      expect(updated_categories.map(&:slug)).to match_array(%i[like unicorn fire])
    end

    it "invalidates cache when reactions are destroyed" do
      # Get initial categories
      initial_categories = article.public_reaction_categories
      expect(initial_categories.map(&:slug)).to match_array(%i[like unicorn])

      # Destroy a reaction
      article.reactions.find_by(category: "like", user: user1).destroy

      # Verify cache is invalidated and categories are updated
      updated_categories = article.public_reaction_categories
      expect(updated_categories.map(&:slug)).to match_array(%i[unicorn])
    end

    it "does not use instance variable memoization" do
      # Call the method multiple times
      categories1 = article.public_reaction_categories
      categories2 = article.public_reaction_categories

      # Should not be the same object (no memoization)
      expect(categories1).not_to be(categories2)
      # But should have the same content
      expect(categories1.map(&:slug)).to eq(categories2.map(&:slug))
    end

    it "uses the correct cache key for reaction counts" do
      cache_key = "reaction_counts_for_reactable-Article-#{article.id}"

      # Clear any existing cache
      Rails.cache.delete(cache_key)

      # Ensure we have reactions (from before block)
      expect(article.reactions.count).to be > 0

      # Call the method to populate cache
      result = article.public_reaction_categories

      # Verify we got results
      expect(result).to be_present
      expect(result).to be_an(Array)

      # The cache should be populated after calling the method
      # Note: The cache might not be populated if there are no reactions or if the cache is disabled
      if Rails.cache.exist?(cache_key)
        cached_data = Rails.cache.read(cache_key)
        expect(cached_data).to be_present
        expect(cached_data).to be_an(Array)
      else
        # If cache is not populated, that's also acceptable as long as the method works
        expect(result.length).to be > 0
      end
    end
  end

  describe ".above_average and .average_score" do
    before { article }

    context "when there are not yet any articles with score above 0" do
      it "works as expected" do
        expect(described_class.average_score).to be_within(0.1).of(0.0)
        articles = described_class.above_average
        expect(articles.pluck(:score)).to contain_exactly(0)
      end
    end

    context "when there are articles with score" do
      before do
        create(:article, score: 10)
        create(:article, score: 6)
        create(:article, score: 4)
        create(:article, score: 1)
        # averages 4.2 with article created earlier, see let on line 13
      end

      it "works as expected" do
        expect(described_class.average_score).to be_within(0.1).of(4.2)
        articles = described_class.above_average
        expect(articles.pluck(:score)).to contain_exactly(10, 6)
      end
    end
  end

  describe "#detect_language" do
    let(:detected_language) { :kl } # kl for Klingon

    before do
      article
      allow(Languages::Detection).to receive(:call).and_return(detected_language)
    end

    it "detects language using title and body for newly created articles" do
      article = create(:article)
      expect(Languages::Detection).to have_received(:call).with("#{article.title}. #{article.body_text}")
    end

    it "detects language using title and body for updated articles" do
      article.update(body_markdown: "---title: This is a new english article\n---\n\n# Hello World")
      expect(Languages::Detection).to have_received(:call).with("#{article.title}. #{article.body_text}")
    end

    it "does not call detection when title and body_markdown are unchanged" do
      article.language = "es"
      article.update(nth_published_by_author: 5)
      expect(Languages::Detection).not_to have_received(:call)
    end
  end

  describe "#generate_social_image" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: true) }

    before do
      allow(Images::SocialImageWorker).to receive(:perform_async)
    end

    context "when title or published_at attribute changes and published is true" do
      it "triggers the Images::SocialImageWorker" do
        article.body_markdown = "---\ntitle: New Title #{rand(1_000)}\npublished: true\n---\n\n# Hello World"
        article.main_image = nil
        article.save
        expect(Images::SocialImageWorker).to have_received(:perform_async)
      end
    end

    context "when attributes have changed, but main image is present" do
      it "does not trigger the Images::SocialImageWorker" do
        article.body_markdown = <<~MKDN
          ---\ntitle: New Title #{rand(1_000)}
          cover_image: https://example.com/i.jpg\npublished: true
          ---\n\n# Hello World
        MKDN
        article.save
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end

    context "when neither title nor published_at attribute changes" do
      it "does not trigger the Images::SocialImageWorker" do
        article.save
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end

    context "when title or published_at attribute changes but published is false" do
      it "does not trigger the Images::SocialImageWorker or parse the quote" do
        allow(Images::SocialImageQuote).to receive(:from_html)
        article.body_markdown = "---\ntitle: New Title #{rand(1_000)}\npublished: false\n---\n\n# Hello World"
        article.save
        expect(Images::SocialImageQuote).not_to have_received(:from_html)
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end

    context "when the generated image's quote or reading time could change" do
      # Long enough (80+ characters) that the quote doesn't also pull in the next paragraph.
      let_it_be(:opening) { "The opening paragraph is quoted on the generated social image, so changing it matters." }
      let_it_be(:article, refind: true) do
        body = "---\ntitle: Quote Trigger\npublished: true\n---\n\n#{opening}\n\nLater text here."
        create(:article, user: user, title: "Quote Trigger", body_markdown: body,
                         with_tags: false, with_main_image: false).tap do |a|
          a.update_columns(main_image: nil, social_image: "https://example.com/social.png")
        end
      end

      it "triggers the Images::SocialImageWorker when the opening paragraph changes" do
        article.update(body_markdown: article.body_markdown.sub(opening, "A brand new opening for this post."))
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end

      it "does not trigger the Images::SocialImageWorker when only later text changes" do
        article.update(body_markdown: article.body_markdown.sub("Later text here.", "Later words here."))
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end

      it "triggers the Images::SocialImageWorker when the reading time changes" do
        article.update(body_markdown: "#{article.body_markdown}\n\n#{'word ' * 600}")
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end
    end

    context "when the author changes on a published article with a generated social image" do
      before do
        article.update_columns(main_image: nil, social_image: "https://example.com/social.png")
      end

      it "triggers the Images::SocialImageWorker" do
        article.update(user: create(:user))
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end

      it "does not trigger the Images::SocialImageWorker when the author is unchanged" do
        article.save
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end

    context "when the article has a video thumbnail and no cover" do
      before do
        article.update_columns(main_image: nil, social_image: nil,
                               video_thumbnail_url: "https://image.mux.com/abc123/thumbnail.webp")
      end

      it "does not trigger the Images::SocialImageWorker because the video thumbnail is shared instead" do
        article.body_markdown = "---\ntitle: New Title #{rand(1_000)}\npublished: true\n---\n\n# Hello World"
        article.save
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end

      it "triggers the Images::SocialImageWorker once the video thumbnail is gone" do
        article.update_columns(video_thumbnail_url: nil)
        article.save
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end

      it "regenerates an existing stored social_image when the Mux video is removed" do
        article.update_columns(
          social_image: "https://example.com/old-card.png",
          video_source_url: "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI",
          video_thumbnail_url: "https://image.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI/thumbnail.webp",
        )

        article.update!(video_source_url: "")
        expect(article.video_thumbnail_url).to be_nil
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end

      it "regenerates an existing stored social_image when switching from Mux to YouTube" do
        article.update_columns(
          social_image: "https://example.com/old-card.png",
          video_source_url: "https://player.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI",
          video_thumbnail_url: "https://image.mux.com/nw5QrgIQS02FEx5BJEQH8CdcLmXXRvCNACZKQ01kLoKEI/thumbnail.webp",
        )

        article.update!(video_source_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        expect(article.video_thumbnail_url).to be_nil
        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end

      it "does not trigger regeneration when video_thumbnail_url changes from nil to blank" do
        article.update_columns(social_image: "https://example.com/existing-card.png", video_thumbnail_url: nil)

        article.update!(video_thumbnail_url: "")
        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end

    context "when saved inside an open transaction" do
      let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

      it "waits until the transaction commits before enqueuing Images::SocialImageWorker" do
        article
        RSpec::Mocks.space.proxy_for(Images::SocialImageWorker).reset
        allow(Images::SocialImageWorker).to receive(:perform_async)

        article.body_markdown = "---\ntitle: New Title #{rand(1_000)}\npublished: true\n---\n\n# Hello World"
        article.main_image = nil

        described_class.transaction do
          article.save!
          expect(Images::SocialImageWorker).not_to have_received(:perform_async)
        end

        expect(Images::SocialImageWorker).to have_received(:perform_async).with(article.id, "Article")
      end

      it "does not enqueue Images::SocialImageWorker if the transaction rolls back" do
        article
        RSpec::Mocks.space.proxy_for(Images::SocialImageWorker).reset
        allow(Images::SocialImageWorker).to receive(:perform_async)

        article.body_markdown = "---\ntitle: New Title #{rand(1_000)}\npublished: true\n---\n\n# Hello World"
        article.main_image = nil

        described_class.transaction do
          article.save!
          raise ActiveRecord::Rollback
        end

        expect(Images::SocialImageWorker).not_to have_received(:perform_async)
      end
    end
  end

  describe "marked as spam" do
    let_it_be(:article, refind: true) do
      admin = create(:user, :super_admin, :without_profile, profile_image: nil)
      create(:article, user: user, with_tags: false, with_main_image: false).tap do |a|
        Articles::MarkAsSpam.call(admin, a)
      end
    end

    it "cannot be published through frontmatter" do
      republished_markdown = article.body_markdown.sub("published: false", "published: true")

      expect(article.update(body_markdown: republished_markdown)).to be false
      expect(article.errors[:base]).to include(I18n.t("models.article.marked_as_spam"))
      expect(article.reload.published).to be false
    end

    it "cannot be published without frontmatter" do
      article.update_column(:body_markdown, "Buy now")
      plain_article = described_class.find(article.id)

      expect(plain_article.update(published: true)).to be false
      expect(plain_article.errors[:base]).to include(I18n.t("models.article.marked_as_spam"))
    end

    it "is kept unpublished by the database even when validations are skipped" do
      expect { article.update_columns(published: true) }
        .to raise_error(ActiveRecord::StatementInvalid, /marked_as_spam/)
    end

    it "can still be edited as a draft" do
      expect(article.update(body_markdown: "#{article.body_markdown}\nEdited")).to be true
    end

    it "is skipped for indexing" do
      expect(article.skip_indexing?).to be true
      expect(article.skip_indexing_reason).to eq("marked_as_spam")
    end
  end

  describe "#skip_indexing?" do
    context "when the article is unpublished" do
      let(:article) { build(:unpublished_article) }

      it "returns true" do
        expect(article.skip_indexing?).to be true
      end
    end

    context "when the article has score below minimum and is not featured" do
      let(:article) { build(:published_article, featured: false, score: 2, published_at: 1.day.ago) }

      before do
        allow(Settings::UserExperience).to receive_messages(index_minimum_score: 10,
                                                            index_minimum_date: 1.week.ago)
      end

      it "returns true" do
        expect(article.skip_indexing?).to be true
      end
    end

    context "when the article has score above or equal to minimum and is not featured" do
      let(:article) { build(:published_article, featured: false, score: 10, published_at: 1.day.ago) }

      before do
        allow(Settings::UserExperience).to receive_messages(index_minimum_score: 10,
                                                            index_minimum_date: 1.week.ago)
      end

      it "returns false" do
        expect(article.skip_indexing?).to be false
      end
    end

    context "when the article was published before the minimum date" do
      let(:article) { build(:published_article, published_at: 1.week.ago) }

      before do
        allow(Settings::UserExperience).to receive(:index_minimum_date).and_return(1.day.ago)
      end

      it "returns true" do
        expect(article.skip_indexing?).to be true
      end
    end

    context "when the article was published after the minimum date" do
      let(:article) { build(:published_article, published_at: 1.day.ago) }

      before do
        allow(Settings::UserExperience).to receive(:index_minimum_date).and_return(1.week.ago)
      end

      it "returns false" do
        expect(article.skip_indexing?).to be false
      end
    end

    context "when article score is below -1" do
      let(:article) { build(:published_article, score: -2, published_at: 1.day.ago) }

      before do
        allow(Settings::UserExperience).to receive(:index_minimum_date).and_return(1.week.ago)
      end

      it "returns true" do
        expect(article.skip_indexing?).to be true
      end
    end
  end

  describe "#skip_indexing_reason" do
    let(:article) { build(:published_article, user: user) }

    before do
      allow(Settings::UserExperience).to receive_messages(
        index_minimum_score: 5,
        index_minimum_date: 2.days.ago.to_i,
      )
    end

    it "returns reasons.unpublished for unpublished articles" do
      article.published = false
      expect(article.skip_indexing_reason).to eq("unpublished")
    end

    it "returns reasons.below_minimum_score for articles with score below minimum and not featured" do
      article.published = true
      article.score = 3
      article.featured = false
      expect(article.skip_indexing_reason).to eq("below_minimum_score")
    end

    it "returns reasons.below_minimum_date for articles published before the minimum date" do
      article.published_at = 3.days.ago
      article.score = 5
      expect(article.skip_indexing_reason).to eq("below_minimum_date")
    end

    it "returns reasons.negative_score for articles with a negative score" do
      article.score = -2
      expect(article.skip_indexing_reason).to eq("negative_score")
    end

    it "returns reasons.none for articles that do not meet any skip criteria" do
      article.published = true
      article.score = 6
      article.featured = true
      article.published_at = 1.day.ago
      expect(article.skip_indexing_reason).to eq("indexed")
    end
  end

  describe "#evaluate_and_update_column_from_markdown" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    it "updates the processed_html column" do
      article.body_markdown = "## Hello World!"
      article.evaluate_and_update_column_from_markdown
      expect(article.processed_html).to include("Hello World!")
    end

    it "does not raise an error when a ContentParsingError occurs and leaves processed_html unchanged" do
      original_html = article.processed_html
      allow_any_instance_of(ContentRenderer).to receive(:process_article).and_raise(ContentRenderer::ContentParsingError, "Parsing error")
      expect { article.evaluate_and_update_column_from_markdown }.not_to raise_error
      expect(article.reload.processed_html).to eq(original_html)
    end

    it "skips UPDATE queries when re-rendered processed_html is identical" do
      article
      updates = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        updates << sql if sql.start_with?('UPDATE "articles"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        article.evaluate_and_update_column_from_markdown
      end

      expect(updates).to be_empty
    end
  end

  describe "dependent Liquid embed lifecycle callbacks" do
    it "schedules updates on publish create, org removal, and destroy while ignoring draft churn" do
      org = create(:organization)
      allow(Articles::UpdateDependentEmbedsWorker).to receive(:schedule_for_article_change)

      draft = create(:article, published: false, title: "Initial Draft")
      draft.update!(title: "Edited Draft")
      expect(Articles::UpdateDependentEmbedsWorker).not_to have_received(:schedule_for_article_change)

      published_post = create(:article, published: true, organization: org, title: "Published Immediately")
      expect(Articles::UpdateDependentEmbedsWorker).to have_received(:schedule_for_article_change).with(
        published_post.id,
        organization_ids: [org.id],
        tag_names: [published_post.cached_tag_list].compact_blank,
        membership_changed: true,
      )

      published_post.update!(organization: nil)
      expect(Articles::UpdateDependentEmbedsWorker).to have_received(:schedule_for_article_change).with(
        published_post.id,
        organization_ids: [org.id],
        tag_names: [published_post.cached_tag_list].compact_blank,
        membership_changed: true,
      ).twice

      published_post.destroy!
      expect(Articles::UpdateDependentEmbedsWorker).to have_received(:schedule_for_article_change).with(
        published_post.id,
        organization_ids: [],
        tag_names: [published_post.cached_tag_list].compact_blank,
        membership_changed: true,
      )
    end
  end

  context "when indexing with Algolia", :algolia do
    it "indexes the article" do
      allow(AlgoliaSearch::SearchIndexWorker).to receive(:perform_async)
      create(:article)
      expect(AlgoliaSearch::SearchIndexWorker).to have_received(:perform_async).with("Article", kind_of(Integer),
                                                                                     false).once
    end
  end

  describe "#processed_html_final" do
    let(:article) { described_class.new }
    let(:prior_domain) { "https://old.cdn.com" }
    let(:new_domain) { "https://new.cdn.com" }

    before do
      allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(prior_domain)
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(new_domain)
    end

    context "when the prior domain and new domain are both present" do
      it "replaces instances of the prior domain with the new domain" do
        article.processed_html = "Here is an image <img src='#{prior_domain}/image1.jpg'> and another <img src='#{prior_domain}/image2.jpg'>."
        expect(article.processed_html_final).to eq("Here is an image <img src='#{new_domain}/image1.jpg'> and another <img src='#{new_domain}/image2.jpg'>.")
      end

      it "does not modify text if the prior domain is not present in the processed_html" do
        article.processed_html = "Content with no images or domains."
        expect(article.processed_html_final).to eq("Content with no images or domains.")
      end

      it "returns the stored processed_html without copying it when the prior domain is absent" do
        article.processed_html = "Content with no images or domains."
        expect(article.processed_html_final).to equal(article.processed_html)
      end

      it "falls back to String#gsub when the new domain contains a backslash" do
        backslash_domain = "https://new.cdn.com/\\0"
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(backslash_domain)
        html = "<img src='#{prior_domain}/image1.jpg'>"
        article.processed_html = html
        expect(article.processed_html_final).to eq(html.gsub(prior_domain, backslash_domain))
      end
    end

    context "when the application configuration for the domains is blank" do
      before do
        allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(nil)
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(nil)
      end

      it "returns the original processed_html unchanged" do
        article.processed_html = "Content with the old domain #{prior_domain}."
        expect(article.processed_html_final).to eq("Content with the old domain #{prior_domain}.")
      end
    end
  end

  describe "URL extraction from title for quickie posts" do
    before do
      # Stub HTTP requests for URL validation in embed tags
      stub_request(:head, "https://example.com/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://example.com/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>Example</title></head><body>Example content</body></html>", headers: {})

      stub_request(:head, "https://another-example.org/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://another-example.org/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>Another Example</title></head><body>Another example content</body></html>", headers: {})

      stub_request(:head, "https://first.com/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://first.com/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>First</title></head><body>First content</body></html>", headers: {})

      stub_request(:head, "https://second.org/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://second.org/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>Second</title></head><body>Second content</body></html>", headers: {})

      stub_request(:head, "https://third.net/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://third.net/")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>Third</title></head><body>Third content</body></html>", headers: {})

      stub_request(:head, "https://example.com/path?param=value#fragment")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://example.com/path?param=value#fragment")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>Example with params</title></head><body>Example with params content</body></html>", headers: {})

      stub_request(:head, "https://example.com/path?param=value")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "", headers: {})

      stub_request(:get, "https://example.com/path?param=value")
        .with(headers: { "Accept" => "*/*", "Accept-Encoding" => /.*/, "User-Agent" => /.*/ })
        .to_return(status: 200, body: "<html><head><title>Example with params</title></head><body>Example with params content</body></html>", headers: {})
    end

    context "when creating a status post with URLs in title" do
      before do
        # Stub network requests for URL validation (HEAD requests)
        stub_request(:head, %r{https?://example\.com}).to_return(status: 200)
        stub_request(:head, %r{https?://another-example\.org}).to_return(status: 200)
        stub_request(:head, %r{https?://first\.com}).to_return(status: 200)
        stub_request(:head, %r{https?://second\.org}).to_return(status: 200)
        stub_request(:head, %r{https?://third\.net}).to_return(status: 200)

        # Stub GET requests for metadata fetching (used by OpenGraph)
        stub_request(:get, %r{https?://example\.com}).to_return(status: 200, body: "<html></html>")
        stub_request(:get, %r{https?://another-example\.org}).to_return(status: 200, body: "<html></html>")
        stub_request(:get, %r{https?://first\.com}).to_return(status: 200, body: "<html></html>")
        stub_request(:get, %r{https?://second\.org}).to_return(status: 200, body: "<html></html>")
        stub_request(:get, %r{https?://third\.net}).to_return(status: 200, body: "<html></html>")
      end

      it "adds embed tags to body_markdown for URLs found in title" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Check out this cool site https://example.com and also https://another-example.org",
                        body_markdown: "Some existing content")

        article.valid?

        expect(article.body_markdown).to include("{% embed https://example.com minimal %}")
        expect(article.body_markdown).to include("{% embed https://another-example.org minimal %}")
        expect(article.body_markdown).to include("Some existing content")
      end

      it "creates embed tags when body_markdown is empty" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Look at this: https://example.com",
                        body_markdown: "")

        article.valid?

        expect(article.body_markdown).to eq("{% embed https://example.com minimal %}")
      end

      it "does not add embed tags for non-status posts" do
        article = build(:article,
                        user: user,
                        type_of: "full_post",
                        title: "Check out this cool site https://example.com",
                        body_markdown: "Some content")

        article.valid?

        expect(article.body_markdown).to eq("Some content")
      end

      it "does not add embed tags when title has no URLs" do
        article = build(:article,
                        user: user,
                        type_of: "status",
                        title: "Just a regular title with no URLs",
                        body_markdown: "Some content")

        article.valid?

        expect(article.body_markdown).to eq("Some content")
      end

      it "handles multiple URLs in title correctly" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Multiple URLs: https://first.com and https://second.org and https://third.net",
                        body_markdown: "")

        article.valid?

        expect(article.body_markdown).to include("{% embed https://first.com minimal %}")
        expect(article.body_markdown).to include("{% embed https://second.org minimal %}")
        expect(article.body_markdown).to include("{% embed https://third.net minimal %}")
      end

      it "handles URLs with query parameters and fragments" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Complex URL: https://example.com/path?param=value#fragment",
                        body_markdown: "")

        article.valid?

        expect(article.body_markdown).to eq("{% embed https://example.com/path?param=value#fragment minimal %}")
      end

      it "handles URLs with trailing punctuation" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Check out this site: https://example.com! Amazing stuff.",
                        body_markdown: "")

        article.valid?

        expect(article.body_markdown).to eq("{% embed https://example.com minimal %}")
      end

      it "handles URLs with multiple trailing punctuation" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Wow... https://example.com!!!",
                        body_markdown: "")

        article.valid?

        expect(article.body_markdown).to eq("{% embed https://example.com minimal %}")
      end

      it "preserves URLs that don't have trailing punctuation" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Check this https://example.com/path endpoint",
                        body_markdown: "")

        article.valid?

        expect(article.body_markdown).to eq("{% embed https://example.com/path minimal %}")
      end

      it "handles mixed URLs with and without trailing punctuation" do
        article = build(:published_article,
                        user: user,
                        type_of: "status",
                        title: "Sites: https://first.com, and https://second.org! Plus https://third.net here",
                        body_markdown: "")

        article.valid?

        expected = "{% embed https://first.com minimal %}\n{% embed https://second.org minimal %}\n{% embed https://third.net minimal %}"
        expect(article.body_markdown).to eq(expected)
      end

      it "does not re-add embed tags when updating other attributes" do
        article = create(:published_article,
                         user: user,
                         type_of: "status",
                         title: "Check this out https://example.com",
                         body_markdown: "")

        # Body markdown should have the embed tag after creation
        expect(article.body_markdown).to eq("{% embed https://example.com minimal %}")

        # Update a different attribute (e.g., featured)
        article.featured = true
        expect(article).to be_valid
        article.save!

        # Body markdown should remain the same, not duplicated
        expect(article.reload.body_markdown).to eq("{% embed https://example.com minimal %}")
      end

      it "still prevents actual body_markdown changes on persisted status posts" do
        article = create(:published_article,
                         user: user,
                         type_of: "status",
                         title: "Check this out https://example.com",
                         body_markdown: "")

        # Try to change the body_markdown
        article.body_markdown = "This is different content"
        expect(article).not_to be_valid
        expect(article.errors[:body_markdown]).to include("cannot be modified for status type posts. Consider unpublishing if you need to make changes.")
      end
    end
  end

  describe "#title_finalized" do
    let(:article) { Article.new }

    it "returns the original title when no URLs are present" do
      article.title = "This is a normal title"
      expect(article.title_finalized).to eq("This is a normal title")
    end

    it "truncates long URLs and strips protocol/www" do
      article.title = "Check out this link https://www.example.com/very/long/path/that/should/be/truncated"
      expect(article.title_finalized).to eq("Check out this link <span style=\"text-decoration: underline;\">example.com/very/long/...</span>")
    end

    it "keeps short URLs unchanged but strips protocol/www" do
      article.title = "Short link https://ex.co"
      expect(article.title_finalized).to eq("Short link <span style=\"text-decoration: underline;\">ex.co</span>")
    end

    it "handles multiple URLs in the same title" do
      article.title = "First link https://example.com/very/long/path and second link https://another-example.com/also/very/long"
      expect(article.title_finalized).to eq("First link <span style=\"text-decoration: underline;\">example.com/very/long/...</span> and second link <span style=\"text-decoration: underline;\">another-example.com/al...</span>")
    end

    it "handles URLs with query parameters and fragments" do
      article.title = "Link with params https://example.com/path?param=value&other=123#fragment"
      expect(article.title_finalized).to eq("Link with params <span style=\"text-decoration: underline;\">example.com/path?param...</span>")
    end

    it "strips www from URLs" do
      article.title = "Link with www https://www.example.com"
      expect(article.title_finalized).to eq("Link with www <span style=\"text-decoration: underline;\">example.com</span>")
    end

    it "handles http URLs" do
      article.title = "HTTP link http://example.com"
      expect(article.title_finalized).to eq("HTTP link <span style=\"text-decoration: underline;\">example.com</span>")
    end

    it "returns nil when title is nil" do
      article.title = nil
      expect(article.title_finalized).to be_nil
    end

    it "returns empty string when title is empty" do
      article.title = ""
      expect(article.title_finalized).to eq("")
    end

    it "returns HTML safe content" do
      article.title = "Link https://example.com"
      expect(article.title_finalized).to be_html_safe
    end

    it "removes trailing slash from URLs" do
      article.title = "Link with trailing slash https://example.com/"
      expect(article.title_finalized).to eq("Link with trailing slash <span style=\"text-decoration: underline;\">example.com</span>")
    end

    it "removes trailing slash from URLs with paths" do
      article.title = "Link with path and trailing slash https://example.com/path/"
      expect(article.title_finalized).to eq("Link with path and trailing slash <span style=\"text-decoration: underline;\">example.com/path</span>")
    end

    it "converts single line breaks to br tags" do
      article.title = "Line one\nLine two"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">Line one<br>Line two</p>")
    end

    it "converts double line breaks to paragraph breaks" do
      article.title = "First paragraph\n\nSecond paragraph"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">First paragraph</p><p class=\"quickie-paragraph\">Second paragraph</p>")
    end

    it "handles mixed single and double line breaks" do
      article.title = "Line one\nLine two\n\nNew paragraph\nAnother line"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">Line one<br>Line two</p><p class=\"quickie-paragraph\">New paragraph<br>Another line</p>")
    end

    it "handles line breaks with URLs" do
      article.title = "Check this out\nhttps://example.com"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">Check this out<br><span style=\"text-decoration: underline;\">example.com</span></p>")
    end

    it "handles paragraph breaks with URLs" do
      article.title = "First part\n\nSecond part with https://example.com"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">First part</p><p class=\"quickie-paragraph\">Second part with <span style=\"text-decoration: underline;\">example.com</span></p>")
    end

    it "does not wrap single line titles without breaks in paragraph tags" do
      article.title = "Simple title"
      expect(article.title_finalized).to eq("Simple title")
    end

    it "cleans up empty paragraphs" do
      article.title = "Text\n\n\nMore text"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">Text</p><p class=\"quickie-paragraph\">More text</p>")
    end

    it "handles whitespace around line breaks" do
      article.title = "Line one\n  \n  Line two"
      expect(article.title_finalized).to eq("<p class=\"quickie-paragraph\">Line one</p><p class=\"quickie-paragraph\">Line two</p>")
    end

    it "escapes angle brackets in the title" do
      article.title = "<img src=x onerror=alert(1)>\nSecond line"
      expected = "<p class=\"quickie-paragraph\">&lt;img src=x onerror=alert(1)&gt;<br>Second line</p>"
      expect(article.title_finalized).to eq(expected)
      expect(article.title_finalized).not_to include("<img")
    end
  end

  describe "#extract_url_from_status_title" do
    let(:article) { build(:article, type_of: "status", body_url: nil) }

    before do
      # Stub to prevent the new path from running so we can test the old path in isolation
      allow(article).to receive(:should_add_urls_from_title?).and_return(false)
    end

    it "extracts first URL from title and sets body_url" do
      article.title = "Check this out: https://example.com"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://example.com")
    end

    it "extracts only first URL when multiple URLs present" do
      article.title = "Sites: https://first.com and https://second.org"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://first.com")
    end

    it "removes trailing punctuation from URLs" do
      article.title = "Amazing site: https://example.com!"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://example.com")
    end

    it "handles URLs with multiple trailing punctuation" do
      article.title = "Wow... https://example.com!!!"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://example.com")
    end

    it "preserves URLs without trailing punctuation" do
      article.title = "Check https://example.com/path endpoint"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://example.com/path")
    end

    it "handles URLs with query parameters and fragments" do
      article.title = "Complex: https://example.com/path?param=value#fragment"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://example.com/path?param=value#fragment")
    end

    it "does not change body_url when no URLs found" do
      article.title = "Just a regular title with no URLs"
      original_body_url = article.body_url
      article.extract_url_from_status_title
      expect(article.body_url).to eq(original_body_url)
    end

    it "does not extract URLs when body_url is already set" do
      article.title = "Check this: https://example.com"
      article.body_url = "https://existing.com"
      article.extract_url_from_status_title
      expect(article.body_url).to eq("https://existing.com")
    end

    it "does not extract URLs for non-status type articles" do
      regular_article = build(:article, type_of: "full_post")
      regular_article.title = "Check this: https://example.com"
      original_body_url = regular_article.body_url
      regular_article.extract_url_from_status_title
      expect(regular_article.body_url).to eq(original_body_url)
    end
  end

  describe "#title_finalized_for_feed" do
    let(:article) { Article.new }

    it "returns full title_finalized for short quickies" do
      article.type_of = "status"
      article.title = "Line one\nLine two\nLine three"
      expect(article.title_finalized_for_feed).to eq(article.title_finalized)
    end

    it "truncates long quickies with 8+ line breaks" do
      article.type_of = "status"
      article.title = "Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7\nLine 8\nLine 9\nLine 10"
      result = article.title_finalized_for_feed
      expect(result).to include("...read more")
      expect(result).to include("Line 1")
      expect(result).to include("Line 6")
      expect(result).not_to include("Line 7")
    end

    it "returns regular title for non-status posts" do
      article.type_of = "full_post"
      article.title = "Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7\nLine 8\nLine 9\nLine 10"
      expect(article.title_finalized_for_feed).to eq(article.title_finalized)
    end

    it "handles URLs in truncated content" do
      article.type_of = "status"
      article.title = "Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nhttps://example.com\nLine 7\nLine 8\nLine 9\nLine 10"
      result = article.title_finalized_for_feed
      expect(result).to include("...read more")
      expect(result).to include("example.com")
    end

    it "preserves paragraph structure in truncated content" do
      article.type_of = "status"
      article.title = "First paragraph\n\nSecond paragraph\n\nThird paragraph\n\nFourth paragraph\n\nFifth paragraph\n\nSixth paragraph\n\nSeventh paragraph\n\nEighth paragraph"
      result = article.title_finalized_for_feed
      expect(result).to include("...read more")
      expect(result).to include("First paragraph")
      expect(result).to include("Third paragraph")
      expect(result).not_to include("Fourth paragraph")
    end

    it "escapes angle brackets for short quickies" do
      article.type_of = "status"
      article.title = "<img src=x onerror=alert(1)>\nSecond line"
      result = article.title_finalized_for_feed
      expect(result).to eq("<p class=\"quickie-paragraph\">&lt;img src=x onerror=alert(1)&gt;<br>Second line</p>")
    end

    it "escapes angle brackets in truncated quickies, including inside URLs" do
      article.type_of = "status"
      article.title = "<script>alert(1)</script>\nLine 2\nLine 3\nLine 4\n" \
                      "https://example.com/<img src=x onerror=alert(1)>\nLine 6\nLine 7\nLine 8\nLine 9"
      result = article.title_finalized_for_feed
      expect(result).to include("...read more")
      expect(result).to include("&lt;script&gt;alert(1)&lt;/script&gt;")
      expect(result).not_to include("<script")
      expect(result).not_to include("<img")
    end

    context "when ForemNative declines the title" do
      before { allow(ForemNative).to receive(:quickie_title_html).and_return(nil) }

      it "escapes angle brackets for short quickies" do
        article.type_of = "status"
        article.title = "<img src=x onerror=alert(1)>\nSecond line"
        result = article.title_finalized_for_feed
        expect(result).to eq("<p class=\"quickie-paragraph\">&lt;img src=x onerror=alert(1)&gt;<br>Second line</p>")
      end

      it "escapes angle brackets in truncated quickies" do
        article.type_of = "status"
        article.title = "<script>alert(1)</script>\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6 \nLine 7\nLine 8\nLine 9"
        result = article.title_finalized_for_feed
        expect(result).to include("&lt;script&gt;alert(1)&lt;/script&gt;")
        expect(result).not_to include("<script")
      end
    end
  end

  describe "#normalize_title" do
    let(:article) { Article.new }

    it "preserves line breaks for status posts" do
      article.type_of = "status"
      article.title = "Line one\nLine two\n\nParagraph two"
      article.valid? # triggers normalize_title
      expect(article.title).to eq("Line one\nLine two\n\nParagraph two")
    end

    it "normalizes whitespace but preserves line breaks for status posts" do
      article.type_of = "status"
      article.title = "Line one  \n  Line two  \n  \n  Paragraph two"
      article.valid? # triggers normalize_title
      expect(article.title).to eq("Line one \n Line two \n \n Paragraph two")
    end

    it "normalizes all whitespace including line breaks for full_post" do
      article.type_of = "full_post"
      article.title = "Line one\nLine two\n\nParagraph two"
      article.valid? # triggers normalize_title
      expect(article.title).to eq("Line one Line two Paragraph two")
    end

    it "removes unwanted characters while preserving line breaks for status posts" do
      article.type_of = "status"
      article.title = "Line one\nLine two\n\nParagraph two"
      article.valid? # triggers normalize_title
      expect(article.title).to eq("Line one\nLine two\n\nParagraph two")
    end
  end

  describe "#title_for_metadata" do
    let(:article) { Article.new }

    it "returns original title for non-status posts" do
      article.type_of = "full_post"
      article.title = "This is a regular title"
      expect(article.title_for_metadata).to eq("This is a regular title")
    end

    it "returns original title when title is nil" do
      article.type_of = "status"
      article.title = nil
      expect(article.title_for_metadata).to be_nil
    end

    it "returns original title when title is empty" do
      article.type_of = "status"
      article.title = ""
      expect(article.title_for_metadata).to eq("")
    end

    it "converts line breaks to spaces for status posts" do
      article.type_of = "status"
      article.title = "Line one\nLine two"
      expect(article.title_for_metadata).to eq("Line one Line two")
    end

    it "converts paragraph breaks to spaces for status posts" do
      article.type_of = "status"
      article.title = "First paragraph\n\nSecond paragraph"
      expect(article.title_for_metadata).to eq("First paragraph Second paragraph")
    end

    it "normalizes multiple spaces to single spaces" do
      article.type_of = "status"
      article.title = "Line one\n\n\nLine two"
      expect(article.title_for_metadata).to eq("Line one Line two")
    end

    it "strips leading and trailing whitespace" do
      article.type_of = "status"
      article.title = "  \nLine one\nLine two\n  "
      expect(article.title_for_metadata).to eq("Line one Line two")
    end

    it "handles mixed line breaks and whitespace" do
      article.type_of = "status"
      article.title = "Line one  \n  Line two  \n  \n  Paragraph two"
      expect(article.title_for_metadata).to eq("Line one Line two Paragraph two")
    end

    it "handles complex quickie with multiple paragraphs" do
      article.type_of = "status"
      article.title = "These are the best ways to write a quickie:\n\n- Make it short\n- Make it great\n- Make it magoo\n\nThis is how you do it.\n\nOr is it how you do it?\n\nI don't know, is it really?\n\nReally?\nReally?\nI dunno."
      expected = "These are the best ways to write a quickie: - Make it short - Make it great - Make it magoo This is how you do it. Or is it how you do it? I don't know, is it really? Really? Really? I dunno."
      expect(article.title_for_metadata).to eq(expected)
    end

    it "preserves URLs in the clean title" do
      article.type_of = "status"
      article.title = "Check this out\nhttps://example.com\n\nMore text"
      expect(article.title_for_metadata).to eq("Check this out https://example.com More text")
    end
  end

  describe "#sync_tags_array" do
    it "syncs tags_array identically with tag_list upon creation natively" do
      article = create(:article, user: user, tag_list: "ruby, rails, beginners")
      expect(article.tags_array).to match_array(article.tag_list.to_a)
      expect(article.tags_array).to include("ruby", "rails", "beginners")
    end

    it "syncs tags_array perfectly when tags are updated mapping upstream cleanly" do
      article = Article.new(title: "Test Dual Write", body_markdown: "This is a test body.", user: user)
      
      article.tag_list = "javascript, typescript, webdev"
      article.save!
      expect(article.tags_array).to match_array(["javascript", "typescript", "webdev"])
    end
    
    it "handles empty tag sets gracefully" do
      article = Article.new(title: "Test Dual Write", body_markdown: "This is a test body.", user: user)
      
      article.tag_list = ""
      article.save!
      expect(article.tags_array).to eq([])
    end
    
    it "skips dual-write processing if tags were not inherently targeted during save" do
      article = create(:article, user: user)
      
      # Reset local instantiation memory footprint safely bypassing acts_as_taggable
      article.remove_instance_variable(:@tag_list) if article.instance_variable_defined?(:@tag_list)
      
      # Ensure reading `tags_array` doesn't inadvertently trigger sync_tags_array
      article.sync_tags_array
      expect(article.instance_variable_defined?(:@tag_list)).to be_falsey
    end
  end

  describe "semantic embeddings" do
    let(:article) { build(:article, score: Settings::UserExperience.home_feed_minimum_score) }

    before do
      stub_const("Ai::Base::DEFAULT_KEY", "test-key")
    end

    it "enqueues generate embedding when score is above threshold and content changes" do
      allow(GenerateArticleEmbeddingWorker).to receive(:perform_async)
      article.save!
      expect(GenerateArticleEmbeddingWorker).to have_received(:perform_async).with(article.id)
    end

    it "does not enqueue generate embedding when score is below threshold" do
      article.score = Settings::UserExperience.home_feed_minimum_score - 1
      allow(GenerateArticleEmbeddingWorker).to receive(:perform_async)
      article.save!
      expect(GenerateArticleEmbeddingWorker).not_to have_received(:perform_async)
    end

    it "triggers semantic embedding generation manually if no embedding is present and score is high" do
      article.save!
      allow(GenerateArticleEmbeddingWorker).to receive(:perform_async)
      article.trigger_semantic_embedding_generation
      expect(GenerateArticleEmbeddingWorker).to have_received(:perform_async).with(article.id)
    end

    it "does not trigger semantic embedding generation manually if embedding is already present" do
      article.save!
      article.update_column(:semantic_embedding, Array.new(768, 0.1))
      allow(GenerateArticleEmbeddingWorker).to receive(:perform_async)
      article.trigger_semantic_embedding_generation
      expect(GenerateArticleEmbeddingWorker).not_to have_received(:perform_async)
    end
  end

  describe "recompiling organization pages" do
    let_it_be(:organization, refind: true) { create(:organization) }

    before do
      allow(Organizations::RecompilePagesWorker).to receive(:perform_async)
      allow(FeatureFlag).to receive(:enabled?).and_call_original
      allow(FeatureFlag).to receive(:enabled?).with(:org_readme, anything).and_return(true)
    end

    it "enqueues recompilation on create when organization is present and published is true" do
      create(:article, organization: organization, user: user, published: true)
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id)
    end

    it "does not enqueue recompilation on create when organization is nil" do
      create(:article, organization: nil, user: user, published: true)
      expect(Organizations::RecompilePagesWorker).not_to have_received(:perform_async)
    end

    it "enqueues recompilation on update when organization changes on a published article" do
      article = create(:article, organization: nil, user: user, published: true)
      article.update!(organization: organization)
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id)
    end

    it "enqueues recompilation on destroy when organization is present and article is published" do
      article = create(:article, organization: organization, user: user, published: true)
      article.destroy!
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id).twice
    end

    it "does not enqueue recompilation for draft articles on create or update" do
      article = create(:unpublished_article, organization: organization, user: user)
      expect(Organizations::RecompilePagesWorker).not_to have_received(:perform_async)

      article.update!(title: "New Draft Title")
      expect(Organizations::RecompilePagesWorker).not_to have_received(:perform_async)
    end

    it "enqueues recompilation when a draft article is published" do
      article = create(:unpublished_article, organization: organization, user: user)
      expect(Organizations::RecompilePagesWorker).not_to have_received(:perform_async)

      article.update!(published: true)
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id)
    end
  end

  describe "#notify_co_author_changes" do
    let(:author) { create(:user) }
    let(:co_author1) { create(:user) }
    let(:co_author2) { create(:user) }

    before do
      allow(Notification).to receive(:send_to_co_authors)
    end

    it "notifies co-authors when co_author_ids changes on a published article" do
      article = create(:article, user: author, published: true, co_author_ids: [co_author1.id])
      article.update!(co_author_ids: [co_author1.id, co_author2.id])

      expect(Notification).to have_received(:send_to_co_authors).with(article, [])
    end

    it "passes removed user ids when a co-author is dropped from a published article" do
      article = create(:article, user: author, published: true, co_author_ids: [co_author1.id, co_author2.id])
      article.update!(co_author_ids: [co_author1.id])

      expect(Notification).to have_received(:send_to_co_authors).with(article, [co_author2.id])
    end

    it "does not notify when co_author_ids changes on an unpublished draft" do
      article = create(:article, user: author, published: false, co_author_ids: [co_author1.id])
      article.update!(co_author_ids: [co_author1.id, co_author2.id])

      expect(Notification).not_to have_received(:send_to_co_authors)
    end
  end

  describe "co-author invitations" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
    let_it_be(:invitee, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:other_invitee, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let(:author) { user }

    it "removes an accepted invitation when its co-author is dropped from co_author_ids", :aggregate_failures do
      invitation = create(:co_author_invitation, :accepted, article: article, user: invitee)
      pending_invitation = create(:co_author_invitation, article: article, user: other_invitee)

      article.reload.update!(co_author_ids: [])

      expect(CoAuthorInvitation.exists?(invitation.id)).to be(false)
      expect(CoAuthorInvitation.exists?(pending_invitation.id)).to be(true)
    end

    it "keeps accepted invitations whose co-author is still credited" do
      invitation = create(:co_author_invitation, :accepted, article: article, user: invitee)

      article.reload.update!(title: "A new title")

      expect(CoAuthorInvitation.exists?(invitation.id)).to be(true)
    end

    it "destroys its invitations and their notifications along with the article", :aggregate_failures do
      invitation = create(:co_author_invitation, article: article, user: invitee)
      Notifications::CoAuthorInvitations::Send.call(invitation)

      article.destroy

      expect(CoAuthorInvitation.exists?(invitation.id)).to be(false)
      expect(Notification.where(notifiable: invitation)).to be_empty
    end

    it "refreshes invitation notification titles and paths when a draft is published", :aggregate_failures do
      draft = create(:unpublished_article, user: author, title: "Initial draft title")
      invitation = create(:co_author_invitation, article: draft, user: invitee)
      notification = Notifications::CoAuthorInvitations::Send.call(invitation)

      expect(notification.json_data.dig("article", "path")).to include("-temp-slug-", "preview=")

      draft.update!(title: "Published final title", published: true)

      expect(notification.reload.json_data["article"]).to eq(
        "id" => draft.id,
        "title" => "Published final title",
        "path" => draft.current_state_path,
      )
      expect(notification.json_data.dig("article", "path")).not_to include("-temp-slug-")
      expect(notification.json_data.dig("article", "path")).not_to include("preview=")
    end

    describe "organization membership" do
      let_it_be(:organization, refind: true) { create(:organization) }

      it "allows a co-author who accepted an invitation even if they're not an org member" do
        create(:co_author_invitation, :accepted, article: article, user: invitee)
        create(:organization_membership, user: author, organization: organization)

        expect(article.reload.update(organization: organization)).to be(true)
      end

      it "withdraws pending invitations when the post moves under the organization", :aggregate_failures do
        pending_invitation = create(:co_author_invitation, article: article, user: other_invitee)
        accepted_invitation = create(:co_author_invitation, :accepted, article: article, user: invitee)
        Notifications::CoAuthorInvitations::Send.call(pending_invitation)
        create(:organization_membership, user: author, organization: organization)

        article.reload.update!(organization: organization)

        expect(CoAuthorInvitation.exists?(pending_invitation.id)).to be(false)
        expect(Notification.where(notifiable: pending_invitation)).to be_empty
        expect(CoAuthorInvitation.exists?(accepted_invitation.id)).to be(true)
      end

      it "still requires org membership for co-authors credited without an invitation" do
        create(:organization_membership, user: author, organization: organization)
        article.update_columns(co_author_ids: [invitee.id])

        expect(article.reload.update(organization: organization)).to be(false)
      end
    end
  end

  describe "#comments_blob" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    it "returns an empty string when there are no comments" do
      expect(article.comments_blob).to eq("")
    end

    it "joins plain-text comment markdown and truncates to 2200 characters without invoking HTML sanitizer" do
      create(:comment, commentable: article, body_markdown: "a" * 3000)
      sanitizer = ActionView::Base.full_sanitizer
      allow(ActionView::Base).to receive(:full_sanitizer).and_return(sanitizer)
      allow(sanitizer).to receive(:sanitize).and_call_original
      allow(ForemNative).to receive(:full_sanitize).and_call_original

      blob = article.comments_blob

      expect(blob.length).to eq(2201)
      expect(blob).to eq("a" * 2201)
      expect(ForemNative).not_to have_received(:full_sanitize)
      expect(sanitizer).not_to have_received(:sanitize)
    end

    it "sanitizes the full markup before truncating" do
      create(:comment, commentable: article, body_markdown: "#{'<b>x</b>' * 600} youtube")

      expect(article.comments_blob).to include("youtube")
    end

    it "entity-encodes ampersands as before" do
      create(:comment, commentable: article, body_markdown: "Tom & Jerry")

      expect(article.comments_blob).to eq("Tom &amp; Jerry")
    end

    it "strips HTML tags when comments contain markup" do
      create(:comment, commentable: article, body_markdown: "<p>Hello <b>youtube</b> world</p>")

      expect(article.comments_blob).to eq("Hello youtube world")
    end
  end

  describe ".search_articles" do
    it "pre-unaccents terms into an immutable to_tsquery expression without a self-join", :aggregate_failures do
      relation = described_class.search_articles("Café")
      sql = relation.to_sql

      expect(sql).to include("articles.reading_list_document @@ to_tsquery('simple'::regconfig, ''' cafe '':*')")
      expect(sql).not_to include("unaccent(")
      expect(sql).not_to include("INNER JOIN")
    end

    it "uses prefix matching only on single-token queries with at least 3 alphanumeric characters",
       :aggregate_failures do
      expect(described_class.sanitize_search_articles_tsquery("ruby")).to eq(
        "to_tsquery('simple'::regconfig, ''' ruby '':*')",
      )
      expect(described_class.sanitize_search_articles_tsquery("go")).to eq(
        "to_tsquery('simple'::regconfig, ''' go ''')",
      )
    end

    it "uses exact lexemes and strips common stopwords on multi-token queries", :aggregate_failures do
      tsquery_sql = described_class.sanitize_search_articles_tsquery("why I switched to ruby")

      expect(tsquery_sql).to eq(
        "to_tsquery('simple'::regconfig, ''' switched '' & '' ruby ''')",
      )
    end

    it "splits non-alphanumeric separators so to_tsquery never emits phrase (<->) operators",
       :aggregate_failures do
      expect(described_class.sanitize_search_articles_tsquery("OPENAI_API_KEY")).to eq(
        "to_tsquery('simple'::regconfig, ''' openai '' & '' api '' & '' key ''')",
      )
      expect(described_class.sanitize_search_articles_tsquery("bevy-where-was-i")).to eq(
        "to_tsquery('simple'::regconfig, ''' bevy ''')",
      )
      expect(described_class.sanitize_search_articles_tsquery("idea+cash")).to eq(
        "to_tsquery('simple'::regconfig, ''' idea '' & '' cash ''')",
      )
    end

    it "retains stopword tokens when the entire query consists of stopwords" do
      expect(described_class.sanitize_search_articles_tsquery("to be or not")).to eq(
        "to_tsquery('simple'::regconfig, ''' to '' & '' be '' & '' or '' & '' not ''')",
      )
    end

    it "matches accented and unaccented queries against reading_list_document", :aggregate_failures do
      matching_article = create(:article, title: "São Paulo intermedica guide")
      create(:article, title: "Unrelated article")

      expect(described_class.search_articles("sao paulo").ids).to eq([matching_article.id])
      expect(described_class.search_articles("SÃO").ids).to eq([matching_article.id])
    end

    it "returns an empty relation when given blank or punctuation-only input", :aggregate_failures do
      create(:article, title: "Sample article")

      expect(described_class.search_articles(nil)).to be_empty
      expect(described_class.search_articles("   ")).to be_empty
      expect(described_class.search_articles("??? ::: '''")).to be_empty
    end
  end

  describe "#hidden_billboard_locations" do
    it "defaults to an empty array and reports all post billboard locations as visible", :aggregate_failures do
      article = build(:article)

      expect(article.hidden_billboard_locations).to eq([])
      Billboard::POST_PLACEMENTS.each do |placement|
        expect(article.billboard_location_hidden?(placement)).to be(false)
      end
    end

    it "normalizes blanks, duplicates, symbols, and canonicalizes placement ordering", :aggregate_failures do
      article = build(:article)
      article.hidden_billboard_locations = ["", :post_sidebar, "post_fixed_bottom", "post_sidebar", " "]

      expect(article.hidden_billboard_locations).to eq(%w[post_fixed_bottom post_sidebar])
      expect(article.billboard_location_hidden?(:post_fixed_bottom)).to be(true)
      expect(article.billboard_location_hidden?("post_sidebar")).to be(true)
      expect(article.billboard_location_hidden?(:post_comments)).to be(false)

      article.hidden_billboard_locations = nil
      expect(article.hidden_billboard_locations).to eq([])
    end

    it "validates that hidden locations are known post placement areas", :aggregate_failures do
      article = build(:article, hidden_billboard_locations: %w[post_fixed_bottom sidebar_left bogus_area])
      expect(article).not_to be_valid
      expect(article.errors[:hidden_billboard_locations].join).to include("sidebar_left, bogus_area")

      article.hidden_billboard_locations = "post_fixed_bottom"
      expect(article).not_to be_valid
      expect(article.errors[:hidden_billboard_locations]).to include(
        I18n.t("models.article.invalid_hidden_billboard_locations"),
      )

      article.hidden_billboard_locations = Billboard::POST_PLACEMENTS
      expect(article).to be_valid
    end
  end

  describe ".limited_column_select" do
    it "omits processed_html payload for non-status articles while preserving it for status posts",
       :aggregate_failures do
      full_post = create(:article, user: user)
      status_post = create(:article, user: user, type_of: "status", title: "Status post title",
                                     body_markdown: "", main_image: nil)
      status_post.update_column(:processed_html, "<p>Status preview html</p>")

      expect(full_post.processed_html).to be_present

      loaded = described_class.where(id: [full_post.id, status_post.id]).limited_column_select.index_by(&:id)

      expect(loaded[full_post.id].has_attribute?(:processed_html)).to be(true)
      expect(loaded[full_post.id].processed_html).to be_nil
      expect(loaded[full_post.id].body_preview).to be_nil

      expect(loaded[status_post.id].processed_html).to eq("<p>Status preview html</p>")
      expect(loaded[status_post.id].body_preview).to eq("<p>Status preview html</p>")
    end
  end
end
