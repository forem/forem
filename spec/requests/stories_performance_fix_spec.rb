require "rails_helper"

RSpec.describe "StoriesPerformanceFix" do
  let(:user) { create(:user) }

  def create(name, *traits, **options)
    return super(:user, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  describe "GET /:username/:slug (article show with collection)" do
    let(:collection) { create(:collection, user: user) }
    let(:article) do
      create(:article, user: user, published: true, with_collection: collection,
                       cached_tag_list: "ruby, rails", main_image: "https://example.com/image.png")
    end

    it "renders collection navigation, user stickies (GetUserStickies), and trending stickies (SuggestStickies) " \
       "without MissingAttributeError", :aggregate_failures do
      other_collection_article = create(
        :article, user: user, published: true, with_collection: collection,
                  cached_tag_list: "ruby", main_image: "https://example.com/other.png"
      )
      career_article = create(
        :article, user: create(:user, :without_profile), published: true,
                  cached_tag_list: "career", score: 50, comment_score: 20
      )
      career_article.update_columns(published_at: 1.day.ago)

      # Collection partial uses: id, path, title, slug, published_at, crossposted_at,
      # user_id, organization_id, cached_tag_list, subforem_id, main_image.
      # GetUserStickies uses: id, path, title, cached_tag_list, organization_id, user_id, subforem_id.
      get article.path
      follow_redirect! if response.status == 301
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("series-switcher", other_collection_article.title)
      expect(response.body).to include("More from")

      # Remove the other same-author article so GetUserStickies returns empty and SuggestStickies runs.
      # SuggestStickies uses: id, path, title, cached_tag_list, cached_user, organization_id, user_id.
      other_collection_article.destroy!
      get article.path
      follow_redirect! if response.status == 301
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Trending on", career_article.title)
    end
  end

  describe "GET /:username (user profile with articles)" do
    it "renders profile stories, pinned articles, reading time, and preloaded context notes without loading " \
       "processed_html", :aggregate_failures do
      unpinned_article = create(
        :article, user: user, published: true, cached_tag_list: "ruby",
                  main_image: "https://example.com/image.png"
      )
      pinned_article = create(
        :article, user: user, published: true, cached_tag_list: "ruby",
                  main_image: "https://example.com/image.png"
      )
      create(:profile_pin, profile: user, pinnable: pinned_article)
      create(:context_note, article: unpinned_article, content: "first note")
      create(:context_note, article: unpinned_article, content: "second note")
      create(:context_note, article: pinned_article, content: "pinned note")

      story_queries = []
      context_note_queries = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql]
        story_queries << sql if sql.start_with?('SELECT "articles"."path", "articles"."title"')
        context_note_queries += 1 if sql.include?('"context_notes"')
      end

      # minimal_feed_column_select provides: path, title, id, published, comments_count,
      # public_reactions_count, cached_tag_list, main_image, main_image_background_hex_color,
      # updated_at, slug, video, user_id, organization_id, video_source_url, video_code,
      # video_thumbnail_url, video_closed_caption_track_url, cached_user, cached_organization,
      # published_at, crossposted_at, description, reading_time, video_duration_in_seconds,
      # score, last_comment_at, main_image_height, type_of, edited_at, subforem_id
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get "/#{user.username}"
      end

      expect(response).to have_http_status(:ok)
      expect(story_queries.size).to eq(2)
      expect(story_queries).to all(exclude("processed_html"))
      expect(context_note_queries).to eq(1)
      expect(response.body).to include(
        unpinned_article.title, pinned_article.title, "min read", "Pinned", "first note", "pinned note"
      )
      expect(response.body).not_to include("second note")
    end
  end

  describe "GET /:org_slug (organization profile with articles)" do
    let(:org) { create(:organization) }

    it "renders organization profile page and article cards with all required columns", :aggregate_failures do
      create(:organization_membership, user: user, organization: org)
      org_articles = Array.new(2) do
        create(:article, organization: org, user: user, published: true,
                         cached_tag_list: "devops", main_image: "https://example.com/org.png")
      end

      get "/#{org.slug}"

      expect(response).to have_http_status(:ok)
      org_articles.each do |a|
        expect(response.body).to include(a.title)
      end
    end
  end
end
