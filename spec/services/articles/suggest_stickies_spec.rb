require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::SuggestStickies, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:suggestion_author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    RequestStore.clear!
    create(:article, user: user, published: true, cached_tag_list: "ruby", with_tags: false, with_main_image: false)
  end

  def create(name, *traits, **options)
    if name == :article
      options[:user] = suggestion_author unless options.key?(:user) || options.key?(:user_id)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    Array.new(amount) { create(name, *traits, **options) }
  end

  # Create articles with SUGGESTION_TAGS that meet the score/comment_score thresholds.
  # Only contexts that need suggestion candidates include this shared context.
  shared_context "with qualifying suggestion articles" do
    let_it_be(:career_articles, refind: true) do
      RequestStore.clear!
      create_list(:article, 3, :past, published: true, cached_tag_list: "career",
                                      score: 50, comment_score: 20, past_published_at: 1.day.ago)
    end
    let_it_be(:discuss_articles, refind: true) do
      RequestStore.clear!
      create_list(:article, 2, :past, published: true, cached_tag_list: "discuss",
                                      score: 50, comment_score: 20, past_published_at: 1.day.ago)
    end
  end

  describe ".call" do
    context "with qualifying suggestion articles" do
      include_context "with qualifying suggestion articles"

      it "returns a sampled array of view-ready articles, excluding the current article and its author",
         :aggregate_failures do
        result = described_class.call(article)
        expect(result).to be_a(Array)
        expect(result.size).to eq(3)

        sticky = result.first
        # Columns explicitly selected for _sticky_nav (suggest stickies section):
        expect { sticky.id }.not_to raise_error
        expect { sticky.path }.not_to raise_error
        expect { sticky.title }.not_to raise_error
        expect { sticky.cached_tag_list }.not_to raise_error
        expect { sticky.cached_user }.not_to raise_error
        expect { sticky.organization_id }.not_to raise_error
        expect { sticky.user_id }.not_to raise_error

        # _sticky_nav calls article.cached_user.profile_image_url_for and cached_user.name
        expect(sticky.cached_user).not_to be_nil
        expect { sticky.cached_user.name }.not_to raise_error

        # _sticky_nav calls article.decorate.cached_tag_list_array
        expect { sticky.decorate.cached_tag_list_array }.not_to raise_error

        # Does not load unnecessary columns (proves optimization)
        expect { sticky.body_markdown }.to raise_error(ActiveModel::MissingAttributeError)
        expect { sticky.processed_html }.to raise_error(ActiveModel::MissingAttributeError)

        full_result = described_class.call(article, sample_size: 10)
        expect(full_result.map(&:id)).to match_array((career_articles + discuss_articles).map(&:id))
        expect(full_result.map(&:id)).not_to include(article.id)
        expect(full_result.map(&:user_id)).not_to include(article.user_id)
      end

      it "does not include archived articles" do
        career_articles.first.update_column(:archived, true)
        discuss_articles.first.update_column(:archived, true)
        result = described_class.call(article, sample_size: 10)
        expect(result.map(&:id)).not_to include(career_articles.first.id, discuss_articles.first.id)
      end

      it "deduplicates articles that match both tag_articles and more_articles" do
        article.update_column(:cached_tag_list, "career")
        result = described_class.call(article.reload, sample_size: 10)
        expect(result.map(&:id)).to eq(result.map(&:id).uniq)
      end
    end

    it "skips the tag_articles query when cached_tag_list is nil or only contains discuss", :aggregate_failures do
      allow(Article).to receive(:cached_tagged_with_any).and_call_original

      [nil, "discuss"].each do |cached_tag_list|
        article.update_column(:cached_tag_list, cached_tag_list)
        expect(described_class.call(article.reload)).to be_a(Array)
      end

      expect(Article).to have_received(:cached_tagged_with_any).with(described_class::SUGGESTION_TAGS).twice
      expect(Article).not_to have_received(:cached_tagged_with_any).with([])
    end

    it "excludes articles below the non-production score and comment_score thresholds" do
      low_scored = create(:article, published: true, tags: "ruby, career",
                                    score: -1, comment_score: -2)
      low_scored.update_columns(published_at: 1.day.ago)

      result = described_class.call(article, sample_size: 10)
      expect(result.map(&:id)).not_to include(low_scored.id)
    end

    context "when in production environment" do
      let(:ruby_article) { article }

      before do
        allow(Rails.env).to receive(:production?).and_return(true)
      end

      it "includes tag_articles with score > 25 or comment_score > 15 and excludes those below both" do
        high_score_tag_article = create(:article, published: true, tags: "ruby",
                                                  score: 26, comment_score: 0)
        high_comment_score_tag_article = create(:article, published: true, tags: "ruby",
                                                          score: 5, comment_score: 16)
        below_threshold_tag_article = create(:article, published: true, tags: "ruby",
                                                       score: 25, comment_score: 15,
                                                       public_reactions_count: 50, comments_count: 20)
        [high_score_tag_article, high_comment_score_tag_article, below_threshold_tag_article].each do |a|
          a.update_columns(published_at: 1.day.ago)
        end

        result_ids = described_class.call(ruby_article, sample_size: 20).map(&:id)
        expect(result_ids).to include(high_score_tag_article.id, high_comment_score_tag_article.id)
        expect(result_ids).not_to include(below_threshold_tag_article.id)
      end

      it "requires comment_score > 15 for more_articles" do
        score_only_suggestion_article = create(:article, published: true, tags: "productivity",
                                                         score: 40, comment_score: 15, comments_count: 20)
        qualifying_suggestion_article = create(:article, published: true, tags: "productivity",
                                                         score: 10, comment_score: 16)
        [score_only_suggestion_article, qualifying_suggestion_article].each do |a|
          a.update_columns(published_at: 1.day.ago)
        end

        result_ids = described_class.call(ruby_article, sample_size: 20).map(&:id)
        expect(result_ids).to include(qualifying_suggestion_article.id)
        expect(result_ids).not_to include(score_only_suggestion_article.id)
      end
    end

    context "when Rails.cache is backed by a real store" do
      include_context "with qualifying suggestion articles"

      before do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        MemoryFirstCache.clear
      end

      after { MemoryFirstCache.clear }

      it "reuses MemoryFirstCache with PK revalidation and excludes unpublished/archived", :aggregate_failures do
        first_result = described_class.call(article, sample_size: 10)
        expect(first_result.map(&:id)).to match_array((career_articles + discuss_articles).map(&:id))
        expect(first_result.first.cached_user.name).to eq(suggestion_author.name)
        expect(first_result.first.decorate.cached_tag_list_array).not_to be_empty
        expect { first_result.first.body_markdown }.to raise_error(ActiveModel::MissingAttributeError)
        career_articles.first.update_column(:published, false)
        discuss_articles.first.update_column(:archived, true)
        career_articles[1].update_column(:path, "/updated/new-path")
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          second_result = described_class.call(article, sample_size: 3)
          expect(second_result.size).to eq(3)
          expect(second_result.map(&:id)).not_to include(career_articles.first.id, discuss_articles.first.id)
          expect(second_result.detect { |a| a.id == career_articles[1].id }.path).to eq("/updated/new-path")
        end
        expect(queries).to contain_exactly(satisfy { |sql| sql.exclude?("RANDOM()") })
      end

      it "replenishes rejected candidates and rechecks current ownership" do
        extra = create_list(:article, 2, user: suggestion_author, published: true, cached_tag_list: "discuss")
        ruby_articles = create_list(:article, 4, user: suggestion_author, published: true, cached_tag_list: "ruby")
        transferred = create(:article, published: true, cached_tag_list: "ruby")
        described_class.call(article)
        # All 7 suggestion articles are always sampled; only 3 of the 5 tag articles are.
        Article.where(id: (career_articles + discuss_articles + extra).map(&:id)).update_all(archived: true)
        transferred.update_column(:user_id, user.id)
        expect(described_class.call(article, sample_size: 10).map(&:id)).to match_array(ruby_articles.map(&:id))
      end
    end
  end
end
