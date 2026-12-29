require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe EdgeCache::BustArticle, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end

  let(:article) { create(:article) }

  def create(name, *traits, **options)
    if name == :article
      options[:user] = user unless options.key?(:user) || options.key?(:user_id)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  before do
    allow(EdgeCache::PurgeByKey).to receive(:call)
  end

  it "defines TIMEFRAMES" do
    expect(described_class.const_defined?(:TIMEFRAMES)).to be true
  end

  it "adjusts TIMEFRAMES according to the current time" do
    current_year = Time.current.year

    Timecop.freeze(3.years.ago) do
      timestamp, _interval = described_class::TIMEFRAMES.first
      expect(timestamp.call.year).to be <= current_year - 3
    end
  end

  it "batches article and user surrogate keys into a single EdgeCache::PurgeByKey call", :aggregate_failures do
    article
    RSpec::Mocks.space.proxy_for(EdgeCache::PurgeByKey).reset
    allow(EdgeCache::PurgeByKey).to receive(:call)

    described_class.call(article)

    expect(EdgeCache::PurgeByKey).to have_received(:call).once do |keys, fallback_paths:|
      expect(keys).to include(article.record_key, *article.user.profile_cache_keys)
      expect(fallback_paths).to include(article.path, *article.user.profile_cache_bust_paths)
    end
  end

  it "does not raise when article has no user" do
    article_without_user = create(:article)
    article_without_user.user = nil
    RSpec::Mocks.space.proxy_for(EdgeCache::PurgeByKey).reset
    allow(EdgeCache::PurgeByKey).to receive(:call)

    expect { described_class.call(article_without_user) }.not_to raise_error
    expect(EdgeCache::PurgeByKey).to have_received(:call).once do |keys, fallback_paths:|
      expect(keys).to include(article_without_user.record_key)
      expect(fallback_paths).to include(article_without_user.path)
    end
  end

  context "when an article is part of an organization" do
    let_it_be(:organization, refind: true) do
      RequestStore.clear!
      create(:organization)
    end

    it "includes the organization surrogate key and fallback path" do
      article.organization = organization
      RSpec::Mocks.space.proxy_for(EdgeCache::PurgeByKey).reset
      allow(EdgeCache::PurgeByKey).to receive(:call)

      described_class.call(article)

      expect(EdgeCache::PurgeByKey).to have_received(:call).once do |keys, fallback_paths:|
        expect(keys).to include(organization.record_key)
        expect(fallback_paths).to include(organization.path)
      end
    end

    it "includes the custom domain article URL in fallback_paths when org custom domain is enabled" do
      organization.update!(custom_domain: "blog.example.com")
      article.organization = organization
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      RSpec::Mocks.space.proxy_for(EdgeCache::PurgeByKey).reset
      allow(EdgeCache::PurgeByKey).to receive(:call)

      described_class.call(article)

      expect(EdgeCache::PurgeByKey).to have_received(:call).once do |keys, fallback_paths:|
        expect(keys).to include(organization.record_key)
        expect(fallback_paths).to include(URL.url("/#{article.slug}", organization.custom_domain))
      end
    end
  end

  describe "timeframe pruning in home and tag target collection" do
    def insert_competitor_articles(count, tag:, published_at:, score: 0, hotness_score: 0)
      now = Time.current
      token = SecureRandom.hex(4)
      Article.insert_all!(Array.new(count) do |i|
        slug = "competitor-#{token}-#{i}"
        { user_id: user.id, title: "Competitor #{token} #{i}", slug: slug, path: "/#{user.username}/#{slug}",
          published: true, published_at: published_at, score: score, hotness_score: hotness_score,
          cached_tag_list: tag, tags_array: [tag], created_at: published_at, updated_at: now }
      end)
    end

    def captured_purge_for(target_article)
      captured = nil
      allow(EdgeCache::PurgeByKey).to receive(:call) do |keys, fallback_paths:|
        captured = { keys: keys, fallback_paths: fallback_paths }
      end
      described_class.call(target_article)
      captured
    end

    it "stops checking wider timeframes once a recent article is not in the top 3 for week" do
      insert_competitor_articles(3, tag: "javascript", score: 100, published_at: 2.days.ago)
      low = create(:article, :past, tags: "javascript", score: 1, published: true, past_published_at: 1.day.ago)

      result = captured_purge_for(low)

      expect(result[:keys]).not_to include(match(/\Astories-top-(week|month|year|infinity)\z/))
      expect(result[:fallback_paths]).not_to include(match(%r{\A/top/(week|month|year|infinity)\z}))
    end

    it "skips narrower timeframes when article was published before the timeframe cutoff" do
      old = create(:article, :past, tags: "ruby", score: 500, published: true, past_published_at: 6.months.ago)

      result = captured_purge_for(old)

      expect(result[:keys]).not_to include("stories-top-week", "stories-top-month")
      expect(result[:keys]).to include("stories-top-year", "stories-top-infinity",
                                       "tag-ruby-top-year", "tag-ruby-top-infinity", "api-articles-tag-ruby-top")
      expect(result[:fallback_paths]).not_to include("/top/week", "/top/month")
      expect(result[:fallback_paths]).to include("/top/year", "/top/infinity")
    end

    it "busts top surrogate keys and fallback paths for an article in the top 3 among lower-scoring articles" do
      insert_competitor_articles(2, tag: "go", score: 50, published_at: 2.days.ago)
      insert_competitor_articles(3, tag: "go", score: 5, published_at: 2.days.ago)
      third = create(:article, :past, tags: "go", score: 20, published: true, past_published_at: 1.day.ago)

      result = captured_purge_for(third)

      expect(result[:keys]).to include("stories-top-week", "tag-go-top-week", "api-articles-tag-go-top")
      expect(result[:fallback_paths]).to include("/top/week", "/t/go/top/week", "/api/articles?tag=go&top=0")
    end

    it "ranks by the stored score rather than a stale in-memory score" do
      insert_competitor_articles(3, tag: "elixir", score: 100, published_at: 2.days.ago)
      low = create(:article, :past, tags: "elixir", score: 1, published: true, past_published_at: 1.day.ago)
      high = create(:article, :past, tags: "rust", score: 500, published: true, past_published_at: 1.day.ago)

      low.score = 1000
      low_result = captured_purge_for(low)
      expect(low_result[:keys]).not_to include("api-articles-tag-elixir-top")
      expect(low_result[:fallback_paths]).not_to include("/api/articles?tag=elixir&top=0")

      high.score = 0
      high_result = captured_purge_for(high)
      expect(high_result[:keys]).to include("api-articles-tag-rust-top")
      expect(high_result[:fallback_paths]).to include("/api/articles?tag=rust&top=0")
    end

    it "deduplicates surrogate keys and fallback paths across multiple tags and timeframes" do
      top = create(:article, :past, tags: "ruby, rails", score: 500, published: true, past_published_at: 1.day.ago)

      result = captured_purge_for(top)

      expect(result[:keys]).to eq(result[:keys].uniq)
      expect(result[:fallback_paths]).to eq(result[:fallback_paths].uniq)
      expect(result[:keys]).to include("api-articles-tag-ruby-top", "api-articles-tag-rails-top")
    end

    it "bounds hotness_score checks and ranks by the stored hotness_score" do
      allow(described_class).to receive(:rand).with(2).and_return(1)

      insert_competitor_articles(4, tag: "go", hotness_score: 500, published_at: 2.days.ago)
      low_hot = create(:article, :past, tags: "go", hotness_score: 50, published: true, past_published_at: 2.days.ago)
      top_hot = create(:article, :past, tags: "go", hotness_score: 900, published: true, past_published_at: 2.days.ago)

      low_hot.hotness_score = 10_000
      low_result = captured_purge_for(low_hot)
      expect(low_result[:keys]).not_to include("tag-go-home", "main_app_home_page")
      expect(low_result[:fallback_paths]).not_to include("/t/go", "/")

      top_hot.hotness_score = 0
      top_result = captured_purge_for(top_hot)
      expect(top_result[:keys]).to include("tag-go-home", "main_app_home_page")
      expect(top_result[:fallback_paths]).to include("/t/go", "/")
    end
  end
end
