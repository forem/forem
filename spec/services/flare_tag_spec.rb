require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe FlareTag, type: :labor do
  let_it_be(:ama_tag, refind: true) do
    RequestStore.clear!
    create(:tag, name: "ama", bg_color_hex: "#f3f3f3", text_color_hex: "#cccccc")
  end
  let_it_be(:explainlikeimfive_tag) { create(:tag, name: "explainlikeimfive") }
  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article) { create(:article, user_id: user.id, with_main_image: false) }
  let_it_be(:ama_article) { create(:article, user_id: user.id, tags: "ama", with_main_image: false) }
  let_it_be(:eli5_article) { create(:article, user_id: user.id, tags: "explainlikeimfive", with_main_image: false) }
  let_it_be(:ama_eli5_article) do
    create(:article, user_id: user.id, tags: %w[ama explainlikeimfive], with_main_image: false)
  end
  let_it_be(:eli5_ama_article) do
    create(:article, user_id: user.id, tags: %w[explainlikeimfive ama], with_main_image: false)
  end

  before do
    stub_const(
      "FlareTag::FLARE_TAG_IDS_HASH",
      { "ama" => ama_tag.id, "explainlikeimfive" => explainlikeimfive_tag.id },
    )
  end

  describe "#flare_tag" do
    it "returns nil if there is no flare tag" do
      expect(described_class.new(article).tag).to be_nil
    end

    it "returns a flare tag if there is a flare tag in the list" do
      expect(described_class.new(ama_article).tag.name).to eq("ama")
    end

    it "returns nil if an except is provided" do
      expect(described_class.new(eli5_article, "explainlikeimfive").tag).to be_nil
    end

    it "returns first found flare tag if there are 2 flare tags in the list" do
      expect(described_class.new(ama_eli5_article).tag.name).to eq("ama")
    end

    it "returns the tag's colors" do
      expect(described_class.new(ama_article).tag.slice(:bg_color_hex, :text_color_hex))
        .to eq("bg_color_hex" => "#f3f3f3", "text_color_hex" => "#cccccc")
    end

    it "loads the flare tags once per request across articles" do
      articles = [ama_article, eli5_article, article]
      RequestStore.clear!
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      names = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        articles.map { |a| described_class.new(a).tag&.name }
      end

      expect(names).to eq(["ama", "explainlikeimfive", nil])
      expect(queries.size).to eq(1)
    end
  end

  describe ".tags_by_article_id" do
    let(:both_article) { eli5_ama_article }
    let(:articles) { [article, ama_article, both_article] }

    it "returns an empty hash when no article has a flare tag" do
      expect(described_class.tags_by_article_id([article])).to eq({})
    end

    it "matches the per-article flare tag for every article" do
      result = described_class.tags_by_article_id(articles)

      expect(result.keys).to contain_exactly(ama_article.id, both_article.id)
      articles.each do |a|
        expect(result[a.id]&.attributes&.slice("name", "bg_color_hex", "text_color_hex"))
          .to eq(described_class.new(a).tag&.attributes&.slice("name", "bg_color_hex", "text_color_hex"))
      end
    end

    it "honors the except tag" do
      result = described_class.tags_by_article_id(articles, "explainlikeimfive")

      expect(result.keys).to contain_exactly(ama_article.id)
    end

    it "loads the flare tags in a single query" do
      articles
      RequestStore.clear!
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.tags_by_article_id(articles)
      end

      expect(queries.size).to eq(1)
    end
  end

  describe ".tags_by_id caching" do
    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(memory_store)
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    after do
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    it "serves flare tags from MemoryFirstCache across requests and busts on commit", :aggregate_failures do
      first = described_class.tags_by_id
      expect(first[ama_tag.id].attributes.slice("id", "name", "bg_color_hex", "text_color_hex"))
        .to eq("id" => ama_tag.id, "name" => "ama", "bg_color_hex" => "#f3f3f3", "text_color_hex" => "#cccccc")

      RequestStore.clear!
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      cached = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.tags_by_id }
      expect(queries).to be_empty
      expect(cached[ama_tag.id].bg_color_hex).to eq("#f3f3f3")
      expect(cached[explainlikeimfive_tag.id].bg_color_hex).to be_nil

      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(described_class.tags_by_id[ama_tag.id].text_color_hex).to eq("#cccccc")
      end
      expect(queries).to be_empty

      ama_tag.update!(bg_color_hex: "#112233")
      expect(described_class.tags_by_id[ama_tag.id].bg_color_hex).to eq("#112233")

      ama_tag.destroy!
      expect(described_class.tags_by_id[ama_tag.id]).to be_nil
    end
  end

  describe "#tag_hash" do
    let(:valid_article) { ama_article }

    it "returns nil if an article doesn't have a flare tag" do
      expect(described_class.new(article).tag_hash).to be_nil
    end

    it "returns a hash with the flare tag's name" do
      expect(described_class.new(valid_article).tag_hash.value?("ama")).to be true
    end

    it "returns a hash with the flare tag's bg_color_hex" do
      expect(described_class.new(valid_article).tag_hash.value?("#f3f3f3")).to be true
    end

    it "returns a hash with the flare tag's text_color_hex" do
      expect(described_class.new(valid_article).tag_hash.value?("#cccccc")).to be true
    end
  end
end
