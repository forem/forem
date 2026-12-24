require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/NestedGroups
RSpec.describe "Stories::TaggedArticlesIndex" do
  describe "tag index pages" do
    context "with tag, article, and organization fixtures" do
      describe "GET /tag/:tag" do
        # Clear RequestStore before before_all and refind shared records after rollback.
        let_it_be(:user, refind: true) do
          RequestStore.clear!
          create(:user)
        end
        let_it_be(:tag, refind: true) { create(:tag) }
        let_it_be(:org, refind: true) { create(:organization) }
        let_it_be(:unsupported_tag, refind: true) { create(:tag, supported: false) }
        let(:article) { create(:article, user: user, tags: tag.name, score: 5) }

        def create(name, *traits, **options)
          opts = traits.last.is_a?(Hash) ? traits.pop.merge(options) : options
          return super(:user, :without_profile, *traits, profile_image: nil, **opts) if name == :user
          return super(:article, *traits, with_main_image: false, **opts) if name == :article

          super(name, *traits, **opts)
        end

        def create_list(name, amount, *traits, **options)
          Array.new(amount) { create(name, *traits, **options) }
        end

        before do
          stub_const("Stories::TaggedArticlesController::SIGNED_OUT_RECORD_COUNT", 10)
        end

        context "with caching headers" do
          it "renders page and sets proper headers", :aggregate_failures do
            article
            allow(Articles::ActiveThreadsQuery).to receive(:call).and_call_original
            queries = []
            callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('"articles"."title"') }
            ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
              get "/t/#{tag.name}"
            end

            renders_page
            sets_fastly_headers
            sets_nginx_headers
            expect(response.body).to include(CGI.escapeHTML(article.title), 'href="/assets/tags',
                                             '<span class="olderposts-pagenumber">')
            expect(queries).not_to be_empty
            expect(queries.grep(/processed_html/)).to be_empty
            expect(Articles::ActiveThreadsQuery).not_to have_received(:call)

            get "/t/#{tag.name}", params: { i: "i" }
            expect(response.body).to include('href="/assets/tags')

            get "/t/#{tag.name}", params: { page: [2] }
            expect(response).to have_http_status(:ok)
          end

          def renders_page
            expect(response).to have_http_status(:ok)
            expect(response.body).to include(tag.name)
          end

          def sets_fastly_headers
            expected_cache_control_headers = %w[public no-cache]
            expect(response.headers["Cache-Control"].split(", ")).to match_array(expected_cache_control_headers)

            expected_surrogate_control_headers = %w[max-age=86400 stale-while-revalidate=1000 stale-if-error=86400]
            expect(response.headers["Surrogate-Control"].split(", ")).to match_array(expected_surrogate_control_headers)

            # articles/139
            expected_surrogate_key_headers = ["articles/#{Article.last.id} tags/#{tag.id} tag-#{tag.name}-home"]
            expect(response.headers["Surrogate-Key"].split(", ")).to match_array(expected_surrogate_key_headers)
          end

          def sets_nginx_headers
            expect(response.headers["X-Accel-Expires"]).to eq("86400")
          end

          it "renders timeframe and latest tag feeds with filtering and dedicated surrogate keys",
             :aggregate_failures do
            article
            bad_article = create(:article, user: user, tags: tag.name, score: -30)
            ancient_article = create(:article, :past, user: user, tags: tag.name, score: 500,
                                                      past_published_at: 6.years.ago)

            get "/t/#{tag.name}/top/week"
            expect(response.body).to include(tag.name, CGI.escapeHTML(article.title))
            expect(response.body).not_to include(CGI.escapeHTML(bad_article.title))
            expect(response.headers["Surrogate-Key"].split).to include(
              article.record_key, tag.record_key, "tag-#{tag.name}-top-week"
            )

            get "/t/#{tag.name}/top/month"
            expect(response.body).to include(tag.name)
            expect(response.headers["Surrogate-Key"].split).to include("tag-#{tag.name}-top-month")

            get "/t/#{tag.name}/top/year"
            expect(response.body).to include(tag.name)
            expect(response.headers["Surrogate-Key"].split).to include("tag-#{tag.name}-top-year")

            get "/t/#{tag.name}/top/infinity"
            expect(response.body).to include(tag.name, CGI.escapeHTML(ancient_article.title))
            expect(response.headers["Surrogate-Key"].split).to include("tag-#{tag.name}-top-infinity")

            get "/t/#{tag.name}/latest"
            expect(response.headers["Surrogate-Key"].split).to include(
              article.record_key, tag.record_key, "tag-#{tag.name}-latest"
            )
          end

          it "orders top/week stories by score descending with id tiebreaker matching infinite scroll",
             :aggregate_failures do
            top_score = create(:article, user: user, tags: tag.name, score: 50)
            top_score.update_columns(score: 50, public_reactions_count: 2)
            tied_older = create(:article, user: user, tags: tag.name, score: 30)
            tied_older.update_columns(score: 30, public_reactions_count: 100)
            tied_newer = create(:article, user: user, tags: tag.name, score: 30)
            tied_newer.update_columns(score: 30, public_reactions_count: 5)
            lower_score = create(:article, user: user, tags: tag.name, score: 10)
            lower_score.update_columns(score: 10, public_reactions_count: 200)

            expected_ids = [top_score.id, tied_newer.id, tied_older.id, lower_score.id]

            get "/t/#{tag.name}/top/week"
            expect(response).to have_http_status(:ok)
            expect(controller.instance_variable_get(:@stories).map(&:id)).to eq(expected_ids)

            get search_feed_content_path, params: {
              class_name: "Article",
              tag_names: [tag.name],
              sort_by: "score",
              sort_direction: "desc",
              published_at: { gte: 1.week.ago.iso8601 },
              page: 0,
              per_page: 15
            }
            expect(response).to have_http_status(:ok)
            expect(response.parsed_body["result"].pluck("id")).to eq(expected_ids)
          end

          it "tags alias redirects with the aliased tag surrogate key", :aggregate_failures do
            aliased_tag = create(:tag, name: "jsalias", alias_for: tag.name)

            get "/t/#{aliased_tag.name}"
            expect(response).to redirect_to("/t/#{tag.name}")
            expect(response).to have_http_status(:moved_permanently)
            expect(response.headers["Surrogate-Key"].split).to include(
              aliased_tag.record_key, "tag-#{aliased_tag.name}-home"
            )
          end
        end

        it "keeps featured, favorited and min-score stories in the default feed via an unindexed score arm",
           :aggregate_failures do
          allow(Settings::UserExperience).to receive(:home_feed_minimum_score).and_return(10)
          featured = create(:article, user: user, tags: tag.name, featured: true, score: 0)
          favorited = create(:article, user: user, tags: tag.name, favorited_by_user_id: user.id, score: 0)
          scored = create(:article, user: user, tags: tag.name, score: 10)
          create(:article, user: user, tags: tag.name, score: 9)
          queries = []
          callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("hotness_score") }
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/t/#{tag.name}" }

          expect(response).to have_http_status(:ok)
          expect(controller.instance_variable_get(:@stories).map(&:id))
            .to contain_exactly(featured.id, favorited.id, scored.id)
          expect(queries.first).to include("(articles.score + 0) >=")
          expect(queries.first).not_to include('"articles"."score" >=')
        end

        it "coalesces published predicates only on unbounded default tag feeds without changing results",
           :aggregate_failures do
          stub_const("Stories::TaggedArticlesController::SIGNED_OUT_RECORD_COUNT", 1)
          first_page = create(:article, :past, user: user, tags: tag.name, featured: true,
                                               past_published_at: 2.days.ago)
          second_page = create(:article, :past, user: user, tags: tag.name, featured: true,
                                                past_published_at: 1.day.ago)
          draft = create(:article, user: user, tags: tag.name, featured: true, published: false)
          scheduled = create(:article, user: user, tags: tag.name, featured: true, published_at: 1.day.from_now)
          nil_published = create(:article, user: user, tags: tag.name, featured: true)
          [first_page, second_page, draft, scheduled].zip([500, 100, 400, 300]).each do |record, score|
            record.update_column(:hotness_score, score)
          end
          nil_published.update_columns(published: true, published_at: nil, hotness_score: 350)

          capture = lambda do |path, marker = "hotness_score"|
            sql = []
            cb = ->(*, payload) { sql << payload[:sql] if payload[:sql].include?(marker) }
            ActiveSupport::Notifications.subscribed(cb, "sql.active_record") { get path }
            sql.first
          end

          bare_published = /"articles"\."published" = (?:TRUE|\$\d+)\b/i
          page_two_sql = capture.call("/t/#{tag.name}/page/2")
          expect(response).to have_http_status(:ok)
          expect(controller.instance_variable_get(:@stories).map(&:id)).to eq([second_page.id])
          expect(page_two_sql).to include("COALESCE(articles.published AND articles.published_at <=")
          expect(page_two_sql).not_to match(bare_published)

          approval_tag = create(:tag, supported: true, requires_approval: true)
          create_list(:article, 2, user: user, tags: approval_tag.name, approved: true, featured: true, score: 20)
          [
            ["/t/#{tag.name}", "hotness_score"],
            ["/t/#{tag.name}/latest", 'ORDER BY "articles"."published_at" DESC'],
            ["/t/#{tag.name}/top/week", 'ORDER BY "articles"."score" DESC'],
            ["/t/#{approval_tag.name}/page/2", "hotness_score"],
          ].each do |path, marker|
            sql = capture.call(path, marker)
            expect(response).to have_http_status(:ok)
            expect(sql).to match(bare_published)
            expect(sql).not_to include("COALESCE(articles.published AND")
          end

          sign_in user
          signed_in_sql = capture.call("/t/#{tag.name}")
          expect(response).to have_http_status(:ok)
          expect(controller.instance_variable_get(:@stories).map(&:id)).to eq([first_page.id, second_page.id])
          expect(signed_in_sql).to include("COALESCE(articles.published AND articles.published_at <=")
          expect(signed_in_sql).not_to match(bare_published)
        end

        it "renders page when tag is not supported but has at least one approved article", :aggregate_failures do
          create(:article, :past, user: user, published: true, approved: true, tags: unsupported_tag,
                                  past_published_at: 5.years.ago)

          get "/t/#{unsupported_tag.name}/top/week"
          expect(response).to be_successful

          get "/t/#{unsupported_tag.name}/top/infinity"
          expect(response).to be_successful
        end

        it "returns not found if no published posts and tag not supported" do
          expect { get "/t/#{unsupported_tag.name}" }.to raise_error(ActiveRecord::RecordNotFound)
        end

        it "renders not found if there are approved but scheduled posts" do
          create(:article, user: user, published: true, approved: true, tags: unsupported_tag,
                           published_at: 1.hour.from_now)
          expect { get "/t/#{unsupported_tag.name}" }.to raise_error(ActiveRecord::RecordNotFound)
        end

        it "handles non-basic feed strategy" do
          allow(Settings::UserExperience).to receive(:feed_strategy).and_return("rich")
          allow(Rails.cache).to receive(:fetch).and_call_original

          get "/t/#{tag.name}"
          expect(response.body).to include(tag.name)
          expected_args = ["#{tag.cache_key}/article-cached-tagged-count", { expires_in: 72.hours }]
          expect(Rails.cache).to have_received(:fetch).with(*expected_args).once
        end

        it "does not fetch or count published articles for unsupported tags", :aggregate_failures do
          create(:article, user: user, published: true, approved: true, tags: unsupported_tag, score: 5)
          allow(Rails.cache).to receive(:fetch).and_call_original

          get "/t/#{unsupported_tag.name}"

          expect(response).to have_http_status(:ok)
          expect(Rails.cache).not_to have_received(:fetch).with(
            "#{unsupported_tag.cache_key}/article-cached-tagged-count",
            { expires_in: 72.hours },
          )
        end

        it "skips the existence query for unsupported tags when the page has stories", :aggregate_failures do
          tagged_article = create(:article, user: user, published: true, approved: true, tags: unsupported_tag,
                                            score: 5)
          create(:context_note, article: tagged_article, content: "first tag note")
          create(:context_note, article: tagged_article, content: "second tag note")
          queries = []
          callback = ->(*, payload) { queries << payload[:sql] }
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            get "/t/#{unsupported_tag.name}"
          end

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(CGI.escapeHTML(tagged_article.title), "first tag note")
          expect(response.body).not_to include("second tag note")
          expect(queries.grep(/SELECT 1 AS one FROM "articles"/)).to be_empty
          expect(queries.grep(/FROM "context_notes"/).size).to eq(1)
          expect(queries.grep(/FROM "context_notes"/).first).to include('ORDER BY "context_notes"."id" ASC')
        end

        it "checks unsupported tag existence via taggings while honoring offset and approval", :aggregate_failures do
          create(:article, :past, user: user, published: true, approved: true, tags: unsupported_tag,
                                  past_published_at: 5.years.ago)
          queries = []
          callback = ->(*, payload) { queries << payload[:sql] }
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            get "/t/#{unsupported_tag.name}"
          end

          expect(response).to have_http_status(:ok)
          exists_queries = queries.grep(/SELECT 1 AS one FROM "articles"/)
          expect(exists_queries.size).to eq(1)
          expect(exists_queries.first).to include('INNER JOIN "taggings"', '"taggings"."context" =')
          expect(exists_queries.first).not_to include("tags_array @>", "cached_tag_list")

          expect { get "/t/#{unsupported_tag.name}/page/2" }.to raise_error(ActiveRecord::RecordNotFound)

          approval_tag = create(:tag, supported: false, requires_approval: true)
          create(:article, :past, user: user, published: true, approved: false, tags: approval_tag,
                                  past_published_at: 5.years.ago)
          expect { get "/t/#{approval_tag.name}" }.to raise_error(ActiveRecord::RecordNotFound)

          create(:article, :past, user: user, published: true, approved: true, tags: approval_tag,
                                  past_published_at: 5.years.ago)
          get "/t/#{approval_tag.name}"
          expect(response).to have_http_status(:ok)
        end

        it "aligns unsupported tag existence with tags_array when OPTIMIZED_TAGGABLE_QUERY is enabled",
           :aggregate_failures do
          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with("OPTIMIZED_TAGGABLE_QUERY").and_return("true")

          legacy_article = create(:article, :past, user: user, published: true, approved: true,
                                                   tags: unsupported_tag, past_published_at: 5.years.ago)
          legacy_article.update_columns(tags_array: [])

          expect { get "/t/#{unsupported_tag.name}" }.to raise_error(ActiveRecord::RecordNotFound)

          legacy_article.update_columns(tags_array: [unsupported_tag.name])
          queries = []
          callback = ->(*, payload) { queries << payload[:sql] }
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            get "/t/#{unsupported_tag.name}"
          end

          expect(response).to have_http_status(:ok)
          exists_queries = queries.grep(/SELECT 1 AS one FROM "articles"/)
          expect(exists_queries.size).to eq(1)
          expect(exists_queries.first).to include(
            'INNER JOIN "taggings"', '"taggings"."context" =', "array_position(articles.tags_array,"
          )
          expect(exists_queries.first).not_to include("tags_array @>", "cached_tag_list")

          stub_const("Stories::TaggedArticlesController::SIGNED_OUT_RECORD_COUNT", 1)
          unbackfilled_article = create(:article, :past, user: user, published: true, approved: true,
                                                         tags: unsupported_tag, past_published_at: 5.years.ago)
          unbackfilled_article.update_columns(tags_array: [])
          expect { get "/t/#{unsupported_tag.name}/page/2" }.to raise_error(ActiveRecord::RecordNotFound)
        end

        it "renders normal page if no articles but tag is supported" do
          expect { get "/t/#{tag.name}" }.not_to raise_error
        end

        it "shows meta keywords if set" do
          allow(Settings::General).to receive(:meta_keywords).and_return({ tag: "software engineering, ruby" })
          get "/t/#{tag.name}"
          expect(response.body)
            .to include("<meta name=\"keywords\" content=\"software engineering, ruby, #{tag.name}\">")
        end

        it "does not show meta keywords if not set" do
          allow(Settings::General).to receive(:meta_keywords).and_return({ tag: "" })
          get "/t/#{tag.name}"
          expect(response.body).not_to include(
            "<meta name=\"keywords\" content=\"software engineering, ruby, #{tag.name}\">",
          )
        end

        context "when the tag has moderators" do
          let(:mod_user) { create(:user, username: "tag_mod_alpha") }
          let(:new_mod_user) { create(:user, username: "tag_mod_beta") }

          before do
            sign_in user
            TagModerators::Add.call(mod_user.id, tag.id)
          end

          it "loads moderators without a rolify join and updates the cached sidebar on add/remove",
             :aggregate_failures do
            queries = []
            callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
            ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
              get "/t/#{tag.name}"
            end

            expect(response.body).to include(mod_user.username)
            expect(response.body).not_to include(new_mod_user.username)
            expect(queries.grep(/INNER JOIN "users_roles".*INNER JOIN "roles"/)).to be_empty

            TagModerators::Add.call(new_mod_user.id, tag.id)
            get "/t/#{tag.name}"
            expect(response.body).to include(new_mod_user.username)

            TagModerators::Remove.call(mod_user, tag)
            get "/t/#{tag.name}"
            expect(response.body).not_to include(mod_user.username)
          end
        end

        context "with user signed in" do
          before do
            sign_in user
          end

          it "shows tags, active discuss threads, and skips pagination and count cache", :aggregate_failures do
            discuss_article = create(:article, user: user, tags: "#{tag.name}, discuss", score: 10)
            allow(Articles::ActiveThreadsQuery).to receive(:call).and_call_original
            allow(Rails.cache).to receive(:fetch).and_call_original
            queries = []
            callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
            ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
              get "/t/#{tag.name}"
            end
            expect(response.body).to include(
              "crayons-navigation__item crayons-navigation__item--current",
              CGI.escapeHTML(discuss_article.title),
            )
            expect(queries.grep(/FROM "users_roles"/)).to be_empty
            expect(Rails.cache).not_to have_received(:fetch).with(
              "#{tag.cache_key}/article-cached-tagged-count",
              { expires_in: 72.hours },
            )
            expect(Articles::ActiveThreadsQuery).to have_received(:call).with(
              tags: [tag.name, "discuss"],
              time_ago: nil,
            ).once
            has_mod_action_button
            does_not_paginate
            sets_remember_token

            allow(Settings::UserExperience).to receive(:public).and_return(false)
            get "/t/#{tag.name}/latest"
            expect(response.body).to include("crayons-navigation__item crayons-navigation__item--current")
            # The link should be `/t/tag2` (without a trailing slash) instead of `/t/tag2/`
            expect(response.body).to include("<a data-text=\"Relevant\" href=\"/t/#{tag.name}\"")
          end

          def has_mod_action_button
            expect(response.body).to include('class="crayons-btn crayons-btn--outlined mod-action-button fs-s"')
          end

          def does_not_paginate
            expect(response.body).not_to include('<span class="olderposts-pagenumber">')
          end

          def sets_remember_token
            expect(response.cookies["remember_user_token"]).not_to be_nil
          end
        end

        context "without user signed in" do
          it "does not query organizations once per org story", :aggregate_failures do
            count_org_queries = lambda do
              org_queries = 0
              callback = lambda do |*, payload|
                org_queries += 1 if payload[:sql].include?("FROM \"organizations\"")
              end
              ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
                get "/t/#{tag.name}"
              end
              org_queries
            end

            create(:article, user: user, organization: org, tags: tag.name, score: 5)
            # Warm-up render: the first request pays one-off lookups unrelated to stories.
            count_org_queries.call
            baseline = count_org_queries.call
            expect(response).to have_http_status(:ok)

            2.times { create(:article, user: user, organization: create(:organization), tags: tag.name, score: 5) }

            expect(count_org_queries.call).to be <= baseline
            expect(response).to have_http_status(:ok)
            expect(response.body).to include(CGI.escapeHTML(org.name))
          end

          it "renders tag index properly with many posts and page 2 without right sidebar", :aggregate_failures do
            stub_const("Stories::TaggedArticlesController::SIGNED_OUT_RECORD_COUNT", 2)
            create_list(:article, 3, user: user, featured: true, tags: [tag.name], score: 20)
            get "/t/#{tag.name}"

            shows_sign_in_notice
            does_not_include_current_page_link(tag)
            does_not_set_remember_token
            renders_pagination

            get "/t/#{tag.name}/page/2"
            expect(response.body).not_to include('<div id="sidebar-wrapper-right"')
            renders_page_2_title(tag)
            renders_page_2_canonical_url(tag)
          end

          def shows_sign_in_notice
            expect(response.body).not_to include("crayons-navigation__item crayons-navigation__item--current")
            expect(response.body).to include("for the ability to sort posts by")
          end

          def does_not_include_current_page_link(tag)
            expect(response.body).to include('<span class="olderposts-pagenumber">1')
            expect(response.body).not_to include("<a href=\"/t/#{tag.name}/page/1")
            expect(response.body).not_to include("<a href=\"/t/#{tag.name}/page/3")
          end

          def does_not_set_remember_token
            expect(response.cookies["remember_user_token"]).to be_nil
          end

          def renders_pagination
            expect(response.body).to include('<span class="olderposts-pagenumber">')
          end

          it "renders proper page 1", :aggregate_failures do
            get "/t/#{tag.name}/page/1"

            renders_title(tag)
            renders_canonical_url(tag)
          end

          def renders_title(tag)
            expect(response.body).to include("<title>#{tag.name.capitalize} - ")
          end

          def renders_canonical_url(tag)
            expect(response.body).to include("<link rel=\"canonical\" href=\"http://forem.test/t/#{tag.name}\" />")
          end

          def renders_page_2_title(tag)
            expect(response.body).to include("<title>#{tag.name.capitalize} Page 2 - ")
          end

          def renders_page_2_canonical_url(tag)
            expected_tag = "<link rel=\"canonical\" href=\"http://forem.test/t/#{tag.name}/page/2\" />"
            expect(response.body).to include(expected_tag)
          end

          it "returns not found when page is below 1 or exceeds MAX_PAGE", :aggregate_failures do
            expect { get "/t/#{tag.name}/page/0" }.to raise_error(ActiveRecord::RecordNotFound)
            expect do
              get "/t/#{tag.name}/page/#{Stories::TaggedArticlesController::MAX_PAGE + 1}"
            end.to raise_error(ActiveRecord::RecordNotFound)
          end

          it "clamps sidebar pagination links to MAX_PAGE", :aggregate_failures do
            allow(Rails.cache).to receive(:fetch).and_call_original
            allow(Rails.cache).to receive(:fetch)
              .with("#{tag.cache_key}/article-cached-tagged-count", { expires_in: 72.hours })
              .and_return(50_000)

            get "/t/#{tag.name}"

            expect(response).to have_http_status(:ok)
            expected_link = %(<a href="http://forem.test/t/#{tag.name}/page/100" class="olderposts-pagenumber">100</a>)
            expect(response.body).to include(expected_link)
            expect(response.body).not_to include("/page/5000")
          end

          def capture_count_queries(tag_name)
            count_queries = []
            callback = lambda do |*, payload|
              next unless payload[:sql].include?("SELECT COUNT(*)")

              binds = payload[:type_casted_binds]
              binds = binds.call if binds.respond_to?(:call)
              count_queries << { sql: payload[:sql], binds: Array(binds) }
            end
            ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
              get "/t/#{tag_name}"
            end
            count_queries
          end

          def capped_subquery_count?(query, expected_limit)
            match = query[:sql].match(/LIMIT (?:\$(\d+)|(\d+))\b.*subquery_for_count/)
            return false unless match

            match[1] ? query[:binds][match[1].to_i - 1] == expected_limit : match[2].to_i == expected_limit
          end

          it "caps the published article count query at SIGNED_OUT_RECORD_COUNT * MAX_PAGE", :aggregate_failures do
            stub_const("Stories::TaggedArticlesController::SIGNED_OUT_RECORD_COUNT", 1)
            stub_const("Stories::TaggedArticlesController::MAX_PAGE", 2)
            create_list(:article, 3, user: user, published: true, tags: [tag.name], score: 20)

            count_queries = capture_count_queries(tag.name)

            expect(response).to have_http_status(:ok)
            expect(count_queries).to include(satisfy { |query| capped_subquery_count?(query, 2) })
            expected_link = %(<a href="http://forem.test/t/#{tag.name}/page/2" class="olderposts-pagenumber">2</a>)
            expect(response.body).to include(expected_link)
            expect(response.body).not_to include("/page/3")
          end

          it "caps the approved article count query when tag requires approval", :aggregate_failures do
            approval_tag = create(:tag, supported: true, requires_approval: true)
            stub_const("Stories::TaggedArticlesController::SIGNED_OUT_RECORD_COUNT", 1)
            stub_const("Stories::TaggedArticlesController::MAX_PAGE", 2)
            create_list(:article, 3, user: user, published: true, approved: true, tags: [approval_tag.name], score: 20)

            count_queries = capture_count_queries(approval_tag.name)

            expect(response).to have_http_status(:ok)
            expect(count_queries).to include(satisfy { |query| capped_subquery_count?(query, 2) })
            expect(response.body).to include(
              %(<a href="http://forem.test/t/#{approval_tag.name}/page/2" class="olderposts-pagenumber">2</a>),
            )
            expect(response.body).not_to include("/page/3")
          end
        end
      end
    end
  end
end
# rubocop:enable RSpec/NestedGroups
