require "rails_helper"

RSpec.describe "Video cover of a post linked inside a card", :js do
  let(:video_article) { create(:article) }

  def create_host_article(embed_tag)
    create(:article, body_markdown: <<~MARKDOWN)
      ---
      title: Card embed host
      published: true
      ---

      {% card %}
      #{embed_tag}
      {% endcard %}
    MARKDOWN
  end

  before do
    video_article.update_columns(video: "https://www.youtube.com/embed/psJDRBy0cMk")
  end

  {
    "link" => ->(article) { "{% link #{article.path} %}" },
    "embed" => ->(article) { "{% embed #{URL.url(article.path)} %}" }
  }.each do |tag_name, build_tag|
    it "shows the player in a 16:9 box that the iframe fills with {% #{tag_name} %}", :aggregate_failures do
      host_article = create_host_article(build_tag.call(video_article))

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
end
