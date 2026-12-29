require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/api/badges" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: admin) }
  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:regular_api_secret) { create(:api_secret, user: regular_user) }
  let_it_be(:badge, refind: true) { create(:badge, allow_multiple_awards: false) }

  let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:headers) { v1_headers.merge({ "api-key" => api_secret.secret }) }
  let(:tiny_gif_data) do
    "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xFF\xFF\xFF!\xF9\x04\x01\x00\x00\x00\x00," \
      "\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x01D\x00;"
  end

  def create(name, *traits, **options)
    return super(:user, *([:without_profile] | traits), profile_image: nil, **options) if name == :user

    super
  end

  describe "GET /api/badges" do
    # Regular-user rejection for this endpoint is covered in "access control" below.
    context "when authorized (as an admin)" do
      it "returns newest badges first, paginated 50 per page", :aggregate_failures do
        oldest_badge = badge
        oldest_badge.update_columns(created_at: 1.day.ago)
        # Bulk-insert the filler rows: the index only paginates and orders, so 50 uploaded images add nothing.
        now = Time.current
        Badge.insert_all(Array.new(50) do |i|
          { title: "Paginated Badge #{i}", slug: "paginated-badge-#{i}", description: "Filler",
            badge_image: "image1.jpeg", created_at: now - i.seconds, updated_at: now }
        end)

        get api_badges_path, headers: headers

        expect(response).to have_http_status(:ok)
        first_page = response.parsed_body
        expect(first_page.pluck("title")).to eq(Array.new(50) { |i| "Paginated Badge #{i}" })
        expect(first_page.pluck("id")).not_to include(oldest_badge.id)

        get api_badges_path, params: { page: 2 }, headers: headers

        expect(response.parsed_body.pluck("id")).to eq([oldest_badge.id])
      end
    end
  end

  describe "GET /api/badges/:id" do
    context "when authorized (as an admin)" do
      it "returns the specified badge" do
        get api_badge_path(badge.id), headers: headers
        expect(response).to have_http_status(:ok)
        json_response = response.parsed_body
        expect(json_response["id"]).to eq(badge.id)
      end
    end
  end

  describe "POST /api/badges" do
    let(:valid_params) do
      {
        badge: {
          title: "Test Badge",
          description: "A badge for testing",
          remote_badge_image_url: "https://example.com/image.png",
          credits_awarded: 0,
          allow_multiple_awards: true
        }
      }
    end

    context "when authorized (as an admin)" do
      it "creates a new badge with valid params" do
        stub_request(:get, "https://example.com/image.png").to_return(status: 200, body: tiny_gif_data)

        expect do
          post api_badges_path, params: valid_params, headers: headers
        end.to change(Badge, :count).by(1)

        expect(response).to have_http_status(:created)
        expect(Badge.last.allow_multiple_awards).to be true
      end
    end
  end

  describe "PATCH /api/badges/:id" do
    let(:update_params) do
      {
        badge: {
          title: "Updated Badge Title",
          allow_multiple_awards: true
        }
      }
    end

    context "when authorized (as an admin)" do
      it "updates the badge with valid params" do
        patch api_badge_path(badge.id), params: update_params, headers: headers

        expect(response).to have_http_status(:ok)
        reloaded_badge = badge.reload
        expect(reloaded_badge.title).to eq("Updated Badge Title")
        expect(reloaded_badge.allow_multiple_awards).to be true
      end

      it "does not update the badge with invalid params" do
        invalid_params = { badge: { title: "" } }
        patch api_badge_path(badge.id), params: invalid_params, headers: headers

        expect(response).to have_http_status(:unprocessable_entity)
      end
    end
  end

  describe "DELETE /api/badges/:id" do
    context "when unauthorized (not an admin)" do
      let(:headers) { v1_headers.merge({ "api-key" => regular_api_secret.secret }) }

      it "rejects the request without deleting the badge", :aggregate_failures do
        delete api_badge_path(badge.id), headers: headers
        expect(response).to have_http_status(:unauthorized)
        expect(Badge.exists?(badge.id)).to be(true)
      end
    end

    context "when authorized (as an admin)" do
      it "deletes the badge" do
        badge_to_delete = create(:badge)

        expect do
          delete api_badge_path(badge_to_delete.id), headers: headers
        end.to change(Badge, :count).by(-1)

        expect(response).to have_http_status(:no_content)
      end
    end
  end

  describe "access control" do
    let_it_be(:scoped_admin, refind: true) do
      create(:user, :without_profile, profile_image: nil).tap { |u| u.add_role(:single_resource_admin, Badge) }
    end
    let_it_be(:scoped_admin_secret) { create(:api_secret, user: scoped_admin) }

    def headers_for(api_user)
      v1_headers.merge({ "api-key" => create(:api_secret, user: api_user).secret })
    end

    it "allows super admins" do
      get api_badges_path, headers: headers_for(create(:user, :super_admin))
      expect(response).to have_http_status(:ok)
    end

    it "allows single resource admins for Badge" do
      get api_badges_path, headers: v1_headers.merge({ "api-key" => scoped_admin_secret.secret })
      expect(response).to have_http_status(:ok)
    end

    it "lets single resource admins for Badge create badges" do
      stub_request(:get, "https://example.com/image.png").to_return(status: 200, body: tiny_gif_data)
      params = {
        badge: {
          title: "Scoped Admin Badge",
          description: "Created by a scoped admin",
          remote_badge_image_url: "https://example.com/image.png"
        }
      }

      expect do
        post api_badges_path, params: params, headers: v1_headers.merge({ "api-key" => scoped_admin_secret.secret })
      end.to change(Badge, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "rejects single resource admins for an unrelated resource" do
      other_admin = create(:user).tap { |u| u.add_role(:single_resource_admin, BadgeAchievement) }
      get api_badges_path, headers: headers_for(other_admin)
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects regular users" do
      get api_badges_path, headers: v1_headers.merge({ "api-key" => regular_api_secret.secret })
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
