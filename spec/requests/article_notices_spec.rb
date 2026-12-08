require "rails_helper"

RSpec.describe "Article site notices" do
  let(:author) { create(:user, profile_image: nil) }
  let(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }

  def html
    Nokogiri::HTML(response.body)
  end

  it "renders a separately attributed, dated, plain-text notice immediately before the article body",
     :aggregate_failures do
    notice = article.create_site_notice!(
      message: "Please review the <em>updated guidance</em>.",
      placement: "body",
      link_url: "https://example.com/guidance",
      created_at: Time.zone.parse("2026-11-12 10:15:00"),
    )

    get article.path

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    expect(html.css(".article-site-notice").size).to eq(1)
    banner = html.at_css("aside.article-site-notice")
    expect(banner["aria-labelledby"]).to eq(banner.at_css("h2")["id"])
    expect(banner.at_css("h2").text).to eq("Notice from #{community_name}")
    expect(banner.at_css("time")["datetime"]).to eq(notice.created_at.utc.iso8601)
    expect(banner.at_css("time")["class"]).to be_nil
    expect(banner.at_css("time")["data-localized"]).to eq("true")
    expect(banner.text).to include(notice.message)
    expect(banner.at_css("em")).to be_nil
    expect(banner.at_css("a")["href"]).to eq(notice.link_url)
    expect(banner.next_element["id"]).to eq("article-body")
  end

  it "renders a discussion notice only above the in-page comment form with one notice query", :aggregate_failures do
    article.create_site_notice!(message: "Keep comments on topic.", placement: "discussion")
    queries = []
    collect_queries = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "article_notices"') }

    ActiveSupport::Notifications.subscribed(collect_queries, "sql.active_record") { get article.path }

    expect(response).to have_http_status(:ok)
    expect(queries.size).to eq(1)
    expect(html.css(".article-site-notice").size).to eq(1)
    expect(html.at_css("#comments-container > .article-site-notice")).to be_present
    expect(html.at_css("#comments-container > .article-site-notice ~ form.comment-form")).to be_present
    expect(html.at_css(".article-site-notice a")).to be_nil
  end

  it "shows the discussion notice on the full discussion page, but not on an individual comment", :aggregate_failures do
    article.create_site_notice!(message: "Keep comments on topic.", placement: "discussion")
    comment = create(:comment, user: author, commentable: article)

    get "#{article.path}/comments"

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    expect(html.at_css("#comments-container > .article-site-notice ~ form.comment-form")).to be_present

    get comment.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-site-notice")).to be_nil
  end

  it "renders a body notice before fullscreen content and loads discussion notices through the comments iframe",
     :aggregate_failures do
    admin = create(:user, :admin, profile_image: nil)
    fullscreen = create(:article, user: admin, type_of: :fullscreen_embed, with_tags: false, with_main_image: false)
    notice = fullscreen.create_site_notice!(message: "Context for this embed.", placement: "body")

    get fullscreen.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css("#fullscreen-body > .article-site-notice + .fullscreen-embed-content")).to be_present
    expect(html.at_css("#fullscreen-body .fullscreen-embed-content").inner_html)
      .to include(fullscreen.processed_html_final)

    notice.update!(placement: "discussion")
    get fullscreen.path

    expect(html.at_css(".article-site-notice")).to be_nil
    get html.at_css("#comments-modal iframe")["src"]

    expect(response).to have_http_status(:ok)
    expect(html.at_css("#comments-container > .article-site-notice ~ form.comment-form")).to be_present
  end

  it "renders the notice on the organization's custom-domain article page", :aggregate_failures do
    organization = create(:organization, custom_domain: "blog.example.com")
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
    article.update!(organization: organization)
    article.create_site_notice!(message: "A note from the site.", placement: "body")

    get "http://blog.example.com/#{article.slug}"

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    expect(html.at_css(".article-site-notice + #article-body")).to be_present
  end

  it "leaves out the notice after it is removed", :aggregate_failures do
    notice = article.create_site_notice!(message: "This notice will be removed.", placement: "body")

    get article.path
    expect(html.at_css(".article-site-notice")).to be_present

    notice.destroy!
    get article.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-site-notice")).to be_nil
  end

  it "does not render a previously attached notice on an unpublished preview", :aggregate_failures do
    article.create_site_notice!(message: "A notice for the published article.", placement: "body")
    article.update_columns(published: false)

    get article.path, params: { preview: article.password }

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-site-notice")).to be_nil
  end
end
