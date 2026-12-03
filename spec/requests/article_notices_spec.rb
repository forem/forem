require "rails_helper"

RSpec.describe "Article notices" do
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
    expect(html.css(".article-notice").size).to eq(1)
    banner = html.at_css("aside.article-notice")
    expect(banner["aria-labelledby"]).to eq(banner.at_css("h2")["id"])
    expect(banner.at_css("h2").text).to eq("Notice from #{community_name}")
    expect(banner.at_css("time")["datetime"]).to eq(notice.created_at.utc.iso8601)
    expect(banner.text).to include(notice.message)
    expect(banner.at_css("em")).to be_nil
    expect(banner.at_css("a")["href"]).to eq(notice.link_url)
    expect(banner.at_css("a")["rel"]).to be_nil
    expect(banner.next_element["id"]).to eq("article-body")
  end

  it "renders an independent post's discussion notice above the form without querying organization notices",
     :aggregate_failures do
    article.create_site_notice!(message: "Keep comments on topic.", placement: "discussion")
    queries = []
    collect_queries = lambda do |*, payload|
      queries << payload[:sql] if payload[:sql].match?(/FROM "(?:organization_)?article_notices"/)
    end

    ActiveSupport::Notifications.subscribed(collect_queries, "sql.active_record") { get article.path }

    expect(response).to have_http_status(:ok)
    expect(queries).to contain_exactly(a_string_including('FROM "article_notices"'))
    expect(html.css(".article-notice").size).to eq(1)
    expect(html.at_css("#comments-container > .article-notice")).to be_present
    expect(html.at_css("#comments-container > .article-notice ~ form.comment-form")).to be_present
    expect(html.at_css(".article-notice a")).to be_nil
  end

  it "shows the discussion notice on the full discussion page, but not on an individual comment", :aggregate_failures do
    article.create_site_notice!(message: "Keep comments on topic.", placement: "discussion")
    comment = create(:comment, user: author, commentable: article)

    get "#{article.path}/comments"

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    expect(html.at_css("#comments-container > .article-notice ~ form.comment-form")).to be_present

    get comment.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil
  end

  it "renders both notices before fullscreen content and loads moved notices through the comments iframe",
     :aggregate_failures do
    admin = create(:user, :admin, profile_image: nil)
    organization = create(:organization)
    fullscreen = create(:article, user: admin, organization: organization, type_of: :fullscreen_embed,
                                  with_tags: false, with_main_image: false)
    site_message = ("Read the site's updated instructions before continuing. " * 6).first(300)
    org_message = ("Follow the migration guide before using this version. " * 6).first(300)
    fullscreen.create_site_notice!(message: site_message, placement: "body")
    notice = fullscreen.create_organization_notice!(organization: organization, message: org_message, placement: "body")

    get fullscreen.path

    expect(response).to have_http_status(:ok)
    notice_stack = html.at_css("#fullscreen-body > .fullscreen-embed-notices[role='region'][tabindex='0']")
    expect(notice_stack.css("h2").map(&:text)).to eq(
      ["Notice from #{community_name}", "Organization notice from #{organization.name}"],
    )
    expect(notice_stack["aria-labelledby"].split).to eq(notice_stack.css("h2").pluck("id"))
    expect(notice_stack.text).to include(site_message, org_message)
    expect(notice_stack.next_element["class"]).to eq("fullscreen-embed-content")
    expect(html.at_css("#fullscreen-body .fullscreen-embed-content").inner_html)
      .to include(fullscreen.processed_html_final)

    notice.update!(placement: "discussion")
    get fullscreen.path

    expect(html.css(".article-notice h2").map(&:text)).to eq(["Notice from #{community_name}"])
    get html.at_css("#comments-modal iframe")["src"]

    expect(response).to have_http_status(:ok)
    expect(html.at_css("#comments-container > .article-notice ~ form.comment-form")).to be_present
    expect(html.at_css(".article-notice h2").text).to eq("Organization notice from #{organization.name}")
  end

  it "renders both distinctly labelled notices on the organization's custom-domain page, site first",
     :aggregate_failures do
    organization = create(:organization, custom_domain: "blog.example.com")
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
    article.update!(organization: organization)
    article.create_site_notice!(message: "A note from the site.", placement: "body")
    organization_notice = article.create_organization_notice!(
      organization: organization,
      message: "See the migration guide.",
      placement: "body",
      link_url: "https://example.com/migration",
      created_at: Time.zone.parse("2026-11-12 10:15:00"),
    )

    get "http://blog.example.com/#{article.slug}"

    expect(response).to have_http_status(:ok)
    expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
    banners = html.css(".article-notice")
    expect(banners.map { |banner| banner.at_css("h2").text }).to eq(
      ["Notice from #{community_name}", "Organization notice from #{organization.name}"],
    )
    labels = banners.pluck("aria-labelledby")
    expect(labels.uniq.size).to eq(2)
    expect(labels).to eq(banners.map { |banner| banner.at_css("h2")["id"] })
    expect(banners.last.at_css("time")["datetime"]).to eq(organization_notice.created_at.utc.iso8601)
    expect(banners.last.at_css("a")["href"]).to eq(organization_notice.link_url)
    expect(banners.last.at_css("a").text).to include("example.com")
    expect(banners.last.at_css("a")["rel"].split).to contain_exactly("nofollow", "ugc")
    expect(html.at_css(".article-notice + #article-body")).to be_present
  end

  it "keeps mixed placements separate and orders two discussion notices site first", :aggregate_failures do
    organization = create(:organization)
    article.update!(organization: organization)
    site_notice = article.create_site_notice!(message: "A note from the site.", placement: "body")
    article.create_organization_notice!(organization: organization, message: "A note from the org.",
                                        placement: "discussion")

    get article.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice + #article-body").previous_element.text).to include(site_notice.message)
    expect(html.at_css("#comments-container .article-notice h3").text)
      .to eq("Organization notice from #{organization.name}")
    expect(html.css(".article-notice").size).to eq(2)

    site_notice.update!(placement: "discussion")
    get "#{article.path}/comments"

    expect(response).to have_http_status(:ok)
    expect(html.css("#comments-container > .article-notice h2").map(&:text)).to eq(
      ["Notice from #{community_name}", "Organization notice from #{organization.name}"],
    )
    expect(html.at_css("#comments-container > .article-notice + form.comment-form")).to be_present
  end

  it "does not render a previous organization's notice after a post changes organizations", :aggregate_failures do
    organization = create(:organization)
    article.update!(organization: organization)
    article.create_organization_notice!(organization: organization, message: "From the former organization.",
                                        placement: "body")
    article.update_columns(organization_id: create(:organization).id)

    get article.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil
  end

  it "leaves out the notice after it is removed", :aggregate_failures do
    notice = article.create_site_notice!(message: "This notice will be removed.", placement: "body")

    get article.path
    expect(html.at_css(".article-notice")).to be_present

    notice.destroy!
    get article.path

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil
  end

  it "does not render a previously attached notice on an unpublished preview", :aggregate_failures do
    article.create_site_notice!(message: "A notice for the published article.", placement: "body")
    article.update_columns(published: false)

    get article.path, params: { preview: article.password }

    expect(response).to have_http_status(:ok)
    expect(html.at_css(".article-notice")).to be_nil
  end
end
