require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::OrganizationArticleReactions" do
  let_it_be(:organization, refind: true) do
    RequestStore.clear!
    create(:organization)
  end
  let_it_be(:other_organization, refind: true) { create(:organization) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:third_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:trusted_user, refind: true) { create(:user, :without_profile, :trusted, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:article, refind: true) do
    create(:article, organization: organization, user: user, with_tags: false, with_main_image: false)
  end

  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json", "api-key" => api_secret.secret } }
  let(:path) { "/api/organizations/#{organization.id}/article_reactions" }

  before { FeatureFlag.enable(:org_article_reactions, FeatureFlag::Actor[organization]) }

  def create(name, *traits, **options)
    case name
    when :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    when :article
      options = { user: user, with_tags: false, with_main_image: false }.merge(options)
    when :comment
      options[:user] ||= user unless options.key?(:user_id)
    end

    super
  end

  context "when authorizing" do
    it "rejects unauthenticated callers, outsiders, and non-admin members, and allows org admins",
       :aggregate_failures do
      get path, headers: headers.except("api-key")
      expect(response).to have_http_status(:unauthorized)

      get path, headers: headers
      expect(response).to have_http_status(:unauthorized)

      membership = create(:organization_membership, organization: organization, user: user)
      %w[member pending guest].each do |role|
        membership.update!(type_of_user: role)
        get path, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end

      membership.update!(type_of_user: "admin")
      get path, headers: headers
      expect(response).to have_http_status(:ok)
    end

    it "allows super admins for enabled organizations and returns 404 for missing organizations",
       :aggregate_failures do
      user.add_role(:super_admin)

      get path, headers: headers
      expect(response).to have_http_status(:ok)

      get "/api/organizations/0/article_reactions", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "rejects admins and super admins when the organization is not enabled", :aggregate_failures do
      create(:organization_membership, organization: organization, user: user, type_of_user: "admin")
      FeatureFlag.disable(:org_article_reactions, FeatureFlag::Actor[organization])
      FeatureFlag.enable(:org_article_reactions, FeatureFlag::Actor[other_organization])

      get path, headers: headers
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:super_admin)
      get path, headers: headers
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when the caller is an organization admin" do
    let_it_be(:admin_membership) do
      create(:organization_membership, organization: organization, user: user, type_of_user: "admin")
    end

    it "returns public reactions with public user fields via API key or session auth", :aggregate_failures do
      second_user.update!(github_username: "reactor-gh", twitter_username: "reactor_tw")
      reaction = create(:reaction, reactable: article, user: second_user, category: "unicorn")

      get path, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([{
                                           "article_id" => article.id,
                                           "category" => "unicorn",
                                           "created_at" => reaction.created_at.as_json,
                                           "user" => {
                                             "user_id" => second_user.id,
                                             "username" => second_user.username,
                                             "name" => second_user.name,
                                             "github_username" => "reactor-gh",
                                             "twitter_username" => "reactor_tw"
                                           }
                                         }])
      expect(response.parsed_body.first["user"].keys).not_to include("email")
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")

      sign_in user
      get path, headers: headers.except("api-key")
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(1)
    end

    it "excludes reading list saves, privileged reactions, non-matching articles, and comments",
       :aggregate_failures do
      create(:subforem, domain: "forem.test")
      like = create(:reaction, reactable: article, user: second_user)
      create(:reading_reaction, reactable: article, user: user)
      create(:reaction, reactable: article, user: trusted_user, category: "thumbsup")
      create(:thumbsdown_reaction, reactable: article, user: trusted_user)
      create(:vomit_reaction, reactable: article, user: trusted_user)
      create(:reaction, reactable: create(:article, organization: other_organization), user: user)
      unpublished = create(:article, organization: organization)
      create(:reaction, reactable: unpublished, user: user)
      unpublished.update_columns(published: false)
      create(:reaction, reactable: create(:article, organization: organization, subforem: create(:subforem)),
                        user: user)
      create(:reaction, reactable: create(:comment, commentable: article), user: user)

      get path, headers: headers

      expect(response.parsed_body.map { |r| [r["article_id"], r["category"], r["user"]["user_id"]] })
        .to eq([[article.id, "like", like.user_id]])
    end

    it "drops removed reactions and reactions whose user was deleted before or during loading",
       :aggregate_failures do
      kept = create(:reaction, reactable: article, user: user)
      create(:reaction, reactable: article, user: user, category: "unicorn").destroy!
      create(:reaction, reactable: article, user: second_user).user.destroy!
      orphaned = create(:reaction, reactable: article, user: third_user)
      deleted = false
      delete_user = lambda do |*, payload|
        next if deleted || payload[:sql].exclude?('ORDER BY "reactions"."created_at" DESC')

        deleted = true
        orphaned.user.destroy!
      end

      ActiveSupport::Notifications.subscribed(delete_user, "sql.active_record") { get path, headers: headers }

      expect(deleted).to be(true)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |r| r["user"]["user_id"] }).to eq([kept.user_id])
    end

    it "filters by article_id, ignores non-scalar query params, and rejects invalid article_id values",
       :aggregate_failures do
      other_article = create(:article, organization: organization)
      create(:reaction, reactable: article, user: user)
      wanted = create(:reaction, reactable: other_article, user: second_user)
      outside = create(:article)
      create(:reaction, reactable: outside, user: user)

      get path, params: { article_id: other_article.id }, headers: headers
      expect(response.parsed_body.map { |r| r["user"]["user_id"] }).to eq([wanted.user_id])

      get path, params: { article_id: outside.id }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])

      ["", "0", "abc", "#{other_article.id}abc", "-1", "1.5"].each do |article_id|
        get path, params: { article_id: article_id }, headers: headers
        expect(response).to have_http_status(:unprocessable_entity)
      end

      queries = ["page[]=2", "per_page[]=1", "article_id[]=#{other_article.id}", "article_id[x]=#{other_article.id}"]
      queries.each do |query|
        get "#{path}?#{query}", headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(2)
      end
    end

    it "filters by since (UTC and non-UTC offsets) and rejects invalid timestamps", :aggregate_failures do
      cutoff = 1.day.ago.change(usec: 0)
      before_cutoff = create(:reaction, reactable: article, user: user)
      before_cutoff.update_columns(created_at: cutoff - 1.hour)
      after_cutoff = create(:reaction, reactable: article, user: second_user)
      after_cutoff.update_columns(created_at: cutoff + 1.hour)

      get path, params: { since: cutoff.iso8601 }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |r| r["user"]["user_id"] }).to eq([after_cutoff.user_id])

      get path, params: { since: cutoff.in_time_zone("Asia/Kolkata").iso8601 }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |r| r["user"]["user_id"] }).to eq([after_cutoff.user_id])

      ["", " ", "yesterday", "2026-01-01", "2026-01-01T00:00:00", "2026-01-01T00:00:00+00:99",
       "2026-01-01T00:00:00+25:00", "2026-13-45T00:00:00Z", "2026-02-30T00:00:00Z", "2026-02-31"].each do |since|
        get path, params: { since: since }, headers: headers
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
      end
    end

    it "orders newest first with id tie-breaker and enforces pagination bounds and defaults",
       :aggregate_failures do
      first = create(:reaction, reactable: article, user: user)
      second = create(:reaction, reactable: article, user: second_user)
      third = create(:reaction, reactable: article, user: third_user)
      first.update_columns(created_at: 2.days.ago)
      second.update_columns(created_at: 1.day.ago)
      third.update_columns(created_at: second.created_at)

      get path, params: { per_page: 2 }, headers: headers
      expect(response.parsed_body.map { |r| r["user"]["user_id"] }).to eq([third.user_id, second.user_id])

      get path, params: { per_page: 2, page: 2 }, headers: headers
      expect(response.parsed_body.map { |r| r["user"]["user_id"] }).to eq([first.user_id])

      get path, params: { page: 1001 }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])

      get path, params: { page: 1001, since: "yesterday" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      stub_const("#{Api::V1::OrganizationArticleReactionsController}::MAX_PAGE", 1)
      get path, params: { per_page: 1, page: 2 }, headers: headers
      expect(response.parsed_body).to eq([])

      stub_const("#{Api::V1::OrganizationArticleReactionsController}::DEFAULT_PER_PAGE", 2)
      ["", "0", "-5"].each do |per_page|
        get path, params: { per_page: per_page }, headers: headers
        expect(response.parsed_body.size).to eq(2)
      end
    end
  end
end
