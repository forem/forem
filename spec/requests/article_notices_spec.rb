require "rails_helper"

RSpec.describe "Article notices" do
  let(:author) { create(:user, profile_image: nil) }
  let(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }

  def html
    Nokogiri::HTML(response.body)
  end

  it "skips querying article_notices completely when article_notices_count is zero", :aggregate_failures do
    queries = []
    collect_queries = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "article_notices"') }

    ActiveSupport::Notifications.subscribed(collect_queries, "sql.active_record") do
      get article.path
      expect(response).to have_http_status(:ok)
      get "#{article.path}/comments"
      expect(response).to have_http_status(:ok)
    end

    expect(queries).to be_empty
    expect(html.css(".article-notice")).to be_empty
  end

  it "renders attributed, dated, Markdown-rendered notices immediately before the article body with unique ARIA IDs",
     :aggregate_failures do
    organization = create(:organization)
    org_notice = article.article_notices.create!(
      owner: organization,
      body_markdown: "Org note with `code`.",
      placement: "body",
      created_at: Time.zone.parse("2026-11-11 08:00:00"),
    )
    site_notice = article.article_notices.create!(
      owner: nil,
      body_markdown: "Please review the *updated guidance* at [guidelines](https://example.com/guidance).",
      placement: "body",
      created_at: Time.zone.parse("2026-11-12 10:15:00"),
    )

    get article.path

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)

    banners = html.css("aside.article-notice")
    expect(banners.size).to eq(2)

    # Site-owned notice comes before org-owned notice even if created later
    first_banner, second_banner = banners
    expect(first_banner["data-notice-id"]).to eq(site_notice.id.to_s)
    expect(first_banner["aria-labelledby"]).to eq("article-notice-heading-#{site_notice.id}")
    expect(first_banner.at_css("h2")["id"]).to eq("article-notice-heading-#{site_notice.id}")
    expect(first_banner.at_css("h2").text).to eq("Notice from #{community_name}")
    expect(first_banner.at_css("time")["datetime"]).to eq(site_notice.created_at.utc.iso8601)
    expect(first_banner.at_css("time")["class"]).to be_nil
    expect(first_banner.at_css("time")["data-localized"]).to eq("true")
    expect(first_banner.at_css("em")&.text).to eq("updated guidance")
    link = first_banner.at_css("a")
    expect(link["href"]).to eq("https://example.com/guidance")
    expect(link["target"]).to eq("_blank")
    expect(link["rel"]).to include("noopener", "noreferrer")

    expect(second_banner["data-notice-id"]).to eq(org_notice.id.to_s)
    expect(second_banner["aria-labelledby"]).to eq("article-notice-heading-#{org_notice.id}")
    expect(second_banner.at_css("h2").text).to eq("Notice from #{organization.name}")
    expect(second_banner.at_css("code")&.text).to eq("code")
    expect(second_banner.next_element["id"]).to eq("article-body")
  end

  it "renders discussion notices only above the in-page comment form with one notice query", :aggregate_failures do
    article.article_notices.create!(body_markdown: "Keep comments on topic.", placement: "discussion")
    queries = []
    collect_queries = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "article_notices"') }

    ActiveSupport::Notifications.subscribed(collect_queries, "sql.active_record") { get article.path }

    expect(response).to have_http_status(:ok)
    expect(queries.size).to eq(1)
    expect(html.css(".article-notice").size).to eq(1)
    expect(html.at_css("#comments-container > .article-notice")).to be_present
    expect(html.at_css("#comments-container > .article-notice ~ form.comment-form")).to be_present
  end

  it "shows discussion notices on the full discussion page, but not on an individual comment", :aggregate_failures do
    article.article_notices.create!(body_markdown: "Keep comments on topic.", placement: "discussion")
    comment = create(:comment, user: author, commentable: article)

    get "#{article.path}/comments"

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    expect(html.at_css("#comments-container > .article-notice ~ form.comment-form")).to be_present

    get comment.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil
  end

  it "renders body notices before fullscreen content and loads discussion notices through the comments iframe",
     :aggregate_failures do
    admin = create(:user, :admin, profile_image: nil)
    fullscreen = create(:article, user: admin, type_of: :fullscreen_embed, with_tags: false, with_main_image: false)
    notice = fullscreen.article_notices.create!(body_markdown: "Context for this embed.", placement: "body")

    get fullscreen.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css("#fullscreen-body > .article-notice + .fullscreen-embed-content")).to be_present
    expect(html.at_css("#fullscreen-body .fullscreen-embed-content").inner_html)
      .to include(fullscreen.processed_html_final)

    notice.update!(placement: "discussion")
    get fullscreen.path

    expect(html.at_css(".article-notice")).to be_nil
    get html.at_css("#comments-modal iframe")["src"]

    expect(response).to have_http_status(:ok)
    expect(html.at_css("#comments-container > .article-notice ~ form.comment-form")).to be_present
  end

  it "renders notices on an organization's custom-domain article page", :aggregate_failures do
    organization = create(:organization, custom_domain: "blog.example.com")
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
    article.update!(organization: organization)
    article.article_notices.create!(body_markdown: "A note from the site.", placement: "body")

    get "http://blog.example.com/#{article.slug}"

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    expect(html.at_css(".article-notice + #article-body")).to be_present
  end

  it "leaves out notices after removal and on unpublished previews", :aggregate_failures do
    notice = article.article_notices.create!(body_markdown: "Temporary notice.", placement: "body")

    get article.path
    expect(html.at_css(".article-notice")).to be_present

    article.update_columns(published: false)
    get article.path, params: { preview: article.password }
    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil

    article.update_columns(published: true)
    notice.destroy!
    get article.path
    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil
  end
end
