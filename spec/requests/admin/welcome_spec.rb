require "rails_helper"

RSpec.describe "/admin/apps/welcome" do
  context "when the user is not an admin" do
    let(:user) { create(:user) }

    before do
      sign_in user
    end

    it "blocks the request" do
      expect do
        get admin_welcome_index_path
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  context "when the user is a super admin" do
    let(:super_admin) { create(:user, :super_admin) }

    before { sign_in super_admin }

    def article_queries(&block)
      queries = []
      subscriber = lambda do |*, payload|
        queries << payload[:sql] if payload[:sql].include?('FROM "articles"')
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record", &block)
      queries
    end

    it "skips the article lookup when no staff account is configured" do
      allow(Settings::Community).to receive(:staff_user_id).and_return(nil)

      expect(article_queries { get admin_welcome_index_path }).to be_empty
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('rel="next"', 'rel="prev"')
    end

    it "links directly to the thread without pagination when it fits on one page" do
      allow(Settings::Community).to receive(:staff_user_id).and_return(super_admin.id)
      thread = create(:article, user: super_admin, title: "Welcome Thread - Latest")

      get admin_welcome_index_path

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("a[href='#{thread.path}']").text).to eq(thread.title)
      expect(page.css('a[rel="next"], a[rel="prev"]')).to be_empty
    end

    it "pages through only staff welcome threads, newest first with ties broken by ID", :aggregate_failures do
      staff = create(:user)
      allow(Settings::Community).to receive(:staff_user_id).and_return(staff.id)
      now = Time.current
      threads = Array.new(25) do |i|
        slug = "thread-#{i}"
        { user_id: staff.id, title: "Welcome Thread - #{i}", path: "/#{slug}", slug: slug, created_at: now }
      end
      Article.insert_all!(threads)
      older = create(:article, user: staff, title: "Welcome Thread - Earlier", created_at: 1.day.ago)
      create(:article, user: staff, title: "Unrelated post")
      create(:article, user: super_admin, title: "Welcome Thread - Other author")

      queries = article_queries { get admin_welcome_index_path }
      expect(queries.size).to eq(1)
      expect(queries.first).to include('SELECT "articles"."id", "articles"."title", "articles"."path" FROM', "LIMIT")

      first_page = Nokogiri::HTML(response.body)
      expect(first_page.css("a.crayons-card").map(&:text)).to eq(threads.reverse.pluck(:title))
      expect(first_page.at_css('a[rel="prev"]')).to be_nil

      get first_page.at_css('a[rel="next"]')["href"]
      last_page = Nokogiri::HTML(response.body)
      expect(last_page.css("a.crayons-card").map(&:text)).to eq([older.title])
      expect(last_page.at_css('a[rel="prev"]')["href"]).to eq(admin_welcome_index_path)
      expect(last_page.at_css('a[rel="next"]')).to be_nil
    end

    it "keeps a previous link on an empty later page" do
      allow(Settings::Community).to receive(:staff_user_id).and_return(super_admin.id)

      get admin_welcome_index_path(page: 3)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('a[rel="prev"]')["href"]).to eq(admin_welcome_index_path(page: 2))
      expect(page.at_css('a[rel="next"]')).to be_nil
    end

    it "defaults non-scalar page parameters to the first page" do
      allow(Settings::Community).to receive(:staff_user_id).and_return(super_admin.id)
      thread = create(:article, user: super_admin, title: "Welcome Thread - Safe Page")

      get "#{admin_welcome_index_path}?page[]=2"

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("a[href='#{thread.path}']").text).to eq(thread.title)
    end
  end

  context "when the user is a single resource admin" do
    let(:single_resource_admin) { create(:user, :single_resource_admin, resource: Welcome) }

    before do
      sign_in single_resource_admin
      get admin_welcome_index_path
    end

    it "allows the request" do
      expect(response).to have_http_status(:ok)
    end
  end

  context "when the user is the wrong single resource admin" do
    let(:single_resource_admin) { create(:user, :single_resource_admin, resource: Article) }

    before do
      sign_in single_resource_admin
    end

    it "blocks the request" do
      expect do
        get admin_welcome_index_path
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  # Regression test for https://github.com/forem/forem/issues/14315
  it "renders the editor to create a welcome thread" do
    admin = create(:user, :super_admin)
    sign_in admin
    allow(Settings::Community).to receive(:staff_user_id).and_return(admin.id)

    post admin_welcome_index_path

    expect(response).to have_http_status(:found)
    follow_redirect!
    expect(response.body).to match(/Introduce yourself to the community/)
  end
end
