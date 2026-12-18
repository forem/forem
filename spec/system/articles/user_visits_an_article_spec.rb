require "rails_helper"

RSpec.describe "Views an article" do
  let(:user) { create(:user) }
  let(:article) { create(:article, user: user) }

  before do
    sign_in user
  end

  def create(name, *traits, **options)
    if name == :user
      options[:profile_image] = nil unless options.key?(:profile_image)
    elsif name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  it "stops a user from moderating an article" do
    # TODO: @maetromac this spec must run first to pass. Due to the usage of RequestStore, there's a false positive
    # with EdgeSafetyCheck. Reason is yet to be determined.
    expect { visit("/#{user.username}/#{article.slug}/mod") }.to raise_error(Pundit::NotAuthorizedError)
  end

  # TODO: @sre ideally the date assertions should have js:true enabled since we use
  # js helpers to ensure the datetime is locale. However, testing locale
  # datetimes has proven to be very flaky which is why the js is not included here.
  it "shows an article with its readable publish date and published timestamp", :aggregate_failures do
    visit article.path

    expect(page).to have_content(article.title)
    expect(page).to have_css("article time", text: article.readable_publish_date.gsub("  ", " "))
    expect(page).to have_css("article time[datetime='#{article.decorate.published_timestamp}']")
  end

  def author_action_bar_layout
    page.evaluate_script(<<~JS)
      (() => {
        const container = document.getElementById('article-show-container');
        const space = document.getElementById('action-space');
        const title = container.querySelector('h1');
        const author = container.querySelector('.crayons-article__header__author').getBoundingClientRect();
        const bar = space.getBoundingClientRect();
        const row = space.parentElement.getBoundingClientRect();
        const hydratedTitleTop = title.getBoundingClientRect().top;

        const links = Array.from(space.children);
        space.replaceChildren();
        const preHydrationTitleTop = title.getBoundingClientRect().top;
        space.replaceChildren(...links);

        return {
          viewportWidth: window.innerWidth,
          barWidth: bar.width, barRight: bar.right, barTop: bar.top, barBottom: bar.bottom,
          rowWidth: row.width, rowRight: row.right, authorTop: author.top,
          preHydrationTitleTop, hydratedTitleTop
        };
      })()
    JS
  end

  describe "article actions" do
    let(:scheduled_article) { create(:article, user: user, published: true, published_at: Date.tomorrow) }
    let(:unpublished_article) { create(:article, user: user, published: false) }
    let(:scheduled_article_path) { "#{scheduled_article.path}?preview=#{scheduled_article.password}" }
    let(:unpublished_article_path) { "#{unpublished_article.path}?preview=#{unpublished_article.password}" }

    def expect_preview_actions
      visit scheduled_article_path
      expect(page).to have_css("#article-show-container[data-published='true'][data-scheduled='true']")
      expect(find("a#author-click-to-edit").matches_style?(display: "inline-block")).to be true
      expect(page).to have_no_link("article-action-space-manage")

      visit unpublished_article_path
      expect(page).to have_css("#article-show-container[data-published='false']")
      expect(find("a#author-click-to-edit").matches_style?(display: "inline-block")).to be true
      expect(page).to have_no_link("article-action-space-manage")
    end

    def expect_mobile_action_bar(path, inline:)
      visit path
      expect(page).to have_css("#article-show-container.current-user-is-article-author")
      expect(find_by_id("action-space")).to have_link("Manage")

      layout = author_action_bar_layout
      expect(layout["viewportWidth"]).to eq(390)
      expect(layout["barRight"]).to be_within(2).of(layout["rowRight"])
      expect(layout["preHydrationTitleTop"]).to eq(layout["hydratedTitleTop"])

      if inline
        expect(layout["barWidth"]).to be < layout["rowWidth"]
        expect(layout["barTop"]).to be_within(2).of(layout["authorTop"])
      else
        expect(layout["barWidth"]).to be_within(2).of(layout["rowWidth"])
        expect(layout["authorTop"] - layout["barBottom"]).to be_within(1).of(16)
      end
    end

    it "shows edit on previews and adapts the published mobile bar to the author name, organization and admin role",
       :aggregate_failures, :js do
      original_size = page.current_window.size
      user.update!(name: "Nitish")

      # The previews also cache the signed-in viewer for the first paint of the published article.
      expect_preview_actions
      expect(page).to have_css("body[data-loaded='true'][data-user]")

      page.current_window.resize_to(390, 844)
      expect_mobile_action_bar(article.path, inline: true)

      user.update!(name: "Alexandria Montgomery-Richardson")
      expect_mobile_action_bar(article.path, inline: false)

      user.update!(name: "Nitish")
      organization = create(:organization, name: "Acme Open Source Foundation")
      create(:organization_membership, user: user, organization: organization)
      org_article = create(:article, user: user, organization: organization)
      expect_mobile_action_bar(org_article.path, inline: false)
      expect(find(".crayons-article__header__author")).to have_link(organization.name)

      # Finish the organization page's request before refreshing the viewer with the new role.
      expect(page).to have_css("body[data-loaded='true'][data-user]:not(.user-role--admin)")
      user.add_role(:admin)
      page.execute_script("browserStoreCache('remove'); fetchBaseData()")
      expect(page).to have_css("body.user-role--admin[data-user]")
      expect_mobile_action_bar(article.path, inline: true)
      expect(find_by_id("action-space")).to have_link("Admin")
    ensure
      page.current_window.resize_to(*original_size)
    end

    it "hides the edit link from logged-out and non-author users on scheduled and unpublished previews",
       :aggregate_failures do
      preview_paths = [scheduled_article_path, unpublished_article_path]

      sign_out user
      preview_paths.each do |path|
        visit path
        expect(page.body).not_to include("Click to edit")
      end

      sign_in create(:user, :without_profile)
      preview_paths.each do |path|
        visit path
        expect(page.body).to include('display: none;">Click to edit</a>')
      end
    end

    # Requests without the preview password (author redirect, 404 for logged-out
    # and non-authorized users) are covered in spec/requests/stories_show_spec.rb.
  end

  it "shows non-negative comments", :aggregate_failures do
    comments = Array.new(4) do |i|
      create(:comment, commentable: article, user: user, body_markdown: "Comment body #{i}")
    end
    admin = create(:user, :admin, :without_profile)
    create(:thumbsdown_reaction, reactable: comments.last, user: admin)
    sidekiq_perform_enqueued_jobs(only: Comments::CalculateScoreWorker)

    expect(comments.first(3).map { |comment| comment.reload.score }).to all(be >= 0)
    expect(comments.last.reload.score).to be < 0

    visit article.path
    expect(page).to have_css(".single-comment-node", visible: :visible, count: 4)
    expect(page).to have_css("#comment-node-#{comments.last.id}", visible: :visible)

    sign_out user
    visit article.path
    expect(page).to have_css(".single-comment-node", visible: :visible, count: 3)
    expect(page).to have_no_css("#comment-node-#{comments.last.id}")
  end

  describe "sticky nav sidebar" do
    let(:article) { create(:article, user: user, with_tags: true) }

    it "suggests trending articles when the author has no others, and author articles once available",
       :aggregate_failures do
      create(:article, user: create(:user, :without_profile), with_tags: true)
      visit article.path
      expect(page).to have_text("Trending on #{Settings::Community.community_name}")

      create(:article, user: user, with_tags: true)
      visit article.path
      expect(page).to have_text("More from #{user.name}")
    end
  end

  describe "when showing the date" do
    context "when articles have long markdowns and different published dates" do
      let(:first_article) { build(:article, user: user, with_tags: false, with_main_image: false) }
      let(:second_article) { build(:article, user: user, with_tags: false, with_main_image: false) }

      before do
        [first_article, second_article].each do |article|
          additional_characters_length = (ArticleDecorator::LONG_MARKDOWN_THRESHOLD + 1) - article.body_markdown.length
          article.body_markdown << Faker::Hipster.paragraph_by_chars(characters: additional_characters_length)
          article.save!
        end
      end

      # TODO: @sre ideally this spec should have js:true enabled since we use
      # js helpers to ensure the datetime is locale. However, testing locale
      # datetimes has proven to be very flaky which is why the js is not included
      # here
      it "shows the identical readable publish dates in each page", :aggregate_failures do
        visit first_article.path
        expect(page).to have_css("article time", text: first_article.readable_publish_date.gsub("  ", " "))
        expect(page).to have_css(".crayons-card--secondary time",
                                 text: first_article.readable_publish_date.gsub("  ", " "))
        visit second_article.path
        expect(page).to have_css("article time", text: second_article.readable_publish_date.gsub("  ", " "))
        expect(page).to have_css(".crayons-card--secondary time",
                                 text: second_article.readable_publish_date.gsub("  ", " "))
      end
    end
  end

  describe "when articles belong to a collection" do
    let(:collection) { create(:collection, user: user) }
    let(:articles_selector) { "//div[@class='series-switcher__list']//a" }

    it "lists regular and crossposted articles in ascending published/crossposted order", :aggregate_failures do
      article1 = create(:article, user: user)
      article2 = create(:article, user: user)
      article1.update_columns(
        collection_id: collection.id,
        published_at: Time.zone.parse("2020-03-15T13:50:09Z"),
      )
      article2.update_columns(collection_id: collection.id)

      visit article1.path
      expect(page.all(:xpath, articles_selector).pluck(:href)).to eq([article1.path, article2.path])

      crossposted_article = create(:article, user: user)
      crossposted_article.update_columns(
        canonical_url: Faker::Internet.url,
        collection_id: collection.id,
        crossposted_at: Time.zone.parse("2020-03-21T10:25:00Z"),
        feed_source_url: Faker::Internet.url,
        published_at: Time.zone.parse("2020-02-21T06:00:00Z"),
        published_from_feed: true,
      )

      visit article1.path
      expect(page.all(:xpath, articles_selector).pluck(:href)).to eq(
        [article1.path, crossposted_article.path, article2.path],
      )
    end
  end

  it "keeps article body headings readable even when an unscoped heading style is present",
     :aggregate_failures, :js do
    article_with_headings = create(
      :article,
      user: user,
      body_markdown: <<~MARKDOWN,
        ---
        title: Article With Headings
        published: true
        ---

        ## Overview

        Introductory paragraph text.

        ### First Detail

        Body text under the subsection heading.
      MARKDOWN
    )

    visit article_with_headings.path
    expect(page).to have_css(".crayons-article__body > h3", text: "First Detail")

    colors = page.evaluate_script(<<~JS)
      (() => {
        const style = document.createElement('style');
        style.textContent = 'h3 { color: rgb(255, 255, 255); }';
        document.head.appendChild(style);
        try {
          const body = document.querySelector('.crayons-article__body');
          const heading = body.querySelector(':scope > h3');
          return {
            bodyColor: getComputedStyle(body).color,
            headingColor: getComputedStyle(heading).color,
          };
        } finally {
          style.remove();
        }
      })()
    JS

    expect(colors["headingColor"]).to eq(colors["bodyColor"])
    expect(colors["headingColor"]).not_to eq("rgb(255, 255, 255)")
  end
end
