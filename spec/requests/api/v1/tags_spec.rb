require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Tags" do
  before_all { RequestStore.clear! }

  let_it_be(:shared_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:shared_api_secret) { create(:api_secret, user: shared_user) }
  let_it_be(:shared_moderator, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "GET /api/tags" do
    let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

    it "returns tags ordered by descending taggings_count with json representation and surrogate keys",
       :aggregate_failures do
      badge = create(:badge)
      tag_with_badge = create(:tag, taggings_count: 5, badge: badge)
      tag = create(:tag, taggings_count: 10)

      get api_tags_path, headers: headers

      response_tag = response.parsed_body.first
      response_tag_with_badge = response.parsed_body.last
      expect_valid_json_body(response_tag, tag)
      expect_valid_json_body(response_tag_with_badge, tag_with_badge)
      expect(response.parsed_body.pluck("id")).to eq([tag.id, tag_with_badge.id])
      expected_key = ["tags", tag.record_key, tag_with_badge.record_key].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "supports pagination and respects API_PER_PAGE_MAX limit set in ENV variable", :aggregate_failures do
      create_list(:tag, 3)

      get api_tags_path, params: { page: 1, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(2)

      get api_tags_path, params: { page: 2, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

      get api_tags_path, params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.count).to eq(2)
    end

    context "when looking up a tag by name" do
      let_it_be(:tag, refind: true) { create(:tag, name: "javascript", taggings_count: 1) }
      let_it_be(:ruby_tag) { create(:tag, name: "ruby", taggings_count: 10) }

      it "matches the name case-insensitively, sets the surrogate key, and returns empty when missing",
         :aggregate_failures do
        get api_tags_path, params: { name: "javascript" }, headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.size).to eq(1)
        expect_valid_json_body(response.parsed_body.first, tag)
        expect(response.headers["surrogate-key"].split.to_set).to eq(["tags", tag.record_key].to_set)

        get api_tags_path, params: { name: "JavaScript" }, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([tag.id])

        get api_tags_path, params: { name: "java" }, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])
      end

      it "finds an unsupported tag on the root subforem, where the list only has supported tags" do
        root_subforem = create(:subforem, domain: "root.com", root: true)
        allow(Subforem).to receive_messages(cached_id_by_domain: root_subforem.id, cached_root_id: root_subforem.id,
                                            cached_default_id: root_subforem.id)
        tag.update_column(:supported, false)

        get api_tags_path, headers: headers
        expect(response.parsed_body.pluck("id")).not_to include(tag.id)

        get api_tags_path, params: { name: "javascript" }, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([tag.id])
      end
    end
  end

  describe "GET /api/tags/supported" do
    let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

    it "returns only supported tags unpaginated, ordered by taggings_count, with edge-cache headers",
       :aggregate_failures do
      now = Time.current
      extra_ids = Tag.insert_all(
        Array.new(10) do |i|
          { name: "supportedtag#{i}", supported: true, taggings_count: i + 1, created_at: now, updated_at: now }
        end,
        returning: %i[id],
      ).rows.flatten
      top_tag = create(:tag, supported: true, taggings_count: 50)
      supported_ids = [top_tag.id, *extra_ids.reverse]
      create(:tag, supported: false, taggings_count: 100)

      get supported_api_tags_path, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq(supported_ids)
      expect_valid_json_body(response.parsed_body.first, top_tag.reload)
      expect(response.headers["surrogate-key"].split.to_set)
        .to eq([Tag::SUPPORTED_TAGS_SURROGATE_KEY, *supported_ids.map { |id| "tags/#{id}" }].to_set)
      expect(response.headers["surrogate-control"]).to include("max-age")
    end

    context "when on a non-root subforem" do
      let(:root_subforem) { create(:subforem, domain: "root.com", root: true) }
      let(:subforem) { create(:subforem, domain: "sub.com") }

      before do
        allow(Subforem).to receive_messages(cached_id_by_domain: subforem.id, cached_root_id: root_subforem.id,
                                            cached_default_id: root_subforem.id)
      end

      it "returns the tags supported by that subforem" do
        in_subforem = create(:tag, supported: true)
        unsupported_rel = create(:tag, supported: true)
        create(:tag, supported: true)
        TagSubforemRelationship.create!(tag: in_subforem, subforem: subforem, supported: true)
        TagSubforemRelationship.create!(tag: unsupported_rel, subforem: subforem, supported: false)

        get supported_api_tags_path, headers: headers

        expect(response.parsed_body.pluck("id")).to eq([in_subforem.id])
      end
    end
  end

  describe "POST /api/tags" do
    let(:api_secret) { shared_api_secret }
    let(:user) { shared_user }
    let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
    let(:auth_headers) { v1_headers.merge("api-key" => api_secret.secret) }
    let(:tag_params) do
      {
        name: "javascript", pretty_name: "JavaScript", short_summary: "All about JS",
        wiki_body_markdown: "A tag wiki.", supported: true, bg_color_hex: "#123456",
        text_color_hex: "#ffffff", context_note_instructions: "Include the JS version."
      }
    end

    it "permits super_admin users and does not route V0 requests", :aggregate_failures do
      user.add_role(:super_admin)

      expect do
        post api_tags_path, params: tag_params.to_json, headers: auth_headers
      end.to change(Tag, :count).by(1)

      tag = Tag.last
      expect(response).to have_http_status(:created)
      expect(tag).to have_attributes(tag_params)
      expect(tag.wiki_body_html).to include("A tag wiki.")
      expect(response.parsed_body).to eq(tag_params.stringify_keys.merge("id" => tag.id))

      expect do
        post "/api/tags", params: tag_params.to_json, headers: auth_headers.except("Accept")
      end.to raise_error(ActionController::RoutingError)
    end

    context "when the user is a single resource admin for Tag" do
      before { user.add_role(:single_resource_admin, Tag) }

      it "creates the tag" do
        post api_tags_path, params: tag_params.to_json, headers: auth_headers

        expect(response).to have_http_status(:created)
        expect(Tag.last.name).to eq("javascript")
      end
    end

    context "when the user is an admin" do
      before do
        user.add_role(:admin)
        Audit::Subscribe.listen :admin_api
      end

      after { Audit::Subscribe.forget :admin_api }

      it "lowercases the name, ignores unallowed fields, and audits creation", :aggregate_failures do
        post api_tags_path,
             params: tag_params.merge(name: "JavaScript", alias_for: "ruby", suggested: true).to_json,
             headers: auth_headers

        expect(response).to have_http_status(:created)
        tag = Tag.find(response.parsed_body["id"])
        expect(tag).to have_attributes(name: "javascript", alias_for: nil, suggested: false)

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.user_id).to eq(user.id)
        expect(log.slug).to eq("api_tag_create")
        expect(log.data).to eq("action" => "api_tag_create", "tag_id" => tag.id)
      end

      it "handles duplicate names, case-insensitive duplicates, and unique-constraint races without logging",
         :aggregate_failures do
        existing = create(:tag, name: "javascript", pretty_name: "Existing")

        expect do
          post api_tags_path, params: tag_params.merge(name: "JavaScript").to_json, headers: auth_headers
        end.not_to change(Tag, :count)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to include("id" => existing.id, "error" => a_string_including("Name"))
        expect(existing.reload.pretty_name).to eq("Existing")

        candidate = Tag.new(tag_params)
        unrelated_candidate = Tag.new(tag_params.merge(name: "unrelated"))
        allow(Tag).to receive(:new).and_return(candidate, unrelated_candidate)
        allow(candidate).to receive(:save).and_raise(ActiveRecord::RecordNotUnique)
        allow(unrelated_candidate).to receive(:save).and_raise(ActiveRecord::RecordNotUnique)

        expect do
          post api_tags_path, params: tag_params.to_json, headers: auth_headers
        end.not_to change(Tag, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to include(
          "id" => existing.id, "error" => a_string_including("Name"), "status" => 422,
        )
        expect(existing.reload.pretty_name).to eq("Existing")
        expect(AuditLog.where(slug: "api_tag_create")).not_to exist

        expect do
          post api_tags_path, params: tag_params.merge(name: "unrelated").to_json, headers: auth_headers
        end.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "rejects missing or invalid names and invalid update fields without creating a tag or logging",
         :aggregate_failures do
        ["bad-name", "x" * 31, "", nil].each do |name|
          payload = name.nil? ? tag_params.except(:name) : tag_params.merge(name: name)
          expect do
            post api_tags_path, params: payload.to_json, headers: auth_headers
          end.not_to change(Tag, :count)

          expect(response).to have_http_status(:unprocessable_entity)
          expect(response.parsed_body["error"]).to include("Name")
          expect(response.parsed_body).not_to have_key("id")
        end

        post api_tags_path, params: tag_params.merge(bg_color_hex: "invalid").to_json, headers: auth_headers
        expect(response).to have_http_status(:unprocessable_entity)
        expect(Tag.find_by(name: "javascript")).to be_nil
        expect(AuditLog.where(slug: "api_tag_create")).not_to exist
      end
    end

    it "returns unauthorized without an API key or for non-admin, other-resource admin, or suspended admin users",
       :aggregate_failures do
      post api_tags_path, params: tag_params.to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)

      expect do
        post api_tags_path, params: tag_params.to_json, headers: auth_headers
      end.not_to change(Tag, :count)
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:single_resource_admin, Billboard)
      post api_tags_path, params: tag_params.to_json, headers: auth_headers
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:admin)
      user.add_role(:suspended)
      post api_tags_path, params: tag_params.to_json, headers: auth_headers
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "PUT /api/tags/:id" do
    let_it_be(:tag, refind: true) do
      create(:tag, supported: false, pretty_name: "Old", short_summary: "Old summary")
    end
    let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
    let(:api_secret) { shared_api_secret }
    let(:user) { shared_user }
    let(:auth_headers) { v1_headers.merge("api-key" => api_secret.secret) }
    let(:tag_params) do
      {
        pretty_name: "JavaScript",
        short_summary: "All about JS",
        wiki_body_markdown: "## About\n\nA tag wiki.",
        supported: true,
        bg_color_hex: "#123456",
        text_color_hex: "#ffffff",
        context_note_instructions: "Add context about the JS version."
      }
    end

    context "when the user is a super admin" do
      before { user.add_role(:super_admin) }

      it "updates the allowed fields and returns them so the caller can confirm the edit", :aggregate_failures do
        put api_tag_path(tag.id), params: tag_params.to_json, headers: auth_headers

        expect(response).to have_http_status(:ok)
        tag.reload
        expect(tag).to have_attributes(tag_params)
        expect(tag.wiki_body_html).to include("A tag wiki.")
        expect(response.parsed_body.keys).to match_array(%w[id name] + tag_params.keys.map(&:to_s))
        expect(response.parsed_body).to eq(tag_params.stringify_keys.merge("id" => tag.id, "name" => tag.name))
      end

      it "returns the current values of fields that were not sent and ignores unallowed fields", :aggregate_failures do
        tag.update!(wiki_body_markdown: "Existing wiki", context_note_instructions: "Existing note")

        put api_tag_path(tag.id),
            params: { name: "renamed", alias_for: "other", short_summary: "New summary" }.to_json,
            headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(
          "short_summary" => "New summary", "pretty_name" => "Old", "supported" => false,
          "wiki_body_markdown" => "Existing wiki", "context_note_instructions" => "Existing note"
        )
        expect(tag.reload).to have_attributes(
          name: tag.name, alias_for: nil, short_summary: "New summary", pretty_name: "Old", supported: false,
        )
      end

      it "enqueues the tag cache bust, which also purges the supported tags list" do
        sidekiq_assert_enqueued_with(job: Tags::BustCacheWorker, args: [tag.name]) do
          put api_tag_path(tag.id), params: { supported: true }.to_json, headers: auth_headers
        end
      end

      it "returns unprocessable entity for invalid values" do
        put api_tag_path(tag.id), params: { bg_color_hex: "not-a-color" }.to_json, headers: auth_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(tag.reload.bg_color_hex).not_to eq("not-a-color")
      end

      it "returns not found for an unknown tag" do
        put api_tag_path(Tag.maximum(:id).to_i + 1), params: tag_params.to_json, headers: auth_headers

        expect(response).to have_http_status(:not_found)
      end
    end

    context "when a super admin updates a tag with the admin API audit listener on" do
      before do
        user.add_role(:super_admin)
        Audit::Subscribe.listen :admin_api
      end

      after { Audit::Subscribe.forget :admin_api }

      it "creates an audit log of the update", :aggregate_failures do
        put api_tag_path(tag.id), params: { pretty_name: "JS" }.to_json, headers: auth_headers

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.slug).to eq("api_tag_update")
        expect(log.data).to include("action" => "api_tag_update", "tag_id" => tag.id, "tag_name" => tag.name)
        expect(log.data["params"]).to eq("pretty_name" => "JS")
        expect(log.user_id).to eq(user.id)
      end
    end

    context "when the user is a single resource admin for Tag" do
      before { user.add_role(:single_resource_admin, Tag) }

      it "updates the tag" do
        put api_tag_path(tag.id), params: { pretty_name: "Scoped" }.to_json, headers: auth_headers

        expect(response).to have_http_status(:ok)
        expect(tag.reload.pretty_name).to eq("Scoped")
      end
    end

    it "returns unauthorized without an api key or for non-admin, moderator, other-resource, or suspended users",
       :aggregate_failures do
      put api_tag_path(tag.id), params: { pretty_name: "Nope" }.to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)

      put api_tag_path(tag.id), params: { pretty_name: "Nope" }.to_json, headers: auth_headers
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:tag_moderator, tag)
      put api_tag_path(tag.id), params: { pretty_name: "Nope" }.to_json, headers: auth_headers
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:single_resource_admin, Billboard)
      put api_tag_path(tag.id), params: { pretty_name: "Nope" }.to_json, headers: auth_headers
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:super_admin)
      user.add_role(:suspended)
      put api_tag_path(tag.id), params: { pretty_name: "Nope" }.to_json, headers: auth_headers
      expect(response).to have_http_status(:unauthorized)
      expect(tag.reload.pretty_name).to eq("Old")
    end

    context "when the V0 API is used" do
      it "does not route the request" do
        user.add_role(:super_admin)

        v0_headers = { "content-type" => "application/json", "api-key" => api_secret.secret }

        expect do
          put "/api/tags/#{tag.id}", params: { pretty_name: "Nope" }.to_json, headers: v0_headers
        end.to raise_error(ActionController::RoutingError)
        expect(tag.reload.pretty_name).to eq("Old")
      end
    end
  end

  describe "POST and DELETE /api/tags/:id/moderators" do
    let_it_be(:tag, refind: true) { create(:tag, name: "javascript", supported: false) }
    let(:api_secret) { shared_api_secret }
    let(:user) { shared_user }
    let(:moderator) { shared_moderator }
    let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
    let(:auth_headers) { v1_headers.merge("api-key" => api_secret.secret) }

    def add_moderator(params, headers: auth_headers)
      post moderators_api_tag_path(tag.id), params: params.to_json, headers: headers
    end

    def remove_moderator(params, headers: auth_headers)
      delete moderators_api_tag_path(tag.id), params: params.to_json, headers: headers
    end

    context "when the user is an admin" do
      before do
        user.add_role(:admin)
        Audit::Subscribe.listen :admin_api
      end

      after { Audit::Subscribe.forget :admin_api }

      it "adds and removes moderators by username/user_id, validates states/identifiers, audits, and checks V0",
         :aggregate_failures do
        add_moderator({ username: moderator.username })

        expect(response).to have_http_status(:created)
        expect(response.parsed_body).to eq(
          "tag_id" => tag.id, "tag_name" => "javascript", "user_id" => moderator.id, "username" => moderator.username,
        )
        expect(tag.tag_moderator_ids).to include(moderator.id)
        expect(moderator.reload.trusted?).to be(true)
        expect(tag.reload.supported).to be(true)

        allow(TagModerators::Add).to receive(:call)
        expect { add_moderator({ username: moderator.username }) }.not_to change(AuditLog, :count)
        expect(TagModerators::Add).not_to have_received(:call)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq("#{moderator.username} is already a moderator of this tag")

        remove_moderator({ username: moderator.username })
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["user_id"]).to eq(moderator.id)
        expect(tag.tag_moderator_ids).not_to include(moderator.id)
        expect(AuditLog.last.data).to eq(
          "action" => "api_tag_moderator_remove", "tag_id" => tag.id, "user_id" => moderator.id,
        )

        expect { remove_moderator({ user_id: moderator.id }) }.not_to change(AuditLog, :count)
        expect(response).to have_http_status(:unprocessable_entity)

        allow(TagModerators::Add).to receive(:call).and_call_original
        add_moderator({ user_id: moderator.id })
        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.user_id).to eq(user.id)
        expect(log.slug).to eq("api_tag_moderator_add")
        expect(log.data).to eq("action" => "api_tag_moderator_add", "tag_id" => tag.id, "user_id" => moderator.id)

        add_moderator({ username: "nobody-here" })
        expect(response).to have_http_status(:not_found)

        remove_moderator({ user_id: User.maximum(:id).to_i + 1 })
        expect(response).to have_http_status(:not_found)

        add_moderator({})
        expect(response).to have_http_status(:unprocessable_entity)

        unknown_id = Tag.maximum(:id).to_i + 1
        post moderators_api_tag_path(unknown_id), params: { username: moderator.username }.to_json,
                                                  headers: auth_headers
        expect(response).to have_http_status(:not_found)

        v0_headers = { "content-type" => "application/json", "api-key" => api_secret.secret }
        expect do
          post "/api/tags/#{tag.id}/moderators", params: { username: moderator.username }.to_json, headers: v0_headers
        end.to raise_error(ActionController::RoutingError)
      end
    end

    context "when the user is a single resource admin for Tag" do
      before { user.add_role(:single_resource_admin, Tag) }

      it "adds and removes a moderator" do
        add_moderator({ username: moderator.username })
        expect(response).to have_http_status(:created)

        remove_moderator({ username: moderator.username })
        expect(response).to have_http_status(:ok)
        expect(tag.tag_moderator_ids).not_to include(moderator.id)
      end
    end

    it "returns unauthorized without an API key or for non-admin, tag moderator, or other-resource admin users",
       :aggregate_failures do
      add_moderator({ username: moderator.username }, headers: v1_headers)
      expect(response).to have_http_status(:unauthorized)

      add_moderator({ username: moderator.username })
      expect(response).to have_http_status(:unauthorized)

      user.add_role(:tag_moderator, tag)
      add_moderator({ username: moderator.username })
      expect(response).to have_http_status(:unauthorized)
      expect(tag.tag_moderator_ids).not_to include(moderator.id)

      moderator.add_role(:tag_moderator, tag)
      user.add_role(:single_resource_admin, Billboard)
      remove_moderator({ username: moderator.username })
      expect(response).to have_http_status(:unauthorized)
      expect(tag.tag_moderator_ids).to include(moderator.id)
    end
  end

  private

  def expect_valid_json_body(body, tag)
    expect(body.keys).to match_array(%w[id name bg_color_hex text_color_hex short_summary])
    expect(body["id"]).to eq(tag.id)
    expect(body["name"]).to eq(tag.name)
    expect(body["bg_color_hex"]).to eq(tag.bg_color_hex)
    expect(body["text_color_hex"]).to eq(tag.text_color_hex)
  end
end
