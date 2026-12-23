require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Search::ReadingList, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:article_1, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:article_2, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let(:article_not_in_reading_list) { article_2 }
  let(:unpublished_article) { create(:article, user: author, with_tags: false, with_main_image: false) }

  def extract_from_results(result, attribute)
    result[:items].pluck(:reactable).pluck(attribute)
  end

  def count_of_published_readling_items_for(user:)
    Article.published.where(id: user.reactions.readinglist.map(&:reactable_id)).count
  end

  describe "::search_documents" do
    it "returns an empty result without a user" do
      expect(described_class.search_documents(nil)).to be_empty
    end

    it "returns only the user's published reading list articles and their total count", :aggregate_failures do
      create(:reaction, user: user, reactable: article, category: :readinglist, status: :valid)
      create(:reaction, user: user, reactable: article_1, category: :readinglist, status: :valid)
      create(:reaction, user: user, reactable: unpublished_article, category: :readinglist, status: :valid)
      unpublished_article.update_columns(published: false)

      result = described_class.search_documents(user)
      expect(extract_from_results(result, :path)).to include(article.path, article_1.path)
      expect(extract_from_results(result, :path)).not_to include(article_not_in_reading_list.path)
      expect(extract_from_results(result, :path)).not_to include(unpublished_article.path)
      expect(result[:total]).to eq(count_of_published_readling_items_for(user: user))

      create(
        :reaction,
        reactable: article_not_in_reading_list,
        category: :readinglist,
        user: article_not_in_reading_list.user,
      )

      result = described_class.search_documents(user)
      expect(extract_from_results(result, :path)).not_to include(article_not_in_reading_list.path)
    end

    context "when describing the result format" do
      let(:result) { described_class.search_documents(user) }

      before do
        article.update_columns(cached_tag_list: "javascript, html, discuss")
        create(:reaction, user: user, reactable: article, category: :readinglist, status: :valid)
      end

      it "returns the correct attributes for the result, item, reactable, and user", :aggregate_failures do
        expect(result.keys).to match_array(%i[items total])
        expect(result[:total]).to be_present
        expect(result[:items]).to be_present

        item = result[:items].first

        expect(item.keys).to match_array(%i[id user_id reactable])

        # The user's reading includes published and unpublished
        # articles.  We want to make sure that what we found in the
        # search is on the user's reading list.
        expect(user.reactions.readinglist.map(&:id)).to include(item[:id])
        expect(item[:user_id]).to eq(user.id)

        reactable = item[:reactable]

        expect(reactable.keys).to match_array(
          %i[
            path readable_publish_date_string reading_time
            tag_list tags title user
          ],
        )
        expect(reactable[:path]).to eq(article.path)
        expect(reactable[:readable_publish_date_string]).to eq(article.readable_publish_date)
        expect(reactable[:reading_time]).to eq(article.reading_time)
        tags = article.cached_tag_list.to_s.split(", ")
        expect(reactable[:tag_list]).to eq(tags)
        expect(reactable[:tags]).to eq(tags.map { |tag| { name: tag } })
        expect(reactable[:title]).to eq(article.title)

        reactable_user = reactable[:user]
        expect(reactable_user.keys).to eq(%i[name profile_image_90 username])
        expect(reactable_user[:name]).to eq(article.user.name)
        expect(reactable_user[:profile_image_90]).to eq(article.user.profile_image_90)
        expect(reactable_user[:username]).to eq(article.user.username)
      end
    end

    context "when filtering by statuses" do
      it "returns valid and confirmed items by default and selects archived items upon request",
         :aggregate_failures do
        item = create(:reaction, user: user, reactable: article, category: :readinglist, status: :valid)
        expect(described_class.search_documents(user)[:items].first[:id]).to eq(item.id)

        item.update_columns(status: :confirmed)
        expect(described_class.search_documents(user)[:items].first[:id]).to eq(item.id)

        archived_item = create(:reaction, user: user, reactable: article_1, category: :readinglist, status: :archived)

        # rubocop:disable Rails/PluckId
        ids = described_class.search_documents(user, statuses: :archived)[:items].pluck(:id)
        # rubocop:enable Rails/PluckId

        expect(ids).to include(archived_item.id)
        expect(ids).not_to include(item.id)
      end
    end

    context "when filtering by tags and statuses" do
      it "filters by exact tags, multiple tags, partial tags, and status combinations", :aggregate_failures do
        article_1.update_columns(cached_tag_list: "beginners, ruby, javascript")
        article_2.update_columns(cached_tag_list: "beginners")
        valid_item = create(:reaction, reactable: article_1, user: user, category: :readinglist, status: :valid)
        archived_item = create(:reaction, reactable: article_2, user: user, category: :readinglist, status: :valid)

        result = described_class.search_documents(user, tags: [:foobar])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, tags: [:ruby])
        expect(extract_from_results(result, :path)).to contain_exactly(article_1.path)

        result = described_class.search_documents(user, tags: %i[beginners ruby])
        expect(extract_from_results(result, :path)).to include(article_1.path)
        expect(extract_from_results(result, :path)).not_to include(article_2.path)

        result = described_class.search_documents(user, tags: [:java])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, tags: [:asc])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, tags: [:script])
        expect(extract_from_results(result, :path)).to be_empty

        archived_item.update_columns(status: :archived)
        result = described_class.search_documents(user, statuses: %i[valid], tags: %i[beginners])

        # rubocop:disable Rails/PluckId
        item_ids = result[:items].pluck(:id)
        # rubocop:enable Rails/PluckId
        expect(item_ids).to include(valid_item.id)
        expect(item_ids).not_to include(archived_item.id)
      end
    end

    context "when searching for a term" do
      it "matches across article, organization, and author fields and combines with status and tag filters",
         :aggregate_failures do
        create(:reaction, user: user, reactable: article, category: :readinglist, status: :valid)
        article.update_columns(body_markdown: "Life of the party")

        result = described_class.search_documents(user, term: "part")
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "fiesta")
        expect(extract_from_results(result, :path)).to be_empty

        article.update_columns(body_markdown: "unrelated", title: "Life of the party")

        result = described_class.search_documents(user, term: "part")
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "fiesta")
        expect(extract_from_results(result, :path)).to be_empty

        article.update_columns(title: "unrelated", cached_tag_list: "javascript, beginners, ruby")

        result = described_class.search_documents(user, term: "beginner")
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "newbie")
        expect(extract_from_results(result, :path)).to be_empty

        article.organization = create(:organization, name: "ACME corp")
        article.save!

        result = described_class.search_documents(user, term: "ACME")
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "ECMA")
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, term: article.user_name.first(3))
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "notaname")
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, term: article.user_username.first(3))
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "notausername")
        expect(extract_from_results(result, :path)).to be_empty

        article.update_columns(body_markdown: "Life of the party")

        result = described_class.search_documents(user, term: "part", statuses: %i[valid])
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "part", statuses: %i[archived])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, term: "fiesta", statuses: %i[valid])
        expect(extract_from_results(result, :path)).to be_empty

        article.update_columns(body_markdown: "Life of the party", cached_tag_list: "javascript, beginners, ruby")

        result = described_class.search_documents(user, term: "part", tags: %i[javascript])
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "part", tags: %i[python])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, term: "fiesta", tags: %i[javascript])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, term: "part", statuses: %i[valid], tags: %i[javascript])
        expect(extract_from_results(result, :path)).to include(article.path)

        result = described_class.search_documents(user, term: "part", statuses: %i[archived], tags: %i[javascript])
        expect(extract_from_results(result, :path)).to be_empty

        result = described_class.search_documents(user, term: "part", statuses: %i[valid], tags: %i[python])
        expect(extract_from_results(result, :path)).to be_empty
      end
    end

    context "when paginating" do
      let(:articles) { [article, article_1, article_2] }

      let!(:reactions) do
        articles.map { |item| create(:reaction, category: :readinglist, reactable: item, user: user) }
      end

      it "returns paginated items, pre-pagination total count, and empty out-of-bounds results", :aggregate_failures do
        result = described_class.search_documents(user, page: 1, per_page: 1)
        expect(result[:total]).to eq(count_of_published_readling_items_for(user: user))
        expect(result[:items].length).to eq(1)

        result = described_class.search_documents(user, page: 2, per_page: 1)
        expect(result[:items].length).to eq(1)

        result = described_class.search_documents(user, page: 99)
        expect(result[:items]).to be_empty
      end

      it "orders pages by save time and reaction ID even when using a merge join" do
        saved_at = 1.day.ago
        reactions.first.update_columns(created_at: saved_at + 1.hour)
        reactions.second.update_columns(created_at: saved_at)
        reactions.third.update_columns(created_at: saved_at)

        Article.connection.execute("SET LOCAL enable_nestloop = off")
        Article.connection.execute("SET LOCAL enable_hashjoin = off")

        item_ids = Array.new(3) do |page|
          described_class.search_documents(user, page: page, per_page: 1)[:items].first[:id]
        end

        expect(item_ids).to eq(reactions.values_at(0, 2, 1).map(&:id))
      end

      it "continues to order text search results by relevance" do
        article.update_columns(title: "Quartzneedle", body_markdown: "First article")
        article_1.update_columns(title: "Second article", body_markdown: "Quartzneedle")
        reactions.first.update_columns(created_at: 2.days.ago)
        reactions.second.update_columns(created_at: 1.day.ago)

        result = described_class.search_documents(user, term: "quartzneedle")

        expect(extract_from_results(result, :path)).to eq([article.path, article_1.path])
      end
    end

    context "when filtering by subforem" do
      let(:subforem_a) { create(:subforem, discoverable: true) }
      let(:subforem_b) { create(:subforem, discoverable: true) }
      let(:root_subforem) { create(:subforem, root: true) }
      let(:article_in_subforem_a) do
        create(:article, user: author, subforem_id: subforem_a.id, with_tags: false, with_main_image: false)
      end
      let(:article_in_subforem_b) do
        create(:article, user: author, subforem_id: subforem_b.id, with_tags: false, with_main_image: false)
      end
      let(:article_with_no_subforem) do
        create(:article, user: author, subforem_id: nil, with_tags: false, with_main_image: false)
      end

      before do
        # Add all articles to the user's reading list
        create(:reaction, user: user, reactable: article_in_subforem_a, category: :readinglist, status: :valid)
        create(:reaction, user: user, reactable: article_in_subforem_b, category: :readinglist, status: :valid)
        create(:reaction, user: user, reactable: article_with_no_subforem, category: :readinglist, status: :valid)
      end

      after do
        RequestStore.store[:subforem_id] = nil
        RequestStore.store[:root_subforem_id] = nil
      end

      it "filters by subforem_id, returns all for root or nil, and combines with tags, term, and status filters",
         :aggregate_failures do
        result = described_class.search_documents(user, subforem_id: subforem_a.id)
        paths = extract_from_results(result, :path)

        expect(result[:total]).to eq(1)
        expect(paths).to include(article_in_subforem_a.path)
        expect(paths).not_to include(article_in_subforem_b.path)
        expect(paths).not_to include(article_with_no_subforem.path)

        all_result = described_class.search_documents(user, subforem_id: nil)
        expect(extract_from_results(all_result, :path)).to include(
          article_in_subforem_a.path, article_in_subforem_b.path, article_with_no_subforem.path
        )

        RequestStore.store[:root_subforem_id] = root_subforem.id

        result = described_class.search_documents(user, subforem_id: root_subforem.id)
        paths = extract_from_results(result, :path)

        expect(paths).to include(article_in_subforem_a.path)
        expect(paths).to include(article_in_subforem_b.path)
        expect(paths).to include(article_with_no_subforem.path)
        RequestStore.store[:root_subforem_id] = nil

        article_in_subforem_a.update_columns(cached_tag_list: "ruby")
        article_in_subforem_b.update_columns(cached_tag_list: "javascript")

        result = described_class.search_documents(user, subforem_id: subforem_a.id, tags: [:ruby])
        paths = extract_from_results(result, :path)

        expect(paths).to include(article_in_subforem_a.path)
        expect(paths).not_to include(article_in_subforem_b.path)

        article_in_subforem_a.update_columns(title: "Ruby on Rails Guide")
        article_in_subforem_b.update_columns(title: "JavaScript Tips")

        result = described_class.search_documents(user, subforem_id: subforem_a.id, term: "Rails")
        paths = extract_from_results(result, :path)

        expect(paths).to include(article_in_subforem_a.path)
        expect(paths).not_to include(article_in_subforem_b.path)

        valid_reaction = user.reactions.readinglist.find_by(reactable: article_in_subforem_a)
        valid_reaction.update_columns(status: :valid)

        archived_reaction = user.reactions.readinglist.find_by(reactable: article_in_subforem_b)
        archived_reaction.update_columns(status: :archived)

        result = described_class.search_documents(user, subforem_id: subforem_a.id, statuses: [:valid])
        paths = extract_from_results(result, :path)

        expect(paths).to include(article_in_subforem_a.path)
        expect(paths).not_to include(article_in_subforem_b.path)
      end
    end
  end
end
