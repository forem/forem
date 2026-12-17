require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Api::V0::CommentsController and Api::V1::CommentsController share Api::CommentsController
# and identical Jbuilder views. Exhaustive shared-concern matrices live in
# spec/requests/api/v1/comments_spec.rb; this spec covers V0 routing, deprecation headers,
# Jbuilder fallback parity, format rejection, and representative article/podcast flows.
RSpec.describe "Api::V0::Comments" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:root_comment, refind: true) { create(:comment, commentable: article, user: user) }
  let_it_be(:child_comment, refind: true) { create(:comment, commentable: article, parent: root_comment, user: user) }
  let_it_be(:grandchild_comment, refind: true) do
    create(:comment, commentable: article, parent: child_comment, user: user)
  end
  let_it_be(:great_grandchild_comment, refind: true) do
    create(:comment, commentable: article, parent: grandchild_comment, user: user)
  end
  let_it_be(:podcast, refind: true) { create(:podcast) }
  let_it_be(:podcast_episode, refind: true) { create(:podcast_episode, podcast: podcast) }
  let_it_be(:podcast_comment, refind: true) { create(:comment, commentable: podcast_episode, user: user) }

  def build_comment_tree
    great_grandchild_comment
  end

  def find_root_comment(response)
    response.parsed_body.detect do |cm|
      cm["id_code"] == root_comment.id_code_generated
    end
  end

  def find_child_comment(response, action = :index)
    body = response.parsed_body

    root_comment_json = if action == :index
                          body.detect do |cm|
                            cm["id_code"] == root_comment.id_code_generated
                          end
                        else
                          body
                        end

    root_comment_json["children"].detect do |cm|
      cm["id_code"] == child_comment["id_code"]
    end
  end

  describe "GET /api/comments" do
    it "returns not found if wrong article id" do
      get api_comments_path(a_id: "gobbledygook")

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the article is unpublished" do
      root_comment
      article.update_columns(published: false)

      get api_comments_path(a_id: article.id)

      expect(response).to have_http_status(:not_found)
    end

    it "returns the nested comment tree and metadata for an article", :aggregate_failures do
      build_comment_tree

      get api_comments_path(a_id: article.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(1)
      expect(response.parsed_body.pluck("id_code")).to match_array(article.comments.roots.map(&:id_code_generated))

      child_comment_json = find_child_comment(response)
      expect(child_comment_json["id_code"]).to eq(child_comment.id_code_generated)

      root_comment_json = find_root_comment(response)
      expect(root_comment_json).to include("created_at" => root_comment.created_at.utc.iso8601)
      expect(root_comment_json.dig("children", 0, "children", 0, "id_code")).to eq(
        grandchild_comment.id_code_generated,
      )
      expect(root_comment_json.dig("children", 0, "children", 0, "children", 0, "id_code")).to eq(
        great_grandchild_comment.id_code_generated,
      )
    end

    it "sets the correct edge caching surrogate key for all the comments" do
      build_comment_tree
      sibling_root_comment = create(:comment, commentable: article, user: user)

      get api_comments_path(a_id: article.id)

      expected_key = [
        article.record_key, "comments", sibling_root_comment.record_key,
        root_comment.record_key, child_comment.record_key,
        grandchild_comment.record_key, great_grandchild_comment.record_key
      ].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    context "when getting by podcast episode id" do
      it "not found if bad podcast episode id" do
        get api_comments_path(p_id: "asdfghjkl")
        expect(response).to have_http_status(:not_found)
      end

      it "returns comment if good podcast episode id", :aggregate_failures do
        get api_comments_path(p_id: podcast_episode.id)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
        expect(response.headers["surrogate-key"].split).to include(
          podcast_episode.record_key, "podcasts/#{podcast.slug}", podcast_comment.record_key
        )
      end
    end
  end

  describe "GET /api/comments/:id" do
    it "returns not found if wrong comment id" do
      get api_comment_path("foobar")

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the comment belongs to an unpublished article" do
      comment = root_comment
      article.update_columns(published: false)

      get api_comment_path(comment.id_code_generated)

      expect(response).to have_http_status(:not_found)
    end

    it "returns the comment, its nested descendants, and edge caching surrogate key", :aggregate_failures do
      build_comment_tree

      get api_comment_path(root_comment.id_code_generated)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id_code"]).to eq(root_comment.id_code_generated)
      expect(find_child_comment(response, :show)["id_code"]).to eq(child_comment.id_code_generated)
      expect(response.parsed_body.dig("children", 0, "children", 0, "id_code")).to eq(
        grandchild_comment.id_code_generated,
      )
      expect(response.parsed_body.dig("children", 0, "children", 0, "children", 0, "id_code")).to eq(
        great_grandchild_comment.id_code_generated,
      )

      expected_key = [
        article.record_key, "comments", root_comment.record_key, child_comment.record_key,
        grandchild_comment.record_key, great_grandchild_comment.record_key
      ].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "includes podcast episode and podcast surrogate keys for a podcast comment", :aggregate_failures do
      get api_comment_path(podcast_comment.id_code_generated)

      expect(response).to have_http_status(:ok)
      expect(response.headers["surrogate-key"].split).to include(
        podcast_episode.record_key, "podcasts/#{podcast.slug}", "comments", podcast_comment.record_key
      )
    end

    it "matches the Jbuilder fallback on V0 index and show with identical headers and JSON",
       :aggregate_failures do
      expect(ForemNative.available?).to be(true)
      allow(ForemNative).to receive(:serialize_api_comments_json).and_call_original

      build_comment_tree
      child_comment.update!(deleted: true)

      get api_comments_path(a_id: article.id)
      native_index_body = response.body
      native_index_keys = response.headers["surrogate-key"].split.to_set
      native_index_warning = response.headers["Warning"]
      expect(native_index_warning).to include("V0 (beta) API")
      deleted_index_child = find_child_comment(response)
      expect(deleted_index_child).to include("body_html" => "<p>#{Comment.title_deleted}</p>", "user" => {})
      expect(deleted_index_child["children"]).not_to be_empty

      get api_comment_path(root_comment.id_code_generated)
      native_show_body = response.body
      native_show_keys = response.headers["surrogate-key"].split.to_set
      deleted_show_child = find_child_comment(response, :show)
      expect(deleted_show_child).to include("body_html" => "<p>#{Comment.title_deleted}</p>", "user" => {})
      expect(deleted_show_child["children"]).not_to be_empty
      expect(ForemNative).to have_received(:serialize_api_comments_json).twice

      allow(ForemNative).to receive(:available?).and_return(false)

      get api_comments_path(a_id: article.id)
      expect(response.body).to eq(native_index_body)
      expect(response.headers["surrogate-key"].split.to_set).to eq(native_index_keys)
      expect(response.headers["Warning"]).to eq(native_index_warning)

      get api_comment_path(root_comment.id_code_generated)
      expect(response.body).to eq(native_show_body)
      expect(response.headers["surrogate-key"].split.to_set).to eq(native_show_keys)
    end

    it "preserves unsupported format rejection on V0 comments index" do
      build_comment_tree

      expect do
        get api_comments_path(a_id: article.id, format: :xml)
      end.to raise_error(ActionController::UnknownFormat)
    end
  end
end
