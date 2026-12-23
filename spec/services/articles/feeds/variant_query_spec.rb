require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::VariantQuery, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:signed_in_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:user] ||= author unless options.key?(:user_id)
      options[:tag_list] = "ruby" unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user article].include?(name)

    super
  end

  # We're exercising each named feed variant to ensure that the queries are valid SQL.
  # Only test the 3 most recent variant files to reduce test time
  Rails.root.glob(File.join(Articles::Feeds::VariantAssembler::DIRECTORY, "/*.json"))
    .sort_by(&:basename)
    .last(3)
    .reverse_each do |pathname|
    variant = pathname.basename(".json").to_s.to_sym

    describe ".build_for with #{variant} variant" do
      subject(:query_call) { variant_query.call }

      let(:variant_query) { described_class.build_for(variant: variant, user: user) }

      it "executes valid SQL for nil and signed-in users without querying reactions or comment collections",
         :aggregate_failures do
        article = create(:article)
        create(:comment, commentable: article, user: author, score: 20)
        create(:reaction, reactable: article, user: signed_in_user, category: "like")
        article.update_column(:score, 100)

        expected_pattern = /
          AND\ articles\.published_at\ >\ '[^']+'\s+
          AND\ \(\(articles\.published_at\ >\ '[^']+'\)\ OR\ \(articles\.last_comment_at\ >\ '[^']+'\)\)
        /x

        nil_user_query = described_class.build_for(variant: variant, user: nil).call
        expect(nil_user_query).to be_a(ActiveRecord::Relation)
        expect(nil_user_query.to_sql.squish).to match(expected_pattern)
        expect(nil_user_query.to_a).to contain_exactly(article)

        user_query = described_class.build_for(variant: variant, user: signed_in_user).call
        expect(user_query).to be_a(ActiveRecord::Relation)

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        results = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { user_query.to_a }

        expect(results).to contain_exactly(article)
        expect(queries.select { |sql| sql.include?('"reactions"') }).to be_empty
        expect(queries.select { |sql| sql.include?('FROM "comments"') }).to be_empty
        expect(results.first.public_reaction_categories.map(&:slug)).to eq([:like])
      end

      # Filtering, lookback, and composition rules below are variant-agnostic VariantQuery logic;
      # exercise them once against :original instead of repeating them across every variant.
      next unless variant == :original

      describe "#call with nil user" do
        let(:user) { nil }

        it "includes an article in the conditional lookback window only when it has a recent comment",
           :aggregate_failures do
          lookback_offset = variant_query.config.max_days_since_published.days
          recent_comment_article = create(:article, with_tags: false)
          recent_comment_article.update_columns(published_at: (lookback_offset + 6.hours).ago,
                                                last_comment_at: 4.hours.ago)
          stale_comment_article = create(:article, with_tags: false)
          stale_comment_article.update_columns(published_at: (lookback_offset + 6.hours).ago,
                                               last_comment_at: 8.hours.ago)
          too_old_article = create(:article, with_tags: false)
          too_old_article.update_columns(published_at: (lookback_offset + 18.hours).ago,
                                         last_comment_at: 4.hours.ago)

          results = query_call.to_a
          expect(results).to include(recent_comment_article)
          expect(results).not_to include(stale_comment_article, too_old_article)
        end

        it "loads articles from the current subforem without querying subforems", :aggregate_failures do
          subforem = create(:subforem)
          article = create(:article, with_tags: false)
          article.update_column(:subforem_id, subforem.id)
          RequestStore.store[:subforem_id] = subforem.id

          subforem_queries = []
          callback = lambda do |_name, _start, _finish, _id, payload|
            subforem_queries << payload[:sql] if payload[:sql].include?('"subforems"')
          end
          result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { query_call.to_a }

          expect(result).to contain_exactly(article)
          expect(subforem_queries).to be_empty
        ensure
          RequestStore.store.delete(:subforem_id)
        end
      end

      describe "#call with a non-nil user" do
        let(:user) { signed_in_user }

        it "excludes negative scored articles while returning non-negative ones", :aggregate_failures do
          positive_article = create(:article, score: 1)
          negative_article = create(:article, score: -1)
          expect(query_call).to be_a(ActiveRecord::Relation)
          results = query_call.to_a
          expect(results).to include(positive_article)
          expect(results).not_to include(negative_article)
        end

        it "applies the user's last page view lookback and recent comment window", :aggregate_failures do
          viewed_article = create(:article, with_tags: false)
          create_list(:page_view, 2, user: user, article: viewed_article) # Recent pageviews

          stale_comment_article = create(:article)
          stale_comment_article.update_columns(published_at: 27.hours.ago, last_comment_at: 22.hours.ago)

          recent_comment_article = create(:article)
          recent_comment_article.update_columns(published_at: 27.hours.ago, last_comment_at: 4.hours.ago)

          too_old_article = create(:article)
          too_old_article.update_columns(published_at: 38.hours.ago, last_comment_at: 4.hours.ago)

          expect(query_call).to be_a(ActiveRecord::Relation)
          results = query_call.to_a
          expect(results).to include(recent_comment_article)
          expect(results).not_to include(stale_comment_article, too_old_article)
        end

        it "accepts comment variants without eagerly loading their full comment collections", :aggregate_failures do
          query = described_class.build_for(variant: variant, user: build_stubbed(:user))
          # rubocop:disable Performance/CollectionLiteralInLoop
          %w[top_comments
             more_inclusive_top_comments
             recent_good_comments
             more_inclusive_recent_good_comments
             most_inclusive_recent_good_comments].each do |test_value|
            expect(query.call(comments_variant: test_value).includes_values)
              .not_to include({ test_value.to_sym => :user })
          end
          # rubocop:enable Performance/CollectionLiteralInLoop
        end

        it "filters articles according to user AI disclosure preferences", :aggregate_failures do
          no_ai_article = create(:article, ai_disclosure_level: :no_ai)
          autonomous_article = create(:article, ai_disclosure_level: :fully_autonomous)

          user.setting.update!(feed_ai_preference: :hide_fully_autonomous)
          hidden_results = described_class.build_for(variant: variant, user: user).call.to_a
          expect(hidden_results).to include(no_ai_article)
          expect(hidden_results).not_to include(autonomous_article)

          user.setting.update!(feed_ai_preference: :show_all)
          all_results = described_class.build_for(variant: variant, user: user).call.to_a
          expect(all_results).to include(no_ai_article, autonomous_article)
        end
      end

      describe "#featured_story_and_default_home_feed" do
        let(:user) { nil }

        it "returns an array with two elements and entries", :aggregate_failures do
          featured_article = create(:article, with_tags: false, main_image: "https://example.com/featured.png")
          create_list(:article, 2, user: author, with_tags: false, with_main_image: false)
          response = variant_query.featured_story_and_default_home_feed(user_signed_in: false)
          expect(response).to be_a(Array)
          expect(response[0]).to eq(featured_article)
          expect(response[1]).to be_a(ActiveRecord::Relation)
          # You cannot use "count" because the constructed query
          # includes a select clause which gums up the counting
          # mechanism.
          expect(response[1].length).to eq(3)
        end
      end
    end
  end

  Rails.root.glob("spec/fixtures/feed-variants/broken/*.json").each do |pathname|
    variant = pathname.basename(".json").to_s.to_sym
    describe ".build_for with broken #{variant} variant" do
      subject(:query_call) { variant_query.call }

      let(:variant_config) do
        # Assembling the config and not polluting the variant cache with broken levers.
        Articles::Feeds::VariantAssembler.call(variant: variant, variants: {},
                                               dir: "spec/fixtures/feed-variants/broken")
      end
      let(:variant_query) { described_class.build_for(variant: variant, user: user, assembler: stubbed_assembler) }

      # We already assembled the variant's config, let's short circuit that for the query
      let(:stubbed_assembler) { ->(*) { variant_config } }

      context "with a non-nil user" do
        let(:user) { build_stubbed(:user) }

        it { within_block_is_expected.to raise_error(Articles::Feeds::RelevancyLever::ConfigurationError) }
      end

      context "with a nil user" do
        let(:user) { nil }

        it { within_block_is_expected.to raise_error(Articles::Feeds::RelevancyLever::ConfigurationError) }
      end
    end
  end
end
