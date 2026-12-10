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
    MARKDOWN
  end

  before do
    video_article.update_columns(video: "https://www.youtube.com/embed/psJDRBy0cMk")
  end

  it "shows the player in a 16:9 box that the iframe fills", :aggregate_failures do
    visit host_article.path
    expect(page).to have_css(".crayons-card .crayons-article__cover__image__feed iframe")

    box = page.evaluate_script(<<~JS)
      (() => {
        const wrapper = document.querySelector('.crayons-card .crayons-article__cover__image__feed');
        const outer = wrapper.getBoundingClientRect();
        const inner = wrapper.querySelector('iframe').getBoundingClientRect();

        return {
          wrapperWidth: outer.width,
          wrapperHeight: outer.height,
          iframeWidth: inner.width,
          iframeHeight: inner.height
        };
      })()
    JS

    expect(box["wrapperWidth"] / box["wrapperHeight"]).to be_within(0.02).of(16.0 / 9)
    expect(box["iframeWidth"]).to be_within(1).of(box["wrapperWidth"])
    expect(box["iframeHeight"]).to be_within(1).of(box["wrapperHeight"])
  end
end
