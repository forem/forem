require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Feed comment preview loading" do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:viewer, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:first_article, refind: true) do
    create(:article, user: author, featured: true, score: 100, tags: "ruby", with_main_image: false).tap do |article|
      article.update_columns(score: 100, published_at: 1.day.ago)
    end
  end
  let_it_be(:second_article, refind: true) do
    create(:article, user: author, featured: true, score: 100, tags: "ruby", with_main_image: false).tap do |article|
      article.update_columns(score: 100, published_at: 1.day.ago)
    end
  end
  let_it_be(:base_comments) do
    [first_article, second_article].flat_map do |article|
      Array.new(4) do |index|
        create(:comment, commentable: article, user: author, score: 20,
                         body_markdown: "Preview #{article.id}-#{index}", created_at: (10 - index).minutes.ago)
      end
    end
  end
  let(:articles) { [first_article, second_article] }
  let(:comments) { base_comments.dup }

  before do
    sign_in viewer
  end

  def capture_comment_loading(&block)
    result = { queries: [], rows: 0, context_note_queries: [] }
    sql_callback = lambda do |*, payload|
      next if payload[:name] == "SCHEMA"

      result[:queries] << payload[:sql] if payload[:sql].include?('FROM "comments"')
      result[:context_note_queries] << payload[:sql] if payload[:sql].include?('FROM "context_notes"')
    end
    instantiation_callback = lambda do |*, payload|
      result[:rows] += payload[:record_count] if payload[:class_name] == "Comment"
    end

    ActiveSupport::Notifications.subscribed(sql_callback, "sql.active_record") do
      ActiveSupport::Notifications.subscribed(instantiation_callback, "instantiation.active_record", &block)
    end
    result
  end

  def expected_previews(article)
    comments.select { |comment| comment.commentable_id == article.id }
      .sort_by(&:created_at).last(3).reverse.map do |comment|
        {
          "comment_id" => comment.id,
          "user_id" => author.id,
          "published_timestamp" => comment.decorate.published_timestamp,
          "published_at_int" => comment.decorate.published_at_int,
          "safe_processed_html" => comment.safe_processed_html,
          "path" => comment.path,
          "username" => author.username,
          "name" => author.name,
          "profile_image_90" => author.profile_image_90
        }
      end
  end

  it "bounds cold comment loading, skips comment queries on cache hits, loads only changed cards, and bounds later " \
     "pages across feed strategies", :aggregate_failures do
    original = ActionController::Base.perform_caching
    ActionController::Base.perform_caching = true
    create(:feed_config)

    %w[basic configured weighted large_forem_experimental].each_with_index do |strategy, index|
      allow(Settings::UserExperience).to receive(:feed_strategy).and_return(strategy)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      loading = capture_comment_loading { get stories_feed_path }

      expect(response).to have_http_status(:ok)
      first_payload = response.parsed_body
      articles.each do |article|
        card = first_payload.detect { |item| item["id"] == article.id }
        expect(card.fetch("top_comments")).to eq(expected_previews(article))
      end
      expect(loading[:rows]).to eq(6)
      expect(loading[:queries].size).to eq(1)
      expect(loading[:context_note_queries].size).to eq(1)
      expect(loading[:context_note_queries].first).to include('ORDER BY "context_notes"."id" ASC')
      projection = loading[:queries].first.split(" FROM ").first
      expect(projection).to include('"comments"."processed_html"')
      expect(projection).not_to include('"comments".*', '"body_markdown"', '"body_html"', '"semantic_embedding"')

      cached_loading = capture_comment_loading { get stories_feed_path }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.sort_by { |item| item["id"] }).to eq(first_payload.sort_by { |item| item["id"] })
      expect(cached_loading).to eq(queries: [], rows: 0, context_note_queries: [])

      unchanged_card = first_payload.detect { |item| item["id"] == articles.last.id }
      articles.first.update_column(:last_comment_at, (index + 1).minutes.from_now)

      partial_loading = capture_comment_loading { get stories_feed_path }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.detect { |item| item["id"] == articles.last.id }).to eq(unchanged_card)
      expect(partial_loading[:rows]).to eq(3)
      expect(partial_loading[:queries].size).to eq(1)
      expect(partial_loading[:context_note_queries].size).to eq(1)
    end

    allow(Articles::Feeds::Latest).to receive(:call).with(tag: nil, page: 3)
      .and_return(Article.where(id: articles.map(&:id)).limited_column_select)

    later_page_loading = capture_comment_loading { get stories_feed_path(page: 3, timeframe: "latest") }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck("id")).to match_array(articles.map(&:id))
    expect(later_page_loading[:rows]).to eq(6)
    expect(later_page_loading[:queries].size).to eq(1)
  ensure
    ActionController::Base.perform_caching = original
  end

  it "excludes replies, hidden, deleted, and low-score comments before choosing previews", :aggregate_failures do
    allow(Settings::UserExperience).to receive(:feed_strategy).and_return("configured")
    create(:feed_config)
    create(:comment, commentable: articles.first, user: author, parent: comments.first, score: 30)
    create(:comment, commentable: articles.first, user: author, hidden_by_commentable_user: true, score: 30)
    create(:comment, commentable: articles.first, user: author, deleted: true, score: 30)
    create(:comment, commentable: articles.first, user: author, score: 4)
    comments << create(
      :comment,
      commentable: articles.first,
      user: author,
      score: 5,
      body_markdown: "Newest eligible comment at the score boundary",
    )

    loading = capture_comment_loading { get stories_feed_path }

    card = response.parsed_body.detect { |item| item["id"] == articles.first.id }
    expect(card.fetch("top_comments")).to eq(expected_previews(articles.first))
    expect(loading[:rows]).to eq(6)
    expect(articles.first.more_inclusive_recent_good_comments.count).to eq(5)
  end

  it "skips preloading on the HTML home page and handles signed-out, empty-comment, and pinned stories",
     :aggregate_failures do
    allow(Settings::UserExperience).to receive(:feed_strategy).and_return("large_forem_experimental")

    html_loading = capture_comment_loading { get "/" }

    expect(response).to have_http_status(:ok)
    expect(html_loading).to eq(queries: [], rows: 0, context_note_queries: [])

    sign_out viewer
    allow(Settings::UserExperience).to receive(:feed_strategy).and_return("basic")

    signed_out_loading = capture_comment_loading { get stories_feed_path }

    expect(response).to have_http_status(:ok)
    articles.each do |article|
      card = response.parsed_body.detect { |item| item["id"] == article.id }
      expect(card.fetch("top_comments")).to eq(expected_previews(article))
    end
    expect(signed_out_loading[:rows]).to eq(6)
    expect(signed_out_loading[:queries].size).to eq(1)
    expect(signed_out_loading[:context_note_queries].size).to eq(1)
    expect(signed_out_loading[:context_note_queries].first).to include('ORDER BY "context_notes"."id" ASC')

    sign_in viewer
    empty_article = create(:article, user: author, featured: true, score: 100, with_tags: false, with_main_image: false)

    empty_loading = capture_comment_loading { get stories_feed_path }

    empty_card = response.parsed_body.detect { |item| item["id"] == empty_article.id }
    expect(empty_card.fetch("top_comments")).to eq([])
    expect(empty_loading[:rows]).to eq(6)

    pinned = create(:article, user: author, with_tags: false, with_main_image: false)
    pinned_comments = create_list(:comment, 4, commentable: pinned, user: author, score: 20)
    pinned.update_columns(score: -1000, featured: false)
    PinnedArticle.set(pinned)

    pinned_loading = capture_comment_loading { get stories_feed_path }

    expect(response).to have_http_status(:ok)
    pinned_card = response.parsed_body.first
    expect(pinned_card.fetch("id")).to eq(pinned.id)
    expect(pinned_card.fetch("top_comments").size).to eq(3)
    expect(pinned_card.fetch("top_comments").pluck("comment_id")).to match_array(pinned_comments.last(3).map(&:id))
    expect(pinned_loading[:rows]).to eq(9)
    expect(pinned_loading[:queries].size).to eq(1)
    expect(pinned_loading[:context_note_queries].size).to eq(1)
  end
end
