require "rails_helper"

RSpec.describe OrgPostsTag, type: :liquid_tag do
  let(:organization) { create(:organization) }
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:liquid_tag_options) { { source: organization, user: nil } }

  def create_post(*traits, user: author, **attributes)
    create(
      :article, *traits, user: user, organization: organization, with_tags: false, with_main_image: false, **attributes
    )
  end

  def parse_tag(input, options = liquid_tag_options)
    Liquid::Template.parse("{% org_posts #{input} %}", options)
  end

  def rendered_titles(options = nil)
    input = [organization.slug, options].compact.join(" ")
    html = parse_tag(input).render
    Nokogiri::HTML.fragment(html).css("[data-feed-content-id]").map do |card|
      card.at_css(".crayons-story__title").text.strip
    end
  end

  before do
    Liquid::Template.register_tag("org_posts", described_class)
  end

  context "when given a valid organization slug" do
    it "renders published articles" do
      article = create(:article, organization: organization, published: true, title: "A reader's guide")
      expect(rendered_titles).to eq([article.title])
    end

    it "renders without error when no articles exist" do
      liquid = parse_tag(organization.slug)
      rendered = liquid.render
      expect(rendered).to include("ltag-org-posts")
    end
  end

  context "when given an invalid slug" do
    it "raises an error" do
      expect do
        parse_tag("nonexistent-org-slug")
      end.to raise_error(StandardError, /Invalid organization slug/)
    end
  end

  context "when used outside Organization context" do
    it "raises an InvalidParseContext error" do
      expect do
        parse_tag(organization.slug, { source: Article.new, user: nil })
      end.to raise_error(LiquidTags::Errors::InvalidParseContext)
    end
  end

  describe "limit option" do
    it "limits the rendered cards to five when requested and eight by default", :aggregate_failures do
      other_author = create(:user, :without_profile, profile_image: nil)
      5.times { create_post }
      4.times { create_post(user: other_author) }

      expect(rendered_titles("limit=5").size).to eq(5)
      expect(rendered_titles.size).to eq(8)
    end

    it "rejects out-of-range and non-integer limits", :aggregate_failures do
      message = /Limit must be between 1 and 30/
      expect { parse_tag("#{organization.slug} limit=31") }.to raise_error(StandardError, message)
      expect { parse_tag("#{organization.slug} limit=0") }.to raise_error(StandardError, message)
      expect { parse_tag("#{organization.slug} limit=abc") }.to raise_error(StandardError, message)
    end
  end

  describe "sort option" do
    it "sorts cards by the requested metric and defaults to newest first", :aggregate_failures do
      # Give each sort a distinct order so a mix-up between columns fails.
      popular = create_post
      popular.update_columns(public_reactions_count: 100, comments_count: 1, score: 10, published_at: 1.hour.ago)
      newest = create_post
      newest.update_columns(public_reactions_count: 1, comments_count: 5, score: 200, published_at: 1.minute.ago)
      discussed = create_post
      discussed.update_columns(public_reactions_count: 10, comments_count: 50, score: 1, published_at: 30.minutes.ago)

      expect(rendered_titles("sort=reactions")).to eq([popular.title, discussed.title, newest.title])
      expect(rendered_titles("sort=comments")).to eq([discussed.title, newest.title, popular.title])
      expect(rendered_titles("sort=score")).to eq([newest.title, popular.title, discussed.title])
      expect(rendered_titles("sort=recent")).to eq([newest.title, discussed.title, popular.title])
      expect(rendered_titles).to eq([newest.title, discussed.title, popular.title])
    end

    it "raises an error for invalid sort value" do
      expect do
        parse_tag("#{organization.slug} sort=invalid")
      end.to raise_error(StandardError, /Sort must be one of/)
    end
  end

  describe "minimum engagement options" do
    it "filters reactions and comments independently", :aggregate_failures do
      popular = create_post
      popular.update_columns(public_reactions_count: 10, comments_count: 1)
      discussed = create_post
      discussed.update_columns(public_reactions_count: 2, comments_count: 10)

      expect(rendered_titles("min_reactions=5")).to eq([popular.title])
      expect(rendered_titles("min_comments=3")).to eq([discussed.title])
    end
  end

  describe "since option" do
    it "filters posts older than relative duration" do
      old_article = create_post(:past, past_published_at: 60.days.ago)
      recent_article = create_post(:past, past_published_at: 10.days.ago)

      titles = rendered_titles("since=30d")
      expect(titles).to include(recent_article.title)
      expect(titles).not_to include(old_article.title)
    end

    it "filters posts before an absolute date" do
      old_article = create_post(:past, past_published_at: Date.new(2024, 6, 1))
      recent_article = create_post(:past, past_published_at: Date.new(2025, 6, 1))

      titles = rendered_titles("since=2025-01-01")
      expect(titles).to include(recent_article.title)
      expect(titles).not_to include(old_article.title)
    end

    it "raises an error for invalid since format" do
      expect do
        parse_tag("#{organization.slug} since=xyz")
      end.to raise_error(StandardError, /Since must be a relative duration/)
    end
  end

  describe "combined filters" do
    it "applies multiple filters together" do
      old_popular = create_post(:past, past_published_at: 120.days.ago)
      old_popular.update_columns(public_reactions_count: 20)

      recent_low = create_post(:past, past_published_at: 5.days.ago)
      recent_low.update_columns(public_reactions_count: 1)

      matching = create_post(:past, past_published_at: 5.days.ago)
      matching.update_columns(public_reactions_count: 15)

      titles = rendered_titles("limit=5 sort=reactions min_reactions=10 since=90d")
      expect(titles).to include(matching.title)
      expect(titles).not_to include(old_popular.title)
      expect(titles).not_to include(recent_low.title)
    end
  end

  describe "invalid options" do
    it "raises an error for unknown option key" do
      expect do
        parse_tag("#{organization.slug} foo=bar")
      end.to raise_error(StandardError, /Invalid option 'foo'/)
    end

    it "raises an error for malformed option" do
      expect do
        parse_tag("#{organization.slug} notanoption")
      end.to raise_error(StandardError, /Invalid option/)
    end
  end
end
