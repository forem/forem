require "rails_helper"

RSpec.describe Homepage::ArticlesQuery, type: :query do
  let(:default_author) { insert_user }

  def insert_user
    now = Time.current
    token = SecureRandom.hex(6)
    id = User.insert_all!(
      [{
        name: "Query User #{token}",
        username: "query_user_#{token}",
        email: "query_user_#{token}@example.com",
        registered: true,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.flatten.first
    User.find(id)
  end

  def insert_articles(count, **options)
    now = Time.current
    user_id = options.key?(:user) ? options[:user].id : options.fetch(:user_id, default_author.id)
    published = options.fetch(:published, true)
    published_at = options.key?(:published_at) ? options[:published_at] : now
    rows = Array.new(count) do
      {
        user_id: user_id,
        organization_id: options[:organization]&.id || options[:organization_id],
        published: published,
        published_at: published_at,
        approved: options.fetch(:approved, true),
        hotness_score: options.fetch(:hotness_score, 0),
        public_reactions_count: options.fetch(:public_reactions_count, 0),
        comments_count: options.fetch(:comments_count, 0),
        score: options.fetch(:score, 0),
        cached_tag_list: "",
        created_at: now,
        updated_at: now
      }
    end
    ids = Article.insert_all!(rows, returning: %i[id]).rows.flatten
    Article.where(id: ids).order(:id).to_a
  end

  def create(name, *traits, **options)
    return insert_user if name == :user && traits.empty? && options.empty?

    if name == :article && traits.empty?
      unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
        return insert_articles(1, **options).first
      end

      options[:user] ||= default_author unless options.key?(:user_id)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    if name == :article && traits.empty? && (%i[tag_list tags with_tags] & options.keys).empty?
      return insert_articles(amount, **options)
    end

    super
  end

  describe ".call" do
    it "returns a relation object" do
      expect(described_class.call).to be_a(ActiveRecord::Relation)
    end

    it "returns only published articles and excludes scheduled and draft articles", :aggregate_failures do
      published_article = create(:article)
      scheduled_article = create(:article, published_at: Date.current + 5.days)
      draft_article = create(:article, published: false, published_at: nil)

      result_ids = described_class.call.ids
      expect(result_ids).to eq([published_article.id])
      expect(result_ids).not_to include(scheduled_article.id, draft_article.id)
    end

    describe "approved" do
      it "filters by approved status and orders approved articles by hotness_score", :aggregate_failures do
        cooler = create(:article, approved: true, hotness_score: 10)
        hotter = create(:article, approved: true, hotness_score: 20)
        unapproved = create(:article, approved: false, hotness_score: 30)

        expect(described_class.call.ids).to contain_exactly(cooler.id, hotter.id, unapproved.id)

        approved_ids = described_class.call(approved: true).ids
        expect(approved_ids).to contain_exactly(cooler.id, hotter.id)
        expect(approved_ids).not_to include(unapproved.id)

        unapproved_ids = described_class.call(approved: false).ids
        expect(unapproved_ids).to eq([unapproved.id])
        expect(unapproved_ids).not_to include(cooler.id, hotter.id)

        expect(described_class.call(approved: true, sort_by: "hotness_score").ids).to eq([hotter.id, cooler.id])
      end

      it "has a partial hotness_score index backing the approved feed", :aggregate_failures do
        index = ActiveRecord::Base.connection.indexes(:articles)
          .detect { |i| i.name == "index_articles_on_hotness_score_for_approved_published" }

        expect(index&.where).to include("approved = true")
        expect(index&.where).to include("published = true")
      end
    end

    describe "published_at" do
      it "filters by publication date", :aggregate_failures do
        article = create(:article)

        expect(described_class.call(published_at: nil).size).to eq(1)
        expect(described_class.call(published_at: article.published_at).size).to eq(1)
        expect(described_class.call(published_at: 1.month.ago..).size).to eq(1)
        expect(described_class.call(published_at: 1.month.from_now)).to be_empty
      end
    end

    describe "user_id" do
      it "returns no articles if the user id does not exist" do
        expect(described_class.call(user_id: 9999)).to be_empty
      end

      it "filters articles belonging to the given user id", :aggregate_failures do
        article_user1 = create(:article)
        article_user2 = create(:article, user: create(:user))

        expect(described_class.call(user_id: article_user1.user_id).ids).to include(article_user1.id)
        expect(described_class.call(user_id: article_user1.user_id).ids).not_to include(article_user2.id)
      end
    end

    describe "organization_id" do
      it "returns no articles if the organization id does not exist" do
        expect(described_class.call(organization_id: 9999)).to be_empty
      end

      it "filters articles belonging to the given organization id", :aggregate_failures do
        org1 = create(:organization)
        org2 = create(:organization)
        article_org1 = create(:article, organization: org1)
        article_org2 = create(:article, organization: org2)
        article_no_org = create(:article)

        expect(described_class.call(organization_id: org1.id).ids).to include(article_org1.id)
        expect(described_class.call(organization_id: org1.id).ids).not_to include(article_org2.id)
        expect(described_class.call(organization_id: org1.id).ids).not_to include(article_no_org.id)
      end
    end

    describe "score and spam author filtering" do
      it "returns negative-score posts for non-spam users and excludes spam-role authors", :aggregate_failures do
        author = create(:user)
        trusted_author = create(:user, :trusted)
        suspended_author = create(:user, :suspended)
        spam_author = create(:user, :spam)
        trusted_spam_author = create(:user, :trusted, :spam)

        very_low_post = create(:article, user: author, score: -295)
        slightly_low_post = create(:article, user: author, score: -1)
        normal_post = create(:article, user: author, score: 5)
        trusted_low_post = create(:article, user: trusted_author, score: -50)
        suspended_low_post = create(:article, user: suspended_author, score: -50)
        create(:article, user: spam_author, score: -500)
        create(:article, user: spam_author, score: 10)
        create(:article, user: trusted_spam_author, score: 10)

        expect(described_class.call(user_id: author.id).ids).to contain_exactly(
          very_low_post.id, slightly_low_post.id, normal_post.id
        )
        expect(described_class.call(user_id: trusted_author.id).ids).to eq([trusted_low_post.id])
        expect(described_class.call(user_id: suspended_author.id).ids).to eq([suspended_low_post.id])
        expect(described_class.call(user_id: spam_author.id).ids).to be_empty
        expect(described_class.call(user_id: trusted_spam_author.id).ids).to be_empty
      end

      it "returns negative-score org posts from non-spam members and excludes spam-role members",
         :aggregate_failures do
        org = create(:organization)
        member = create(:user)
        spam_member = create(:user, :spam)

        member_negative_post = create(:article, user: member, organization: org, score: -295)
        member_positive_post = create(:article, user: member, organization: org, score: 5)
        create(:article, user: spam_member, organization: org, score: -500)
        create(:article, user: spam_member, organization: org, score: 10)

        expect(described_class.call(organization_id: org.id).ids).to contain_exactly(
          member_negative_post.id, member_positive_post.id
        )
      end

      it "keeps score >= 0 on unscoped feeds, tag feeds, blank profile params, and tagged profile queries",
         :aggregate_failures do
        org = create(:organization)
        author = create(:user)
        positive_post = create(:article, user: author, organization: org, score: 0, tag_list: "ruby")
        negative_post = create(:article, user: author, organization: org, score: -1, tag_list: "ruby")

        expect(described_class.call.ids).to contain_exactly(positive_post.id)
        expect(described_class.call(tags: [:ruby]).ids).to contain_exactly(positive_post.id)
        expect(described_class.call(user_id: author.id, tags: [:ruby]).ids).to contain_exactly(positive_post.id)
        expect(described_class.call(user_id: author.id, tagged: true).ids).to contain_exactly(positive_post.id)
        expect(described_class.call(organization_id: org.id, tags: [:ruby]).ids).to contain_exactly(positive_post.id)
        expect(described_class.call(organization_id: org.id, tagged: true).ids).to contain_exactly(positive_post.id)
        expect(described_class.call(user_id: "   ").ids).to contain_exactly(positive_post.id)
        expect(described_class.call(organization_id: "").ids).to contain_exactly(positive_post.id)
        expect(described_class.call.ids).not_to include(negative_post.id)
      end

      it "uses a NOT EXISTS anti-join with role_id expression guard when profile-scoped", :aggregate_failures do
        user_sql = described_class.call(user_id: default_author.id).to_sql
        org_sql = described_class.call(organization_id: 1).to_sql
        unscoped_sql = described_class.call.to_sql
        tagged_user_sql = described_class.call(user_id: default_author.id, tags: [:ruby]).to_sql
        tagged_flag_sql = described_class.call(user_id: default_author.id, tagged: true).to_sql

        [user_sql, org_sql].each do |sql|
          expect(sql).to include("NOT EXISTS")
          expect(sql).to include("INNER JOIN roles ON roles.id = (users_roles.role_id + 0)")
          expect(sql).not_to include("score >= 0")
          expect(sql).not_to include("LEFT JOIN")
          expect(sql).not_to include("DISTINCT")
          expect(sql.scan("NOT EXISTS").size).to eq(1)
        end

        [unscoped_sql, tagged_user_sql, tagged_flag_sql].each do |sql|
          expect(sql).to include("score >= 0")
          expect(sql).not_to include("NOT EXISTS")
        end

        expect(tagged_flag_sql).not_to include("cached_tag_list ~")
      end
    end

    describe "tags" do
      it "filters by exact tag matches without returning partial matches", :aggregate_failures do
        beginners_article = create(:article, tag_list: "beginners")
        ruby_article = create(:article, tag_list: "ruby")
        create(:article, tag_list: "javascript")

        expect(described_class.call(tags: [:python])).to be_empty
        expect(described_class.call(tags: [:beginners]).ids).to eq([beginners_article.id])
        expect(described_class.call(tags: %i[beginners python]).ids).to eq([beginners_article.id])
        expect(described_class.call(tags: %i[beginners ruby]).ids).to contain_exactly(
          beginners_article.id, ruby_article.id
        )
        expect(described_class.call(tags: %i[java]).ids).to be_empty
        expect(described_class.call(tags: %i[asc]).ids).to be_empty
        expect(described_class.call(tags: %i[script]).ids).to be_empty
      end
    end

    describe "hidden_tags" do
      it "excludes articles matching hidden_tags and ignores blank values", :aggregate_failures do
        article1 = create(:article, tag_list: "twice, first")
        article2 = create(:article, tag_list: "second, twice")
        article3 = create(:article)

        expect(described_class.call(hidden_tags: ["twice"])).to contain_exactly(article3)

        first_hidden = described_class.call(hidden_tags: ["first"])
        expect(first_hidden).not_to include(article1)
        expect(first_hidden).to include(article2)

        second_hidden = described_class.call(hidden_tags: ["second"])
        expect(second_hidden).to include(article1)
        expect(second_hidden).not_to include(article2)

        expect(described_class.call(hidden_tags: [])).to contain_exactly(article1, article2, article3)
        expect(described_class.call(hidden_tags: nil)).to contain_exactly(article1, article2, article3)
        expect(described_class.call(hidden_tags: "")).to contain_exactly(article1, article2, article3)
      end
    end

    describe "pagination" do
      it "paginates by default" do
        stub_const("Homepage::ArticlesQuery::DEFAULT_PER_PAGE", 1)

        create_list(:article, 2)

        expect(described_class.call.size).to eq(1)
      end

      it "supports pagination params" do
        create_list(:article, 2)

        expect(described_class.call(page: 1, per_page: 1).size).to eq(1)
      end

      it "returns an empty relation when page exceeds MAX_PAGE" do
        create(:article)

        expect(described_class.call(page: Homepage::ArticlesQuery::MAX_PAGE)).to be_empty
      end

      it "returns an empty relation when offset exceeds MAX_OFFSET" do
        create(:article)

        expect(described_class.call(page: 101, per_page: 100)).to be_empty
      end
    end

    describe "sorting" do
      it "sorts by hotness_score", :aggregate_failures do
        article1, article2 = create_list(:article, 2)

        article1.update_columns(hotness_score: 1)
        article2.update_columns(hotness_score: 2)

        result = described_class.call(sort_by: :hotness_score, sort_direction: :desc).ids
        expect(result).to eq([article2.id, article1.id])

        result = described_class.call(sort_by: :hotness_score, sort_direction: :asc).ids
        expect(result).to eq([article1.id, article2.id])
      end

      it "sorts by public_reactions_count", :aggregate_failures do
        article1, article2 = create_list(:article, 2)

        article1.update_columns(public_reactions_count: 1)
        article2.update_columns(public_reactions_count: 2)

        result = described_class.call(sort_by: :public_reactions_count, sort_direction: :desc).ids
        expect(result).to eq([article2.id, article1.id])

        result = described_class.call(sort_by: :public_reactions_count, sort_direction: :asc).ids
        expect(result).to eq([article1.id, article2.id])
      end

      it "sorts by published_at", :aggregate_failures do
        article1, article2 = create_list(:article, 2)

        article1.update_columns(published_at: 2.weeks.ago)
        article2.update_columns(published_at: 1.week.ago)

        result = described_class.call(sort_by: :published_at, sort_direction: :desc).ids
        expect(result).to eq([article2.id, article1.id])

        result = described_class.call(sort_by: :published_at, sort_direction: :asc).ids
        expect(result).to eq([article1.id, article2.id])
      end

      it "sorts by score for unscoped and tag feeds", :aggregate_failures do
        article1 = create(:article, tag_list: "ruby")
        article2 = create(:article, tag_list: "ruby")

        article1.update_columns(score: 1, public_reactions_count: 50)
        article2.update_columns(score: 20, public_reactions_count: 5)

        result = described_class.call(sort_by: :score, sort_direction: :desc).ids
        expect(result).to eq([article2.id, article1.id])

        result = described_class.call(sort_by: :score, sort_direction: :asc).ids
        expect(result).to eq([article1.id, article2.id])

        result = described_class.call(tags: [:ruby], sort_by: :score, sort_direction: :desc).ids
        expect(result).to eq([article2.id, article1.id])

        result = described_class.call(user_id: "   ", organization_id: "", sort_by: :score, sort_direction: :desc).ids
        expect(result).to eq([article2.id, article1.id])
      end

      it "does not sort by score for profile or organization feeds", :aggregate_failures do
        author = create(:user)
        org = create(:organization)

        [
          { user_id: author.id, sort_by: :score, sort_direction: :desc },
          { user_id: author.id, sort_by: :score, sort_direction: :asc },
          { organization_id: org.id, sort_by: :score, sort_direction: :desc },
          { organization_id: org.id, sort_by: :score, sort_direction: :asc },
          { user_id: author.id, tags: [:ruby], sort_by: :score, sort_direction: :desc },
          { organization_id: org.id, tags: [:ruby], sort_by: :score, sort_direction: :desc },
        ].each do |query_params|
          relation = described_class.call(**query_params)
          expect(relation.order_values).to be_empty
          expect(relation.to_sql).not_to include("ORDER BY")
        end
      end

      it "breaks ties between equally ranked articles by id", :aggregate_failures do
        published_at = 1.day.ago
        articles = create_list(:article, 3)
        articles.each do |article|
          article.update_columns(published_at: published_at, public_reactions_count: 5, hotness_score: 100, score: 10)
        end

        %i[published_at public_reactions_count hotness_score score].each do |sort_by|
          result = described_class.call(sort_by: sort_by, sort_direction: :desc).ids
          expect(result).to eq(articles.map(&:id).sort.reverse)

          result = described_class.call(sort_by: sort_by, sort_direction: :asc).ids
          expect(result).to eq(articles.map(&:id).sort)
        end
      end

      it "returns every article exactly once across pages when sort values are tied" do
        published_at = 1.day.ago
        articles = create_list(:article, 5)
        articles.each { |article| article.update_columns(published_at: published_at) }

        paged_ids = (0..2).flat_map do |page|
          described_class.call(sort_by: :published_at, sort_direction: :desc, page: page, per_page: 2).ids
        end

        expect(paged_ids).to eq(articles.map(&:id).sort.reverse)
      end

      it "does not sort by unknown parameters" do
        allow(Article).to receive(:order)

        article1, article2 = create_list(:article, 2)

        article1.update_columns(comments_count: 1)
        article2.update_columns(comments_count: 2)

        described_class.call(sort_by: :comments_count, sort_direction: :desc)

        expect(Article).not_to have_received(:order)
      end
    end
  end
end
