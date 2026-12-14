require "rails_helper"

RSpec.describe "Api::V1::Comments" do
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let(:root_comment) { create(:comment, commentable: article, user: user) }
  let(:child_comment) do
    create(:comment, commentable: article, parent: root_comment, user: user)
  end
  let(:grandchild_comment) do
    create(:comment, commentable: article, parent: child_comment, user: user)
  end
  let(:great_grandchild_comment) do
    create(:comment, commentable: article, parent: grandchild_comment, user: user)
  end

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
      get api_comments_path(a_id: "gobbledygook"), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the article is unpublished" do
      root_comment
      article.update_columns(published: false)

      get api_comments_path(a_id: article.id), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the article is scheduled for the future" do
      root_comment
      article.update_columns(published_at: 1.day.from_now)

      get api_comments_path(a_id: article.id), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns the nested comment tree, metadata, AI disclosure fields, and surrogate keys", :aggregate_failures do
      build_comment_tree
      root_comment.update!(ai_disclosure_level: :some_ai)
      sibling_root_comment = create(:comment, commentable: article, user: user)

      get api_comments_path(a_id: article.id), headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(2)
      expect(response.parsed_body.pluck("id_code")).to match_array(article.comments.roots.map(&:id_code_generated))

      child_comment_json = find_child_comment(response)
      expect(child_comment_json["id_code"]).to eq(child_comment.id_code_generated)

      root_comment_json = find_root_comment(response)
      expect(root_comment_json).to include(
        "created_at" => root_comment.created_at.utc.iso8601,
        "ai_disclosure_level" => "some_ai",
      )
      expect(root_comment_json).to have_key("ai_disclosure_label")
      expect(root_comment_json.dig("children", 0, "children", 0, "id_code")).to eq(
        grandchild_comment.id_code_generated,
      )
      expect(root_comment_json.dig("children", 0, "children", 0, "children", 0, "id_code")).to eq(
        great_grandchild_comment.id_code_generated,
      )

      expected_key = [
        article.record_key, "comments", sibling_root_comment.record_key,
        root_comment.record_key, child_comment.record_key,
        grandchild_comment.record_key, great_grandchild_comment.record_key
      ].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "redacts deleted and hidden comments while preserving their children", :aggregate_failures do
      grandchild_comment
      child_comment.update!(deleted: true)

      get api_comments_path(a_id: article.id), headers: headers

      deleted_child = find_child_comment(response)
      expect(deleted_child["id_code"]).to eq(child_comment.id_code_generated)
      expect(deleted_child["body_html"]).to eq("<p>#{Comment.title_deleted}</p>")
      expect(deleted_child["user"]).to be_empty
      expect(deleted_child["children"]).not_to be_empty

      child_comment.update!(deleted: false, hidden_by_commentable_user: true)

      get api_comments_path(a_id: article.id), headers: headers

      hidden_child = find_child_comment(response)
      expect(hidden_child["id_code"]).to eq(child_comment.id_code_generated)
      expect(hidden_child["body_html"]).to eq("<p>#{Comment.title_hidden}</p>")
      expect(hidden_child["user"]).to be_empty
      expect(hidden_child["children"]).not_to be_empty
    end

    context "when getting by podcast episode id" do
      let(:podcast) { create(:podcast) }
      let(:podcast_episode) { create(:podcast_episode, podcast: podcast) }
      let(:comment) { create(:comment, commentable: podcast_episode, user: user) }

      it "not found if bad podcast episode id" do
        get api_comments_path(p_id: "asdfghjkl"), headers: headers
        expect(response).to have_http_status(:not_found)
      end

      it "returns comment if good podcast episode id", :aggregate_failures do
        comment
        get api_comments_path(p_id: podcast_episode.id), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
        expect(response.headers["surrogate-key"].split).to include(
          podcast_episode.record_key, "podcasts/#{podcast.slug}", comment.record_key
        )
      end

      it "returns not found when the podcast episode is unreachable" do
        comment
        podcast_episode.update!(reachable: false)

        get api_comments_path(p_id: podcast_episode.id), headers: headers

        expect(response).to have_http_status(:not_found)
      end

      it "returns not found when the podcast is unpublished" do
        comment
        podcast.update!(published: false)

        get api_comments_path(p_id: podcast_episode.id), headers: headers

        expect(response).to have_http_status(:not_found)
      end
    end

    context "when using pagination" do
      it "paginates with page/per_page, ignores per_page without page, and handles Kaminari and enum fallbacks",
         :aggregate_failures do
        user.create_profile!
        root_comment
        create_list(:comment, 3, commentable: article, user: user)

        get api_comments_path(a_id: article.id, per_page: 2), headers: headers
        expect(response.parsed_body.size).to eq(4)

        get api_comments_path(a_id: article.id, page: 2, per_page: 2), headers: headers
        expect(response.parsed_body.size).to eq(2)

        get api_comments_path(a_id: article.id, page: 1), headers: headers
        expect(response.parsed_body.size).to eq(4)
        expect(find_root_comment(response)).to include(
          "created_at" => root_comment.created_at.utc.iso8601,
        )

        get api_comments_path(a_id: article.id, page: 1, per_page: "+2"), headers: headers
        expect(response).to have_http_status(:ok)
        # Kaminari ignores "+2" and uses its default page size (25), returning all 4 roots
        expect(response.parsed_body.size).to eq(4)

        root_comment.update_column(:ai_disclosure_level, 2)
        get api_comments_path(a_id: article.id, page: 1, per_page: 1), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.first["ai_disclosure_level"]).to be_nil
      end

      it "scopes surrogate-key headers to returned paginated comments and matches Jbuilder fallback",
         :aggregate_failures do
        expect(ForemNative.available?).to be(true)
        allow(ForemNative).to receive(:serialize_api_comments_json).and_call_original

        user.create_profile!
        build_comment_tree
        create(:comment, commentable: article, user: user)
        child_comment.update!(deleted: true)
        grandchild_comment.update!(hidden_by_commentable_user: true)

        get api_comments_path(a_id: article.id, page: 1, per_page: 1), headers: headers
        expect(ForemNative).to have_received(:serialize_api_comments_json).once
        native_body = response.parsed_body
        native_keys = response.headers["surrogate-key"].split.to_set

        expected_keys = [
          article.record_key, "comments",
          root_comment.record_key, child_comment.record_key,
          grandchild_comment.record_key, great_grandchild_comment.record_key
        ].to_set
        expect(native_body.size).to eq(1)
        expect(native_keys).to eq(expected_keys)

        allow(ForemNative).to receive(:available?).and_return(false)
        get api_comments_path(a_id: article.id, page: 1, per_page: 1), headers: headers
        expect(response.parsed_body).to eq(native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
      end

      it "only loads authors for the selected page when paginating", :aggregate_failures do
        root_comment
        off_page_user = create(:user, :without_profile, profile_image: nil)
        create(:comment, commentable: article, user: off_page_user)

        allow(Images::Profile).to receive(:call).and_call_original
        get api_comments_path(a_id: article.id, page: 1, per_page: 1), headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
        # Only the single on-page author's two sizes (640 and 90) are resolved
        expect(Images::Profile).to have_received(:call).twice
      end

      it "disables the paginated author mask and matches Jbuilder when ancestry prefixes are inconsistent",
         :aggregate_failures do
        expect(ForemNative.available?).to be(true)
        user.create_profile!
        root_comment
        second_root = create(:comment, commentable: article, user: user)
        inconsistent_user = create(:user, profile_image: nil)
        inconsistent_child = create(:comment, commentable: article, user: inconsistent_user)
        inconsistent_child.update_column(:ancestry, "#{root_comment.id}/#{second_root.id}")

        get api_comments_path(a_id: article.id, page: 2, per_page: 1), headers: headers
        expect(response).to have_http_status(:ok)
        native_body = response.parsed_body
        native_keys = response.headers["surrogate-key"].split.to_set

        expect(native_body.first["id_code"]).to eq(second_root.id_code_generated)
        expect(native_body.first["children"].pluck("id_code")).to include(inconsistent_child.id_code_generated)

        allow(ForemNative).to receive(:available?).and_return(false)
        get api_comments_path(a_id: article.id, page: 2, per_page: 1), headers: headers
        expect(response.parsed_body).to eq(native_body)
        expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
      end

      it "uses an (id, ancestry) skeleton pluck so off-page processed_html rows are not fetched",
         :aggregate_failures do
        build_comment_tree
        off_page_root = create(:comment, commentable: article, user: user)
        off_page_reply = create(:comment, commentable: article, parent: off_page_root, user: user)

        comment_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"
          next unless payload[:sql].include?('FROM "comments"')

          id_binds = payload[:binds].filter_map { |bind| bind.value if bind.name == "id" }
          comment_queries << { sql: payload[:sql], id_binds: id_binds }
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get api_comments_path(a_id: article.id, page: 1, per_page: 1), headers: headers
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
        expect(response.parsed_body.first["id_code"]).to eq(root_comment.id_code_generated)

        expect(comment_queries.size).to eq(2)
        skeleton_query, hydration_query = comment_queries
        expect(skeleton_query[:sql]).not_to include("processed_html")
        expect(hydration_query[:sql]).to include("processed_html")
        expect(hydration_query[:sql]).to include('"comments"."id" IN')
        expect(hydration_query[:id_binds]).to contain_exactly(
          root_comment.id, child_comment.id, grandchild_comment.id, great_grandchild_comment.id
        )
        expect(hydration_query[:id_binds]).not_to include(off_page_root.id, off_page_reply.id)

        comment_queries.clear
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get api_comments_path(a_id: article.id, page: 99, per_page: 1), headers: headers
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])
        expect(comment_queries.size).to eq(1)
        expect(comment_queries.first[:sql]).not_to include("processed_html")
      end
    end
  end

  describe "GET /api/comments/:id" do
    it "returns not found if wrong comment id" do
      get api_comment_path("foobar"), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the comment belongs to an unpublished article" do
      comment = root_comment
      article.update_columns(published: false)

      get api_comment_path(comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the comment belongs to a scheduled article" do
      comment = root_comment
      article.update_columns(published_at: 1.day.from_now)

      get api_comment_path(comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the comment belongs to an unreachable podcast episode" do
      podcast = create(:podcast)
      episode = create(:podcast_episode, podcast: podcast)
      comment = create(:comment, commentable: episode, user: user)
      episode.update!(reachable: false)

      get api_comment_path(comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the comment belongs to an unpublished podcast" do
      podcast = create(:podcast)
      episode = create(:podcast_episode, podcast: podcast)
      comment = create(:comment, commentable: episode, user: user)
      podcast.update!(published: false)

      get api_comment_path(comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns not found when the comment has no commentable" do
      comment = root_comment
      comment.update_columns(commentable_id: nil, commentable_type: nil)

      get api_comment_path(comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns the comment, its nested descendants, surrogate keys, and respects MAX_DEPTH", :aggregate_failures do
      build_comment_tree

      get api_comment_path(root_comment.id_code_generated), headers: headers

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

      stub_const("Api::CommentsController::MAX_DEPTH", 2)
      get api_comment_path(root_comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("children", 0, "children")).to eq([])
    end

    it "includes podcast episode and podcast surrogate keys for a podcast comment", :aggregate_failures do
      podcast = create(:podcast)
      episode = create(:podcast_episode, podcast: podcast)
      comment = create(:comment, commentable: episode, user: user)

      get api_comment_path(comment.id_code_generated), headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.headers["surrogate-key"].split).to include(
        episode.record_key, "podcasts/#{podcast.slug}", "comments", comment.record_key
      )
    end

    it "redacts deleted and hidden comments while preserving their children", :aggregate_failures do
      grandchild_comment
      child_comment.update!(deleted: true)

      get api_comment_path(root_comment.id_code_generated), headers: headers

      deleted_child = find_child_comment(response, :show)
      expect(deleted_child["id_code"]).to eq(child_comment.id_code_generated)
      expect(deleted_child["body_html"]).to eq("<p>[deleted]</p>")
      expect(deleted_child["user"]).to be_empty
      expect(deleted_child["children"]).not_to be_empty

      child_comment.update!(deleted: false, hidden_by_commentable_user: true)

      get api_comment_path(root_comment.id_code_generated), headers: headers

      hidden_child = find_child_comment(response, :show)
      expect(hidden_child["id_code"]).to eq(child_comment.id_code_generated)
      expect(hidden_child["body_html"]).to eq("<p>[hidden by post author]</p>")
      expect(hidden_child["user"]).to be_empty
      expect(hidden_child["children"]).not_to be_empty
    end

    it "matches the Jbuilder fallback response body, media type, and surrogate keys for nested subtrees",
       :aggregate_failures do
      expect(ForemNative.available?).to be(true)
      allow(ForemNative).to receive(:serialize_api_comments_json).and_call_original

      user.create_profile!.update_column(:website_url, "  https://example.com/dev  ")
      build_comment_tree
      root_comment.update!(ai_disclosure_level: :fully_autonomous)
      child_comment.update!(deleted: true)
      grandchild_comment.update!(hidden_by_commentable_user: true)

      get api_comment_path(root_comment.id_code_generated), headers: headers
      expect(ForemNative).to have_received(:serialize_api_comments_json).once
      native_body = response.parsed_body
      native_raw = response.body
      native_media_type = response.media_type
      native_keys = response.headers["surrogate-key"].split.to_set

      expect(native_body.dig("user", "website_url")).to eq("https://example.com/dev")

      allow(ForemNative).to receive(:available?).and_return(false)
      get api_comment_path(root_comment.id_code_generated), headers: headers

      expect(response.media_type).to eq(native_media_type)
      expect(response.parsed_body).to eq(native_body)
      expect(response.body).to eq(native_raw)
      expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
    end
  end

  describe "POST /api/comments/preview" do
    let(:api_secret) { create(:api_secret, user: user) }
    let(:auth_headers) do
      headers.merge("api-key" => api_secret.secret, "content-type" => "application/json")
    end

    it "returns 401 when unauthenticated" do
      post preview_api_comments_path,
           params: { body_markdown: "Hello **world**" }.to_json,
           headers: headers.merge("content-type" => "application/json")

      expect(response).to have_http_status(:unauthorized)
    end

    it "renders comment markdown preview without persisting a comment" do
      expect do
        post preview_api_comments_path,
             params: { comment: { body_markdown: "Hello **world** from [link](https://example.com)" } }.to_json,
             headers: auth_headers
      end.not_to change(Comment, :count)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["processed_html"]).to include("<strong>world</strong>")
      expect(response.parsed_body["processed_html"]).to include("nofollow")
    end
  end
end
