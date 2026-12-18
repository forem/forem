require "rails_helper"

RSpec.describe ForemSsrHelper do
  let(:article) { create(:article, with_tags: false, with_main_image: false) }
  let(:headings) { "<h2>Steps</h2><h3><em>Steps</em></h3>" }
  let(:ignored) do
    <<~HTML
      <blockquote><h2>Quote</h2></blockquote><aside><h2>Embed</h2></aside>
      <h3 hidden>Hidden</h3><h4 aria-hidden="true">Decoration</h4><h5> &nbsp;&#xfeff;</h5>
    HTML
  end

  describe "#render_native_article_show", type: :helper do
    before do
      helper.extend(ArticlesHelper, CommentsHelper)
      helper.define_singleton_method(:user_signed_in?) { false }
      helper.define_singleton_method(:internal_navigation?) { false }
      helper.assign(user: article.user, article: article.decorate, comment: Comment.new, comments_order: "top")
    end

    def render_article(body = headings, notices: [])
      article.processed_html = body
      helper.render_native_article_show(
        body_notices: notices, discussion_notices: [], comment_trees_html: "", sticky_nav_articles_html: "",
        bottom_content_mode: 0, bottom_content_html: "", moderation_modals_html: "", hide_comments_modal_html: ""
      )
    end

    it "omits both the disclosure and pack by default when the article_outline feature flag is not present",
       :aggregate_failures do
      allow(helper).to receive(:ssr_article_heading_count).and_call_original
      expect(FeatureFlag.exist?(:article_outline)).to be(false)
      expect(render_article).not_to match(/article-outline|articleOutline/)
      expect(helper).not_to have_received(:ssr_article_heading_count)
    end

    context "when the article_outline feature flag is enabled" do
      before { FeatureFlag.enable(:article_outline) }

      after { FeatureFlag.remove(:article_outline) }

      it "counts headings once and localizes the collapsed outline after notices", :aggregate_failures do
        notices = create_list(:article_notice, 2, article: article)
        allow(helper).to receive(:ssr_article_heading_count).and_call_original
        { en: "In this article", fr: "Dans cet article", pt: "Neste artigo" }.each do |locale, label|
          html = I18n.with_locale(locale) { render_article(headings + ignored, notices: notices) }
          expect(html).to be_html_safe
          doc = Nokogiri::HTML.fragment(html)
          expect(doc.css("script[defer][src*='articleOutline']").size).to eq(1)
          nav = doc.at_css("aside.article-notice + aside.article-notice + nav[data-article-outline]")
          expect(nav["id"]).to be_nil
          expect(nav["aria-label"]).to eq(label)
          expect(nav.at_css("details:not([open]) > summary").text).to eq("#{label} (2)")
          expect(nav.next_element["id"]).to eq("article-body")
        end
        expect(helper).to have_received(:ssr_article_heading_count).once
      end

      it "omits both the disclosure and pack for drafts, scheduled articles and status posts" do
        [{ published: false }, { published: true, published_at: 1.day.from_now },
         { type_of: :status, published_at: 1.day.ago }].each do |attributes|
          article.assign_attributes(attributes)
          expect(render_article).not_to match(/article-outline|articleOutline/)
        end
      end

      it "requires two readable headings even after an edit", :aggregate_failures do
        expect(render_article).to include("article-outline")
        expect(render_article("<h2>Only</h2>")).not_to match(/article-outline|articleOutline/)
        expect(render_article("<h2>Only</h2>#{ignored}")).not_to match(/article-outline|articleOutline/)
      end

      it "keeps the article readable if the HTML parser hits a limit", :aggregate_failures do
        body = "#{headings}<p>Text</p>"
        allow(Nokogiri::HTML5).to receive(:fragment).and_call_original
        allow(Nokogiri::HTML5).to receive(:fragment).with(body).and_raise(ArgumentError)
        html = render_article(body)
        expect(html).to include(body)
        expect(html).not_to match(/article-outline|articleOutline/)
      end
    end
  end

  describe "keyboard navigation", :js, type: :system do
    before { FeatureFlag.enable(:article_outline) }

    after { FeatureFlag.remove(:article_outline) }

    it "preserves an early open, shows focus rings and jumps to the selected duplicate", :aggregate_failures do
      article.update_column(:processed_html, headings + ignored)
      # Open the server-rendered disclosure before deferred scripts execute.
      page.driver.browser.page.command("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
        document.addEventListener("readystatechange", () => {
          const summary = document.querySelector("[data-article-outline] summary");
          summary?.focus();
          summary?.click();
        }, { once: true });
      JS
      visit article.path
      buttons = all("[data-article-outline] button", count: 2)
      # InstantClick can run the pack again on an already hydrated disclosure.
      page.driver.browser.page.add_script_tag(url: find("script[src*='articleOutline']", visible: :all)[:src])
      expect(page).to have_css("[data-article-outline] details[open] summary:focus")
      expect(buttons.map { |button| button.text.split.join(" ") }).to eq(["1. Steps", "2. Steps"])
      expect(find("[data-article-outline] ol").style("padding")).to eq("padding" => "8px")
      keyboard = page.driver.browser.keyboard
      keyboard.type(:tab)
      expect(page).to have_css("[data-article-outline] li:first-child button:focus")
      keyboard.type(:escape)
      expect(page).to have_css("[data-article-outline] details:not([open]) > summary:focus")
      keyboard.type(:enter, :tab, :tab, :enter)
      expect(page).to have_css("#article-body > h3:focus", text: "Steps")
      expect(page).to have_no_css("[data-article-outline] details[open]")
    end

    it "keeps #article-outline fragment links targeting the section heading while hydrating", :aggregate_failures do
      body = <<~HTML
        <h2 id="article-outline"><a name="article-outline" href="#article-outline"></a>Article Outline</h2>
        <h3>Details</h3>
      HTML
      article.update_column(:processed_html, body)

      visit "#{article.path}#article-outline"
      find("[data-article-outline] summary").click
      buttons = all("[data-article-outline] button", count: 2)
      expect(buttons.map { |button| button.text.split.join(" ") }).to eq(["1. Article Outline", "2. Details"])
      expect(page).to have_no_css("nav#article-outline")
      expect(evaluate_script('Boolean(document.getElementById("article-outline")?.closest("#article-body"))'))
        .to be(true)
      expect(evaluate_script('Boolean(document.getElementsByName("article-outline")[0]?.closest("#article-body"))'))
        .to be(true)
    end
  end
end
