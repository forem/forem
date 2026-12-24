require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Full discussion sorting and author replies filter" do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:co_author, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:reader, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, co_author_ids: [co_author.id], with_tags: false, with_main_image: false)
  end
  let_it_be(:unreplied_article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:empty_article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end

  let_it_be(:oldest_reader_thread, refind: true) do
    create(:comment, commentable: article, user: reader, score: 5,
                     created_at: 3.days.ago, body_markdown: "oldest-reader-question")
  end
  let_it_be(:author_reply, refind: true) do
    create(:comment, commentable: article, user: author, parent: oldest_reader_thread, score: 10,
                     created_at: 2.days.ago, body_markdown: "author-detailed-answer")
  end
  let_it_be(:top_reader_only_thread, refind: true) do
    create(:comment, commentable: article, user: reader, score: 50,
                     created_at: 2.days.ago, body_markdown: "top-reader-only-comment")
  end
  let_it_be(:newest_coauthor_thread, refind: true) do
    create(:comment, commentable: article, user: reader, score: 20,
                     created_at: 1.day.ago, body_markdown: "newest-coauthor-question")
  end
  let_it_be(:coauthor_reply, refind: true) do
    create(:comment, commentable: article, user: co_author, parent: newest_coauthor_thread, score: 8,
                     created_at: 12.hours.ago, body_markdown: "coauthor-helpful-answer")
  end
  let_it_be(:unreplied_comment, refind: true) do
    create(:comment, commentable: unreplied_article, user: reader, score: 10,
                     body_markdown: "waiting-for-author-response")
  end

  before do
    allow(Settings::Community).to receive(:staff_user_id).and_return(nil)
  end

  describe "sorting full discussions" do
    it "sorts by top (default), latest, and oldest and falls back cleanly on invalid params", :aggregate_failures do
      get "#{article.path}/comments"
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).not_to include("no-store")
      expect(response.headers["Surrogate-Key"]).to include(article.record_key)
      expect(response.body.index("top-reader-only-comment")).to be < response.body.index("newest-coauthor-question")
      expect(response.body.index("newest-coauthor-question")).to be < response.body.index("oldest-reader-question")
      expect(response.body).to include("Author replies (2)")

      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css('[data-testid="discussion-sort-nav"] a[aria-current="page"]').text.strip).to eq("Top")
      expect(doc.at_css('[data-testid="discussion-filter-nav"] a[aria-current="page"]').text.strip)
        .to eq("All comments")

      get "#{article.path}/comments", params: { comments_sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body.index("newest-coauthor-question")).to be < response.body.index("top-reader-only-comment")
      expect(response.body.index("top-reader-only-comment")).to be < response.body.index("oldest-reader-question")

      get "#{article.path}/comments", params: { comments_sort: "oldest" }
      expect(response).to have_http_status(:ok)
      expect(response.body.index("oldest-reader-question")).to be < response.body.index("top-reader-only-comment")
      expect(response.body.index("top-reader-only-comment")).to be < response.body.index("newest-coauthor-question")

      get "#{article.path}/comments", params: { comments_sort: %w[latest], filter: %w[author] }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("top-reader-only-comment")
      expect(response.body.index("top-reader-only-comment")).to be < response.body.index("newest-coauthor-question")
    end
  end

  describe "filtering by author replies" do
    it "keeps full thread context for author and co-author replies and preserves sort order", :aggregate_failures do
      get "#{article.path}/comments", params: { filter: "author", comments_sort: "oldest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(
        "oldest-reader-question", "author-detailed-answer",
        "newest-coauthor-question", "coauthor-helpful-answer"
      )
      expect(response.body).not_to include("top-reader-only-comment")
      expect(response.body.index("oldest-reader-question")).to be < response.body.index("newest-coauthor-question")

      doc = Nokogiri::HTML(response.body)
      all_href = doc.at_css('[data-testid="discussion-filter-nav"] a[href]:not([aria-current])')["href"]
      expect(all_href).to eq("#{article.path}/comments?comments_sort=oldest")
      top_href = doc.at_css('[data-testid="discussion-sort-nav"] a')["href"]
      expect(top_href).to eq("#{article.path}/comments?filter=author")
    end

    it "ignores deleted, hidden, super-low-quality, and signed-out-invisible author replies", :aggregate_failures do
      deleted_thread = create(:comment, commentable: unreplied_article, user: reader, body_markdown: "deleted-reply-q")
      create(:comment, commentable: unreplied_article, user: author, parent: deleted_thread,
                       deleted: true, body_markdown: "deleted-author-reply")

      hidden_thread = create(:comment, commentable: unreplied_article, user: reader, body_markdown: "hidden-reply-q")
      create(:comment, commentable: unreplied_article, user: author, parent: hidden_thread,
                       hidden_by_commentable_user: true, body_markdown: "hidden-author-reply")

      deep_thread = create(:comment, commentable: unreplied_article, user: reader, body_markdown: "deep-thread-q")
      create(:comment, commentable: unreplied_article, user: reader, parent: deep_thread, score: 50,
                       body_markdown: "first-reader-reply")
      create(:comment, commentable: unreplied_article, user: author, parent: deep_thread, score: 1,
                       body_markdown: "deep-author-reply")

      neg_thread = create(:comment, commentable: unreplied_article, user: reader, body_markdown: "neg-reply-q")
      create(:comment, commentable: unreplied_article, user: author, parent: neg_thread, score: -100,
                       body_markdown: "low-quality-no-link-author-reply")

      slq_thread = create(:comment, commentable: unreplied_article, user: reader, body_markdown: "slq-reply-q")
      slq_reply = create(:comment, commentable: unreplied_article, user: author, parent: slq_thread,
                                   body_markdown: "super-low-link [site](https://example.com)")
      slq_reply.update_column(:score, -100)

      neg_parent_thread = create(:comment, commentable: unreplied_article, user: reader, body_markdown: "neg-parent-q")
      neg_parent = create(:comment, commentable: unreplied_article, user: reader, parent: neg_parent_thread,
                                    score: -10, body_markdown: "negative-intermediate")
      create(:comment, commentable: unreplied_article, user: author, parent: neg_parent, score: 10,
                       body_markdown: "author-under-negative")

      stub_const("CommentsHelper::MAX_DESCENDANT_COMMENTS_UNAUTHENTICATED", 1)

      get "#{unreplied_article.path}/comments", params: { filter: "author" }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).not_to include("no-store")
      expect(response.headers["Surrogate-Key"]).to include(unreplied_article.record_key)
      expect(response.body).to include(I18n.t("views.comments.discussion.empty.author"))
      expect(response.body).not_to include("deleted-reply-q", "hidden-reply-q", "deep-thread-q",
                                           "neg-reply-q", "slq-reply-q", "neg-parent-q")

      sign_in reader
      get "#{unreplied_article.path}/comments", params: { filter: "author" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("deep-thread-q", "deep-author-reply", "neg-reply-q",
                                       "low-quality-no-link-author-reply", "neg-parent-q", "author-under-negative")
      expect(response.body).not_to include("deleted-reply-q", "hidden-reply-q", "slq-reply-q", "super-low-link")

      sole_slq = create(:comment, commentable: empty_article, user: author,
                                  body_markdown: "sole-super-low [link](https://example.com)")
      sole_slq.update_column(:score, -100)
      get "#{empty_article.path}/comments", params: { filter: "author" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("views.comments.discussion.empty.author"))
      expect(response.body).not_to include("sole-super-low")
    end

    it "excludes negative-score descendants for signed-out readers regardless of sort order or renderer",
       :aggregate_failures do
      create(:comment, commentable: unreplied_article, user: reader, parent: unreplied_comment, score: 5,
                       created_at: 2.days.ago, body_markdown: "positive-older-reply")
      low_reply = create(:comment, commentable: unreplied_article, user: reader, parent: unreplied_comment,
                                   score: -100, created_at: 1.hour.ago, body_markdown: "low-quality-newest-reply")
      stub_const("CommentsHelper::MAX_DESCENDANT_COMMENTS_UNAUTHENTICATED", 1)

      expect { get low_reply.path }.to raise_error(ActiveRecord::RecordNotFound)

      get "#{unreplied_article.path}/comments", params: { comments_sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("positive-older-reply")
      expect(response.body).not_to include("low-quality-newest-reply")

      allow(ForemNative).to receive(:render_comment_tree).and_return(nil)
      get "#{unreplied_article.path}/comments", params: { comments_sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("positive-older-reply")
      expect(response.body).not_to include("low-quality-newest-reply")

      sign_in reader
      get "#{unreplied_article.path}/comments", params: { comments_sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("low-quality-newest-reply", "positive-older-reply")
    end

    it "shows an empty state with recovery link and hides controls on commentless discussions", :aggregate_failures do
      get "#{unreplied_article.path}/comments", params: { filter: "author", comments_sort: "oldest" }
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css('[data-testid="discussion-empty-state"]').text)
        .to include(I18n.t("views.comments.discussion.empty.author"))
      expect(doc.at_css('[data-testid="discussion-show-all"]')["href"])
        .to eq("#{unreplied_article.path}/comments?comments_sort=oldest")

      get "#{empty_article.path}/comments"
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('data-testid="discussion-controls"')
    end
  end

  describe "locale preservation, podcast episodes, and single-comment permalinks" do
    it "preserves fr and pt locales across filter, sort, and recovery links", :aggregate_failures do
      get "/locale/fr#{article.path}/comments", params: { filter: "author", comments_sort: "latest" }
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css('[data-testid="discussion-filter-nav"]').text)
        .to include("Tous les commentaires", "Réponses de l'auteur (2)")
      expect(doc.at_css('[data-testid="discussion-sort-nav"]').text)
        .to include("Meilleurs", "Plus récents", "Plus anciens")
      expect(doc.css('[data-testid="discussion-controls"] a').map { |a| a.attr("href") })
        .to all(start_with("/locale/fr#{article.path}/comments"))

      get "/locale/xx#{article.path}/comments"
      expect(response).to have_http_status(:ok)
      xx_doc = Nokogiri::HTML(response.body)
      expect(xx_doc.css('[data-testid="discussion-controls"] a').map { |a| a.attr("href") })
        .to all(start_with("#{article.path}/comments"))

      get "/locale/pt#{unreplied_article.path}/comments", params: { filter: "author" }
      expect(response).to have_http_status(:ok)
      pt_doc = Nokogiri::HTML(response.body)
      expect(pt_doc.at_css('[data-testid="discussion-empty-state"]').text)
        .to include("Ainda não há tópicos com respostas do autor.")
      expect(pt_doc.at_css('[data-testid="discussion-show-all"]')["href"])
        .to eq("/locale/pt#{unreplied_article.path}/comments")
    end

    it "supports sorting on podcast episode discussions without author filter and leaves permalinks untouched",
       :aggregate_failures do
      podcast = create(:podcast)
      episode = create(:podcast_episode, podcast: podcast)
      create(:comment, commentable: episode, user: reader, score: 5,
                       created_at: 2.days.ago, body_markdown: "older-podcast-comment")
      create(:comment, commentable: episode, user: reader, score: 1,
                       created_at: 1.day.ago, body_markdown: "newer-podcast-comment")

      get "#{episode.path}/comments", params: { filter: "author", comments_sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('data-testid="discussion-filter-nav"')
      expect(response.body).to include('data-testid="discussion-sort-nav"')
      expect(response.body.index("newer-podcast-comment")).to be < response.body.index("older-podcast-comment")

      get oldest_reader_thread.path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('data-testid="discussion-controls"')
    end
  end
end
