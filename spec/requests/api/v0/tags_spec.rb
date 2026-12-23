require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V0::Tags" do
  before_all { RequestStore.clear! }

  let_it_be(:badge) { create(:badge) }
  let_it_be(:badged_tag) { create(:tag, taggings_count: 5, badge: badge) }
  let_it_be(:top_tag) { create(:tag, name: "rustlang", taggings_count: 10, short_summary: "Fast <safe> & modern 🚀") }
  let_it_be(:unsupported_tag) { create(:tag, supported: false, taggings_count: 1) }

  before do
    # Clear RequestStore to ensure clean state
    RequestStore.store[:subforem_id] = nil
    RequestStore.store[:default_subforem_id] = nil
    RequestStore.store[:root_subforem_id] = nil
  end

  # Shares Api::TagsController with V1; pagination, API_PER_PAGE_MAX, name lookup,
  # and subforem filters run in api/v1/tags_spec.rb.
  describe "GET /api/tags and GET /api/tags/supported" do
    it "routes both V0 endpoints with descending taggings_count, valid JSON, and surrogate keys", :aggregate_failures do
      get api_tags_path

      expect(controller).to be_a(Api::V0::TagsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([top_tag.id, badged_tag.id])
      expect_valid_json_body(response.parsed_body.first, top_tag)
      expect_valid_json_body(response.parsed_body.last, badged_tag)
      expect(response.headers["surrogate-key"].split.to_set)
        .to eq(["tags", top_tag.record_key, badged_tag.record_key].to_set)

      get supported_api_tags_path

      expect(controller).to be_a(Api::V0::TagsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([top_tag.id, badged_tag.id])
      expect(response.headers["surrogate-key"].split.to_set)
        .to eq([Tag::SUPPORTED_TAGS_SURROGATE_KEY, top_tag.record_key, badged_tag.record_key].to_set)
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

  it "matches Jbuilder byte-for-byte via ForemNative", :aggregate_failures do
    native_results = []
    allow(ForemNative).to receive(:serialize_api_tags_json).and_wrap_original do |method, *args, **kwargs|
      method.call(*args, **kwargs).tap { |res| native_results << res }
    end

    get "/api/tags"
    native_body = response.body
    expect(native_results.length).to eq(1)
    expect(native_results.first).to be_a(String)

    allow(ForemNative).to receive(:serialize_api_tags_json).and_return(nil)
    get "/api/tags"
    expect(native_body).to eq(response.body)
  end
end
