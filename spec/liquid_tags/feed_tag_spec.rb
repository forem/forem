require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe FeedTag, type: :liquid_tag do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization) { create(:organization) }
  let_it_be(:tag1) { Tag.find_or_create_by!(name: "javascript") }
  let_it_be(:tag2) { Tag.find_or_create_by!(name: "ruby") }
  let_it_be(:tag3) { Tag.find_or_create_by!(name: "python") }

  def create_feed_article(*traits, tag: nil, reactions: nil, **attrs)
    article = create(:article, *traits, user: user, published: true, with_tags: false, with_main_image: false, **attrs)
    updates = { cached_tag_list: tag, public_reactions_count: reactions }.compact
    article.update_columns(updates) if updates.any?
    article
  end

  def parse_tag(input)
    Liquid::Template.parse("{% feed #{input} %}", { user: user })
  end

  def rendered_article_count(rendered)
    rendered.scan("data-feed-content-id").size
  end

  before do
    Liquid::Template.register_tag("feed", described_class)
  end

  describe "tag source" do
    let_it_be(:js_article) { create_feed_article(tag: tag1.name) }
    let_it_be(:ruby_article) { create_feed_article(tag: tag2.name) }
    let_it_be(:other) { create_feed_article(tag: "unrelated") }

    it "renders posts from a single tag" do
      liquid = parse_tag("tag=#{tag1.name}")
      rendered = liquid.render
      expect(rendered).to include(js_article.title)
      expect(rendered).not_to include(other.title)
    end

    it "renders posts from multiple tags" do
      liquid = parse_tag("tags=#{tag1.name},#{tag2.name}")
      rendered = liquid.render
      expect(rendered).to include(js_article.title)
      expect(rendered).to include(ruby_article.title)
      expect(rendered).not_to include(other.title)
    end
  end

  describe "org source" do
    it "renders posts from an organization" do
      org_article = create_feed_article(organization: organization)
      other = create_feed_article

      liquid = parse_tag("org=#{organization.slug}")
      rendered = liquid.render
      expect(rendered).to include(org_article.title)
      expect(rendered).not_to include(other.title)
    end
  end

  describe "combined org + tags" do
    let_it_be(:js_article) { create_feed_article(organization: organization, tag: tag1.name) }
    let_it_be(:ruby_article) { create_feed_article(organization: organization, tag: tag2.name) }
    let_it_be(:untagged) { create_feed_article(organization: organization, tag: "other") }

    it "filters org posts by tag" do
      liquid = parse_tag("org=#{organization.slug} tag=#{tag1.name}")
      rendered = liquid.render
      expect(rendered).to include(js_article.title)
      expect(rendered).not_to include(untagged.title)
    end

    it "filters org posts by multiple tags" do
      liquid = parse_tag("org=#{organization.slug} tags=#{tag1.name},#{tag2.name}")
      rendered = liquid.render
      expect(rendered).to include(js_article.title)
      expect(rendered).to include(ruby_article.title)
      expect(rendered).not_to include(untagged.title)
    end
  end

  describe "filters" do
    let_it_be(:old) { create_feed_article(:past, past_published_at: 60.days.ago, tag: tag1.name, reactions: 1) }
    let_it_be(:recent) { create_feed_article(:past, past_published_at: 5.days.ago, tag: tag1.name, reactions: 2) }
    let_it_be(:mid) { create_feed_article(:past, past_published_at: 5.days.ago, tag: tag1.name, reactions: 5) }
    let_it_be(:high) { create_feed_article(:past, past_published_at: 5.days.ago, tag: tag1.name, reactions: 100) }

    it "applies limit" do
      liquid = parse_tag("tag=#{tag1.name} limit=3")
      rendered = liquid.render
      expect(rendered_article_count(rendered)).to eq(3)
    end

    it "sorts by reactions" do
      liquid = parse_tag("tag=#{tag1.name} sort=reactions")
      rendered = liquid.render
      expect(rendered.index(high.title)).to be < rendered.index(old.title)
    end

    it "filters by min_reactions" do
      liquid = parse_tag("tag=#{tag1.name} min_reactions=10")
      rendered = liquid.render
      expect(rendered).to include(high.title)
      expect(rendered_article_count(rendered)).to eq(1)
    end

    it "filters by since with relative duration" do
      liquid = parse_tag("tag=#{tag1.name} since=30d")
      rendered = liquid.render
      expect(rendered).to include(recent.title)
      expect(rendered).not_to include(old.title)
    end
  end

  describe "validation errors" do
    it "raises an error when no source is provided" do
      expect do
        parse_tag("limit=5")
      end.to raise_error(StandardError, /requires at least one source/)
    end

    it "raises an error for unknown org" do
      expect do
        parse_tag("org=nonexistent")
      end.to raise_error(StandardError, /not found/)
    end

    it "renders empty for a non-existent tag" do
      liquid = parse_tag("tag=nonexistent")
      rendered = liquid.render
      expect(rendered).to include("ltag-feed")
      expect(rendered_article_count(rendered)).to eq(0)
    end

    it "renders only matching articles when some tags do not exist" do
      article = create(:article, user: user, published: true, with_tags: false, with_main_image: false)
      article.update_columns(cached_tag_list: tag1.name)

      liquid = parse_tag("tags=#{tag1.name},nonexistent")
      rendered = liquid.render
      expect(rendered).to include(article.title)
    end

    it "raises an error for invalid option key" do
      expect do
        parse_tag("tag=#{tag1.name} foo=bar")
      end.to raise_error(StandardError, /Invalid option/)
    end

    it "raises an error for invalid limit" do
      expect do
        parse_tag("tag=#{tag1.name} limit=99")
      end.to raise_error(StandardError, /Limit must be between/)
    end

    it "raises an error for invalid sort" do
      expect do
        parse_tag("tag=#{tag1.name} sort=invalid")
      end.to raise_error(StandardError, /Sort must be one of/)
    end
  end
end
