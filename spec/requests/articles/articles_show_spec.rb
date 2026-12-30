require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ArticlesShow" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:article, refind: true) do
    create(:article, user: user, published: true, with_tags: false, with_main_image: false)
  end

  let(:doc) { Nokogiri::HTML(response.body) }
  let(:text) { doc.at('script[type="application/ld+json"]').text }
  let(:response_json) { JSON.parse(text) }

  def create(name, *traits, **options)
    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  describe "GET /:slug (articles)" do
    it "returns a 200 status and renders tags, posted-on info, author-trust meta, and Article JSON-LD",
       :aggregate_failures do
      allow(Settings::General).to receive(:logo_png).and_return("logo.png")
      user.update_column(:score, 200)
      article = create(:article, user: user, published: true, tag_list: "javascript, html", with_main_image: true)

      get article.path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('<meta name="author-trust" content="3">')

      tags = doc.at_css("#article-show-container")["data-article-tags"].split(",")
      expect(tags).to match_array(%w[javascript html])

      expect(response.body).to include("Posted on")
      expect(response.body).not_to include("Scheduled for")

      expect(response_json).to include(
        "@context" => "http://schema.org",
        "@type" => "Article",
        "mainEntityOfPage" => {
          "@type" => "WebPage",
          "@id" => URL.article(article)
        },
        "url" => URL.article(article),
        "image" => [
          ApplicationController.helpers.article_social_image_url(article, width: 1080, height: 1080),
          ApplicationController.helpers.article_social_image_url(article, width: 1280, height: 720),
          ApplicationController.helpers.article_social_image_url(article, width: 1600, height: 900),
        ],
        "publisher" => {
          "@context" => "http://schema.org",
          "@type" => "Organization",
          "name" => Settings::Community.community_name.to_s,
          "logo" => {
            "@context" => "http://schema.org",
            "@type" => "ImageObject",
            "url" => ApplicationController.helpers.optimized_image_url(Settings::General.logo_png, width: 192,
                                                                                                   fetch_format: "png"),
            "width" => "192",
            "height" => "192"
          }
        },
        "headline" => article.title,
        "author" => {
          "@context" => "http://schema.org",
          "@type" => "Person",
          "url" => URL.user(user),
          "name" => user.name
        },
        "datePublished" => article.published_timestamp,
        "dateModified" => article.published_timestamp,
      )
    end

    [true, false].each do |with_main_image|
      it "generates matching social image meta tags once with_main_image=#{with_main_image}" do
        target_article = if with_main_image
                           create(:article, user: user, published: true, with_main_image: true)
                         else
                           article
                         end
        expected_url = ApplicationController.helpers.article_social_image_url(target_article)
        allow(Articles::SocialImage).to receive(:new).and_call_original

        get target_article.path

        expect(response).to have_http_status(:ok)
        expect(doc.css('meta[property="og:image"]').pluck("content")).to eq([expected_url])
        expect(doc.css('meta[name="twitter:image:src"]').pluck("content")).to eq([expected_url])
        expect(Articles::SocialImage).to have_received(:new).with(anything).once
      end
    end

    it "renders DiscussionForumPosting and nested Comment structured data without extra parent queries",
       :aggregate_failures do
      comment = create(:comment, commentable: article, user: user)
      reply_comment = create(:comment, commentable: article, user: user, ancestry: comment.id.to_s)
      article.update_columns(comments_count: 2, displayed_comments_count: 2)
      allow(Comments::Tree).to receive(:for_commentable).and_call_original

      get article.path

      expect(Comments::Tree).to have_received(:for_commentable).once
      expect(article.last_comment_at).to be_present
      expect(response_json["mainEntity"]).to include(
        "@type" => "DiscussionForumPosting",
        "@id" => "#article-discussion-#{article.id}",
        "headline" => article.title,
        "text" => article.processed_html_final,
        "author" => {
          "@type" => "Person",
          "name" => user.name,
          "url" => URL.user(user)
        },
        "datePublished" => article.published_timestamp,
        "dateModified" => article.published_timestamp,
        "url" => URL.article(article),
      )

      expect(response_json["mainEntity"]["interactionStatistic"]).to include(
        {
          "@type" => "InteractionCounter",
          "interactionType" => "https://schema.org/CommentAction",
          "userInteractionCount" => 2
        },
        {
          "@type" => "InteractionCounter",
          "interactionType" => "https://schema.org/LikeAction",
          "userInteractionCount" => article.public_reactions_count
        },
      )

      expect(response_json["mainEntity"]["comment"]).to be_present
      expect(response_json["mainEntity"]["comment"].first).to include(
        "@type" => "Comment",
        "@id" => "#comment-#{comment.id}",
        "text" => comment.processed_html_final,
        "author" => {
          "@type" => "Person",
          "name" => user.name,
          "url" => URL.user(user)
        },
        "datePublished" => comment.created_at.iso8601,
        "dateModified" => comment.created_at.iso8601,
        "url" => URL.comment(comment),
        "interactionStatistic" => [
          {
            "@type" => "InteractionCounter",
            "interactionType" => "https://schema.org/LikeAction",
            "userInteractionCount" => comment.public_reactions_count
          },
        ],
      )
      root_comment_data = response_json["mainEntity"]["comment"].first
      expect(root_comment_data["comment"]).to be_present
      expect(root_comment_data["comment"].first).to include(
        "@type" => "Comment",
        "@id" => "#comment-#{reply_comment.id}",
        "parentItem" => {
          "@type" => "Comment",
          "@id" => "#comment-#{comment.id}"
        },
      )
    end

    it "uses displayed comment count when it differs from the stored article counter", :aggregate_failures do
      comment = create(:comment, commentable: article, user: user)
      comment.update_column(:score, 0)
      article.update_columns(comments_count: 0, displayed_comments_count: 1)

      get article.path

      expect(response.body).to include('data-comments-count="1"')
      expect(response.body).to include(%(id="comment-node-#{comment.id}"))
      expect(response_json.dig("mainEntity", "interactionStatistic")).to include(
        {
          "@type" => "InteractionCounter",
          "interactionType" => "https://schema.org/CommentAction",
          "userInteractionCount" => 1
        },
      )
    end
  end

  describe "GET /:username/:slug (scheduled)" do
    let(:scheduled_article) { article }
    let(:query_params) { "?preview=#{scheduled_article.password}" }
    let(:scheduled_article_path) { scheduled_article.path + query_params }

    before { article.update_columns(published: true, published_at: Date.tomorrow) }

    it "renders a scheduled article only when given the article password", :aggregate_failures do
      expect { get scheduled_article.path }.to raise_error(ActiveRecord::RecordNotFound)

      get scheduled_article_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(scheduled_article.title, "Scheduled for")
      expect(response.body).not_to include("Posted on", "Click to edit")
    end

    it "shows the future schedule date and earlier source date for a scheduled cross-post across a year boundary",
       :aggregate_failures do
      Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
        Time.use_zone("UTC") do
          scheduled_article.update_columns(
            published: true,
            published_from_feed: true,
            canonical_url: "https://example.com/original-post",
            published_at: Time.utc(2027, 1, 1, 12, 0, 0),
            crossposted_at: Time.utc(2026, 12, 25, 12, 0, 0),
            originally_published_at: Time.utc(2026, 12, 25, 12, 0, 0),
          )

          get scheduled_article_path
          expect(response).to have_http_status(:ok)

          header_meta = Nokogiri::HTML(response.body).at_css(".crayons-article__header__meta p")
          times = header_meta.css("time")
          expect(header_meta.text).to include("Scheduled for Jan 1, 2027")
          expect(header_meta.text).to include("Originally published at example.com on Dec 25")
          expect(times[0]["datetime"]).to eq("2027-01-01T12:00:00Z")
          expect(times[0]["class"]).to eq("date")
          expect(times[1]["datetime"]).to eq("2026-12-25T12:00:00Z")
          expect(times[1]["class"]).to eq("date-no-year")
        end
      end
    end

    it "omits the original publication date when a legacy scheduled cross-post lacks originally_published_at",
       :aggregate_failures do
      Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
        Time.use_zone("UTC") do
          scheduled_article.update_columns(
            published: true,
            published_from_feed: true,
            canonical_url: "https://example.com/legacy-post",
            published_at: Time.utc(2027, 1, 1, 12, 0, 0),
            crossposted_at: Time.utc(2026, 12, 25, 12, 0, 0),
            originally_published_at: nil,
          )

          get scheduled_article_path
          expect(response).to have_http_status(:ok)

          header_meta = Nokogiri::HTML(response.body).at_css(".crayons-article__header__meta p")
          expect(header_meta.text).to include("Scheduled for Jan 1, 2027")
          expect(header_meta.text).to include("Originally published at example.com")
          expect(header_meta.text).not_to include("Originally published at example.com on Jan 1, 2027")
        end
      end
    end

    it "shows the DEV publication date and prior-year source date once a scheduled cross-post goes live",
       :aggregate_failures do
      Timecop.freeze(Time.utc(2027, 1, 2, 12, 0, 0)) do
        Time.use_zone("UTC") do
          scheduled_article.update_columns(
            published: true,
            published_from_feed: true,
            canonical_url: "https://example.com/went-live-post",
            published_at: Time.utc(2027, 1, 1, 12, 0, 0),
            crossposted_at: Time.utc(2027, 1, 1, 12, 0, 0),
            originally_published_at: Time.utc(2026, 12, 25, 12, 0, 0),
          )

          get scheduled_article.path
          expect(response).to have_http_status(:ok)

          header_meta = Nokogiri::HTML(response.body).at_css(".crayons-article__header__meta p")
          times = header_meta.css("time")
          expect(header_meta.text).to include("Posted on Jan 1")
          expect(header_meta.text).to include("Originally published at example.com on Dec 25, 2026")
          expect(times[0]["datetime"]).to eq("2027-01-01T12:00:00Z")
          expect(times[0]["class"]).to eq("date-no-year")
          expect(times[1]["datetime"]).to eq("2026-12-25T12:00:00Z")
          expect(times[1]["class"]).to eq("date")
        end
      end
    end
  end

  it "renders the proper organization for an article when one is present" do
    get organization.path
    expect(response_json).to include(
      {
        "@context" => "http://schema.org",
        "@type" => "Organization",
        "mainEntityOfPage" => {
          "@type" => "WebPage",
          "@id" => URL.organization(organization)
        },
        "url" => URL.organization(organization),
        "image" => organization.profile_image_url_for(length: 320),
        "name" => organization.name,
        "description" => organization.summary
      },
    )
  end

  context "when rendering meta keywords" do
    it "includes article meta keywords only when configured", :aggregate_failures do
      article.update_column(:cached_tag_list, "super sheep")

      allow(Settings::General).to receive(:meta_keywords).and_return({ article: "hello, world" })
      get article.path
      expect(response.body).to include('<meta name="keywords" content="super sheep, hello, world">')

      allow(Settings::General).to receive(:meta_keywords).and_return({ article: "" })
      get article.path
      expect(response.body).not_to include('<meta name="keywords" content="super sheep, hello, world">')
    end
  end

  context "when author has spam role" do
    before do
      article.user.add_role(:spam)
    end

    it "renders 404 for anonymous and non-admin users and renders successfully for admins", :aggregate_failures do
      expect { get article.path }.to raise_error(ActiveRecord::RecordNotFound)

      sign_in user
      expect { get article.path }.to raise_error(ActiveRecord::RecordNotFound)

      user.add_role(:admin)
      get article.path
      expect(response).to be_successful
      expect(response.body).to include("Spam")
    end
  end

  context "when user not signed in or signed in" do
    describe "GET /:slug (user)" do
      it "renders json ld only for full signed-out requests and comment sort only when signed in",
         :aggregate_failures do
        create(:comment, commentable: article, user: user)
        article.update_columns(comments_count: 1, displayed_comments_count: 1)

        get article.path
        expect(response.body).to include "application/ld+json"
        expect(response.body).not_to include "toggle-comments-sort-dropdown"

        allow(Comments::Tree).to receive(:for_commentable).and_call_original
        get "#{article.path}?i=i"
        expect(Comments::Tree).to have_received(:for_commentable).once
        expect(response.body).not_to include "application/ld+json"

        sign_in user
        get article.path
        expect(response.body).not_to include "application/ld+json"
        expect(response.body).to include "toggle-comments-sort-dropdown"
      end
    end
  end

  context "when rendering signed-out Article JSON-LD through ForemNative" do
    let(:html_sensitive) { %(Tom & "Jerry" </script><script>alert('x')</script> <b>bold</b>) }

    def json_ld_scripts
      Nokogiri::HTML(response.body).css('script[type="application/ld+json"]')
    end

    around do |example|
      Time.use_zone("UTC") { example.run }
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("DESYNC_TIMEZONE").and_return("true")
      article.update_columns(title: "Escaping #{html_sensitive}")
      commenter = other_user
      busy_root = create(:comment, score: 20, commentable: article, user: commenter,
                                   body_markdown: "Busy root #{html_sensitive}")
      quiet_root = create(:comment, score: 10, commentable: article, user: user, body_markdown: "Quiet root")
      create(:comment, score: 5, commentable: article, user: user, parent: busy_root, body_markdown: "Reply one")
      create(:comment, score: 4, commentable: article, user: commenter, parent: busy_root,
                       body_markdown: "Reply two #{html_sensitive}")
      create(:comment, score: 3, commentable: article, user: commenter, parent: quiet_root,
                       body_markdown: "Reply three")
      article.update_columns(comments_count: 5, displayed_comments_count: 5)
    end

    it "escapes HTML-sensitive strings, matches Ruby fallback, and defers cleanly under non-UTC Time.zone",
       :aggregate_failures do
      get article.path

      expect(controller.instance_variable_get(:@article_json_ld)).to be_a(ForemNative::PreEncodedJson)
      scripts = json_ld_scripts
      expect(scripts.size).to eq(1)
      expect(response.body).not_to include("</script><script>alert('x')</script> <b>bold</b>")
      native_text = scripts.first.text

      json_ld = JSON.parse(native_text)
      expect(json_ld["headline"]).to eq(article.title)
      comments = json_ld.dig("mainEntity", "comment")
      expect(comments.map { |c| c["comment"].size }).to eq([2, 1])
      expect(comments.first["text"]).to include("Busy root")

      Time.use_zone("Asia/Tokyo") do
        allow(Comments::Tree).to receive(:for_commentable).and_call_original
        get article.path

        expect(controller.instance_variable_get(:@article_json_ld)).to be_a(Hash)
        expect(Comments::Tree).to have_received(:for_commentable).once
        tokyo_json_ld = JSON.parse(json_ld_scripts.first.text)
        expect(tokyo_json_ld.dig("mainEntity", "comment", 0, "datePublished")).to end_with("+09:00")
      end

      allow(ForemNative).to receive(:serialize_article_json_ld).and_return(nil)
      get article.path
      expect(controller.instance_variable_get(:@article_json_ld)).to be_a(Hash)
      fallback_text = json_ld_scripts.first.text

      expect(JSON.parse(native_text)).to eq(JSON.parse(fallback_text))
      expect(native_text).to eq(fallback_text)
    end
  end

  context "with comments" do
    let!(:spam_comment) do
      create(:comment, score: -450, commentable: article, user: user, body_markdown: "Spam comment")
    end

    before do
      create(:comment, score: 10, commentable: article, user: user, body_markdown: "Good comment")
      create(:comment, score: -99, commentable: article, user: user, body_markdown: "Bad comment")
      create(:comment, score: -10, commentable: article, user: user, body_markdown: "Mediocre comment")
    end

    context "when user signed in or signed out" do
      it "filters comments by sign-in status, handles spam replies, and suggests view_full above threshold",
         :aggregate_failures do
        get article.path
        expect(response.body).to include("Good comment")
        expect(response.body).not_to include("Bad comment", "Spam comment", "Mediocre comment")

        sign_in user
        get article.path
        expect(response.body).to include(
          "Good comment",
          "Bad comment",
          "<span class=\"js-comments-count\" data-comments-count=\"3\">(3)</span>",
        )
        expect(response.body).not_to include("Spam comment", "Comment deleted")

        create(:comment, score: 0, commentable: article, user: user, parent: spam_comment,
                         body_markdown: "Child comment")
        article.update_column(:displayed_comments_count, nil)
        get article.path
        expect(response.body).to include(
          "Child comment",
          "Comment deleted",
          "<span class=\"js-comments-count\" data-comments-count=\"5\">(5)</span>",
        )

        article.update_column(:displayed_comments_count, 31)
        get article.path
        expect(response.body).to include("View full discussion (31 comments)")

        sign_out user
        article.update_column(:displayed_comments_count, 16)
        get article.path
        expect(response.body).not_to include("Child comment")
        expect(response.body).to include("View full discussion (16 comments)")
      end
    end
  end

  context "when billboards are rendered or hidden on an article" do
    before { FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG) }

    # The related slot loads from RelatedCardsController instead of a /bb/<area> URL.
    def slot_selector(area)
      return "[data-async-url$=\"/related_card/#{article.id}\"]" if area == Billboard::RELATED_PLACEMENT

      "[data-async-url$=\"/#{area}\"]"
    end

    it "renders the mid-comments billboard only when the first comment has enough children", :aggregate_failures do
      create(:comment, score: 10, commentable: article, user: user, body_markdown: "Good comment")
      first_comment = create(:comment, commentable: article, user: user, score: 100)
      create_list(:comment, 4, commentable: article, user: user, parent: first_comment)
      create(:comment, commentable: article, user: user, score: 2)
      get article.path
      expect(response.body).not_to include("mid-comments-billboard-container")

      create(:comment, commentable: article, user: user, parent: first_comment)
      get article.path
      expect(response.body).to include("mid-comments-billboard-container")
    end

    it "enforces root-comment and long-markdown thresholds and omits configured hidden_billboard_locations",
       :aggregate_failures do
      article.update_column(:body_markdown, "a" * 888)
      create_list(:comment, 7, commentable: article, user: user)

      get article.path
      expect(response.body).not_to include("mid-comments-billboard-container", "body-billboard-container")

      article.update_column(:body_markdown, "a" * 901)
      create(:comment, commentable: article, user: user)
      BillboardPlacementAreaConfig.create!(placement_area: "post_fixed_bottom", fully_cached: true)

      get article.path
      expect(response.body).to include(
        "mid-comments-billboard-container",
        "body-billboard-container",
        "/bb/post_body_bottom\"",
        "/bb/post_body_bottom_secondary\"",
      )
      doc = Nokogiri::HTML(response.body)
      Billboard::POST_PLACEMENTS.each do |area|
        expect(doc.at_css(slot_selector(area))).to be_present
      end

      hidden = %w[post_fixed_bottom post_body_bottom post_sidebar post_comments_secondary post_comments_mid]
      article.update!(hidden_billboard_locations: hidden)

      get article.path
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      hidden.each do |area|
        expect(doc.at_css(slot_selector(area))).to be_nil
      end
      (Billboard::POST_PLACEMENTS - hidden).each do |area|
        expect(doc.at_css(slot_selector(area))).to be_present
      end

      article.update!(hidden_billboard_locations: Billboard::POST_PLACEMENTS)

      get article.path
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      Billboard::POST_PLACEMENTS.each do |area|
        expect(doc.at_css(slot_selector(area))).to be_nil
      end
      expect(doc.css(".js-bb-shuffle-group")).to be_empty
    end
  end

  context "when a billboard placement area is fully cached" do
    it "loads that placement area from the shared URL and renders secondary placements in shuffle groups",
       :aggregate_failures do
      BillboardPlacementAreaConfig.create!(placement_area: "post_comments", fully_cached: true)

      get article.path

      expect(response.body).to include("\"#{billboard_path(placement_area: :post_comments)}\"")
      article_path = lambda do |area|
        article_billboard_path(username: article.username, slug: article.slug, placement_area: area)
      end
      expect(response.body).not_to include("\"#{article_path.call(:post_comments)}\"")
      expect(response.body).to include(
        "\"#{article_path.call(:post_comments_secondary)}\"",
        "\"#{article_path.call(:post_sidebar)}\"",
      )
      expect(response.body.scan("js-bb-shuffle-group").size).to be >= 2
      %w[post_sidebar post_sidebar_secondary post_comments post_comments_secondary].each do |area|
        expect(response.body).to include("/bb/#{area}\"")
      end
    end
  end

  context "when the post_sidebar_related feature flag is off" do
    it "does not render the related slot" do
      get article.path

      expect(Nokogiri::HTML(response.body).at_css(".sidebar-bb--related")).to be_nil
    end
  end

  context "when the post_sidebar_related feature flag is on" do
    before { FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG) }

    it "renders the related slot under the author card, where follow buttons are initialized", :aggregate_failures do
      get article.path

      slot = Nokogiri::HTML(response.body).at_css("#article-show-primary-sticky-nav > .sidebar-bb--related")
      expect(slot).to be_present
      expect(slot["data-async-url"]).to end_with("/related_card/#{article.id}")
      expect(slot["data-follow-button-container"]).to eq("true")
    end
  end

  context "when rendering series and co-authors" do
    it "reuses loaded author, queries co-authors once with narrow columns, and escapes co-author HTML",
       :aggregate_failures do
      xss_payload = '<img src=x onerror="alert(1)">'
      collection = create(:collection, user: user)
      second_article = create(:article, user: user, published: true)
      other_user.update_column(:name, xss_payload)
      co_author = other_user
      Article.where(id: [article.id, second_article.id]).update_all(collection_id: collection.id)
      article.update_columns(co_author_ids: [co_author.id])

      user_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:cached] || payload[:name] == "SCHEMA"

        sql = payload[:sql]
        user_queries << sql if sql.include?('FROM "users"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get article.path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(collection.path, co_author.path, CGI.escapeHTML(co_author.name))
      expect(user_queries.size).to eq(2)
      expect(user_queries.count { |sql| sql.include?('SELECT "users".*') }).to eq(1)
      expect(user_queries.count { |sql| sql.include?('SELECT "users"."name", "users"."username"') }).to eq(1)
      expect(doc.css("img[onerror]")).to be_empty
      expect(response.body).not_to include(xss_payload)

      co_author_link = doc.at_css(%(a.crayons-link[href="#{co_author.path}"]))
      expect(co_author_link).to be_present
      expect(co_author_link.text).to eq(xss_payload)
    end

    it "still loads the collection owner when an organization collection belongs to another user" do
      collection = create(:collection, user: other_user, organization: organization)
      second_article = create(:article, user: other_user, published: true)
      Article.where(id: [article.id, second_article.id]).update_all(collection_id: collection.id)

      get article.path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(collection.path)
    end
  end
end
