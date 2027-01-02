require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Search", :proper_status do
  before_all { RequestStore.clear! }

  let_it_be(:authorized_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:podcast) { create(:podcast) }

  def create(name, *traits, **options)
    case name
    when :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    when :article
      options[:with_main_image] = false unless options.key?(:with_main_image)
      options[:user] = authorized_user unless options.key?(:user) || options.key?(:user_id)
    when :reaction
      options[:user] = authorized_user unless options.key?(:user) || options.key?(:user_id)
    when :podcast_episode
      options[:podcast] = podcast unless options.key?(:podcast) || options.key?(:podcast_id)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if name == :article

    super
  end

  describe "GET /search/tags" do
    before do
      sign_in authorized_user
    end

    it "returns nothing without a name parameter and finds a tag by a partial name", :aggregate_failures do
      tag = create(:tag, name: "elixir")

      get search_tags_path
      expect(response.parsed_body["result"]).to be_empty

      get search_tags_path(name: "eli")
      expect(response.parsed_body["result"].first).to include("name" => tag.name)
    end
  end

  describe "GET /search/usernames" do
    before do
      sign_in authorized_user
    end

    # Ranking, context, and per-field matching are covered in spec/services/search/username_spec.rb.
    it "returns nothing without a username parameter and finds users by partial username or name",
       :aggregate_failures do
      by_username = create(:user, :without_profile, profile_image: nil, username: "Sloan")
      by_name = create(:user, :without_profile, profile_image: nil, username: "mascot_bot", name: "Sloan")

      get search_usernames_path
      expect(response.parsed_body["result"]).to be_empty

      get search_usernames_path(username: "slo")
      expect(response.parsed_body["result"].pluck("username"))
        .to include(by_username.username, by_name.username)
    end
  end

  describe "GET /search/feed_content" do
    let(:homepage_params) { { class_name: "Article", sort_by: "published_at", sort_direction: "desc" } }

    it "routes blank-class and keyword article searches to Search::Article, not Homepage::FetchArticles",
       :aggregate_failures do
      allow(Homepage::FetchArticles).to receive(:call)
      allow(Search::Article).to receive(:search_documents)

      get search_feed_content_path
      get search_feed_content_path(class_name: "Article")
      get search_feed_content_path(class_name: "Article", search_fields: "keyword")

      expect(Homepage::FetchArticles).not_to have_received(:call)
      expect(Search::Article).to have_received(:search_documents).exactly(3).times
    end

    it "pages through articles with the same published_at without repeats or gaps" do
      published_at = 1.day.ago
      articles = create_list(:article, 3, with_tags: false)
      articles.each { |article| article.update_columns(published_at: published_at) }

      paged_ids = (0..2).flat_map do |page|
        get search_feed_content_path(homepage_params.merge(page: page, per_page: 2))
        response.parsed_body["result"].pluck("id")
      end

      expect(paged_ids).to eq(articles.map(&:id).sort.reverse)
    end

    it "returns empty result without querying articles when page exceeds MAX_PAGE" do
      allow(Homepage::FetchArticles).to receive(:call)
      allow(Search::Article).to receive(:search_documents)

      get search_feed_content_path(homepage_params.merge(page: 100))

      expect(response.parsed_body["result"]).to eq([])
      expect(Homepage::FetchArticles).not_to have_received(:call)
      expect(Search::Article).not_to have_received(:search_documents)
    end

    it "ignores non-scalar page and per_page params instead of raising NoMethodError", :aggregate_failures do
      allow(Homepage::FetchArticles).to receive(:call).and_return([])

      get search_feed_content_path(homepage_params.merge(page: { nested: "1" }, per_page: { nested: "10" }))

      expect(response).to have_http_status(:ok)
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(page: nil, per_page: nil))

      get search_feed_content_path(homepage_params.merge(page: ["1"], per_page: ["10"]))

      expect(response).to have_http_status(:ok)
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(page: nil, per_page: nil)).twice

      get search_feed_content_path(homepage_params.merge(page: "2", per_page: { nested: "10" }))

      expect(response).to have_http_status(:ok)
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(page: 2, per_page: nil))
    end

    it "ignores non-scalar sort_direction params instead of raising NoMethodError", :aggregate_failures do
      allow(Homepage::FetchArticles).to receive(:call).and_return([])

      get search_feed_content_path(homepage_params.merge(sort_direction: { nested: "desc" }))

      expect(response).to have_http_status(:ok)
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(sort_direction: nil))

      get search_feed_content_path(homepage_params.merge(sort_direction: ["desc"]))

      expect(response).to have_http_status(:ok)
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(sort_direction: nil)).twice

      get search_feed_content_path(homepage_params.merge(sort_direction: "ASC"))

      expect(response).to have_http_status(:ok)
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(sort_direction: "ASC"))
    end

    it "returns homepage articles and parses published_at correctly", :aggregate_failures do
      article = create(:article, user: authorized_user, with_tags: false)
      get search_feed_content_path(homepage_params)
      expect(response.parsed_body["result"]).to be_present
      get search_feed_content_path(homepage_params.merge(published_at: { gte: article.published_at.iso8601 }))
      expect(response.parsed_body["result"].first["id"]).to eq(article.id)
      datetime = article.published_at + 1.minute
      get search_feed_content_path(homepage_params.merge(published_at: { gte: datetime.iso8601 }))
      expect(response.parsed_body["result"]).to be_empty
    end

    it "forwards the user_id, organization_id, and tag_names parameters to Homepage::FetchArticles",
       :aggregate_failures do
      allow(Homepage::FetchArticles).to receive(:call)

      get search_feed_content_path(homepage_params.merge(user_id: 1))
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(user_id: "1"))

      get search_feed_content_path(homepage_params.merge(organization_id: 1))
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(organization_id: "1"))

      get search_feed_content_path(homepage_params.merge(tag_names: %i[ruby]))
      expect(Homepage::FetchArticles).to have_received(:call).with(hash_including(tags: %w[ruby]))
    end

    context "when filtering low-score posts and spam authors" do
      let_it_be(:spam_user, refind: true) { create(:user, :spam, :without_profile, profile_image: nil) }
      let_it_be(:org) { create(:organization) }

      it "returns negative-score posts on profile and organization scroll and excludes spam authors",
         :aggregate_failures do
        low_score_article = create(:article, user: authorized_user, organization: org, with_tags: false, score: -295)
        normal_article = create(:article, user: authorized_user, organization: org, with_tags: false, score: 5)
        create(:article, user: spam_user, organization: org, with_tags: false, score: -500)
        create(:article, user: spam_user, organization: org, with_tags: false, score: 10)

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          allow(ForemNative).to receive(:serialize_homepage_articles_json).and_call_original

          get search_feed_content_path(homepage_params.merge(user_id: authorized_user.id))
          expect(response).to have_http_status(:ok)
          native_body = response.body
          expect(response.parsed_body["result"].pluck("id")).to contain_exactly(low_score_article.id, normal_article.id)
          expect(ForemNative).to have_received(:serialize_homepage_articles_json).once

          get search_feed_content_path(homepage_params.merge(user_id: spam_user.id))
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"]).to be_empty

          get search_feed_content_path(homepage_params.merge(organization_id: org.id))
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"].pluck("id")).to contain_exactly(low_score_article.id, normal_article.id)

          allow(ForemNative).to receive(:available?).and_return(false)

          get search_feed_content_path(homepage_params.merge(user_id: authorized_user.id))
          expect(response.body).to eq(native_body)

          get search_feed_content_path(homepage_params.merge(user_id: spam_user.id))
          expect(response.parsed_body["result"]).to be_empty
        end
      end

      it "returns cached_base_subscriber and cached_community_leader identically on native and Ruby paths",
         :aggregate_failures do
        authorized_user.add_role(:base_subscriber)
        authorized_user.add_role(:community_leader_level_1)
        create(:article, user: authorized_user, with_tags: false, score: 5)

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_result = nil
          allow(ForemNative).to receive(:serialize_homepage_articles_json).and_wrap_original do |m, *args|
            native_result = m.call(*args)
          end

          get search_feed_content_path(homepage_params.merge(user_id: authorized_user.id))
          expect(response).to have_http_status(:ok)
          expect(ForemNative).to have_received(:serialize_homepage_articles_json).once
          expect(native_result).to be_a(String)
          native_body = response.body
          expect(response.parsed_body["result"].first["user"]).to include(
            "cached_base_subscriber" => true,
            "cached_community_leader" => true,
          )

          allow(ForemNative).to receive(:available?).and_return(false)

          get search_feed_content_path(homepage_params.merge(user_id: authorized_user.id))
          expect(response).to have_http_status(:ok)
          expect(response.body).to eq(native_body)
        end
      end

      it "returns negative-score posts on My posts search while excluding spam authors and global low-score posts",
         :aggregate_failures do
        low_article = create(
          :article, user: authorized_user, with_tags: false, title: "Personal Retrospective Notes", score: -295
        )
        normal_article = create(
          :article, user: authorized_user, with_tags: false, title: "Personal Retrospective Guide", score: 5
        )
        create(:article, user: spam_user, with_tags: false, title: "Personal Retrospective Spam", score: 10)

        get search_feed_content_path(
          class_name: "Article", user_id: authorized_user.id, search_fields: "Retrospective",
        )
        expect(response.parsed_body["result"].pluck("id")).to contain_exactly(low_article.id, normal_article.id)

        get search_feed_content_path(class_name: "Article", user_id: authorized_user.id)
        expect(response.parsed_body["result"].pluck("id")).to contain_exactly(low_article.id, normal_article.id)

        get search_feed_content_path(class_name: "Article", user_id: spam_user.id, search_fields: "Retrospective")
        expect(response.parsed_body["result"]).to be_empty

        get search_feed_content_path(class_name: "Article", search_fields: "Retrospective")
        expect(response.parsed_body["result"].pluck("id")).to include(normal_article.id)
        expect(response.parsed_body["result"].pluck("id")).not_to include(low_article.id)
      end

      it "keeps score >= 0 on shared, tag, tagged-profile, and non-scalar or blank profile requests",
         :aggregate_failures do
        positive_article = create(
          :article, user: authorized_user, organization: org, tags: "ruby", score: 0
        )
        negative_article = create(
          :article, user: authorized_user, organization: org, tags: "ruby", score: -1
        )

        [
          homepage_params,
          homepage_params.merge(tag_names: ["ruby"]),
          homepage_params.merge(user_id: authorized_user.id, tag_names: ["ruby"]),
          homepage_params.merge(organization_id: org.id, tag_names: ["ruby"]),
          homepage_params.merge(user_id: "   "),
          homepage_params.merge(user_id: [authorized_user.id]),
          homepage_params.merge(organization_id: [org.id]),
        ].each do |request_params|
          get search_feed_content_path(request_params)
          expect(response).to have_http_status(:ok)
          ids = response.parsed_body["result"].pluck("id")
          expect(ids).to include(positive_article.id)
          expect(ids).not_to include(negative_article.id)
        end
      end

      it "keeps score >= 0 for tagged Search::Article requests while leaving global keyword matching unchanged",
         :aggregate_failures do
        positive_article = create(
          :article, user: authorized_user, title: "Guide for Ruby", tags: "ruby", score: 0
        )
        negative_article = create(
          :article, user: authorized_user, title: "Guide for Ruby Low Score", tags: "ruby", score: -1
        )
        untagged_global_match = create(
          :article, user: authorized_user, title: "Guide for Ruby Untagged", with_tags: false, score: 5
        )

        # Tagged "My posts" keyword search (e.g. `guide #ruby`) and unsorted tagged user requests
        [
          { class_name: "Article", user_id: authorized_user.id, tag_names: ["ruby"], search_fields: "Guide ruby" },
          { class_name: "Article", user_id: authorized_user.id, tag_names: ["ruby"] },
          { user_id: authorized_user.id, tag_names: ["ruby"] },
        ].each do |request_params|
          get search_feed_content_path(request_params)
          expect(response).to have_http_status(:ok)
          ids = response.parsed_body["result"].pluck("id")
          expect(ids).to include(positive_article.id)
          expect(ids).not_to include(negative_article.id)
        end

        # Same keyword search without tags still returns negative-score posts for My posts
        get search_feed_content_path(
          class_name: "Article", user_id: authorized_user.id, search_fields: "Guide ruby",
        )
        expect(response.parsed_body["result"].pluck("id")).to contain_exactly(
          positive_article.id, negative_article.id, untagged_global_match.id
        )

        # Global keyword search with tag_names still matches untagged title/body hits and excludes negative scores
        get search_feed_content_path(
          class_name: "Article", tag_names: ["ruby"], search_fields: "Guide ruby",
        )
        expect(response.parsed_body["result"].pluck("id")).to contain_exactly(
          positive_article.id, untagged_global_match.id
        )
      end

      it "allows score sorting for Top pagination but not for profile or organization feeds", :aggregate_failures do
        negative_article = create(:article, user: authorized_user, organization: org, tags: "ruby", score: -50)
        negative_article.update_columns(score: -50, public_reactions_count: 0, published_at: 3.days.ago)
        high_score_article = create(:article, user: authorized_user, organization: org, tags: "ruby", score: 50)
        high_score_article.update_columns(score: 50, public_reactions_count: 1, published_at: 2.days.ago)
        low_score_article = create(:article, user: authorized_user, organization: org, tags: "ruby", score: 5)
        low_score_article.update_columns(score: 5, public_reactions_count: 100, published_at: 1.day.ago)

        executed_queries = []
        allow(Homepage::ArticlesQuery).to receive(:call).and_wrap_original do |original, *args, **kwargs|
          original.call(*args, **kwargs).tap do |relation|
            executed_queries << { order_values: relation.order_values, sql: relation.to_sql }
          end
        end

        top_params = {
          class_name: "Article",
          sort_by: "score",
          sort_direction: "desc",
          published_at: { gte: 1.week.ago.iso8601 }
        }

        [top_params, top_params.merge(tag_names: ["ruby"])].each do |request_params|
          get search_feed_content_path(request_params)
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"].pluck("id")).to eq([high_score_article.id, low_score_article.id])
          expect(executed_queries.last[:order_values]).not_to be_empty
        end

        [
          { class_name: "Article", user_id: authorized_user.id, sort_by: "score", sort_direction: "desc" },
          { class_name: "Article", user_id: authorized_user.id, sort_by: "score", sort_direction: "asc" },
          { class_name: "Article", organization_id: org.id, sort_by: "score", sort_direction: "desc" },
          { class_name: "Article", organization_id: org.id, sort_by: "score", sort_direction: "asc" },
        ].each do |request_params|
          get search_feed_content_path(request_params)
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"].pluck("id")).to contain_exactly(
            negative_article.id, low_score_article.id, high_score_article.id
          )
          expect(executed_queries.last[:order_values]).to be_empty
          expect(executed_queries.last[:sql]).not_to include("ORDER BY")
        end

        [
          homepage_params.merge(user_id: authorized_user.id),
          homepage_params.merge(organization_id: org.id),
        ].each do |request_params|
          get search_feed_content_path(request_params)
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"].pluck("id")).to eq(
            [low_score_article.id, high_score_article.id, negative_article.id],
          )
        end
      end
    end

    context "when searching for articles" do
      it "supports the search params and nullifies invalid sort directions", :aggregate_failures do
        allow(Search::Article).to receive(:search_documents).and_call_original
        article = create(:article, user: authorized_user, with_tags: false)
        get search_feed_content_path(
          class_name: "Article", page: 0, per_page: 1, search_fields: article.title,
          sort_by: :published_at, sort_direction: :desc
        )
        expect(response.parsed_body["result"].first["id"]).to eq(article.id)
        expect(Search::Article).to have_received(:search_documents)

        get search_feed_content_path(
          class_name: "Article", page: 0, per_page: 1, search_fields: article.title,
          sort_by: :published_at, sort_direction: :invalid
        )
        expect(response.parsed_body["result"].first["id"]).to eq(article.id)
        expect(Search::Article)
          .to have_received(:search_documents)
          .with(hash_including(sort_direction: nil))
      end

      it "matches the Ruby fallback bit-for-bit on homepage and Postgres article search feeds", :aggregate_failures do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          expect(ForemNative.available?).to be(true)
          native_results = []
          allow(ForemNative).to receive(:serialize_homepage_articles_json).and_wrap_original do |m, *args|
            m.call(*args).tap { |res| native_results << res }
          end

          org = create(:organization)
          flare_tag = create(:tag, name: "ama", bg_color_hex: "#f3f3f3", text_color_hex: "#cccccc")
          article = create(
            :article,
            user: authorized_user,
            organization: org,
            tags: flare_tag.name,
            title: "Rust <Native> & Rails Feed",
            with_main_image: true,
            video_thumbnail_url: "https://example.com/thumb.jpg",
          )
          create(:reaction, reactable: article, category: "like")

          get search_feed_content_path(homepage_params)
          expect(response).to have_http_status(:ok)
          homepage_native_body = response.body
          homepage_media_type = response.media_type
          homepage_cache_control = response.headers["Cache-Control"]

          get search_feed_content_path(
            class_name: "Article", search_fields: "Rust", sort_by: :published_at, sort_direction: :desc,
          )
          expect(response).to have_http_status(:ok)
          search_native_body = response.body

          expect(native_results.length).to eq(2)
          expect(native_results).to all(be_a(String))

          allow(ForemNative).to receive(:available?).and_return(false)

          get search_feed_content_path(homepage_params)
          expect(response.media_type).to eq(homepage_media_type)
          expect(response.headers["Cache-Control"]).to eq(homepage_cache_control)
          expect(response.body).to eq(homepage_native_body)

          get search_feed_content_path(
            class_name: "Article", search_fields: "Rust", sort_by: :published_at, sort_direction: :desc,
          )
          expect(response.body).to eq(search_native_body)
        end
      end
    end

    it "returns the correct keys for paginated comment, user, podcast episode, and tag searches",
       :aggregate_failures do
      article = create(:article, user: authorized_user, with_tags: false)
      comment = create(:comment, user: authorized_user, commentable: article, body_markdown: "Ruby on Rails rocks!")
      podcast_episode = create(:podcast_episode, body: "DHH talks about how Ruby on Rails rocks!")
      tag = create(:tag, name: "webdev")

      get search_feed_content_path(search_fields: "rails", class_name: "Comment", page: 0, per_page: 1)
      expect(response.parsed_body["result"].first).to include("body_text" => comment.body_markdown)

      get search_feed_content_path(
        class_name: "User", page: 0, per_page: 1, search_fields: authorized_user.name,
        sort_by: :created_at, sort_direction: :desc
      )
      expect(response.parsed_body["result"].first["id"]).to eq(authorized_user.id)

      get search_feed_content_path(search_fields: "rails", class_name: "PodcastEpisode", page: 0, per_page: 1)
      expect(response.parsed_body["result"].first).to include("body_text" => podcast_episode.body_text)

      get search_feed_content_path(search_fields: "web", class_name: "Tag", page: 0, per_page: 1)
      expect(response.parsed_body["result"].first).to include("name" => tag.name)
    end

    it "matches the Ruby serializer fallback bit-for-bit across all search entity types", :aggregate_failures do
      sign_in authorized_user
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("DESYNC_TIMEZONE").and_return("true")
      Time.use_zone("UTC") do
        expect(ForemNative.available?).to be(true)

        other_user = create(:user, username: "rustacean_match", name: "Rust <Dev>")
        article = create(:article, user: authorized_user, with_tags: false, title: "Rust <Native> & Search")
        article.update_columns(cached_tag_list: "rust, ruby")
        other_article = create(:article, user: other_user, with_tags: false, title: "Other User Reading List")
        create(:reaction, category: :readinglist, reactable: article, user: authorized_user)
        create(:reaction, category: :readinglist, reactable: other_article, user: other_user)
        visible_comment = create(:comment, user: authorized_user, commentable: article,
                                           body_markdown: "Rails & Rust rocks!")
        hidden_comment = create(:comment, user: authorized_user, commentable: article,
                                          body_markdown: "Hidden Rails & Rust secret",
                                          hidden_by_commentable_user: true)
        org = create(:organization, name: "Forem <Org>")
        episode = create(:podcast_episode, title: "Rust Episode", body: "Discussing Rails & Rust")
        tag = create(:tag, name: "rustlang", supported: true, short_summary: "Systems <lang>")

        native_methods = %i[
          serialize_search_reading_list_json
          serialize_search_comments_json
          serialize_search_organizations_json
          serialize_search_podcast_episodes_json
          serialize_search_tags_json
          serialize_search_users_json
          serialize_search_usernames_json
        ]
        native_returns = Hash.new { |h, k| h[k] = [] }
        native_methods.each do |method_name|
          allow(ForemNative).to receive(method_name).and_wrap_original do |original, *args, **kwargs|
            result = original.call(*args, **kwargs)
            native_returns[method_name] << result
            result
          end
        end

        requests = [
          [search_reactions_path, :serialize_search_reading_list_json],
          [search_tags_path(name: "rust"), :serialize_search_tags_json],
          [search_usernames_path(username: "rustacean_match"), :serialize_search_usernames_json],
          [search_feed_content_path(class_name: "Comment", page: 0, per_page: 10), :serialize_search_comments_json],
          [search_feed_content_path(class_name: "Comment", search_fields: "rails", page: 0, per_page: 10),
           :serialize_search_comments_json],
          [search_feed_content_path(class_name: "Organization", search_fields: org.name, page: 0, per_page: 10),
           :serialize_search_organizations_json],
          [search_feed_content_path(class_name: "PodcastEpisode", search_fields: "rails", page: 0, per_page: 10),
           :serialize_search_podcast_episodes_json],
          [search_feed_content_path(class_name: "Tag", search_fields: "rust", page: 0, per_page: 10),
           :serialize_search_tags_json],
          [search_feed_content_path(class_name: "User", search_fields: authorized_user.name, page: 0, per_page: 10),
           :serialize_search_users_json],
        ]

        native_bodies = requests.map do |path, _method_name|
          get path
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"]).not_to be_empty, "expected non-empty result for #{path}"
          response.body
        end

        native_methods.each do |method_name|
          expect(native_returns[method_name]).not_to be_empty, "expected #{method_name} to be called"
          expect(native_returns[method_name]).to all(be_a(String)), "expected #{method_name} to return String"
        end

        # Verify positive inclusion and negative isolation on native responses.
        expect(native_bodies[0]).to include("Rust \\u003cNative\\u003e \\u0026 Search")
        expect(native_bodies[0]).not_to include("Other User Reading List")
        expect(native_bodies[1]).to include(tag.name)
        expect(native_bodies[2]).to include(other_user.username)
        expect(native_bodies[3]).to include(visible_comment.body_markdown.gsub("&", "\\u0026"))
        expect(native_bodies[3]).not_to include("comment_#{hidden_comment.id}")
        expect(native_bodies[3]).not_to include("Hidden")
        expect(native_bodies[4]).not_to include("Hidden")
        expect(native_bodies[5]).to include(org.slug)
        expect(native_bodies[6]).to include(episode.title)
        expect(native_bodies[7]).to include(tag.name)
        expect(native_bodies[8]).to include(authorized_user.username)

        allow(ForemNative).to receive(:available?).and_return(false)

        requests.each_with_index do |(path, _method_name), idx|
          get path
          expect(response).to have_http_status(:ok)
          expect(response.body).to eq(native_bodies[idx]), "mismatch for #{path}"
        end
      end
    end
  end

  describe "GET /search/reactions" do
    before do
      sign_in authorized_user
    end

    it "returns the correct keys and supports the search params", :aggregate_failures do
      article = create(:article, user: authorized_user, with_tags: false)
      create(:reaction, category: :readinglist, reactable: article, user: authorized_user)

      get search_reactions_path
      expect(response.parsed_body["result"]).to be_present
      expect(response.parsed_body["total"]).to eq(1)

      article.update_columns(title: "Title", cached_tag_list: "ruby, python")
      get search_reactions_path(page: 0, per_page: 1, status: %w[valid], tags: %w[ruby], term: "title")
      expect(response.parsed_body["result"].first["reactable"]).to include("title" => "Title")
    end

    it "returns the same stable page order for native and Ruby responses", :aggregate_failures do
      saved_at = 1.day.ago
      reactions = create_list(:article, 2, with_tags: false).map do |article|
        create(:reaction, category: :readinglist, reactable: article, created_at: saved_at)
      end

      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("DESYNC_TIMEZONE").and_return("true")
      Time.use_zone("UTC") do
        allow(ForemNative).to receive(:serialize_search_reading_list_json).and_call_original

        native_bodies = reactions.reverse.each_with_index.map do |reaction, page|
          get search_reactions_path, params: { page: page, per_page: 1 }
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["result"]).to contain_exactly(hash_including("id" => reaction.id))
          expect(response.parsed_body["total"]).to eq(2)
          response.body
        end

        expect(ForemNative).to have_received(:serialize_search_reading_list_json).twice
        allow(ForemNative).to receive(:available?).and_return(false)

        native_bodies.each_with_index do |body, page|
          get search_reactions_path, params: { page: page, per_page: 1 }
          expect(response).to have_http_status(:ok)
          expect(response.body).to eq(body)
        end
      end
    end

    context "when filtering by subforem" do
      let(:subforem_a) { create(:subforem, domain: "community-a.example.com", discoverable: true) }
      let(:subforem_b) { create(:subforem, domain: "community-b.example.com", discoverable: true) }
      let(:root_subforem) { create(:subforem, domain: "root.example.com", root: true) }
      let(:article_in_subforem_a) do
        create(:article, user: authorized_user, with_tags: false, subforem_id: subforem_a.id)
      end
      let(:article_in_subforem_b) do
        create(:article, user: authorized_user, with_tags: false, subforem_id: subforem_b.id)
      end

      before do
        create(:reaction, category: :readinglist, reactable: article_in_subforem_a, user: authorized_user)
        create(:reaction, category: :readinglist, reactable: article_in_subforem_b, user: authorized_user)

        # Mock Subforem caching methods to return the right values for the middleware
        allow(Subforem).to receive(:cached_id_by_domain).with(subforem_a.domain).and_return(subforem_a.id)
        allow(Subforem).to receive(:cached_id_by_domain).with(subforem_b.domain).and_return(subforem_b.id)
        allow(Subforem).to receive(:cached_id_by_domain).with(root_subforem.domain).and_return(root_subforem.id)
        allow(Subforem).to receive(:cached_root_id).and_return(root_subforem.id)
      end

      it "filters articles and total count by current subforem, root subforem, or no context", :aggregate_failures do
        get search_reactions_path, params: { passed_domain: subforem_a.domain }
        article_paths = response.parsed_body["result"].map { |item| item.dig("reactable", "path") }
        expect(article_paths).to include(article_in_subforem_a.path)
        expect(article_paths).not_to include(article_in_subforem_b.path)
        expect(response.parsed_body["total"]).to eq(1)

        get search_reactions_path, params: { passed_domain: root_subforem.domain }
        article_paths = response.parsed_body["result"].map { |item| item.dig("reactable", "path") }
        expect(article_paths).to include(article_in_subforem_a.path, article_in_subforem_b.path)

        allow(Subforem).to receive(:cached_id_by_domain).and_return(nil)
        get search_reactions_path
        article_paths = response.parsed_body["result"].map { |item| item.dig("reactable", "path") }
        expect(article_paths).to include(article_in_subforem_a.path, article_in_subforem_b.path)
      end
    end
  end
end
