require "rails_helper"

# rubocop:disable RSpec/NestedGroups

RSpec.describe "Api::V1::Organizations" do
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

  def create(name, *traits, **options)
    overrides = traits.last.is_a?(Hash) ? traits.pop.dup : options.dup
    if name == :user
      overrides[:profile_image] = nil unless overrides.key?(:profile_image)
    elsif name == :article
      overrides[:with_tags] = false if overrides.slice(:tag_list, :tags, :with_tags).empty?
      overrides[:with_main_image] = false unless overrides.key?(:with_main_image)
    end
    super(name, *traits, **overrides)
  end

  describe "admin-only endpoints" do
    let!(:org_params) do
      {
        name: "Test Org",
        summary: "a test org",
        url: "https://testorg.io",
        profile_image: "https://dummyimage.com/400x400.png",
        slug: "test-org",
        tag_line: "a tagline"
      }
    end

    context "when unauthorized and requesting from an admin-only endpoint" do
      let(:organization) { create(:organization) }

      it "rejects requests without an authorization token" do
        expect do
          put api_organization_path(organization.id), params: { organization: org_params }, headers: headers
        end.not_to change(User, :count)

        expect(response).to have_http_status(:unauthorized)
      end

      it "rejects requests with a non-admin token" do
        api_secret = create(:api_secret, user: create(:user, :without_profile))
        admin_headers = headers.merge({ "api-key" => api_secret.secret })

        expect do
          put api_organization_path(organization.id),
              params: { organization: org_params.merge({ summary: "new summary" }) },
              headers: admin_headers
        end.not_to change(organization, :summary)

        expect(response).to have_http_status(:unauthorized)
      end

      it "rejects delete requests with a regular admin token" do
        api_secret = create(:api_secret, user: create(:user, :admin, :without_profile))
        admin_headers = headers.merge({ "api-key" => api_secret.secret })

        expect do
          delete api_organization_path(organization.id), headers: admin_headers
        end.not_to change(User, :count)

        expect(response).to have_http_status(:unauthorized)
      end
    end

    describe "POST /api/organizations" do
      let(:user) { create(:user, :super_admin, :without_profile) }
      let(:api_secret) { create(:api_secret, user: user) }
      let(:admin_headers) { headers.merge({ "api-key" => api_secret.secret }) }

      context "when user has site admin privileges and params are valid" do
        before do
          # mock around the remote image url retreival and upload
          profile_image = Images::ProfileImageGenerator.call
          organization = Organization.new(org_params.merge(profile_image: profile_image))
          # Organizations#create controller takes the image param as "profile_image".. if it's not a file,
          # the controller sets the remote_profile_image_url instead
          profile_image_url = org_params[:profile_image]
          allow(Organization).to receive(:new).and_return(organization)
          allow(organization).to receive_messages(profile_image: profile_image, profile_image_url: profile_image_url)
        end

        it "accepts request and creates the organization" do
          expect do
            post api_organizations_path, params: { organization: org_params }, headers: admin_headers
          end.to change(Organization, :count).by(1)

          expect(response).to have_http_status(:created)
          expect(Organization).to have_received(:new).with(
            hash_including(name: org_params[:name], remote_profile_image_url: org_params[:profile_image]),
          )
        end
      end

      it "creates an organization with a multipart profile image", :aggregate_failures do
        image = fixture_file_upload("800x600.png", "image/png")

        expect do
          post api_organizations_path, params: { organization: org_params.merge(profile_image: image) },
                                       headers: admin_headers
        end.to change(Organization, :count).by(1)

        expect(response).to have_http_status(:created)
        organization = Organization.find_by!(slug: org_params[:slug])
        expect(organization.name).to eq(org_params[:name])
        expect(organization.summary).to eq(org_params[:summary])
        expect(organization.profile_image).to be_present
        expect(response.parsed_body["id"]).to eq(organization.id)
      end

      context "when user does not have site-admin-level privileges" do
        let(:user) { create(:user, :admin, :without_profile) }
        let(:api_secret) { create(:api_secret, user: user) }
        let(:admin_headers) { headers.merge({ "api-key" => api_secret.secret }) }

        it "returns a 401 and does not create the organization" do
          expect do
            post api_organizations_path, params: { organization: org_params }, headers: admin_headers
          end.not_to change(Organization, :count)

          expect(response).to have_http_status(:unauthorized)
        end
      end

      context "when params are invalid" do
        it "returns a 422 and does not create the organization" do
          expect do
            post api_organizations_path, params: {}, headers: admin_headers
          end.not_to change(Organization, :count)

          expect(response).to have_http_status(:unprocessable_entity)
        end

        [123, true, false].each do |image|
          it "rejects #{image.inspect} as a profile image" do
            expect do
              post api_organizations_path, params: { organization: org_params.merge(profile_image: image) },
                                           headers: admin_headers, as: :json
            end.not_to change(Organization, :count)

            expect(response).to have_http_status(:unprocessable_entity)
          end
        end
      end
    end

    describe "PUT /api/organizations/:id" do
      let!(:org_admin) { create(:user, :org_admin, :admin, :without_profile) }
      let(:api_secret) { create(:api_secret, user: org_admin) }
      let!(:organization) { org_admin.organizations.first }
      let(:admin_headers) { headers.merge({ "api-key" => api_secret.secret }) }

      it "accepts request and updates the organization with valid params" do
        expect do
          put api_organization_path(organization.id), headers: admin_headers, params: {
            organization: { summary: "new summary" }
          }
        end.to change { organization.reload.summary }.to("new summary")

        expect(response).to have_http_status(:ok)
      end

      it "returns a 422 and does not update the organization with invalid params" do
        expect do
          put api_organization_path(organization.id),
              params: { organization: { slug: "" } },
              headers: admin_headers
        end.not_to change(organization, :name)

        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    describe "DELETE /api/organizations/:id" do
      context "when the user is a super admin" do
        let!(:super_admin) { create(:user, :org_admin, :super_admin, :without_profile) }
        let(:super_api_secret) { create(:api_secret, user: super_admin) }
        let!(:organization) { super_admin.organizations.first }
        let(:super_admin_headers) { headers.merge({ "api-key" => super_api_secret.secret }) }

        it "accepts request and schedules the organization for deletion when found" do
          expect do
            delete api_organization_path(organization.id), headers: super_admin_headers
          end.not_to change(Organization, :count)

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["message"]).to eq(
            "deletion scheduled for organization with ID #{organization.id}",
          )
        end

        it "errors if no organization is found" do
          expect do
            delete api_organization_path(0), headers: super_admin_headers
          end.not_to change(Organization, :count)

          expect(response).to have_http_status(:not_found)
        end
      end

      context "when the user is not a super admin" do
        let!(:org_admin) { create(:user, :org_admin, :admin, :without_profile) }
        let(:api_secret) { create(:api_secret, user: org_admin) }
        let(:admin_headers) { headers.merge({ "api-key" => api_secret.secret }) }
        let!(:organization) { org_admin.organizations.first }

        it "responds with an error" do
          expect do
            delete api_organization_path(organization.id), headers: admin_headers
          end.not_to change(Organization, :count)

          expect(response).to have_http_status(:unauthorized)
        end
      end
    end
  end

  describe "GET /api/organizations" do
    before { create(:organization) }

    it "retrieves all organizations and renders the collection as json" do
      get api_organizations_path, headers: headers
      expect(response).to have_http_status(:success)
      expect(response.parsed_body.size).to eq(1)
      expect(response.parsed_body.first.keys).to match_array(%w[id name profile_image slug summary tag_line url])
    end
  end

  describe "GET /api/organizations/:id" do
    let(:organization) { create(:organization) }

    it "returns the correct json representation of the organization", :aggregate_failures do
      get api_organization_path(organization.id), headers: headers
      response_organization = response.parsed_body
      expect(response_organization).to include(
        {
          "name" => organization.name,
          "summary" => organization.summary,
          "profile_image" => organization.profile_image_url,
          "url" => organization.url,
          "username" => organization.slug
        },
      )

      %w[
        id username name summary twitter_username github_username url location tech_stack tag_line story
      ].each do |attr|
        expect(response_organization[attr]).to eq(organization.public_send(attr))
      end
    end

    it "matches Jbuilder byte-for-byte via ForemNative", :aggregate_failures do
      organization.update!(name: "Forem <V1> & Co.", summary: "Open source 🚀")

      native_results = []
      allow(ForemNative).to receive(:serialize_api_organization_json).and_wrap_original do |method, *args|
        method.call(*args).tap { |res| native_results << res }
      end

      get api_organization_path(organization.id), headers: headers
      native_body = response.body
      native_media_type = response.media_type
      expect(native_results.length).to eq(1)
      expect(native_results.first).to be_a(String)

      allow(ForemNative).to receive(:serialize_api_organization_json).and_return(nil)
      get api_organization_path(organization.id), headers: headers
      expect(response.media_type).to eq(native_media_type)
      expect(native_body).to eq(response.body)
    end

    it "returns 404 if the organizations id is not found" do
      get "/api/organizations/0", headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/organizations/:username" do
    let(:organization) { create(:organization) }

    it "returns 404 if the organizations username is not found" do
      get "/api/organizations/invalid-username", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "returns the correct json representation of the organization", :aggregate_failures do
      get api_organization_path(organization.username), headers: headers

      response_organization = response.parsed_body
      expect(response_organization).to include(
        {
          "profile_image" => organization.profile_image_url,
          "type_of" => "organization",
          "joined_at" => organization.created_at.utc.iso8601
        },
      )

      %w[
        id username name summary twitter_username github_username url location tech_stack tag_line story
      ].each do |attr|
        expect(response_organization[attr]).to eq(organization.public_send(attr))
      end
    end
  end

  describe "GET /api/organizations/:organization_id_or_slug/users" do
    let(:org_user) { create(:user, :org_member) }
    let(:organization) { org_user.organizations.first }

    it "returns the organization's users by ID or username and 404 when missing", :aggregate_failures do
      get api_organization_users_path(organization.id), headers: headers
      expect(response).to have_http_status(:ok)
      id_body = response.body
      response_org_users = response.parsed_body.first

      expect(response_org_users["type_of"]).to eq("user")
      %w[id username name twitter_username github_username].each do |attr|
        expect(response_org_users[attr]).to eq(org_user.public_send(attr))
      end

      org_user_profile = org_user.profile
      %w[summary location website_url].each do |attr|
        expect(response_org_users[attr]).to eq(org_user_profile.public_send(attr))
      end

      expect(response_org_users["joined_at"]).to eq(org_user.created_at.strftime("%b %e, %Y"))
      expect(response_org_users["profile_image"]).to eq(org_user.profile_image_url_for(length: 320))
      expect(response_org_users.key?("email")).to be false

      get api_organization_users_path(organization.username), headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(id_body)

      get "/api/organizations/invalid-id-or-username/users", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "supports pagination and respects API_PER_PAGE_MAX", :aggregate_failures do
      create(:organization_membership, user: create(:user), organization: organization)

      get api_organization_users_path(organization.id), params: { page: 1, per_page: 1 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      get api_organization_users_path(organization.username), params: { page: 2, per_page: 1 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      get api_organization_users_path(organization.id), params: { page: 3, per_page: 1 }, headers: headers
      expect(response.parsed_body.length).to eq(0)

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)
      create(:organization_membership, user: create(:user), organization: organization)

      get api_organization_users_path(organization.id), params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.count).to eq(2)
    end

    it "matches Jbuilder byte-for-byte via ForemNative under UTC", :aggregate_failures do
      org_user.update!(name: "Ada <V1> & Co.", created_at: Time.utc(2026, 1, 5, 8, 30, 0))
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

      Time.use_zone("UTC") do
        native_results = []
        allow(ForemNative).to receive(:serialize_api_users_json).and_wrap_original do |method, *args|
          method.call(*args).tap { |res| native_results << res }
        end

        get api_organization_users_path(organization.id), headers: headers
        native_body = response.body
        native_media_type = response.media_type
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)

        allow(ForemNative).to receive(:serialize_api_users_json).and_return(nil)
        get api_organization_users_path(organization.id), headers: headers
        expect(response.media_type).to eq(native_media_type)
        expect(native_body).to eq(response.body)
      end
    end
  end

  describe "GET /api/organizations/:organization_id_or_slug/listings" do
    let(:organization) { create(:organization) }

    it "returns 404 if the organization is not found" do
      get "/api/organizations/invalid-id-or-username/listings", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "returns an empty array when looking up by the organization's ID or username" do
      [organization.id, organization.username].each do |identifier|
        get "/api/organizations/#{identifier}/listings", headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])
      end
    end
  end

  describe "GET /api/organizations/:organization_id_or_slug/articles" do
    let(:org_user) { create(:user, :org_member) }
    let(:organization) { org_user.organizations.first }

    it "returns the organization's articles by ID or username and 404 when missing", :aggregate_failures do
      article = create(:article, user: org_user, organization: organization, with_tags: true)

      get api_organization_articles_path(organization.id), headers: headers
      expect(response).to have_http_status(:ok)
      id_body = response.body
      response_article = response.parsed_body.first
      expect(response_article["type_of"]).to eq("article")

      %w[id title slug description path public_reactions_count
         positive_reactions_count comments_count published_timestamp].each do |attr|
        expect(response_article[attr]).to eq(article.public_send(attr))
      end

      expect(response_article["tag_list"]).to match_array(article.tag_list)
      %w[name username twitter_username github_username].each do |attr|
        expect(response_article["user"][attr]).to eq(org_user.public_send(attr))
      end
      expect(response_article["user"]["website_url"]).to eq(org_user.profile.website_url)
      %w[name username slug].each do |attr|
        expect(response_article["organization"][attr]).to eq(organization.public_send(attr))
      end

      get api_organization_articles_path(organization.username), headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(id_body)

      get "/api/organizations/invalid-id-or-username/articles", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "supports pagination and respects API_PER_PAGE_MAX", :aggregate_failures do
      create_list(:article, 2, user: org_user, organization: organization)

      get api_organization_articles_path(organization.id), params: { page: 1, per_page: 1 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      get api_organization_articles_path(organization.username), params: { page: 2, per_page: 1 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      get api_organization_articles_path(organization.id), params: { page: 3, per_page: 1 }, headers: headers
      expect(response.parsed_body.length).to eq(0)

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)
      create(:article, user: org_user, organization: organization)

      get api_organization_articles_path(organization.id), params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.count).to eq(2)
    end

    it "eager-loads user profiles without N+1 queries across multiple authors", :aggregate_failures do
      authors = create_list(:user, 3)
      authors.each do |author|
        create(:article, user: author, organization: organization, with_tags: false, with_main_image: false)
      end

      queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get api_organization_articles_path(organization.id), headers: headers
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.length).to eq(3)
      expect(queries.count { |sql| sql.include?('FROM "profiles"') }).to eq(1)
      org_id_queries = queries.select do |sql|
        sql.include?('FROM "organizations"') && sql.include?('"organizations"."id"')
      end
      expect(org_id_queries.size).to eq(1)
    end
  end
end

# rubocop:enable RSpec/NestedGroups
