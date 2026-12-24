require "rails_helper"

RSpec.describe "Tags", :proper_status do
  describe "GET /tags" do
    def fetch_doc(path, **opts)
      get(path, **opts)
      Nokogiri::HTML(response.body)
    end

    def rendered_tag_names(doc)
      doc.css(".js-tag-card").pluck("data-tag-name")
    end

    def sort_links(doc)
      doc.css("[data-testid='tags-sort-nav'] a").pluck("href")
    end

    def create_ranked_tag(name, hotness:, count:, **attrs)
      create(:tag, name: name, taggings_count: count, **attrs).tap { |t| t.update_column(:hotness_score, hotness) }
    end

    def count_tag_queries(&block)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "tags"') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
      queries.size
    end

    it "returns proper page, excludes tags with alias, and sets Surrogate-Key", :aggregate_failures do
      ruby_tag = create(:tag, name: "ruby")
      js_tag = create(:tag, name: "javascript", alias_for: "")
      create(:tag, name: "aliastag", alias_for: "ruby")

      get tags_path
      expect(response.body).to include("Tags", "ruby", "javascript")
      expect(response.body).not_to include("aliastag")
      expect(response.headers["Surrogate-Key"].split).to include("tags", ruby_tag.record_key, js_tag.record_key)
    end

    it "sorts tags by trending, most posts, and A-Z and falls back on invalid sort", :aggregate_failures do
      create_ranked_tag("python", hotness: 50, count: 100)
      create_ranked_tag("javascript", hotness: 10, count: 500)
      create_ranked_tag("go", hotness: 90, count: 20)

      [
        [nil, "Trending", %w[go python javascript], nil],
        ["popular", "Most posts", %w[javascript python go], "popular"],
        ["alphabetical", "A–Z", %w[go javascript python], "alphabetical"],
        ["unknown", "Trending", %w[go python javascript], nil],
      ].each do |sort, label, expected_order, hidden_sort|
        doc = fetch_doc(tags_path, params: { sort: sort, i: "i" }.compact)
        expect(rendered_tag_names(doc)).to eq(expected_order)
        expect(doc.at_css("[data-testid='tags-sort-nav'] a[aria-current='page']").text.strip).to eq(label)
        expect(doc.at_css("#main-content form[role='search'] input[name='sort']")&.attr("value")).to eq(hidden_sort)
        expect(sort_links(doc)).to eq(["/tags", "/tags?sort=popular", "/tags?sort=alphabetical"])
      end
    end

    it "searches tags with preserved query, result count, sorting, and clear controls", :aggregate_failures do
      create_ranked_tag("ruby", hotness: 30, count: 50)
      create_ranked_tag("javascript", hotness: 20, count: 400)
      create_ranked_tag("java", hotness: 80, count: 100)

      doc = fetch_doc(tags_path(q: "  java  ", sort: "popular"))
      expect(doc.at_css("h1").text.strip).to eq("Search results for java")
      expect(doc.at_css("#nav-search")["value"]).to eq("java")
      expect(rendered_tag_names(doc)).to eq(%w[javascript java])
      expect(doc.at_css("[data-testid='tags-search-summary']").text).to include("2 matching tags")
      expect(doc.at_css("#main-content form[role='search']")["action"]).to eq("/tags")
      expect(doc.at_css("[data-testid='tags-clear-search']")["href"]).to eq("/tags?sort=popular")
      expect(sort_links(doc)).to eq(["/tags?q=java", "/tags?q=java&sort=popular", "/tags?q=java&sort=alphabetical"])

      doc = fetch_doc(tags_path(q: "ruby", sort: "alphabetical"))
      expect(rendered_tag_names(doc)).to eq(%w[ruby])
      expect(doc.at_css("[data-testid='tags-search-summary']").text).to include("1 matching tag")

      doc = fetch_doc(tags_path(q: "   "))
      expect(doc.at_css("h1").text.strip).to eq("Tags")
      expect(doc.at_css("[data-testid='tags-search-summary']")).to be_nil
      expect(rendered_tag_names(doc)).to eq(%w[java ruby javascript])
    end

    it "preserves an explicit locale across search, sort, and clear links", :aggregate_failures do
      create_ranked_tag("javascript", hotness: 20, count: 400)
      create_ranked_tag("java", hotness: 80, count: 100)

      doc = fetch_doc(tags_path(locale: "fr", q: "java", sort: "alphabetical"))
      expect(doc.at_css("#main-content form[role='search']")["action"]).to eq("/locale/fr/tags")
      expect(doc.at_css("[data-testid='tags-clear-search']")["href"]).to eq("/locale/fr/tags?sort=alphabetical")
      links = sort_links(doc)
      expect(links).to eq(["", "&sort=popular", "&sort=alphabetical"].map { |s| "/locale/fr/tags?q=java#{s}" })

      doc = fetch_doc(links[1])
      expect(rendered_tag_names(doc)).to eq(%w[javascript java])
      expect(doc.at_css("a[aria-current='page']").text.strip).to eq("Plus de publications")
      expect(doc.at_css("[data-testid='tags-search-summary']").text).to include("2 tags correspondants")

      doc = fetch_doc(tags_path(locale: "fr", q: "missing", sort: "popular"))
      expect(doc.at_css("[data-testid='tags-empty-state']").text).to include("Aucun tag ne correspond à « missing ».")
      expect(doc.at_css("[data-testid='tags-clear-search']")["href"]).to eq("/locale/fr/tags?sort=popular")
      expect(fetch_doc("/locale/xx/tags?sort=popular").at_css("main form[role='search']")["action"]).to eq("/tags")
    end

    it "indicates overflow in one query when search results exceed the display limit", :aggregate_failures do
      now = Time.current
      Tag.insert_all!((1..101).map do |i|
        { name: format("bulktag%03d", i), supported: true, hotness_score: i, created_at: now, updated_at: now }
      end)
      create(:tag, name: "bulktagalias", alias_for: "bulktag001")
      overflow_tag = Tag.find_by!(name: "bulktag101")

      expect(count_tag_queries { get tags_path(q: "bulktag", sort: "alphabetical") }).to eq(1)
      doc = Nokogiri::HTML(response.body)
      expect(rendered_tag_names(doc).size).to eq(TagsController::TAGS_LIMIT)
      expect(response.headers["Surrogate-Key"].split).not_to include(overflow_tag.record_key)
      expect(doc.at_css("[data-testid='tags-search-summary'] span").text.strip).to eq("100+ matching tags")

      overflow_tag.destroy!
      doc = fetch_doc(tags_path(q: "bulktag", sort: "alphabetical"))
      expect(rendered_tag_names(doc).size).to eq(TagsController::TAGS_LIMIT)
      expect(doc.at_css("[data-testid='tags-search-summary'] span").text.strip).to eq("100 matching tags")
    end

    it "renders localized, escaped empty states for no search matches and empty directory", :aggregate_failures do
      doc = fetch_doc(tags_path)
      expect(doc.at_css("[data-testid='tags-empty-state']").text).to include("No tags are available yet.")
      expect(doc.at_css("[data-testid='tags-sort-nav']")).to be_nil
      expect(doc.at_css("[data-testid='tags-clear-search']")).to be_nil

      create(:tag, name: "ruby")
      doc = fetch_doc(tags_path(q: "<b>yeet</b>", sort: "popular"))
      empty_state = doc.at_css("[data-testid='tags-empty-state']")
      expect(empty_state.text).to include('No tags match "<b>yeet</b>".')
      expect(empty_state.at_css("b")).to be_nil
      expect(doc.at_css("#nav-search")["value"]).to eq("<b>yeet</b>")
      expect(doc.at_css("[data-testid='tags-sort-nav']")).to be_nil
      expect(doc.at_css("[data-testid='tags-clear-search']")["href"]).to eq("/tags?sort=popular")
    end

    it "loads tags and badges without duplicate tag queries and respects subforem scoping", :aggregate_failures do
      subforem = create(:subforem, domain: "sub.example.com")
      sub_tag = create_ranked_tag("rust", hotness: 10, count: 120, badge: create(:badge))
      create(:tag_subforem_relationship, tag: sub_tag, subforem: subforem)
      create_ranked_tag("elixir", hotness: 90, count: 900)

      expect(count_tag_queries { get "http://#{subforem.domain}/tags?sort=popular" }).to eq(1)
      expect(rendered_tag_names(Nokogiri::HTML(response.body))).to eq(%w[rust])
    end

    it "displays only published article count on the tag list page" do
      create(:tag, name: "javascript")
      create(:published_article, title: "My Published Article", tag_list: "javascript")
      create(:unpublished_article, title: "My Unpublished Article", tag_list: "javascript")

      get tags_path
      expect(response.body).to include("1 post")
      expect(response.body).not_to include("2 posts")
    end
  end

  describe "GET /tags/bulk" do
    it "returns a JSON representation of matching tags by tag_ids and tag_names", :aggregate_failures do
      tags = create_list(:tag, 3, taggings_count: 10)
      tag_names = tags.first(2).map(&:name)
      tag_ids = tags.last(2).map(&:id)

      get bulk_tags_path, params: { tag_names: tag_names, tag_ids: tag_ids }
      expect(response.parsed_body.pluck("id")).to match_array(tag_ids)
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to match(%r{application/json; charset=utf-8}i)

      get bulk_tags_path, params: { tag_ids: tag_ids }
      expect(response.parsed_body.pluck("id")).to match_array(tag_ids)

      get bulk_tags_path, params: { tag_names: tag_names }
      expect(response.parsed_body.pluck("name")).to match_array(tag_names)
    end
  end

  describe "GET /tags/suggest" do
    it "returns a JSON representation of the top tags and preloads badges in a single query", :aggregate_failures do
      badged_tags = Array.new(2) { create(:tag, badge: create(:badge)) }
      create(:tag)

      badge_queries = []
      callback = lambda do |*, payload|
        badge_queries << payload[:sql] if payload[:sql].include?('FROM "badges"')
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get suggest_tags_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.content_type).to match(%r{application/json; charset=utf-8}i)
      expect(badge_queries.size).to eq(1)
      expect(response.parsed_body.count { |t| t["badge"].present? }).to eq(2)

      response_tag = response.parsed_body.detect { |t| t["name"] == badged_tags.first.name }
      expect(response_tag).to include("rules_html", "short_summary", "bg_color_hex", "badge")
      expect(response_tag["badge"]).to have_key("badge_image")
    end
  end

  describe "GET /t/:tag/edit" do
    let(:tag)                  { create(:tag) }
    let(:another_tag)          { create(:tag) }
    let(:unauthorized_user)    { create(:user, :without_profile, profile_image: nil) }
    let(:tag_moderator)        { create(:user, :without_profile, profile_image: nil) }
    let(:super_admin)          { create(:user, :super_admin, :without_profile, profile_image: nil) }

    before do
      allow(Settings::General).to receive(:suggested_tags).and_return(%w[beginners javascript career])
    end

    it "does not allow not logged-in users" do
      get "/t/#{tag}/edit"
      expect(response).to redirect_to("/magic_links/new")
    end

    it "does not allow users who are not tag moderators" do
      sign_in unauthorized_user
      get "/t/#{tag}/edit"
      expect(response).to have_http_status(:not_found)
    end

    it "allows super admins and prefills black only for uncolored tags", :aggregate_failures do
      colored_tag = create(:tag, bg_color_hex: "#0000ff")
      sign_in super_admin

      get "/t/#{tag}/edit"
      expect(response.body).to include(I18n.t("views.tags.edit.help"))
      expect(response.body).to include('name="tag[bg_color_hex]" id="tag_bg_color_hex" value="#000000"')

      get "/t/#{colored_tag}/edit"
      expect(response.body).to include('name="tag[bg_color_hex]" id="tag_bg_color_hex" value="#0000ff"')
    end

    context "when user is a tag moderator" do
      it "allows authorized tag moderators and forbids editing another tag", :aggregate_failures do
        tag_moderator.add_role(:tag_moderator, tag)
        sign_in tag_moderator

        get "/t/#{tag}/edit"
        expect(response.body).to include(I18n.t("views.tags.edit.help"))

        get "/t/#{another_tag}/edit"
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "UPDATE /tags" do
    valid_params = { tag: { text_color_hex: "", bg_color_hex: "" } }
    let(:tag)                  { create(:tag) }
    let(:another_tag)          { create(:tag) }
    let(:unauthorized_user)    { create(:user, :without_profile, profile_image: nil) }
    let(:tag_moderator)        { create(:user, :without_profile, profile_image: nil) }
    let(:super_admin)          { create(:user, :super_admin, :without_profile, profile_image: nil) }

    it "does not allow not logged-in users" do
      patch "/tag/#{tag.id}"
      expect(response).to redirect_to("/magic_links/new")
    end

    it "does not allow unauthorized users" do
      sign_in unauthorized_user
      patch "/tag/#{tag.id}"
      expect(response).to have_http_status(:not_found)
    end

    it "allows super admins to persist submitted colors", :aggregate_failures do
      sign_in super_admin
      patch "/tag/#{tag.id}", params: valid_params
      expect(response).to redirect_to("/t/#{tag}/edit")

      patch "/tag/#{tag.id}", params: { tag: { text_color_hex: "", bg_color_hex: "#000000" } }
      expect(response).to redirect_to("/t/#{tag}/edit")
      expect(tag.reload.bg_color_hex).to eq("#000000")
    end

    context "when user is a tag moderator" do
      before do
        tag_moderator.add_role(:tag_moderator, tag)
        sign_in tag_moderator
      end

      it "allows authorized tag moderators to update a tag and updates updated_at", :aggregate_failures do
        tag.update_column(:updated_at, 2.weeks.ago)
        patch "/tag/#{tag.id}", params: valid_params
        expect(response).to redirect_to("/t/#{tag}/edit")
        expect(tag.reload.updated_at).to be > 1.minute.ago

        patch("/tag/#{another_tag.id}", params: valid_params)
        expect(response).to have_http_status(:not_found)
      end

      it "displays proper error messages" do
        invalid_text_color_hex = "udjsadasfkdjsa"
        patch "/tag/#{tag.id}", params: {
          tag: { text_color_hex: invalid_text_color_hex, bg_color_hex: "" }
        }
        expect(response.body).to include("Text color hex is invalid")
      end
    end
  end
end
