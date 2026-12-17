require "rails_helper"

RSpec.describe "Home feed comment preview overflow", :js do
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:viewer) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: author, featured: true, score: 100, tags: "ruby") }

  before do
    article.update_columns(score: 100, published_at: 1.day.ago)
    create(:comment,
           commentable: article,
           user: author,
           score: 30,
           created_at: 1.minute.ago,
           body_markdown: "im99%sureyouaretraumareacting," * 10)
    create(:comment,
           commentable: article,
           user: author,
           score: 25,
           created_at: 2.minutes.ago,
           body_markdown: "```\n#{'const_long_identifier_' * 10}\n```")
    sign_in viewer
  end

  after do
    page.current_window.resize_to(1200, 800)
  end

  it "wraps unbroken text inside the card and keeps long code lines horizontally scrollable", :aggregate_failures do
    page.current_window.resize_to(1440, 900)
    visit "/"
    expect(page).to have_css(".crayons-story__comments .crayons-comment", count: 2)

    [1440, 375].each do |width|
      page.current_window.resize_to(width, 900)

      metrics = page.evaluate_script(<<~JS)
        (() => {
          const card = document.querySelector('.crayons-story').getBoundingClientRect();
          const bodies = Array.from(document.querySelectorAll('.crayons-comment__body'));
          const textBody = bodies.find(el => !el.querySelector('pre'));
          const textInner = textBody.querySelector('.crayons-comment__inner');
          const codeBody = bodies.find(el => el.querySelector('pre'));
          const pre = codeBody.querySelector('pre');
          const preStyle = getComputedStyle(pre);

          return {
            viewport: document.documentElement.clientWidth,
            docScrollWidth: document.documentElement.scrollWidth,
            cardRight: card.right,
            bodyRights: bodies.map(el => el.getBoundingClientRect().right),
            textInnerScrollWidth: textInner.scrollWidth,
            textBodyClientWidth: textBody.clientWidth,
            preScrollWidth: pre.scrollWidth,
            preClientWidth: pre.clientWidth,
            preOverflowX: preStyle.overflowX,
            preWordBreak: preStyle.wordBreak
          };
        })()
      JS

      expect(metrics["viewport"]).to eq(width)
      expect(metrics["docScrollWidth"]).to be <= width
      expect(metrics["bodyRights"]).to all(be <= metrics["cardRight"] + 1)
      expect(metrics["textInnerScrollWidth"]).to be <= metrics["textBodyClientWidth"] + 1
      expect(metrics["preScrollWidth"]).to be > metrics["preClientWidth"]
      expect(metrics).to include("preOverflowX" => "auto", "preWordBreak" => "normal")
    end
  end
end
