require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/moderations/privileged_reactions" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:moderator, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:reported_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:single_resource_admin, refind: true) do
    create(:user, :single_resource_admin, :without_profile, profile_image: nil, resource: ModeratorAction)
  end
  let_it_be(:target_article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:target_comment, refind: true) { create(:comment, commentable: target_article, user: author) }
  let_it_be(:user_reaction, refind: true) { create(:vomit_reaction, reactable: reported_user, user: moderator) }
  let_it_be(:comment_reaction, refind: true) { create(:vomit_reaction, reactable: target_comment, user: moderator) }
  let_it_be(:article_reaction, refind: true) { create(:vomit_reaction, reactable: target_article, user: moderator) }

  context "when the user is not an admin" do
    before do
      sign_in author
    end

    it "blocks the request" do
      expect do
        get admin_privileged_reactions_path
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  context "when the user is a single resource admin" do
    it "renders with status 200" do
      sign_in single_resource_admin
      get admin_moderator_actions_path
      expect(response).to have_http_status :ok
    end
  end

  context "when the user is an admin" do
    before do
      sign_in admin
    end

    describe "GETS /admin/moderations/privileged_reactions" do
      it "allows access and renders the privileged reactions page", :aggregate_failures do
        get admin_privileged_reactions_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(moderator.username))
          .and include(%(href="#{reported_user.path}">#{CGI.escapeHTML(reported_user.username)}</a>))
          .and include(%(href="#{target_comment.path}">#{CGI.escapeHTML("#{author.username}'s Comment")}</a>))
          .and include(CGI.escapeHTML(article_reaction.reactable.title))
      end

      it "uses countless pagination and avoids N+1 queries or heavy body column hydration" do
        second_author = create(:user, :without_profile, profile_image: nil)
        second_comment = create(:comment, commentable: target_article, user: second_author)
        create(:vomit_reaction, reactable: second_comment, user: moderator)

        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_privileged_reactions_path
        end

        reaction_count_queries = queries.grep(/SELECT COUNT.*FROM "reactions"/i)
        expect(reaction_count_queries).to be_empty

        user_queries = queries.grep(/SELECT .* FROM "users" WHERE "users"\."id"/i)
        expect(user_queries.size).to be <= 3

        article_queries = queries.grep(/SELECT .* FROM "articles"/i)
        expect(article_queries).not_to be_empty
        expect(article_queries.join(" ")).not_to include("body_markdown", "processed_html")

        comment_queries = queries.grep(/SELECT .* FROM "comments"/i)
        expect(comment_queries).not_to be_empty
        expect(comment_queries.join(" ")).not_to include("body_markdown", "processed_html")
      end

      it "filters by username and category using an indexed user subquery instead of a table join" do
        other_mod = create(
          :user, :trusted, :without_profile, profile_image: nil, username: "distinct_mod_filter_target"
        )
        thumbsup_article = create(:article, user: author, with_tags: false, with_main_image: false)
        create(:reaction, category: "thumbsup", reactable: thumbsup_article, user: other_mod)

        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_privileged_reactions_path, params: {
            q: { user_username_cont: "distinct_mod_filter", category_eq: "thumbsup" }
          }
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(thumbsup_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(article_reaction.reactable.title))

        reaction_queries = queries.grep(/FROM "reactions"/i)
        expect(reaction_queries.join(" ")).to include("ANY(ARRAY(SELECT users.id FROM users WHERE users.username ILIKE")
        expect(reaction_queries.join(" ")).not_to include('LEFT OUTER JOIN "users"')
      end
    end
  end
end
