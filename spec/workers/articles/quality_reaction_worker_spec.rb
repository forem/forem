require "rails_helper"

RSpec.describe Articles::QualityReactionWorker, type: :worker do
  let(:mascot_user) { create(:user, :trusted, :without_profile, username: "mascot", profile_image: nil) }
  let(:user) { mascot_user }
  let(:spam_user) { mascot_user }

  before do
    allow(User).to receive(:mascot_account).and_return(mascot_user)
    # Mock discoverable subforems - only return subforem 1 since that's where our test articles are
    allow(Subforem).to receive(:cached_discoverable_ids).and_return([1])
  end

  def stub_assessor(best:, worst:)
    assessor = instance_double(Ai::ArticleQualityAssessor, assess: { best: best, worst: worst })
    allow(Ai::ArticleQualityAssessor).to receive(:new).and_return(assessor)
  end

  def insert_articles(count, subforem_id: 1, score: 20, published_at: 12.hours.ago, **attributes)
    now = Time.current
    author = attributes.delete(:user) || user
    rows = Array.new(count) do |i|
      slug = "article-#{SecureRandom.hex(4)}-#{i}"
      {
        user_id: author.id,
        subforem_id: subforem_id,
        published: true,
        published_at: published_at,
        type_of: "full_post",
        score: score + i,
        max_score: 0,
        title: "Article #{i}",
        slug: slug,
        path: "/#{author.username}/#{slug}",
        body_markdown: "---\ntitle: Article #{i}\npublished: true\n---\n\nBody #{i}.",
        cached_tag_list: "",
        created_at: now,
        updated_at: now
      }.merge(attributes)
    end
    ids = Article.insert_all!(rows, returning: %i[id]).rows.flatten
    Article.where(id: ids).order(:id).to_a
  end

  def create(name, *traits, **options)
    if name == :article && traits == [:past]
      attrs = options.dup
      published_at = attrs.key?(:past_published_at) ? attrs.delete(:past_published_at) : 12.hours.ago
      return insert_articles(1, published_at: published_at, **attrs).first
    end

    super
  end

  describe "#perform" do
    context "when mascot user doesn't exist" do
      before do
        allow(User).to receive(:mascot_account).and_return(nil)
      end

      it "does nothing" do
        expect { described_class.new.perform }.not_to change(Reaction, :count)
      end
    end

    context "when no articles exist from the past day" do
      it "does nothing" do
        expect { described_class.new.perform }.not_to change(Reaction, :count)
      end
    end

    context "when there are fewer than 5 eligible articles" do
      before do
        create(:article, :past,
               user: user,
               subforem_id: 1,
               title: "Single Article",
               body_markdown: "---\ntitle: Single Article\npublished: true\n---\n\nThis is the only article.",
               score: 30,
               past_published_at: 12.hours.ago)
      end

      it "does nothing" do
        expect { described_class.new.perform }.not_to change(Reaction, :count)
      end
    end

    context "when there are between 5-11 eligible articles" do
      let!(:articles) { insert_articles(5, score: 20) }

      before do
        # Mock the AI service to return the first article as best
        stub_assessor(best: articles.first, worst: articles.last)
      end

      it "only issues thumbs up, not thumbs down" do
        expect { described_class.new.perform }.to change(Reaction, :count).by(1)

        thumbs_up_reaction = Reaction.find_by(
          user: mascot_user,
          category: "thumbsup",
          status: "confirmed",
        )

        expect(thumbs_up_reaction).to be_present
        expect(thumbs_up_reaction.reactable).to eq(articles.first)

        # Should not have created a thumbs down
        expect(Reaction.exists?(
                 user: mascot_user,
                 category: "thumbsdown",
                 status: "confirmed",
               )).to be false
      end
    end

    context "when articles exist from the past day" do
      let!(:high_quality_article) do
        create(:article, :past,
               user: user,
               subforem_id: 1,
               title: "How to Build a Great Community: A Comprehensive Guide",
               body_markdown: "---\ntitle: How to Build a Great Community\npublished: true\n---\n\nDetailed tutorial.",
               score: 50,
               comments_count: 10,
               public_reactions_count: 25,
               reading_time: 8,
               past_published_at: 12.hours.ago)
      end

      let!(:low_quality_article) do
        create(:article, :past,
               user: spam_user,
               subforem_id: 1,
               title: "BUY NOW!!!",
               body_markdown: "---\ntitle: BUY NOW!!!\npublished: true\n---\n\nCLICK HERE TO GET AMAZING DEALS!!!",
               score: 5,
               comments_count: 1,
               public_reactions_count: 2,
               reading_time: 1,
               past_published_at: 6.hours.ago)
      end

      before do
        insert_articles(3, score: 12)
        # Mock the AI service to return predictable results
        stub_assessor(best: high_quality_article, worst: low_quality_article)
      end

      it "issues thumbs up to the best article, logs the action, and uses a correlated NOT EXISTS anti-join",
         :aggregate_failures do
        allow(Rails.logger).to receive(:info)
        count_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          next if payload[:name] == "SCHEMA"

          sql = payload[:sql]
          count_queries << sql if sql.include?("SELECT COUNT(*) FROM (SELECT 1 AS one FROM \"articles\"")
        end

        expect do
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            described_class.new.perform
          end
        end.to change(Reaction, :count).by(1)

        thumbs_up_reaction = Reaction.find_by(
          user: mascot_user,
          category: "thumbsup",
          status: "confirmed",
        )

        expect(thumbs_up_reaction).to be_present
        expect(thumbs_up_reaction.reactable).to eq(high_quality_article)
        expect(count_queries.size).to eq(2)
        expect(count_queries).to all(include("NOT (EXISTS (SELECT 1 FROM \"reactions\""))
        expect(count_queries).to all(include("reactions.reactable_id = articles.id"))
        expect(Rails.logger).to have_received(:info).with(
          "QualityReactionWorker: Subforem 1 - Issued thumbs up to article #{high_quality_article.id} " \
          "(only 4 eligible articles, skipping max_score)",
        )
      end

      it "applies max_score to the worst article when there are at least 12 articles" do
        # Create more articles to reach the 12+ threshold
        insert_articles(9, score: 10)

        expect { described_class.new.perform }.to change(Reaction, :count).by(1)

        # Should not have created a thumbs down reaction
        expect(Reaction.exists?(
                 user: mascot_user,
                 category: "thumbsdown",
                 status: "confirmed",
               )).to be false

        # Should have applied max_score to the worst article
        low_quality_article.reload
        expect(low_quality_article.max_score).to eq(15)
      end

      it "removes conflicting reactions and applies max_score" do
        # Create more articles to ensure we have enough eligible articles even after filtering out existing reactions
        insert_articles(9, score: 10)

        # Create an existing thumbs down on the high quality article
        create(:thumbsdown_reaction,
               user: mascot_user,
               reactable: high_quality_article,
               status: "confirmed")

        # Create an existing thumbs up on the low quality article
        create(:reaction,
               user: mascot_user,
               reactable: low_quality_article,
               category: "thumbsup",
               status: "confirmed")

        # 1 created (thumbs up), 1 destroyed (thumbs down)
        expect do
          described_class.new.perform
        end.not_to change(Reaction, :count)
        # Verify the thumbs up reaction was created on the high quality article
        expect(Reaction.exists?(
                 user: mascot_user,
                 reactable: high_quality_article,
                 category: "thumbsup",
                 status: "confirmed",
               )).to be true

        # Verify max_score was applied to the low quality article
        low_quality_article.reload
        expect(low_quality_article.max_score).to eq(15)
      end

      it "includes articles with nil subforem_id on the default subforem and excludes ineligible articles",
         :aggregate_failures do
        allow(Subforem).to receive(:cached_default_id).and_return(1)
        nil_subforem_article = insert_articles(1, subforem_id: nil, score: 40, published_at: 4.hours.ago).first
        old_article = insert_articles(1, score: 100, published_at: 2.days.ago).first
        negative_score_article = insert_articles(1, score: -10).first
        reacted_article = insert_articles(1, score: 50).first
        create(:reaction, user: mascot_user, reactable: reacted_article, category: "thumbsup", status: "confirmed")

        assessed_articles = nil
        allow(Ai::ArticleQualityAssessor).to receive(:new) do |articles_arg, **_kwargs|
          assessed_articles = articles_arg.to_a
          instance_double(
            Ai::ArticleQualityAssessor,
            assess: { best: nil_subforem_article, worst: low_quality_article },
          )
        end

        described_class.new.perform

        expect(assessed_articles).to include(nil_subforem_article)
        expect(assessed_articles).not_to include(old_article, negative_score_article, reacted_article)
      end
    end

    context "when articles are older than 1 day" do
      before do
        create(:article, :past,
               user: user,
               subforem_id: 1,
               title: "Old Article",
               body_markdown: "---\ntitle: Old Article\npublished: true\n---\n\nThis is an old article.",
               score: 100,
               past_published_at: 2.days.ago)
      end

      it "does not consider articles older than 1 day" do
        expect { described_class.new.perform }.not_to change(Reaction, :count)
      end
    end

    context "when articles have negative scores" do
      before do
        create(:article, :past,
               user: user,
               subforem_id: 1,
               title: "Negative Score Article",
               body_markdown: "---\ntitle: Negative Score Article\npublished: true\n---\n\nNegative score.",
               score: -10,
               past_published_at: 12.hours.ago)
      end

      it "does not consider articles with negative scores" do
        expect { described_class.new.perform }.not_to change(Reaction, :count)
      end
    end

    context "when articles already have mascot reactions" do
      let!(:article_with_reaction) do
        create(:article, :past,
               user: user,
               subforem_id: 1,
               title: "Article with Reaction",
               body_markdown: "---\ntitle: Article with Reaction\npublished: true\n---\n\nAlready reacted.",
               score: 50,
               past_published_at: 12.hours.ago)
      end

      before do
        create(:reaction,
               user: mascot_user,
               reactable: article_with_reaction,
               category: "thumbsup",
               status: "confirmed")
      end

      it "does not consider articles that already have mascot reactions" do
        expect { described_class.new.perform }.not_to change(Reaction, :count)
      end
    end
  end
end
