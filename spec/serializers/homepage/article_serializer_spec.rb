require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Homepage::ArticleSerializer, type: :serializer do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, name: "\"Rowdy\" Roddy Piper \\:/")
  end
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:tag, refind: true) { create(:tag, name: "ama", bg_color_hex: "#f3f3f3", text_color_hex: "#cccccc") }

  describe "#serialized_collection_from" do
    let_it_be(:article, refind: true) do
      create(:article, user: user, organization: organization, tags: tag.name, with_main_image: false)
    end

    before do
      stub_const("FlareTag::FLARE_TAG_IDS_HASH", { "ama" => tag.id })
    end

    it "is parseable as JSON (once converted to_json)" do
      response = described_class.serialized_collection_from(relation: Article.all)
      expect(JSON.parse(response.to_json)[0].dig("user", "name")).to eq(user.name)
    end

    it "includes who favorited the article" do
      leader = other_user
      article.update_columns(favorited_by_user_id: leader.id, favorited_at: Time.current)

      response = described_class.serialized_collection_from(relation: Article.all)

      expect(response.first[:favorited_by_user_id]).to eq(leader.id)
    end

    it "includes the AI disclosure level so search results can show the AI label" do
      article.update_columns(ai_disclosure_level: Article.ai_disclosure_levels[:some_ai])

      response = described_class.serialized_collection_from(relation: Article.all)

      expect(response.first[:ai_disclosure_level]).to eq("some_ai")
    end

    it "includes the AI disclosure level when serializing Homepage::ArticlesQuery results" do
      article.update_columns(ai_disclosure_level: Article.ai_disclosure_levels[:fully_autonomous])

      relation = Homepage::ArticlesQuery.call(sort_by: :hotness_score, sort_direction: :desc)
      response = described_class.serialized_collection_from(relation: relation)

      expect(response.first[:ai_disclosure_level]).to eq("fully_autonomous")
    end

    it "reports not_disclosed for articles without AI disclosure" do
      response = described_class.serialized_collection_from(relation: Article.all)

      expect(response.first[:ai_disclosure_level]).to eq("not_disclosed")
    end

    it "reports no favoriter for unfavorited articles" do
      response = described_class.serialized_collection_from(relation: Article.all)

      expect(response.first[:favorited_by_user_id]).to be_nil
    end

    it "reads reaction counts for all articles in one cache round-trip" do
      other_article = create(:article, user: user, with_tags: false, with_main_image: false)
      create(:reaction, user: other_user, reactable: article, category: "like")
      create(:reaction, user: other_user, reactable: other_article, category: "unicorn")
      allow(Rails.cache).to receive(:read_multi).and_call_original
      allow(Rails.cache).to receive(:fetch).and_call_original

      response = described_class.serialized_collection_from(relation: Article.order(:id))

      expect(response.map { |a| a[:public_reaction_categories].map { |c| c.slug.to_s } }).to eq([%w[like], %w[unicorn]])
      expect(Rails.cache).to have_received(:read_multi)
        .with(a_string_starting_with("reaction_counts_for_reactable"), any_args).once
      expect(Rails.cache).not_to have_received(:fetch).with(/reaction_counts_for_reactable/, anything)
    end

    it "queries articles only once and avoids LEFT OUTER JOIN reactions when serializing Homepage::ArticlesQuery" do
      relation = Homepage::ArticlesQuery.call(sort_by: :hotness_score, sort_direction: :desc)
      article_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        article_queries << sql if sql.include?('FROM "articles"') && !payload[:cached]
      end

      response = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        response = described_class.serialized_collection_from(relation: relation)
      end

      expect(response.size).to eq(1)
      expect(article_queries.size).to eq(1)
      expect(article_queries.first).not_to include('LEFT OUTER JOIN "reactions"')
    end

    it "preloads only required user and organization columns instead of SELECT *" do
      other_article = create(
        :article,
        user: other_user,
        organization: create(:organization),
      )
      queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        queries << sql if (sql.include?('FROM "users"') || sql.include?('FROM "organizations"')) && !payload[:cached]
      end

      response = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        response = described_class.serialized_collection_from(
          relation: Article.where(id: [article.id, other_article.id]).order(:id),
        )
      end

      expect(queries.size).to eq(2)
      expect(queries).to all(exclude('SELECT "users".*', 'SELECT "organizations".*'))
      expect(response.size).to eq(2)
      expect(response.first[:user]).to eq(
        name: user.name,
        profile_image_90: user.profile_image_90,
        username: user.username,
        cached_base_subscriber: false,
        cached_community_leader: false,
      )
      expect(response.first[:organization]).to eq(
        name: organization.name,
        profile_image_90: organization.profile_image_90,
        slug: organization.slug,
      )
    end

    it "includes cached_base_subscriber and cached_community_leader and batch-preloads role names",
       :aggregate_failures do
      user.add_role(:base_subscriber)
      other_user.add_role(:community_leader_level_1)
      other_article = create(:article, user: other_user, with_tags: false, with_main_image: false)

      allow(Rails.cache).to receive(:read_multi).and_call_original
      allow(Rails.cache).to receive(:fetch).and_call_original

      response = described_class.serialized_collection_from(
        relation: Article.where(id: [article.id, other_article.id]).order(:id),
      )

      expect(response.first[:user]).to include(
        cached_base_subscriber: true,
        cached_community_leader: false,
      )
      expect(response.second[:user]).to include(
        cached_base_subscriber: false,
        cached_community_leader: true,
      )
      expect(Rails.cache).to have_received(:read_multi)
        .with(a_string_matching(%r{\Auser-\d+/role_names\z}), any_args).once
      expect(Rails.cache).not_to have_received(:fetch).with(%r{user-\d+/role_names}, anything)
    end
  end

  describe ".serialized_json_from" do
    let_it_be(:article, refind: true) do
      create(:article, user: user, organization: organization, tags: tag.name,
                       with_main_image: false,
                       video_duration_in_seconds: 125.7,
                       video_thumbnail_url: "https://example.com/thumb.jpg")
    end
    let_it_be(:like_reaction) { create(:reaction, user: other_user, reactable: article, category: "like") }
    let_it_be(:unicorn_reaction) { create(:reaction, user: other_user, reactable: article, category: "unicorn") }

    it "matches serialized_collection_from JSON output identically without hydrating Article models",
       :aggregate_failures do
      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_result = nil
        allow(ForemNative).to receive(:serialize_homepage_articles_json).and_wrap_original do |m, *args|
          native_result = m.call(*args)
        end

        instantiated_articles = 0
        callback = lambda do |*, payload|
          instantiated_articles += payload[:record_count].to_i if payload[:class_name] == "Article"
        end

        relation = Homepage::ArticlesQuery.call(sort_by: :hotness_score, sort_direction: :desc)
        encoded = nil
        ActiveSupport::Notifications.subscribed(callback, "instantiation.active_record") do
          encoded = described_class.serialized_json_from(relation: relation)
        end

        expect(encoded).to be_a(described_class::EncodedJson)
        expect(ForemNative).to have_received(:serialize_homepage_articles_json).once
        expect(native_result).to be_a(String)
        expect(instantiated_articles).to eq(0)

        expected_rel = Homepage::ArticlesQuery.call(sort_by: :hotness_score, sort_direction: :desc)
        expected_json = { result: described_class.serialized_collection_from(relation: expected_rel) }.to_json
        expect(encoded.to_str).to eq(expected_json)
      end
    end

    it "selects the first flare tag in article tag order matching serialized_collection_from", :aggregate_failures do
      Time.use_zone("UTC") do
        discuss_tag = create(:tag, name: "discuss", bg_color_hex: "#112233", text_color_hex: "#ffffff")
        multi_flare = create(:article, user: user, tags: "#{discuss_tag.name}, #{tag.name}")
        native_results = []
        allow(ForemNative).to receive(:serialize_homepage_articles_json).and_wrap_original do |m, *args|
          m.call(*args).tap { |res| native_results << res }
        end

        alone_expected = {
          result: described_class.serialized_collection_from(relation: Article.where(id: multi_flare.id))
        }.to_json
        alone_json = described_class.serialized_json_from(relation: Article.where(id: multi_flare.id)).to_str
        expect(alone_json).to eq(alone_expected)
        expect(JSON.parse(alone_json).dig("result", 0, "flare_tag", "name")).to eq("discuss")

        pair_ids = [multi_flare.id, article.id]
        pair_expected = {
          result: described_class.serialized_collection_from(relation: Article.where(id: pair_ids).order(:id))
        }.to_json
        pair_json = described_class.serialized_json_from(relation: Article.where(id: pair_ids).order(:id)).to_str
        expect(pair_json).to eq(pair_expected)
        expect(native_results.length).to eq(2)
        expect(native_results).to all(be_a(String))
      end
    end

    it "includes subscriber and community leader flags identically on native and Ruby paths",
       :aggregate_failures do
      user.add_role(:base_subscriber)
      other_user.add_role(:community_leader_level_1)
      other_article = create(:article, user: other_user, with_tags: false, with_main_image: false)
      ids = [article.id, other_article.id]

      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)
        native_result = nil
        allow(ForemNative).to receive(:serialize_homepage_articles_json).and_wrap_original do |m, *args|
          native_result = m.call(*args)
        end
        allow(Rails.cache).to receive(:read_multi).and_call_original
        allow(Rails.cache).to receive(:fetch).and_call_original

        actual = described_class.serialized_json_from(relation: Article.where(id: ids).order(:id)).to_str
        expect(ForemNative).to have_received(:serialize_homepage_articles_json).once
        expect(native_result).to be_a(String)
        expect(Rails.cache).to have_received(:read_multi)
          .with(a_string_matching(%r{\Auser-\d+/role_names\z}), any_args).once
        expect(Rails.cache).not_to have_received(:fetch).with(%r{user-\d+/role_names}, anything)

        expected = {
          result: described_class.serialized_collection_from(relation: Article.where(id: ids).order(:id))
        }.to_json
        expect(actual).to eq(expected)

        parsed = JSON.parse(actual)["result"]
        expect(parsed.first["user"]).to include(
          "cached_base_subscriber" => true,
          "cached_community_leader" => false,
        )
        expect(parsed.second["user"]).to include(
          "cached_base_subscriber" => false,
          "cached_community_leader" => true,
        )
      end
    end

    it "returns an empty result JSON immediately for empty relations" do
      Time.use_zone("UTC") do
        encoded = described_class.serialized_json_from(relation: Article.none)
        expect(encoded.to_str).to eq('{"result":[]}')
      end
    end

    it "preserves mixed ai_disclosure_level values bit-for-bit on the native fast path", :aggregate_failures do
      Time.use_zone("UTC") do
        some_ai_article = create(:article, user: user, ai_disclosure_level: :some_ai)
        auto_ai_article = create(:article, user: user, ai_disclosure_level: :fully_autonomous)
        ids = [article.id, some_ai_article.id, auto_ai_article.id]

        expected = {
          result: described_class.serialized_collection_from(relation: Article.where(id: ids).order(:id))
        }.to_json
        actual = described_class.serialized_json_from(relation: Article.where(id: ids).order(:id)).to_str

        expect(actual).to eq(expected)
        expect(JSON.parse(actual)["result"].pluck("ai_disclosure_level"))
          .to eq(%w[not_disclosed some_ai fully_autonomous])
      end
    end

    it "falls back transparently for status articles, non-English locales, non-UTC zones, and eager-loading joins",
       :aggregate_failures do
      allow(ForemNative).to receive(:serialize_homepage_articles_json).and_call_original

      Time.use_zone("UTC") do
        status_article = create(:article, user: user, type_of: "status", body_markdown: "", main_image: nil)
        status_article.update!(published: true, title: "Quick status\nupdate")

        expected = JSON.parse(
          {
            result: described_class.serialized_collection_from(relation: Article.where(id: status_article.id))
          }.to_json,
        )
        actual = JSON.parse(
          described_class.serialized_json_from(relation: Article.where(id: status_article.id)).to_str,
        )
        expect(actual).to eq(expected)
        expect(actual["result"].first).to include("title_finalized_for_feed", "title_for_metadata")

        I18n.with_locale(:fr) do
          fr_expected = JSON.parse(
            { result: described_class.serialized_collection_from(relation: Article.where(id: article.id)) }.to_json,
          )
          fr_actual = JSON.parse(
            described_class.serialized_json_from(relation: Article.where(id: article.id)).to_str,
          )
          expect(fr_actual).to eq(fr_expected)
        end

        eager_expected = JSON.parse(
          { result: described_class.serialized_collection_from(
            relation: Article.includes(:organization).where(organizations: { id: organization.id }),
          ) }.to_json,
        )
        eager_actual = JSON.parse(
          described_class.serialized_json_from(
            relation: Article.includes(:organization).where(organizations: { id: organization.id }),
          ).to_str,
        )
        expect(eager_actual).to eq(eager_expected)
      end

      Time.use_zone("America/New_York") do
        tz_expected = JSON.parse(
          { result: described_class.serialized_collection_from(relation: Article.where(id: article.id)) }.to_json,
        )
        tz_actual = JSON.parse(described_class.serialized_json_from(relation: Article.where(id: article.id)).to_str)
        expect(tz_actual).to eq(tz_expected)
      end

      expect(ForemNative).not_to have_received(:serialize_homepage_articles_json)
    end
  end
end
