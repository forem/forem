require "rails_helper"

RSpec.describe FlareTag, type: :labor do
  let(:ama_tag) { create(:tag, name: "ama", bg_color_hex: "#f3f3f3", text_color_hex: "#cccccc") }
  let(:explainlikeimfive_tag) { create(:tag, name: "explainlikeimfive") }
  let(:user) { create(:user) }
  let(:article) { create(:article, user_id: user.id) }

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
      valid_article = create(:article, tags: "ama")
      expect(described_class.new(valid_article).tag.name).to eq("ama")
    end

    it "returns nil if an except is provided" do
      valid_article = create(:article, tags: "explainlikeimfive")
      expect(described_class.new(valid_article, "explainlikeimfive").tag).to be_nil
    end

    it "returns first found flare tag if there are 2 flare tags in the list" do
      valid_article = create(:article, tags: %w[ama explainlikeimfive])
      expect(described_class.new(valid_article).tag.name).to eq("ama")
    end

    it "returns the tag's colors" do
      valid_article = create(:article, tags: "ama")
      expect(described_class.new(valid_article).tag.slice(:bg_color_hex, :text_color_hex))
        .to eq("bg_color_hex" => "#f3f3f3", "text_color_hex" => "#cccccc")
    end

    it "loads the flare tags once per request across articles" do
      articles = [create(:article, tags: "ama"), create(:article, tags: "explainlikeimfive"), article]
      RequestStore.clear!
      queries = []
      callback = lambda { |*, payload| queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      names = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        articles.map { |a| described_class.new(a).tag&.name }
      end

      expect(names).to eq(["ama", "explainlikeimfive", nil])
      expect(queries.size).to eq(1)
    end
  end

  describe ".tags_by_article_id" do
    let(:ama_article) { create(:article, tags: "ama") }
    let(:both_article) { create(:article, tags: %w[explainlikeimfive ama]) }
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
      callback = lambda { |*, payload| queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.tags_by_article_id(articles)
      end

      expect(queries.size).to eq(1)
    end
  end

  describe "#tag_hash" do
    let(:valid_article) { create(:article, tags: ama_tag.name) }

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

  describe ".tags_by_id" do
    it "reuses MemoryFirstCache across requests and invalidates on update or destroy" do
      queries = []
      cb = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      ActiveSupport::Notifications.subscribed(cb, "sql.active_record") do
        2.times do
          RequestStore.clear!
          expect(described_class.tags_by_id[ama_tag.id].bg_color_hex).to eq("#f3f3f3")
        end
      end
      expect(queries.size).to eq(1)

      ama_tag.update!(bg_color_hex: "#123456")
      expect(described_class.tags_by_id[ama_tag.id].bg_color_hex).to eq("#123456")
      ama_tag.destroy!
      expect(described_class.tags_by_id[ama_tag.id]).to be_nil
    end

    it "returns an empty hash without querying when no flare tags are configured" do
      stub_const("FlareTag::FLARE_TAG_IDS_HASH", {})
      queries = []
      cb = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      expect(ActiveSupport::Notifications.subscribed(cb, "sql.active_record") { described_class.tags_by_id }).to eq({})
      expect(queries).to be_empty
    end
  end
end
