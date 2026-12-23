require "rails_helper"

RSpec.describe "Organizations Members" do
  let(:organization) { create(:organization) }
  let(:active_user1) { create(:user) }
  let(:active_user2) { create(:user) }
  let(:pending_user) { create(:user) }

  before do
    create(:organization_membership, user: active_user1, organization: organization, type_of_user: "admin")
    create(:organization_membership, user: active_user2, organization: organization, type_of_user: "member")
    create(:organization_membership, user: pending_user, organization: organization, type_of_user: "pending")
  end

  describe "GET /:slug/members" do
    it "returns only active members (excludes pending)" do
      get organization_members_path(slug: organization.slug)
      expect(response).to have_http_status(:success)

      members = assigns(:members)
      expect(members.count).to eq(2)
      expect(members.pluck(:id)).to contain_exactly(active_user1.id, active_user2.id)
      expect(members.pluck(:id)).not_to include(pending_user.id)
    end

    it "returns JSON with only active members and selects only id, name, and username", :aggregate_failures do
      user_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        user_queries << payload[:sql] if payload[:sql].include?('FROM "users"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get organization_members_path(slug: organization.slug), as: :json
      end
      expect(response).to have_http_status(:success)

      json = response.parsed_body
      expect(json.count).to eq(2)
      expect(json).to contain_exactly(
        { "id" => active_user1.id, "name" => active_user1.name, "username" => active_user1.username },
        { "id" => active_user2.id, "name" => active_user2.name, "username" => active_user2.username },
      )
      expect(user_queries).not_to be_empty
      expect(user_queries).to all(
        include('"users"."id"', '"users"."name"', '"users"."username"')
          .and(exclude('"users".*', "encrypted_password")),
      )
    end

    it "returns 404 for non-existent organization slug" do
      get organization_members_path(slug: "non-existent-org")
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 for non-existent organization slug in JSON format" do
      get organization_members_path(slug: "non-existent-org"), as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /:slug/members writers and search" do
    let(:active_user1) { create(:user, name: "Ada Lovelace", username: "ada_writes") }
    let(:active_user2) { create(:user, name: "Grace Hopper") }
    let(:tabs) { "[data-testid='org-members-controls'] .crayons-tabs__item" }
    let(:names) { ".member-item .crayons-subtitle-3" }
    let(:search_form) { "#main-content form[role='search']" }

    def doc
      Nokogiri::HTML(response.body)
    end

    def texts(selector)
      doc.css(selector).map { |node| node.text.strip }
    end

    before do
      create_list(:published_article, 2, user: active_user2, organization: organization, tag_list: "")
      create(:published_article, user: active_user1, organization: organization, tag_list: "")
      create(:unpublished_article, user: active_user1, organization: organization, tag_list: "")
      create(:published_article, user: pending_user, organization: organization, tag_list: "")
    end

    it "lists members who write for the organization, most published posts first", :aggregate_failures do
      spammer = create(:user, name: "Spam Bot")
      create(:organization_membership, user: spammer, organization: organization, type_of_user: "member")
      create_list(:published_article, 3, user: spammer, organization: organization, tag_list: "")
      spammer.add_role(:spam)
      get organization_members_path(slug: organization.slug, filter: "writers")

      expect(texts(names)).to eq(["Grace Hopper", "Ada Lovelace"])
      expect(texts("[data-testid='org-member-post-count']")).to eq(["2 posts", "1 post"])
      expect(texts(tabs)).to eq(["All members (3)", "Writers (2)"])
      expect(doc.css(tabs).pluck("aria-current")).to eq([nil, "page"])
      expect(doc.at_css("[data-testid='org-members-back']")["href"]).to eq("/#{organization.slug}")
    end

    it "counts only posts on the current subforem" do
      create(:subforem, domain: "www.example.com")
      other_subforem = create(:subforem, domain: "other.com")
      create_list(:published_article, 2, user: active_user1, organization: organization, subforem: other_subforem)
      get organization_members_path(slug: organization.slug, filter: "writers")
      expect(texts("[data-testid='org-member-post-count']")).to eq(["2 posts", "1 post"])
    end

    it "searches members by name or username and keeps the active view", :aggregate_failures do
      get organization_members_path(slug: organization.slug, q: " ADA_ ", filter: "writers")

      expect(texts(names)).to eq(["Ada Lovelace"])
      expect(texts(tabs)).to eq(["All members (1)", "Writers (1)"])
      expect(doc.at_css("[data-testid='org-members-search-summary']").text).to include("1 member matches “ADA_”")
      expect(doc.css("#{search_form} input").to_h { |input| [input["name"], input["value"]] })
        .to eq("filter" => "writers", "q" => "ADA_")

      get organization_members_path(slug: organization.slug, q: "a_a")
      expect(texts(names)).to be_empty # unescaped, `%a_a%` would match "Ada"

      get organization_members_path(slug: organization.slug, q: "Hopper", filter: "unknown")
      expect(texts(names)).to eq(["Grace Hopper"])
      expect(doc.css(tabs).first["aria-current"]).to eq("page")
    end

    it "preserves the locale prefix and translates the member views", :aggregate_failures do
      get organization_members_path(slug: organization.slug, locale: "fr", q: "ada")

      base = "/locale/fr/#{organization.slug}/members"
      expect(doc.at_css(search_form)["action"]).to eq(base)
      expect(doc.css(tabs).pluck("href")).to eq(["#{base}?q=ada", "#{base}?filter=writers&q=ada"])
      expect(texts(tabs).first).to eq("Tous les membres (1)")
      expect(doc.at_css("[data-testid='org-members-back']")["href"]).to eq("/locale/fr/#{organization.slug}")
    end

    it "offers a way back when a search or the writers view comes up empty", :aggregate_failures do
      empty = "[data-testid='org-members-empty']"
      get organization_members_path(slug: organization.slug, q: "nobody-here", filter: "writers")
      expect(doc.at_css(empty).text).to include("No members match “nobody-here”.")
      expect(doc.at_css("#{empty} a")["href"]).to eq("/#{organization.slug}/members?filter=writers")

      quiet_org = create(:organization)
      create(:organization_membership, user: pending_user, organization: quiet_org, type_of_user: "member")
      get organization_members_path(slug: quiet_org.slug, filter: "writers")
      expect(doc.at_css(empty).text).to include("No members have published a post for #{quiet_org.name} yet.")
      expect(doc.at_css("#{empty} a")["href"]).to eq("/#{quiet_org.slug}/members")
    end
  end
end

