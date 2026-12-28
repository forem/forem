require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Unpublish, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:published_article, user: author, tag_list: "") }
  let(:frontmatter) { "---\ntitle: Hellohnnnn#{rand(1000)}\npublished: true\ntags: hiring\n---\n\nHello" }
  let(:frontmatter_article) { create(:article, body_markdown: frontmatter) }

  def create(name, *traits, **options)
    if name == :article
      options[:user] = author unless options.key?(:user) || options.key?(:user_id)
      options[:with_main_image] = false unless options.key?(:with_main_image)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
    end
    super
  end

  it "unpublishes article without frontmatter" do
    expect(article.has_frontmatter?).to be(false)
    expect do
      described_class.call(user, article)
    end.to change(article, :published?).from(true).to(false)
  end

  it "unpublishes article with frontmatter" do
    expect(frontmatter_article.has_frontmatter?).to be(true)
    expect do
      described_class.call(user, frontmatter_article)
    end.to change(frontmatter_article, :published?).from(true).to(false)
  end

  [
    "published: \"true\"",
    "published: 'true'",
    "published: True",
    "published: true # going live",
    "\"published\": true",
  ].each do |published_line|
    it "unpublishes article with frontmatter that says #{published_line}" do
      article = create(:article, body_markdown: frontmatter.sub("published: true", published_line))
      expect(article).to be_published

      described_class.call(user, article)

      expect(article.reload).not_to be_published
      expect(article.body_markdown).to include("\npublished: false\n")
    end
  end

  it "unpublishes article with indented frontmatter keys while preserving indentation" do
    indented_frontmatter = "---\n  title: Indented post\n  published: true\n  tags: ruby\n---\n\nHello"
    article = create(:article, body_markdown: indented_frontmatter)
    expect(article).to be_published

    described_class.call(user, article)

    expect(article.reload).not_to be_published
    expect(article.body_markdown).to include("\n  published: false\n")
  end

  it "unpublishes article with frontmatter that has no published key" do
    article = create(:article, body_markdown: frontmatter.sub("published: true\n", ""))
    article.update_column(:published, true)

    described_class.call(user, described_class_fresh(article))

    expect(article.reload).not_to be_published
  end

  it "only rewrites the published key inside the frontmatter" do
    article = create(:article, body_markdown: "#{frontmatter}\n\npublished: true\n\nmore text")

    described_class.call(user, article)

    expect(article.reload.body_markdown).to end_with("published: true\n\nmore text")
  end

  def described_class_fresh(article)
    Article.find(article.id)
  end
end
