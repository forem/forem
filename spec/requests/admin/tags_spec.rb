require "rails_helper"

RSpec.describe "/admin/content_manager/tags" do
  let(:super_admin) { create(:user, :super_admin) }
  let(:tag)         { create(:tag) }
  let(:badge)       { create(:badge) }
  let(:user)        { create(:user) }

  let(:params) do
    {
      name: "WWW", supported: true, requires_approval: true,
      wiki_body_markdown: "## In here you'll see WWW posts",
      short_summary: "Everything WWW related ", rules_markdown: "## NO SPAM",
      submission_template: "# <TITLE>\n\n<ARTICLE_BODY>",
      pretty_name: "dubdubdub", bg_color_hex: "#333333",
      text_color_hex: "#ffffff", badge_id: badge.id,
      social_preview_template: "article",
      moderation_instructions: "Custom moderation policy details"
    }
  end
  let(:post_resource) { post admin_tags_path, params: { tag: params } }
  let(:put_resource) { put admin_tag_path(tag.id), params: { tag: params } }

  before do
    sign_in super_admin
  end

  describe "GET /admin/content_manager/tags" do
    it "responds with 200 OK" do
      get admin_tags_path
      expect(response).to have_http_status :ok
    end

    it "batch-resolves moderated status without per-tag N+1 role queries or heavy column hydration" do
      moderated_tag = create(:tag, name: "modtag", taggings_count: 10, wiki_body_markdown: "Heavy wiki")
      unmoderated_tag = create(:tag, name: "plain", taggings_count: 5, rules_markdown: "Heavy rules")
      create(:tag, name: "thirdtag", taggings_count: 1)
      user.add_role(:tag_moderator, moderated_tag)

      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_tags_path
      end

      expect(response).to have_http_status(:ok)
      role_queries = queries.grep(/FROM "roles"/i)
      user_role_join_queries = queries.grep(/FROM "users" INNER JOIN "users_roles"/i)
      tag_row_queries = queries.grep(
        /SELECT "tags"\."id", "tags"\."name", "tags"\."alias_for", "tags"\."taggings_count" FROM "tags"/i,
      )

      expect(role_queries.size).to eq(1)
      expect(user_role_join_queries).to be_empty
      expect(tag_row_queries.size).to eq(1)
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "tags"/i)).to be_empty

      rows = Nokogiri::HTML(response.body).css("tbody tr").to_h do |tr|
        cells = tr.css("td").map { |td| td.text.strip }
        [cells[0], cells[4]]
      end
      expect(rows[moderated_tag.name]).to eq("true")
      expect(rows[unmoderated_tag.name]).to eq("false")
    end

    it "marks all displayed tags as moderated when a class-wide tag_moderator role is assigned" do
      tag_a = create(:tag, name: "taga")
      tag_b = create(:tag, name: "tagb")
      user.add_role(:tag_moderator, Tag)

      get admin_tags_path

      rows = Nokogiri::HTML(response.body).css("tbody tr").to_h do |tr|
        cells = tr.css("td").map { |td| td.text.strip }
        [cells[0], cells[4]]
      end
      expect(rows[tag_a.name]).to eq("true")
      expect(rows[tag_b.name]).to eq("true")
    end

    it "filters tags case-insensitively using the i_cont predicate" do
      create(:tag, name: "ruby")
      create(:tag, name: "python")

      get admin_tags_path, params: { q: { name_i_cont: "RuBy" } }

      expect(response).to have_http_status(:ok)
      html = Nokogiri::HTML(response.body)
      expect(html.at_css('input[name="q[name_i_cont]"]')).to be_present
      tag_names = html.css("tbody tr td:first-child").map { |td| td.text.strip }
      expect(tag_names).to contain_exactly("ruby")
    end

    it "maps the legacy name_cont key onto name_i_cont so old URLs keep the filter" do
      create(:tag, name: "ruby")
      create(:tag, name: "python")

      get admin_tags_path, params: { q: { name_cont: "RuBy" } }

      html = Nokogiri::HTML(response.body)
      expect(html.at_css('input[name="q[name_i_cont]"]')["value"]).to eq("RuBy")
      tag_names = html.css("tbody tr td:first-child").map { |td| td.text.strip }
      expect(tag_names).to contain_exactly("ruby")
    end

    it "prefers an explicit name_i_cont over the legacy name_cont key" do
      create(:tag, name: "ruby")
      create(:tag, name: "python")

      get admin_tags_path, params: { q: { name_cont: "ruby", name_i_cont: "PYTHON" } }

      html = Nokogiri::HTML(response.body)
      expect(html.at_css('input[name="q[name_i_cont]"]')["value"]).to eq("PYTHON")
      tag_names = html.css("tbody tr td:first-child").map { |td| td.text.strip }
      expect(tag_names).to contain_exactly("python")
    end

    it "paginates without COUNT(*) queries and preserves filter params across pages" do
      stub_const("Admin::TagsController::PER_PAGE", 2)
      create(:tag, name: "rubya", taggings_count: 30)
      create(:tag, name: "rubyb", taggings_count: 20)
      create(:tag, name: "rubyc", taggings_count: 10)

      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_tags_path, params: { q: { name_i_cont: "ruby", s: "taggings_count desc" } }
      end

      expect(queries.grep(/SELECT COUNT\(\*\) FROM "tags"/i)).to be_empty

      page1_html = Nokogiri::HTML(response.body)
      expect(page1_html.css("tbody tr td:first-child").map { |td| td.text.strip }).to eq(%w[rubya rubyb])
      next_link = page1_html.at_css('nav.admin-pagination a[rel="next"]')
      expect(next_link["href"]).to include("page=2").and include("name_i_cont")
      expect(page1_html.at_css('nav.admin-pagination a[rel="prev"]')).to be_nil

      get next_link["href"]

      page2_html = Nokogiri::HTML(response.body)
      expect(page2_html.css("tbody tr td:first-child").map { |td| td.text.strip }).to eq(%w[rubyc])
      expect(page2_html.at_css('nav.admin-pagination a[rel="prev"]')).to be_present
      expect(page2_html.at_css('nav.admin-pagination a[rel="next"]')).to be_nil
    end
  end

  describe "GET /admin/content_manager/tags/:id" do
    it "responds with 200 OK" do
      get edit_admin_tag_path(tag.id)
      expect(response).to have_http_status :ok
    end

    it "skips querying users when the tag has no moderators and avoids duplicate exists? queries when moderated" do
      unmoderated_queries = []
      callback = lambda do |target|
        lambda do |_name, _start, _finish, _id, payload|
          next if payload[:name] == "SCHEMA" || payload[:cached]

          target << payload[:sql]
        end
      end

      ActiveSupport::Notifications.subscribed(callback.call(unmoderated_queries), "sql.active_record") do
        get edit_admin_tag_path(tag.id)
      end
      expect(unmoderated_queries.grep(/SELECT "users"\."id", "users"\."username" FROM "users"/i)).to be_empty
      expect(response.body).to include("This tag currently has no moderators.")

      user.add_role(:tag_moderator, tag)
      moderated_queries = []
      ActiveSupport::Notifications.subscribed(callback.call(moderated_queries), "sql.active_record") do
        get edit_admin_tag_path(tag.id)
      end

      expect(moderated_queries.grep(/SELECT "users"\."id", "users"\."username" FROM "users"/i).size).to eq(1)
      expect(moderated_queries.grep(/SELECT 1 AS one FROM "users"/i)).to be_empty
      expect(response.body).to include("@#{user.username}")
    end

    it "renders supported and suggested checkboxes with accessible descriptions" do
      get edit_admin_tag_path(tag.id)

      html = Nokogiri::HTML(response.body)

      supported_box = html.at_css('input[type="checkbox"]#tag_supported')
      expect(supported_box["aria-describedby"]).to eq("tag-supported-description")
      expect(html.css('label[for="tag_supported"] p')).to be_empty
      expect(html.css("p#tag-supported-description.crayons-field__description")).to be_present

      suggested_box = html.at_css('input[type="checkbox"]#tag_suggested')
      expect(suggested_box["aria-describedby"]).to eq("tag-suggested-description")
      expect(html.css('label[for="tag_suggested"] p')).to be_empty
      expect(html.css("p#tag-suggested-description.crayons-field__description")).to be_present
    end
  end

  describe "POST /admin/content_manager/tags" do
    it "creates a new tag" do
      expect do
        post_resource
      end.to change(Tag, :count).by(1)
      expect(response.body).to redirect_to edit_admin_tag_path(Tag.last)
    end

    it "reconciles an existing related tag when a new tag starts as an alias", :aggregate_failures do
      create(:tag, name: "rails")
      organization = create(:organization, related_tag_names: ["ror"])

      sidekiq_perform_enqueued_jobs do
        post admin_tags_path, params: { tag: { name: "ror", alias_for: "rails" } }
      end

      expect(organization.reload.related_tag_names).to eq(["rails"])
      FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
      article = create(:published_article, tag_list: "rails")
      expect(Billboards::RelatedCardSelector.call(article: article.decorate))
        .to have_attributes(organization: organization)
    end
  end

  describe "PUT /admin/content_manager/tags" do
    it "updates Tag" do
      put_resource
      tag.reload
      expect(tag.requires_approval).to eq(params[:requires_approval])
      expect(tag.wiki_body_markdown).to eq(params[:wiki_body_markdown])
      expect(tag.short_summary).to eq(params[:short_summary])
      expect(tag.rules_markdown).to eq(params[:rules_markdown])
      expect(tag.submission_template).to eq(params[:submission_template])
      expect(tag.pretty_name).to eq(params[:pretty_name])
      expect(tag.bg_color_hex).to eq(params[:bg_color_hex])
      expect(tag.text_color_hex).to eq(params[:text_color_hex])
      expect(tag.moderation_instructions).to eq(params[:moderation_instructions])
    end

    it "updates posts when making a tag an alias for another tag" do
      create(:tag, name: "rails")
      article1 = create(:article, tags: "ruby, ror")
      article2 = create(:article, tags: "ror, webdev")
      alias_tag = Tag.find_by(name: "ror")

      sidekiq_perform_enqueued_jobs do
        put admin_tag_path(alias_tag), params: { tag: { alias_for: "rails" } }
      end

      expect(article1.reload.cached_tag_list).to eq "ruby, rails"
      expect(article2.reload.cached_tag_list).to eq "rails, webdev"
    end

    it "moves organizations' related tags to the preferred name when a tag becomes an alias" do
      create(:tag, name: "rails")
      alias_tag = create(:tag, name: "ror")
      organization = create(:organization, related_tag_names: %w[ror rails webdev])

      sidekiq_perform_enqueued_jobs do
        put admin_tag_path(alias_tag), params: { tag: { alias_for: "rails" } }
      end

      expect(organization.reload.related_tag_names).to eq(%w[rails webdev])
    end

    it "disallows updates to name" do
      expect { put_resource }.not_to change { tag.reload.name }
    end

    context "when managing subforem relationships" do
      let!(:subforem1) { create(:subforem) }
      let!(:subforem2) { create(:subforem) }

      before do
        # existing relationship
        tag.subforem_relationships.create!(subforem: subforem1)
      end

      it "creates new subforem relationships for provided subforem_ids" do
        new_ids = [subforem1.id, subforem2.id]
        put admin_tag_path(tag), params: { tag: params.merge(subforem_ids: new_ids.map(&:to_s)) }
        expect(tag.reload.subforem_relationships.pluck(:subforem_id)).to match_array(new_ids)
      end

      it "removes subforem relationships not included in subforem_ids" do
        put admin_tag_path(tag), params: { tag: params.merge(subforem_ids: [subforem2.id.to_s]) }
        expect(tag.reload.subforem_relationships.pluck(:subforem_id)).to eq([subforem2.id])
      end
    end
  end
end
