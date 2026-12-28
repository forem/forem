require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Organization directory" do
  before_all { RequestStore.clear! }

  directory_org_keys = %i[
    name slug summary tag_line directory_intro directory_categories
    directory_featured directory_priority verified
  ].freeze

  # Directory listing specs only query Organization columns and never upload avatars;
  # insert_all! skips per-record CarrierWave setup while preview specs keep the factory.
  def insert_directory_org(**attrs)
    now = Time.current
    slug = attrs.fetch(:slug, "org-#{SecureRandom.hex(6)}")
    row = {
      name: attrs.fetch(:name, "Org #{slug}"), slug: slug, secret: SecureRandom.hex(50),
      summary: attrs.fetch(:summary, "Summary for #{slug}"), tag_line: attrs[:tag_line],
      directory_intro: attrs[:directory_intro], directory_categories: attrs.fetch(:directory_categories, []),
      directory_featured: attrs[:directory_featured], directory_priority: attrs.fetch(:directory_priority, 0),
      verified: attrs.fetch(:verified, false), created_at: now, updated_at: now
    }
    Organization.find(Organization.insert_all!([row], returning: %i[id]).rows.first.first)
  end

  define_method(:create) do |name, *traits, **options|
    if name == :organization && traits.empty? && !options.delete(:use_factory) &&
        (options.keys - directory_org_keys).empty?
      return insert_directory_org(**options)
    end

    super(name, *traits, **options)
  end

  describe "GET /orgs/:slug/preview" do
    let_it_be(:org, refind: true) { create(:organization, use_factory: true) }

    after { FeatureFlag.disable(:org_readme, FeatureFlag::Actor[org]) }

    it "renders the main Showcase page and visible tab" do
      create(:page, organization: org, slug: "#{org.slug}/intro", title: "Overview",
                    show_in_navigation: true, body_markdown: "A **featured project**")
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])

      get organization_directory_preview_path(org.slug)
      expect(response).to have_http_status(:ok)
      html = Nokogiri::HTML.fragment(response.body)
      expect(html.at_css(".org-dir-preview__body strong").text).to eq("featured project")
      expect(html.css(".org-dir-preview__tabs span").map(&:text)).to eq(["Overview", "All Posts"])
    end

    it "routes the cover image and avatar through the image optimizer", :aggregate_failures do
      org.update!(cover_image: fixture_file_upload("800x600.png", "image/png"))
      create(:page, organization: org, slug: "#{org.slug}/intro", title: "Overview")
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])
      allow(Images::Optimizer).to receive(:call).and_wrap_original do |_original, url, **opts|
        "https://media.example/w_#{opts[:width]}/#{File.basename(url)}"
      end

      get organization_directory_preview_path(org.slug)

      expect(response).to have_http_status(:ok)
      expect(Images::Optimizer).to have_received(:call)
        .with(a_string_including("organization/cover_image/#{org.id}"), hash_including(width: 760))
      expect(Images::Optimizer).to have_received(:call)
        .with(org.profile_image_url, hash_including(width: 90, height: 90, crop: "crop", never_imagga: true))
      html = Nokogiri::HTML.fragment(response.body)
      expect(html.at_css(".org-dir-preview__cover")["src"]).to start_with("https://media.example/w_760/")
      expect(html.at_css(".org-dir-preview__header img")["src"]).to start_with("https://media.example/w_90/")
    end

    it "renders the custom preview in a hardened sandboxed iframe with cache headers", :aggregate_failures do
      create(:page, organization: org, slug: "#{org.slug}/intro")
      preview_page = create(:page, organization: org, slug: "#{org.slug}/embed/preview",
                                   template: "embed_html", body_html: "<p>Showcase demo</p>")
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])

      get organization_directory_preview_path(org.slug)
      fragment = Nokogiri::HTML.fragment(response.body)
      wrapper = fragment.at_css('[data-sandboxed-embed="true"]')
      expect(wrapper).to be_present
      frame = wrapper.at_css("iframe")
      expect(%w[width height sandbox].map { |attribute| frame[attribute] })
        .to eq(%w[640 420 allow-scripts])
      expect(frame.key?("credentialless")).to be(true)
      expect(frame["referrerpolicy"]).to eq("no-referrer")
      expect(frame["allow"]).to eq(PageTag::IFRAME_ALLOW_POLICY)
      document = Nokogiri::HTML(frame["srcdoc"])
      expect(document.at_css("meta[http-equiv='Content-Security-Policy']")["content"]).to include("default-src 'none'")
      expect(document.at_css("body p").text).to eq("Showcase demo")
      expect(response.headers["Surrogate-Key"]).to include(org.record_key, "show-page-#{preview_page.slug}")
    end

    it "falls back to markdown preview when org members are suspended or unverified under global org_readme",
       :aggregate_failures do
      create(:page, organization: org, slug: "#{org.slug}/intro", body_markdown: "Safe **markdown**")
      create(:page, organization: org, slug: "#{org.slug}/embed/preview",
                    template: "embed_html", body_html: "<p>Untrusted HTML</p>")
      member = create(:user, :without_profile, profile_image: nil)
      create(:organization_membership, user: member, organization: org, type_of_user: "admin")
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])
      member.add_role(:suspended)

      get organization_directory_preview_path(org.slug)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML.fragment(response.body).at_css("iframe")).to be_nil
      expect(response.body).to include("Safe")

      member.remove_role(:suspended)
      FeatureFlag.enable(:org_readme)
      get organization_directory_preview_path(org.slug)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML.fragment(response.body).at_css("iframe")).to be_nil

      org.update!(verified: true)
      get organization_directory_preview_path(org.slug)
      expect(Nokogiri::HTML.fragment(response.body).at_css("iframe")).to be_present
    ensure
      FeatureFlag.disable(:org_readme)
    end

    it "returns no content for an organization with a page and no Showcase flag" do
      create(:page, organization: org, slug: "#{org.slug}/intro")
      get organization_directory_preview_path(org.slug)
      expect(response).to have_http_status(:no_content)
    end

    it "returns no content for an enabled organization without pages" do
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])
      get organization_directory_preview_path(org.slug)
      expect(response).to have_http_status(:no_content)
    end

    it "returns not found for an unknown slug" do
      get organization_directory_preview_path("missing-org")
      expect(response).to have_http_status(:not_found)
    end
  end

  it "discovers existing verified profiles and public showcases without requiring directory fields",
     :aggregate_failures do
    verified = create(:organization, verified: true)
    showcase = create(:organization)
    both = create(:organization, verified: true)
    page_only = create(:organization)
    flag_only = create(:organization, directory_intro: "Optional listing fields")
    [showcase, both, page_only].each { |org| create(:page, organization: org, slug: "#{org.slug}/readme") }
    [showcase, both, flag_only].each { |org| FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org]) }

    get organization_directory_path

    expect(response).to have_http_status(:ok)
    cards = Nokogiri::HTML(response.body).css("[data-directory-card]")
    paths = cards.map { |card| card.at_css("a")["href"] }
    expect(paths.first(3)).to contain_exactly(verified.path, showcase.path, both.path)
    expect(paths.last(2)).to contain_exactly(page_only.path, flag_only.path)
    expect(cards.count { |card| card["data-showcase"] == "true" }).to eq(2)
    expect(cards.count { |card| card["data-verified"] == "true" }).to eq(2)
    both_card = cards.detect { |card| card.at_css("a")["href"] == both.path }
    expect(both_card.at_css(".org-dir-card__identity [aria-label='Verified']")).to be_present
    expect(both_card.at_css(".org-dir-card__footer").text).not_to include("Showcase")
    expect(both_card.at_css(".org-dir-card__footer").text).not_to include("Verified")
    expect(cards.count { |card| card.at_css(".org-dir-card__verified") }).to eq(2)
  end

  it "applies featured overrides before verified and Showcase status" do
    forced = create(:organization, directory_featured: true)
    automatic = create(:organization, verified: true, directory_featured: nil)
    verified = create(:organization, verified: true, directory_featured: false)
    showcase = create(:organization, directory_featured: false)
    create(:page, organization: showcase, slug: "#{showcase.slug}/readme")
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[showcase])

    get organization_directory_path
    html = Nokogiri::HTML(response.body)
    expect(html.css("[aria-labelledby='directory-featured'] [data-directory-card] a").pluck("href"))
      .to contain_exactly(forced.path, automatic.path)
    expect(html.css("[aria-labelledby='directory-remaining'] [data-directory-card] a").pluck("href"))
      .to contain_exactly(verified.path, showcase.path)
  end

  it "finds ordinary profiles even when no organization qualifies for elevation" do
    organization = create(:organization, slug: "directoryexample")
    get organization_directory_path, params: { q: "directoryexample" }
    cards = Nokogiri::HTML(response.body).css("[data-directory-card]")
    expect(cards.map { |card| card.at_css("a")["href"] }).to eq([organization.path])
  end

  it "lists uncategorized organizations and filters the list with featured matches first" do
    ordinary = create(:organization, name: "A Database", directory_categories: ["data_databases"])
    featured = create(
      :organization, name: "Z Database", directory_featured: true, directory_categories: ["data_databases"]
    )
    unrelated = create(:organization, verified: true, directory_categories: ["security"])
    unassigned = create(:organization)

    get organization_directory_path
    html = Nokogiri::HTML(response.body)
    entries = html.css("[data-directory-card] a").pluck("href")
    expect(entries.first(2)).to contain_exactly(featured.path, unrelated.path)
    expect(entries.last(2)).to contain_exactly(ordinary.path, unassigned.path)
    expect(html.at_css(".org-dir-section h2").text).to eq("Featured")

    get organization_directory_path, params: { category: "data_databases" }
    html = Nokogiri::HTML(response.body)
    expect(html.css("[data-directory-card] a").pluck("href")).to eq([featured.path, ordinary.path])
    expect(html.at_css(".org-dir-pills [aria-current=page]").text).to eq("Data & Databases")

    get organization_directory_path, params: { category: "data_databases", status: "verified" }
    expect(Nokogiri::HTML(response.body).css("[data-directory-card]")).to be_empty
  end

  it "shows all category labels and finds the organization under each category" do
    categories = %w[security mobile]
    org = create(:organization, directory_categories: categories)
    get organization_directory_path
    card = Nokogiri::HTML(response.body).at_css("#organization_#{org.id}")
    expect(card["data-category"].split).to eq(categories)
    expect(card.css(".org-dir-meta .org-dir-category").map(&:text)).to eq(%w[Security Mobile])

    categories.each do |category|
      get organization_directory_path(category: category)
      card = Nokogiri::HTML(response.body).at_css("#organization_#{org.id}")
      expect(card).to be_present
      expect(card.css(".org-dir-category")).to be_empty
    end
  end

  it "preserves search and status when selecting or clearing a category" do
    database = create(:organization, name: "Signal Database", verified: true, directory_categories: ["data_databases"])
    create(:organization, name: "Signal API", verified: true, directory_categories: ["apis_integration"])
    create(:organization, name: "Signal Web", directory_categories: ["web_frontend"])
    create(:organization, name: "Other Mobile", verified: true, directory_categories: ["mobile"])

    get organization_directory_path(q: "Signal", status: "verified")
    html = Nokogiri::HTML(response.body)
    pills = html.css(".org-dir-pills a")
    expect(pills.map(&:text)).to contain_exactly("All categories", "APIs & Integration", "Data & Databases")

    get pills.detect { |link| link.text == "Data & Databases" }["href"]
    html = Nokogiri::HTML(response.body)
    expect(html.css("[data-directory-card] a").pluck("href")).to eq([database.path])
    expect(html.at_css(".org-dir-tabs [aria-current=page]").text).to include("Verified")
    expect(html.at_css(".org-dir-pills [aria-current=page]").text).to eq("Data & Databases")
    expect(html.at_css("form input[name=category]")["value"]).to eq("data_databases")
    expect(html.at_css(".org-dir-tabs a")["href"])
      .to eq(organization_directory_path(q: "Signal", category: "data_databases"))
    expect(html.at_css(".org-dir-pills a")["href"]).to eq(organization_directory_path(q: "Signal", status: "verified"))
  end

  it "uses existing profile copy for cards without a directory intro" do
    curated = create(:organization, directory_intro: "Directory introduction", summary: "Profile summary")
    legacy = create(:organization, summary: "Existing summary", tag_line: "Existing tagline")
    minimal = create(:organization, summary: nil, tag_line: "Tagline only")

    get organization_directory_path
    cards = Nokogiri::HTML(response.body).css("[data-directory-card] a").to_h do |link|
      [link["href"], link.at_css("p")&.text]
    end
    expect(cards).to include(curated.path => "Directory introduction", legacy.path => "Existing summary",
                             minimal.path => "Tagline only")
  end

  it "includes page owners when showcases are enabled globally without auto-elevating unverified orgs",
     :aggregate_failures do
    owner = create(:organization)
    create(:page, organization: owner, slug: "#{owner.slug}/readme")
    create(:organization)
    FeatureFlag.enable(:org_readme)

    get organization_directory_path(status: "showcase")
    html = Nokogiri::HTML(response.body)
    expect(html.css("[data-showcase=true] a").pluck("href")).to eq([owner.path])
    expect(html.css("[aria-labelledby='directory-featured'] [data-directory-card]")).to be_empty
  ensure
    FeatureFlag.disable(:org_readme)
  end

  it "finds fallback card text in summaries and taglines" do
    summary = create(:organization, summary: "Observability tools")
    tagline = create(:organization, summary: nil, tag_line: "Observability community")
    create(:organization)

    get organization_directory_path(q: "observability")
    expect(Nokogiri::HTML(response.body).css("[data-directory-card] a").pluck("href"))
      .to contain_exactly(summary.path, tagline.path)
  end

  it "orders Featured and More organizations by priority before name and hides negative priority" do
    low_featured = create(:organization, name: "Alpha Featured", directory_featured: true, directory_priority: 10)
    high_featured = create(:organization, name: "Zulu Featured", directory_featured: true, directory_priority: 90)
    create(:organization, name: "Alpha", directory_priority: -5)
    ordinary = create(:organization, name: "Bravo")
    high = create(:organization, name: "Zulu", directory_priority: 50)

    get organization_directory_path
    html = Nokogiri::HTML(response.body)
    featured_links = html.css("[aria-labelledby='directory-featured'] [data-directory-card] a")
    expect(featured_links.pluck("href")).to eq([high_featured.path, low_featured.path])
    links = html.css("[aria-labelledby='directory-remaining'] [data-directory-card] a")
    expect(links.pluck("href")).to eq([high.path, ordinary.path])
  end

  it "rejects malformed continuation cursors" do
    ["", "123:Name", "abc:1:Name", "+1:1:Name", "1000000000:1:Name", "0:-1:Name",
     "0:1234567890123456789:Name", "0:1:", "0:1: "].each do |cursor|
      get organization_directory_path(continuation: cursor)
      expect(response).to have_http_status(:bad_request)
    end
  end

  it "continues the filtered directory in stable order and offers bounded pages without JavaScript",
     :aggregate_failures do
    stub_const("OrganizationDirectoryController::BATCH_SIZE", 2)
    featured = create(:organization, directory_featured: true, directory_categories: ["security"])
    matching = [["Zulu", 50], ["bravo:one", 10], ["Bravo:one", 10], ["Alpha", 0], ["Delta", 0]].map do |name, priority|
      create(:organization, name: name, directory_priority: priority, directory_categories: ["security"])
    end
    create(:organization, name: "Hidden", directory_priority: -5, directory_categories: ["security"])
    create(:organization, name: "Charlie", directory_categories: ["mobile"])

    get organization_directory_path(category: "security")
    html = Nokogiri::HTML(response.body)
    paths = html.css("[data-directory-card] a").pluck("href")
    expect(paths).to eq([featured.path, *matching.first(2).map(&:path)])
    next_url = html.at_css("org-directory-more a")["href"]

    2.times do
      get html.at_css("org-directory-more")["data-src"]
      expect(response.body).not_to include("<main")
      expect(response).to have_http_status(:ok)
      html = Nokogiri::HTML.fragment(response.body)
      paths.concat(html.css("[data-directory-card] a").pluck("href"))
    end
    expect(html.at_css("org-directory-more")).to be_nil
    expect(paths).to eq([featured.path, *matching.map(&:path)])

    get next_url
    html = Nokogiri::HTML(response.body)
    expect(html.at_css("#directory-remaining + span").text).to eq(matching.size.to_s)
    expect(html.css("main [data-directory-card] a").pluck("href")).to eq(matching[2, 2].map(&:path))

    get html.at_css("org-directory-more a")["href"]
    html = Nokogiri::HTML(response.body)
    expect(html.css("main [data-directory-card] a").pluck("href")).to eq([matching.last.path])
    expect(html.at_css("org-directory-more")).to be_nil
  end

  it "aggregates status tab counts in a single FILTER query and caches showcase metadata across requests",
     :aggregate_failures do
    memory_store = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(memory_store)

    stub_const("OrganizationDirectoryController::BATCH_SIZE", 1)
    verified = create(:organization, verified: true, directory_categories: ["security"])
    showcase = create(:organization, directory_categories: ["security"])
    both = create(:organization, verified: true, directory_categories: ["security"])
    create(:organization, directory_categories: ["security"])
    create(:organization, directory_categories: ["security"])

    [showcase, both].each do |org|
      create(:page, organization: org, slug: "#{org.slug}/readme")
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[org])
    end
    create(:page, organization: showcase, slug: "#{showcase.slug}/embed/preview",
                  template: "embed_html", body_html: "<p>Preview</p>")

    queries = []
    callback = lambda do |*, payload|
      next if payload[:name] == "SCHEMA"

      queries << payload[:sql]
    end

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      get organization_directory_path(category: "security")
    end

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    tab_text = html.css(".org-dir-tabs a").map { |tab| tab.text.squish }
    expect(tab_text).to include("All 5", "Showcase 2", "Verified 2")

    count_queries = queries.select { |sql| sql.include?('FROM "organizations"') && sql.include?("COUNT(*)") }
    filter_count_queries = count_queries.select { |sql| sql.include?("FILTER (WHERE") }
    expect(filter_count_queries.size).to eq(1)
    # 1 FILTER status-count query + 1 ordinary_count query (instead of 3 status counts + 1 ordinary_count)
    expect(count_queries.size).to eq(2)

    more_src = html.at_css("org-directory-more")["data-src"]
    queries.clear

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      get more_src
    end

    expect(response).to have_http_status(:ok)
    expect(queries.select { |sql| sql.include?('FROM "pages"') }).to be_empty
    expect(verified).to be_present
  end

  describe "Following view" do
    let_it_be(:member, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:other_member, refind: true) { create(:user, :without_profile, profile_image: nil) }

    it "falls back to all organizations without showing a Following tab when signed out", :aggregate_failures do
      org = create(:organization, name: "Public Org")

      get organization_directory_path(status: "following")

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Control"]).not_to eq("no-store")
      html = Nokogiri::HTML(response.body)
      expect(html.css("nav.org-dir-tabs a").map { |tab| tab.text.squish }).to eq(["All 1", "Showcase 0", "Verified 0"])
      expect(html.at_css("nav.org-dir-tabs [aria-current='page']").text.squish).to eq("All 1")
      expect(html.css("[data-directory-card] a").pluck("href")).to eq([org.path])
    end

    context "when signed in" do
      around { |example| I18n.with_locale(I18n.default_locale) { example.run } }

      before { sign_in member }

      it "filters followed orgs with single-query counts, no-store caching, categories, and pagination",
         :aggregate_failures do
        stub_const("OrganizationDirectoryController::BATCH_SIZE", 1)
        followed_featured = create(:organization, name: "Alpha Org", verified: true, directory_categories: ["security"])
        followed_first = create(:organization, name: "Bravo Org", directory_categories: ["mobile"])
        followed_second = create(:organization, name: "Charlie Org", directory_categories: ["mobile"])
        hidden_followed = create(:organization, name: "Hidden Org", directory_priority: -5)
        blocked_org = create(:organization, name: "Blocked Org", directory_categories: ["data_databases"])
        unfollowed = create(:organization, name: "Delta Org", directory_categories: ["data_databases"])

        [followed_featured, followed_first, followed_second, hidden_followed, blocked_org].each { |o| member.follow(o) }
        Follow.find_by!(follower: member, followable: blocked_org).update!(blocked: true)
        other_member.follow(unfollowed)

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get organization_directory_path }

        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
        html = Nokogiri::HTML(response.body)
        expect(html.css("nav.org-dir-tabs a").map { |tab| tab.text.squish })
          .to eq(["All 5", "Showcase 0", "Verified 1", "Following 3"])
        count_queries = queries.select { |sql| sql.include?('FROM "organizations"') && sql.include?("COUNT(*)") }
        expect(count_queries.count { |sql| sql.include?("FILTER (WHERE") }).to eq(1)
        expect(count_queries.size).to eq(2)
        expect(queries.grep(/\bFROM\s+"?follows"?\b/i).size).to eq(1)

        queries.clear
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get organization_directory_path(status: "following")
        end
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
        expect(queries.grep(/\bFROM\s+"?follows"?\b/i).size).to eq(1)
        html = Nokogiri::HTML(response.body)
        expect(html.at_css("nav.org-dir-tabs [aria-current='page']").text.squish).to eq("Following 3")
        expect(html.at_css("form input[name='status']")["value"]).to eq("following")
        expect(html.css(".org-dir-pills a").map(&:text)).to eq(["All categories", "Security", "Mobile"])
        expect(html.css("[data-directory-card] a").pluck("href")).to eq([followed_featured.path, followed_first.path])

        get html.at_css("org-directory-more")["data-src"]
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
        expect(Nokogiri::HTML.fragment(response.body).css("[data-directory-card] a").pluck("href"))
          .to eq([followed_second.path])

        get organization_directory_path(status: "following", category: "security")
        expect(Nokogiri::HTML(response.body).css("[data-directory-card] a").pluck("href"))
          .to eq([followed_featured.path])
      end

      it "shows contextual empty states with recovery links and skips follows queries when following none",
         :aggregate_failures do
        create(:organization, name: "Signal Tools", directory_categories: ["developer_tools"])

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get organization_directory_path
          get organization_directory_path(status: "following")
        end
        expect(queries.grep(/\bFROM\s+"?follows"?\b/i)).to be_empty
        empty = Nokogiri::HTML(response.body).at_css(".org-dir-empty")
        expect(empty.text).to include(I18n.t("directory.empty_following"), I18n.t("directory.empty_following_hint"))
        expect(empty.at_css("a")["href"]).to eq(organization_directory_path)

        get organization_directory_path(status: "following", q: "Signal")
        links = Nokogiri::HTML(response.body).css(".org-dir-empty a").to_h { |a| [a.text.strip, a["href"]] }
        expect(links).to eq(
          I18n.t("directory.show_all_following") => organization_directory_path(status: "following"),
          I18n.t("directory.show_all_matching") => organization_directory_path(q: "Signal"),
        )

        get organization_directory_path(status: "following", q: "NoSuchOrg")
        links = Nokogiri::HTML(response.body).css(".org-dir-empty a").to_h { |a| [a.text.strip, a["href"]] }
        expect(links).to eq(
          I18n.t("directory.show_all_following") => organization_directory_path(status: "following"),
          I18n.t("directory.reset") => organization_directory_path,
        )
      end

      %w[fr pt].each do |locale|
        it "preserves the #{locale} locale across tabs, forms, categories, pagination, and empty links",
           :aggregate_failures do
          stub_const("OrganizationDirectoryController::BATCH_SIZE", 1)
          member.follow(create(:organization, name: "Alpha Org", directory_categories: ["security"]))
          member.follow(create(:organization, name: "Bravo Org", directory_categories: ["security"]))

          get "/locale/#{locale}/orgs"
          html = Nokogiri::HTML(response.body)
          expect(html.at_css("form.org-dir-inputs")["action"]).to eq("/locale/#{locale}/orgs")
          following_tab = html.css("nav.org-dir-tabs a").last
          expect(following_tab.text.squish).to eq("#{I18n.t('directory.following', locale: locale)} 2")
          expect(following_tab["href"]).to eq("/locale/#{locale}/orgs?status=following")

          get following_tab["href"]
          filtered = Nokogiri::HTML(response.body)
          expect(filtered.at_css(".org-dir-pills a[data-category='security']")["href"])
            .to eq("/locale/#{locale}/orgs?category=security&status=following")
          expect(filtered.at_css("org-directory-more a")["href"]).to start_with("/locale/#{locale}/orgs?continuation=")
          expect(filtered.at_css("org-directory-more")["data-src"])
            .to start_with("/locale/#{locale}/orgs?continuation=")

          get "/locale/#{locale}/orgs?status=following&q=NoMatch"
          expect(Nokogiri::HTML(response.body).css(".org-dir-empty a").pluck("href"))
            .to eq(["/locale/#{locale}/orgs?status=following", "/locale/#{locale}/orgs"])
        end
      end

      it "does not propagate unsupported locale path segments into directory links", :aggregate_failures do
        get "/locale/es/orgs"
        html = Nokogiri::HTML(response.body)
        expect(html.at_css("form.org-dir-inputs")["action"]).to eq(organization_directory_path)
        expect(html.css("nav.org-dir-tabs a").last["href"]).to eq(organization_directory_path(status: "following"))
      end
    end
  end
end
