require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Suggest, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:candidate_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article_author) { create(:user, :without_profile, profile_image: nil) }

  def insert_articles(count, user:, tags: %w[javascript html discuss], score: 0, archived: false, subforem_id: nil)
    now = Time.current
    tag_array = Array(tags)
    cached_tag_list = tag_array.join(", ")
    has_tags_array = Article.column_names.include?("tags_array")
    rows = Array.new(count) do |i|
      slug = "suggest-#{SecureRandom.hex(4)}-#{i}"
      row = {
        user_id: user.id,
        title: "Suggested Post #{i}",
        slug: slug,
        path: "/#{user.username}/#{slug}",
        published: true,
        published_at: now,
        featured: true,
        score: score,
        archived: archived,
        subforem_id: subforem_id,
        cached_tag_list: cached_tag_list,
        created_at: now,
        updated_at: now
      }
      row[:tags_array] = tag_array if has_tags_array
      row
    end
    ids = Article.insert_all!(rows, returning: %i[id]).rows.flatten
    Article.where(id: ids).order(:id).to_a
  end

  it "returns proper number of articles with post with the same tags", :flaky do
    insert_articles(4, user: candidate_author, tags: ["discuss"], score: 10)
    article = insert_articles(1, user: article_author, tags: ["discuss"]).first
    expect(described_class.call(article).size).to eq(4)
  end

  it "returns proper number of articles with post with different tags", :flaky do
    insert_articles(2, user: candidate_author, tags: ["discuss"], score: 10)
    insert_articles(2, user: candidate_author, tags: ["javascript"], score: 10)
    article = insert_articles(1, user: article_author, tags: ["discuss"], score: 10).first
    expect(described_class.call(article).size).to eq(4)
  end

  it "returns proper number of articles with post without tags", :flaky do
    # Flaky because sometime it returns 3 instead of 4
    insert_articles(5, user: candidate_author, tags: [], score: 10)
    article = insert_articles(1, user: article_author, tags: []).first
    expect(described_class.call(article).size).to eq(4)
  end

  it "returns the number of articles requested", :flaky do
    insert_articles(2, user: candidate_author, score: 8)
    article = insert_articles(1, user: article_author, score: 8).first
    expect(described_class.call(article).size).to eq(2)
  end

  it "does not return archived articles" do
    insert_articles(1, user: candidate_author, tags: ["discuss"], score: 10, archived: true)
    insert_articles(1, user: candidate_author, tags: [], score: 10, archived: true)
    article = insert_articles(1, user: article_author, tags: ["discuss"]).first
    expect(described_class.call(article)).to be_empty
  end

  it "includes articles across subforems when Subforem.disabled_by_env? is true" do
    subforem_a = create(:subforem, domain: "a.example.com")
    subforem_b = create(:subforem, domain: "b.example.com")
    candidate = insert_articles(1, user: candidate_author, tags: ["discuss"], score: 10,
                                   subforem_id: subforem_b.id).first
    article = insert_articles(1, user: article_author, tags: ["discuss"], score: 10,
                                 subforem_id: subforem_a.id).first
    allow(Subforem).to receive(:disabled_by_env?).and_return(true)

    expect(described_class.call(article, max: 1).map(&:id)).to eq([candidate.id])
  end
end
