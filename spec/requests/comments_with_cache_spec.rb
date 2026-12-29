# these tests were written to check the cache invalidation after adding spam role to the user
# the cache is invalidated in Comments::CalculateScoreWorker
# actually, the tests succeed if there is at least updating comment updated_at (in Comments::CalculateScoreWorker)

require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ArticleCommentsWithCache" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :admin, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: admin, published: true, with_tags: false, with_main_image: false)
  end
  let_it_be(:user2, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:parent, refind: true) do
    create(:comment, commentable: article, user: admin, body_markdown: "parent-comment")
  end

  let(:cache_store) { ActiveSupport::Cache.lookup_store(:redis_cache_store) }
  let(:cache) { Rails.cache }

  before do
    allow(Rails).to receive(:cache).and_return(cache_store)
  end

  after do
    cache_store.delete("user-#{user2.id}/role_names")
  end

  def assign_spam_role
    sidekiq_perform_enqueued_jobs do
      Moderator::ManageActivityAndRoles.handle_user_roles(
        admin: admin,
        user: user2,
        user_params: {
          note_for_current_role: "note",
          user_status: "Spam"
        },
      )
    end
  end

  describe "GET /:slug (articles)" do
    it "hides root and nested spam comments while preserving surviving comments after assigning Spam role",
       :aggregate_failures do
      sign_in admin
      create(:comment, commentable: article, user: user2, body_markdown: "root-spam-comment")
      comment = create(:comment, commentable: article, user: user2, parent: parent,
                                 body_markdown: "potential-spam-comment")
      create(:comment, commentable: article, user: admin, body_markdown: "child-comment", parent: comment)

      get article.path
      expect(response.body).to include("root-spam-comment", "potential-spam-comment", "parent-comment", "child-comment")

      assign_spam_role

      get article.path
      expect(response.body).not_to include("root-spam-comment")
      expect(response.body).not_to include("potential-spam-comment")
      expect(response.body).to include("parent-comment", "child-comment")
    end
  end

  describe "GET /:username/comment/:id_code (root comment path)" do
    it "busts cache for root comment" do
      sign_in user2

      comment = create(:comment, commentable: article, user: user2, parent: parent,
                                 body_markdown: "potential-spam-comment")
      create(:comment, commentable: article, user: admin, body_markdown: "child-comment", parent: comment)

      get parent.path
      expect(response.body).to include("potential-spam-comment")
      expect(response.body).to include("parent-comment")
      expect(response.body).to include("child-comment")

      assign_spam_role

      get parent.path
      expect(response.body).not_to include("potential-spam-comment")
    end
  end

  describe "GET /:username/:slug/comments (full comment tree)" do
    around do |example|
      original_cache_store = ActionController::Base.cache_store
      original_perform_caching = ActionController::Base.perform_caching
      ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new
      ActionController::Base.perform_caching = true
      example.run
    ensure
      ActionController::Base.perform_caching = original_perform_caching
      ActionController::Base.cache_store = original_cache_store
    end

    it "renders each top-level thread without writing a per-thread fragment" do
      child = create(:comment, commentable: article, user: user2, parent: parent, body_markdown: "child-comment")
      allow(ActionController::Base.cache_store).to receive(:write).and_call_original

      get "#{article.path}/comments"
      expect(response.body).to include("parent-comment", "child-comment")
      expect(ActionController::Base.cache_store).not_to have_received(:write)
        .with(satisfy { |key| key.to_s.include?("comment_root") }, any_args)

      child.update_columns(processed_html: "<p>edited-child-comment</p>")
      get "#{article.path}/comments"
      expect(response.body).to include("edited-child-comment")
    end
  end
end
