require "rails_helper"

RSpec.describe "Video cover of a post linked inside a card", :js do
  let(:video_article) { create(:article) }
  let(:host_article) do
    create(:article, body_markdown: <<~MARKDOWN)
      ---
      title: Card embed host
      published: true
      ---

      {% card %}
      {% link #{video_article.path} %}
      {% endcard %}

      {% card %}
      {% embed #{URL.url(video_article.path)} %}
      {% endcard %}
    MARKDOWN
  end

  before do
    video_article.update_columns(video: "https://www.youtube.com/embed/psJDRBy0cMk")
  end

  def expect_video_cover(card)
    wrapper = card.find(".crayons-article__cover__image__feed")
    iframe = wrapper.find("iframe[src='#{video_article.video}']")
    cover, player = page.evaluate_script(<<~JS, wrapper, iframe)
      Array.from(arguments, element => element.getBoundingClientRect().toJSON())
    JS

    expect(cover["width"].fdiv(cover["height"])).to be_within(0.02).of(16.0 / 9)
    expect(player["width"]).to be_within(1).of(cover["width"])
    expect(player["height"]).to be_within(1).of(cover["height"])
  end

  it "keeps link and embed players filling their 16:9 covers at normal and short heights", :aggregate_failures do
    original_size = page.current_window.size
    visit host_article.path

    [800, 320].each do |height|
      page.current_window.resize_to(1200, height)
      expect(page.current_window.size).to eq([1200, height])

      link_card, embed_card = all("#article-body .crayons-card.c-embed", count: 2)
      aggregate_failures("link at 1200x#{height}") { expect_video_cover(link_card) }
      aggregate_failures("embed at 1200x#{height}") { expect_video_cover(embed_card) }
    end
  ensure
    page.current_window.resize_to(*original_size)
  end
end
