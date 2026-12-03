require "rails_helper"

# rubocop:disable Layout/LineLength, Layout/TrailingWhitespace, RSpec/AnyInstance, RSpec/ContextWording, RSpec/ExpectChange, RSpec/MultipleExpectations, Rails/ResponseParsedBody, Style/TrailingCommaInArguments
RSpec.describe "Subforems" do
  let(:admin_user) { create(:user, :without_profile, :super_admin, profile_image: nil) }
  let(:moderator_user) do
    create(:user, :without_profile, profile_image: nil).tap do |user|
      user.add_role(:subforem_moderator, subforem)
    end
  end
  let(:regular_user) { create(:user, :without_profile, profile_image: nil) }
  let(:subforem) { create(:subforem, domain: "test1.com", discoverable: true) }

  describe "GET /subforems" do
    context "when user is admin" do
      before { sign_in admin_user }

      it "returns a successful response and lists all subforems" do
        get subforems_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Subforems")
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "returns a successful response and lists subforems" do
        get subforems_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Subforems")
        expect(response.body).to include(subforem.domain)
      end
    end

    context "when user is not admin or moderator" do
      before { sign_in regular_user }

      it "returns a successful response" do
        get subforems_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Subforems")
      end
    end

    context "when user is not signed in" do
      it "returns a successful response" do
        get subforems_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Subforems")
      end
    end
  end

  describe "GET /subforems/:id/edit" do
    context "when user is admin" do
      before { sign_in admin_user }

      it "returns a successful response" do
        get edit_subforem_path(subforem)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit #{subforem.domain}")
      end
    end

    context "when user is subforem moderator for the subforem" do
      before { sign_in moderator_user }

      it "returns a successful response" do
        get edit_subforem_path(subforem)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit #{subforem.domain}")
      end
    end

    context "when user is not moderator for the subforem" do
      let(:other_moderator) { create(:user, :without_profile, profile_image: nil) }
      let(:other_subforem) { create(:subforem, domain: "test2.com") }

      before do
        other_moderator.add_role(:subforem_moderator, other_subforem)
        sign_in other_moderator
      end

      it "returns forbidden" do
        get edit_subforem_path(subforem)
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when user is not signed in" do
      it "redirects to sign in" do
        get edit_subforem_path(subforem)
        expect(response).to redirect_to(new_magic_link_path)
      end
    end
  end

  describe "GET /manage" do
    before do
      # Set the host to match the subforem domain so the middleware sets the correct subforem_id
      host! subforem.domain
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "returns a successful response" do
        get manage_subforem_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit")
        expect(response.body).to include("Supported Tags")
        expect(response.body).to include("Top Unsupported Tags")
      end
    end

    context "when user is subforem moderator for the current subforem" do
      before { sign_in moderator_user }

      it "returns a successful response" do
        get manage_subforem_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit")
      end
    end

    context "when user is not moderator for the current subforem" do
      let(:other_moderator) { create(:user, :without_profile, profile_image: nil) }
      let(:other_subforem) { create(:subforem, domain: "test2.com") }

      before do
        other_moderator.add_role(:subforem_moderator, other_subforem)
        sign_in other_moderator
      end

      it "returns forbidden" do
        get manage_subforem_path
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when user is not signed in" do
      it "redirects to sign in" do
        get manage_subforem_path
        expect(response).to redirect_to(new_magic_link_path)
      end
    end
  end

  describe "PATCH /subforems/:id" do
    context "when user is admin" do
      before { sign_in admin_user }

      it "updates subforem fields, community settings, and user experience settings" do
        allow(Settings::Community).to receive(:community_description).and_call_original
        allow(Settings::Community).to receive(:community_name).and_call_original
        allow(Settings::Community).to receive(:tagline).and_call_original
        allow(Settings::Community).to receive(:member_label).and_call_original

        patch subforem_path(subforem), params: {
          subforem: { domain: "newdomain.com", discoverable: true },
          community_name: "New Community Name",
          community_description: "New description",
          tagline: "New tagline",
          member_label: "developer",
          feed_style: "rich",
          feed_lookback_days: "30",
          primary_brand_color_hex: "#1a1a1a"
        }
        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.messages.updated"))

        subforem.reload
        expect(subforem.domain).to eq("newdomain.com")
        expect(Settings::Community.community_name(subforem_id: subforem.id)).to eq("New Community Name")
        expect(Settings::Community.community_description(subforem_id: subforem.id)).to eq("New description")
        expect(Settings::Community.tagline(subforem_id: subforem.id)).to eq("New tagline")
        expect(Settings::Community.member_label(subforem_id: subforem.id)).to eq("developer")
        expect(Settings::UserExperience.feed_style(subforem_id: subforem.id)).to eq("rich")
        expect(Settings::UserExperience.feed_lookback_days(subforem_id: subforem.id)).to eq(30)
        expect(Settings::UserExperience.primary_brand_color_hex(subforem_id: subforem.id)).to eq("#1a1a1a")
      end
    end

    context "when user is subforem moderator for the subforem" do
      before { sign_in moderator_user }

      it "updates allowed community, user experience, rate limit, and sidebar tag settings" do
        subforem.update!(discoverable: false)
        original_domain = subforem.domain
        original_name = Settings::Community.community_name(subforem_id: subforem.id)
        allow(Settings::Community).to receive(:community_description).and_call_original
        allow(Settings::Community).to receive(:tagline).and_call_original
        allow(Settings::Community).to receive(:member_label).and_call_original

        patch subforem_path(subforem), params: {
          subforem: { domain: "newdomain.com", discoverable: true },
          community_name: "Hacked Community Name",
          community_description: "New description",
          tagline: "New tagline",
          member_label: "user",
          feed_style: "compact",
          feed_lookback_days: "15",
          primary_brand_color_hex: "#1a1a1a",
          internal_content_description_spec: "New spec for moderators",
          expanded_content_advisement_spec: "New expanded advice guidelines",
          sidebar_tags: "ruby,rails,javascript"
        }
        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.messages.updated"))

        subforem.reload
        expect(subforem.domain).to eq(original_domain)
        expect(subforem.discoverable).to be false
        expect(Settings::Community.community_name(subforem_id: subforem.id)).to eq(original_name)
        expect(Settings::Community.community_description(subforem_id: subforem.id)).to eq("New description")
        expect(Settings::Community.tagline(subforem_id: subforem.id)).to eq("New tagline")
        expect(Settings::Community.member_label(subforem_id: subforem.id)).to eq("user")
        expect(Settings::UserExperience.feed_style(subforem_id: subforem.id)).to eq("compact")
        expect(Settings::UserExperience.feed_lookback_days(subforem_id: subforem.id)).to eq(15)
        expect(Settings::UserExperience.primary_brand_color_hex(subforem_id: subforem.id)).to eq("#1a1a1a")
        expect(Settings::RateLimit.internal_content_description_spec(subforem_id: subforem.id)).to eq("New spec for moderators")
        expect(Settings::RateLimit.expanded_content_advisement_spec(subforem_id: subforem.id)).to eq("New expanded advice guidelines")
        expect(Settings::General.sidebar_tags(subforem_id: subforem.id)).to eq(%w[ruby rails javascript])
      end

      it "allows clearing sidebar_tags to blank even when a global setting exists", :aggregate_failures do
        Settings::General.set_sidebar_tags(%w[discuss watercooler], subforem_id: nil)
        Settings::General.set_sidebar_tags(%w[ruby rails], subforem_id: subforem.id)

        patch subforem_path(subforem), params: {
          subforem: { discoverable: true },
          sidebar_tags: ""
        }

        expect(response).to redirect_to(manage_subforem_path)
        expect(Settings::General.sidebar_tags(subforem_id: subforem.id)).to eq([])
      end
    end

    context "when user is not moderator for the subforem" do
      let(:other_moderator) { create(:user, :without_profile, profile_image: nil) }
      let(:other_subforem) { create(:subforem, domain: "test3.com") }

      before do
        other_moderator.add_role(:subforem_moderator, other_subforem)
        sign_in other_moderator
      end

      it "returns forbidden" do
        patch subforem_path(subforem), params: { subforem: { discoverable: true } }
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when user is not signed in" do
      it "redirects to sign in" do
        patch subforem_path(subforem), params: { subforem: { discoverable: true } }
        expect(response).to redirect_to(new_magic_link_path)
      end
    end

    context "when user is super moderator" do
      let(:super_moderator_user) { create(:user, :without_profile, :super_moderator, profile_image: nil) }

      before { sign_in super_moderator_user }

      it "can update community settings and user experience settings and redirects" do
        original_domain = subforem.domain
        original_discoverable = subforem.discoverable
        original_name = Settings::Community.community_name(subforem_id: subforem.id)
        allow(Settings::Community).to receive(:community_description).and_call_original
        allow(Settings::Community).to receive(:tagline).and_call_original
        allow(Settings::Community).to receive(:member_label).and_call_original
        allow(Settings::RateLimit).to receive(:internal_content_description_spec).and_call_original
        allow(Settings::UserExperience).to receive(:feed_style).and_call_original
        allow(Settings::UserExperience).to receive(:primary_brand_color_hex).and_call_original

        patch subforem_path(subforem), params: {
          subforem: { domain: "newdomain.com", discoverable: false, logo_url: "https://example.com/logo.png", bg_image_url: "https://example.com/new-bg.jpg" },
          community_name: "Super Moderator Hack Attempt",
          community_description: "New description",
          tagline: "New tagline",
          member_label: "contributor",
          internal_content_description_spec: "New content spec",
          expanded_content_advisement_spec: "New expanded ad spec",
          feed_style: "basic",
          primary_brand_color_hex: "#0a0a0a"
        }
        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.messages.updated"))

        subforem.reload
        expect(subforem.domain).to eq(original_domain)
        expect(subforem.discoverable).to eq(original_discoverable)
        expect(Settings::Community.community_name(subforem_id: subforem.id)).to eq(original_name)
        expect(Settings::Community.community_description(subforem_id: subforem.id)).to eq("New description")
        expect(Settings::Community.tagline(subforem_id: subforem.id)).to eq("New tagline")
        expect(Settings::Community.member_label(subforem_id: subforem.id)).to eq("contributor")
        expect(Settings::RateLimit.internal_content_description_spec(subforem_id: subforem.id)).to eq("New content spec")
        expect(Settings::RateLimit.expanded_content_advisement_spec(subforem_id: subforem.id)).to eq("New expanded ad spec")
        expect(Settings::UserExperience.feed_style(subforem_id: subforem.id)).to eq("basic")
        expect(Settings::UserExperience.primary_brand_color_hex(subforem_id: subforem.id)).to eq("#0a0a0a")
      end
    end
  end

  describe "POST /subforems/:id/add_tag" do
    let(:tag) { create(:tag) }

    context "when user is admin" do
      before { sign_in admin_user }

      it "adds a tag, rejects already-supported tags, and returns 404 for non-existent tags", :aggregate_failures do
        expect do
          post add_tag_subforem_path(subforem), params: { tag_id: tag.id }
        end.to change { subforem.tag_relationships.where(supported: true).count }.by(1)

        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to include("success" => true)

        post add_tag_subforem_path(subforem), params: { tag_id: tag.id }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(JSON.parse(response.body)).to include("success" => false)

        post add_tag_subforem_path(subforem), params: { tag_id: 99_999 }
        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)).to include("success" => false)
      end

      it "updates existing unsupported relationship to supported" do
        # Create an unsupported relationship first
        relationship = subforem.tag_relationships.create!(tag: tag, supported: false)

        expect do
          post add_tag_subforem_path(subforem), params: { tag_id: tag.id }
        end.not_to change { subforem.tag_relationships.count }

        expect(relationship.reload.supported).to be true
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to include("success" => true)
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "adds a tag to supported tags" do
        expect do
          post add_tag_subforem_path(subforem), params: { tag_id: tag.id }
        end.to change { subforem.tag_relationships.where(supported: true).count }.by(1)

        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to include("success" => true)
      end
    end

    context "when user is super moderator" do
      before do
        moderator_user.add_role(:super_moderator)
        sign_in moderator_user
      end

      it "adds a tag to supported tags" do
        expect do
          post add_tag_subforem_path(subforem), params: { tag_id: tag.id }
        end.to change { subforem.tag_relationships.where(supported: true).count }.by(1)

        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to include("success" => true)
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        post add_tag_subforem_path(subforem), params: { tag_id: tag.id }

        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when user is not authenticated" do
      it "redirects to sign in" do
        post add_tag_subforem_path(subforem), params: { tag_id: tag.id }

        expect(response).to redirect_to(new_magic_link_path)
      end
    end
  end

  describe "image upload functionality" do
    let(:image_file) { fixture_file_upload("800x600.png", "image/png") }

    before do
      # Stub FastImage and uploader callbacks to focus on request/controller flow
      allow(FastImage).to receive(:size).and_return([100, 100])
      allow_any_instance_of(SubforemImageUploader).to receive(:validate_frame_count)
      allow_any_instance_of(SubforemImageUploader).to receive(:strip_exif)
      allow_any_instance_of(SubforemImageUploader).to receive(:resize_to_fill)
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "uploads main logo, nav logo, and social card images" do
        expect do
          put subforem_path(subforem), params: {
            subforem: { main_logo: image_file, nav_logo: image_file, social_card: image_file }
          }
        end.to change { Settings::General.logo_png(subforem_id: subforem.id) }
          .and change { Settings::General.resized_logo(subforem_id: subforem.id) }
          .and change { Settings::General.main_social_image(subforem_id: subforem.id) }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.messages.updated"))
      end
    end

    context "when user is super moderator" do
      before do
        moderator_user.add_role(:super_moderator)
        sign_in moderator_user
      end

      it "uploads main logo image" do
        expect do
          put subforem_path(subforem), params: {
            subforem: { main_logo: image_file }
          }
        end.to change { Settings::General.logo_png(subforem_id: subforem.id) }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.messages.updated"))
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "cannot upload images" do
        expect do
          put subforem_path(subforem), params: {
            subforem: { main_logo: image_file }
          }
        end.not_to change { Settings::General.logo_png(subforem_id: subforem.id) }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.messages.updated"))
      end
    end
  end

  describe "DELETE /subforems/:id/remove_tag" do
    let(:tag) { create(:tag) }

    context "when user is admin" do
      before do
        sign_in admin_user
        subforem.tag_relationships.create!(tag: tag, supported: true)
      end

      it "removes a supported tag and returns an error when the tag is not supported", :aggregate_failures do
        expect do
          delete remove_tag_subforem_path(subforem), params: { tag_id: tag.id }
        end.to change { subforem.tag_relationships.where(supported: true).count }.by(-1)

        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to include("success" => true)

        delete remove_tag_subforem_path(subforem), params: { tag_id: tag.id }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(JSON.parse(response.body)).to include("success" => false)
      end
    end

    context "when user is subforem moderator" do
      before do
        sign_in moderator_user
        subforem.tag_relationships.create!(tag: tag, supported: true)
      end

      it "removes a tag from supported tags" do
        expect do
          delete remove_tag_subforem_path(subforem), params: { tag_id: tag.id }
        end.to change { subforem.tag_relationships.where(supported: true).count }.by(-1)

        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to include("success" => true)
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        delete remove_tag_subforem_path(subforem), params: { tag_id: tag.id }

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "POST /subforems/:id/create_navigation_link" do
    let(:valid_params) do
      {
        navigation_link: {
          name: "Test Link",
          url: "/test",
          icon: "<svg xmlns='http://www.w3.org/2000/svg'></svg>",
          section: "default",
          display_to: "all",
          position: 1
        }
      }
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "creates a navigation link and busts navigation caches", :aggregate_failures do
        allow(EdgeCache::PurgeByKey).to receive(:call)

        expect do
          post create_navigation_link_subforem_path(subforem), params: valid_params
        end.to change { NavigationLink.count }.by(1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.created"))
        
        link = NavigationLink.last
        expect(link.subforem_id).to eq(subforem.id)
        expect(link.name).to eq("Test Link")
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          ["navigation_links", "navigation_links-#{subforem.id}"],
          fallback_paths: "/async_info/navigation_links",
        )
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          %w[tags onboarding-slideshow main_app_home_page],
          fallback_paths: ["/onboarding/tags", "/onboarding", "/"],
        )
      end

      it "handles validation errors" do
        invalid_params = { navigation_link: { name: "", url: "", icon: "" } }
        
        expect do
          post create_navigation_link_subforem_path(subforem), params: invalid_params
        end.not_to change { NavigationLink.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to be_present
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "creates a navigation link" do
        expect do
          post create_navigation_link_subforem_path(subforem), params: valid_params
        end.to change { NavigationLink.count }.by(1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.created"))
      end

      it "rejects navigation links with unsupported SVG icon markup" do
        invalid_icon_params = {
          navigation_link: valid_params[:navigation_link].merge(
            icon: "<svg xmlns='http://www.w3.org/2000/svg' onload='1'><script>1</script></svg>",
          )
        }

        expect do
          post create_navigation_link_subforem_path(subforem), params: invalid_icon_params
        end.not_to change { NavigationLink.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to be_present
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        post create_navigation_link_subforem_path(subforem), params: valid_params

        expect(response).to have_http_status(:forbidden)
      end
    end

    context "with image upload" do
      before do
        sign_in admin_user
        # Stub uploader callbacks to isolate controller behavior
        allow_any_instance_of(NavigationLinkImageUploader).to receive(:validate_frame_count)
        allow_any_instance_of(NavigationLinkImageUploader).to receive(:strip_exif)
      end

      it "creates a navigation link with an image instead of SVG" do
        image_file = fixture_file_upload("800x600.png", "image/png")
        params = {
          navigation_link: {
            name: "Image Link",
            url: "/image-test",
            image: image_file,
            section: "default",
            display_to: "all",
            position: 1
          }
        }

        expect do
          post create_navigation_link_subforem_path(subforem), params: params
        end.to change { NavigationLink.count }.by(1)

        link = NavigationLink.last
        expect(link.subforem_id).to eq(subforem.id)
        expect(link.name).to eq("Image Link")
        expect(link.read_attribute(:image)).to be_present
        expect(link.image.url).to be_present
      end

      it "creates navigation link with default icon when neither icon nor image is provided" do
        params = {
          navigation_link: {
            name: "No Icon Link",
            url: "/no-icon",
            section: "default",
            display_to: "all",
            position: 1
          }
        }

        expect do
          post create_navigation_link_subforem_path(subforem), params: params
        end.to change { NavigationLink.count }.by(1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to be_present
        
        link = NavigationLink.last
        expect(link.icon).to eq(NavigationLink.default_icon_svg)
      end
    end
  end

  describe "PATCH /subforems/:id/update_navigation_link" do
    let(:navigation_link) do
      NavigationLink.create!(
        subforem: subforem,
        name: "Original Link",
        url: "/original",
        icon: "<svg xmlns='http://www.w3.org/2000/svg'></svg>",
        section: "default",
        display_to: "all",
        position: 1
      )
    end

    context "route structure" do
      it "uses positional path parameter for navigation_link_id", :aggregate_failures do
        path = update_navigation_link_subforem_path(1, 42)
        expect(path).to eq("/subforems/1/update_navigation_link/42")
        expect(path).not_to include("navigation_link_id=")
      end
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "updates a navigation link and busts navigation caches", :aggregate_failures do
        allow(EdgeCache::PurgeByKey).to receive(:call)

        patch update_navigation_link_subforem_path(subforem, navigation_link.id),
              params: { navigation_link: { name: "Updated Link", url: "/updated" } }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.updated"))
        
        navigation_link.reload
        expect(navigation_link.name).to eq("Updated Link")
        expect(navigation_link.url).to eq("/updated")
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          ["navigation_links", "navigation_links-#{subforem.id}"],
          fallback_paths: "/async_info/navigation_links",
        )
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          %w[tags onboarding-slideshow main_app_home_page],
          fallback_paths: ["/onboarding/tags", "/onboarding", "/"],
        )
      end

      it "prevents updating navigation link from different subforem" do
        other_subforem = create(:subforem)
        other_link = NavigationLink.create!(
          subforem: other_subforem,
          name: "Other Link",
          url: "/other",
          icon: "<svg xmlns='http://www.w3.org/2000/svg'></svg>",
          section: "default",
          display_to: "all",
          position: 1
        )

        patch update_navigation_link_subforem_path(subforem, other_link.id),
              params: { navigation_link: { name: "Hacked" } }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.not_found"))
        
        other_link.reload
        expect(other_link.name).to eq("Other Link")
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "updates a navigation link" do
        patch update_navigation_link_subforem_path(subforem, navigation_link.id),
              params: { navigation_link: { name: "Updated by Mod" } }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.updated"))
        
        navigation_link.reload
        expect(navigation_link.name).to eq("Updated by Mod")
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        patch update_navigation_link_subforem_path(subforem, navigation_link.id),
              params: { navigation_link: { name: "Hacked" } }

        expect(response).to have_http_status(:forbidden)
      end
    end

    context "with image upload" do
      before do
        sign_in admin_user
        # Stub uploader callbacks to isolate controller behavior
        allow_any_instance_of(NavigationLinkImageUploader).to receive(:validate_frame_count)
        allow_any_instance_of(NavigationLinkImageUploader).to receive(:strip_exif)
      end

      it "updates a navigation link with an image" do
        image_file = fixture_file_upload("800x600.png", "image/png")
        
        patch update_navigation_link_subforem_path(subforem, navigation_link.id),
              params: { navigation_link: { image: image_file } }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.updated"))
        
        navigation_link.reload
        expect(navigation_link.read_attribute(:image)).to be_present
        expect(navigation_link.image.url).to be_present
      end
    end
  end

  describe "DELETE /subforems/:id/destroy_navigation_link" do
    let(:navigation_link) do
      NavigationLink.create!(
        subforem: subforem,
        name: "Link to Delete",
        url: "/delete",
        icon: "<svg xmlns='http://www.w3.org/2000/svg'></svg>",
        section: "default",
        display_to: "all",
        position: 1
      )
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "deletes a navigation link and busts navigation caches", :aggregate_failures do
        link_id = navigation_link.id
        allow(EdgeCache::PurgeByKey).to receive(:call)

        expect do
          delete destroy_navigation_link_subforem_path(subforem, navigation_link_id: link_id)
        end.to change { NavigationLink.count }.by(-1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.deleted"))
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          ["navigation_links", "navigation_links-#{subforem.id}"],
          fallback_paths: "/async_info/navigation_links",
        )
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          %w[tags onboarding-slideshow main_app_home_page],
          fallback_paths: ["/onboarding/tags", "/onboarding", "/"],
        )
      end

      it "prevents deleting navigation link from different subforem" do
        other_subforem = create(:subforem)
        other_link = NavigationLink.create!(
          subforem: other_subforem,
          name: "Other Link",
          url: "/other",
          icon: "<svg xmlns='http://www.w3.org/2000/svg'></svg>",
          section: "default",
          display_to: "all",
          position: 1
        )

        expect do
          delete destroy_navigation_link_subforem_path(subforem, navigation_link_id: other_link.id)
        end.not_to change { NavigationLink.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.not_found"))
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "deletes a navigation link" do
        link_id = navigation_link.id

        expect do
          delete destroy_navigation_link_subforem_path(subforem, navigation_link_id: link_id)
        end.to change { NavigationLink.count }.by(-1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.edit.navigation_links.messages.deleted"))
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        delete destroy_navigation_link_subforem_path(subforem, navigation_link_id: navigation_link.id)

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "GET /subforems/:id/new_page" do
    context "when user is admin" do
      before { sign_in admin_user }

      it "returns a successful response" do
        get new_page_subforem_path(subforem)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Create New Page")
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "returns a successful response" do
        get new_page_subforem_path(subforem)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Create New Page")
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        get new_page_subforem_path(subforem)
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when user is not signed in" do
      it "redirects to sign in" do
        get new_page_subforem_path(subforem)
        expect(response).to redirect_to(new_magic_link_path)
      end
    end
  end

  describe "POST /subforems/:id/create_page" do
    let(:valid_page_params) do
      {
        page: {
          title: "Test Page",
          slug: "test-page",
          description: "A test page",
          body_markdown: "# Welcome\n\nThis is test content."
        }
      }
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "creates a page while enforcing markdown-only content and contained non-top-level settings",
         :aggregate_failures do
        expect do
          post create_page_subforem_path(subforem), params: {
            page: valid_page_params[:page].merge(
              body_html: "<div>Should be ignored</div>",
              body_json: { test: "Should be ignored" }.to_json,
              template: "full_within_layout",
              is_top_level_path: true
            )
          }
        end.to change { Page.count }.by(1)

        page = Page.last
        expect(response).to redirect_to("/page/#{page.slug}")
        expect(flash[:success]).to eq(I18n.t("views.subforems.pages.created"))

        expect(page.subforem_id).to eq(subforem.id)
        expect(page.title).to eq("Test Page")
        expect(page.slug).to eq("test-page")
        expect(page.template).to eq("contained")
        expect(page.is_top_level_path).to be false
        expect(page.body_markdown).to eq("# Welcome\n\nThis is test content.")
        expect(page.body_html).to be_nil
        expect(page.body_json).to be_nil
        expect(page.body_css).to be_nil
      end

      it "handles validation errors" do
        invalid_params = { page: { title: "", slug: "", description: "" } }

        expect do
          post create_page_subforem_path(subforem), params: invalid_params
        end.not_to change { Page.count }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Create New Page")
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "creates a page" do
        expect do
          post create_page_subforem_path(subforem), params: valid_page_params
        end.to change { Page.count }.by(1)

        page = Page.last
        expect(response).to redirect_to("/page/#{page.slug}")
        expect(flash[:success]).to eq(I18n.t("views.subforems.pages.created"))

        expect(page.subforem_id).to eq(subforem.id)
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        post create_page_subforem_path(subforem), params: valid_page_params
        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "GET /subforems/:id/edit_page/:page_id" do
    let(:subforem_page) do
      create(:page, subforem: subforem, title: "Subforem Page", slug: "subforem-page",
                    description: "Test", body_markdown: "# Test", is_top_level_path: false)
    end
    let(:top_level_page) do
      create(:page, subforem: subforem, title: "Top Level", slug: "top-level",
                    description: "Test", body_markdown: "# Test", is_top_level_path: true)
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "returns a successful response for regular and top-level subforem pages", :aggregate_failures do
        get edit_page_subforem_path(subforem, page_id: subforem_page.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit #{subforem_page.title}")

        get edit_page_subforem_path(subforem, page_id: top_level_page.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit #{top_level_page.title}")
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "returns a successful response for regular and top-level pages belonging to their subforem",
         :aggregate_failures do
        get edit_page_subforem_path(subforem, page_id: subforem_page.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit #{subforem_page.title}")

        get edit_page_subforem_path(subforem, page_id: top_level_page.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit #{top_level_page.title}")
      end
    end

    context "when page belongs to different subforem" do
      let(:other_subforem) { create(:subforem, domain: "other.com") }
      let(:other_regular_page) do
        create(:page, subforem: other_subforem, title: "Other Page", slug: "other-page",
                      description: "Test", body_markdown: "# Test", is_top_level_path: false)
      end
      let(:other_top_level_page) do
        create(:page, subforem: other_subforem, title: "Other Top Level", slug: "other-top",
                      description: "Test", body_markdown: "# Test", is_top_level_path: true)
      end

      before { sign_in moderator_user }

      it "blocks editing regular and top-level pages from other subforems", :aggregate_failures do
        get edit_page_subforem_path(subforem, page_id: other_regular_page.id)
        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.not_found"))

        get edit_page_subforem_path(subforem, page_id: other_top_level_page.id)
        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.not_found"))
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        get edit_page_subforem_path(subforem, page_id: subforem_page.id)
        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "PATCH /subforems/:id/update_page/:page_id" do
    let(:subforem_page) do
      create(:page, subforem: subforem, title: "Original Title", slug: "original-slug",
                    description: "Original description", body_markdown: "# Original", is_top_level_path: false)
    end
    let(:top_level_page) do
      create(:page, subforem: subforem, title: "Top Level", slug: "top-level",
                    description: "Top level page", body_markdown: "# Top Level", is_top_level_path: true)
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "updates a subforem page while enforcing markdown-only and contained non-top-level settings" do
        patch update_page_subforem_path(subforem, page_id: subforem_page.id), params: {
          page: {
            title: "Updated Title",
            slug: "updated-slug",
            description: "Updated description",
            body_markdown: "# Updated Content",
            body_html: "<div>Should be ignored</div>",
            body_json: { test: "ignored" }.to_json,
            template: "full_within_layout",
            is_top_level_path: true
          }
        }

        subforem_page.reload
        expect(response).to redirect_to("/page/#{subforem_page.slug}")
        expect(flash[:success]).to eq(I18n.t("views.subforems.pages.updated"))

        expect(subforem_page.title).to eq("Updated Title")
        expect(subforem_page.slug).to eq("updated-slug")
        expect(subforem_page.description).to eq("Updated description")
        expect(subforem_page.body_markdown).to eq("# Updated Content")
        expect(subforem_page.body_html).to be_nil
        expect(subforem_page.body_json).to be_nil
        expect(subforem_page.template).to eq("contained")
        expect(subforem_page.is_top_level_path).to be false
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "updates regular and top-level subforem pages with allowed fields", :aggregate_failures do
        patch update_page_subforem_path(subforem, page_id: subforem_page.id), params: {
          page: {
            title: "Mod Updated",
            body_markdown: "# Mod Content"
          }
        }

        subforem_page.reload
        expect(response).to redirect_to("/page/#{subforem_page.slug}")
        expect(flash[:success]).to eq(I18n.t("views.subforems.pages.updated"))
        expect(subforem_page.title).to eq("Mod Updated")
        expect(subforem_page.body_markdown).to eq("# Mod Content")

        patch update_page_subforem_path(subforem, page_id: top_level_page.id), params: {
          page: {
            title: "Mod Updated Top",
            description: "Mod description"
          }
        }

        top_level_page.reload
        expect(top_level_page.title).to eq("Mod Updated Top")
        expect(top_level_page.description).to eq("Mod description")
      end
    end

    context "when removing the social image" do
      let(:image) { fixture_file_upload("800x600.png", "image/png") }

      before { sign_in admin_user }

      it "clears it on a subforem page" do
        subforem_page.update!(social_image: image)

        patch update_page_subforem_path(subforem, page_id: subforem_page.id), params: {
          page: { remove_social_image: "1" }
        }

        expect(subforem_page.reload.social_image).not_to be_present
      end

      it "clears it on a top level page" do
        top_level_page.update!(social_image: image)

        patch update_page_subforem_path(subforem, page_id: top_level_page.id), params: {
          page: { remove_social_image: "1" }
        }

        expect(top_level_page.reload.social_image).not_to be_present
      end

      it "keeps a replacement upload sent together with the remove flag" do
        subforem_page.update!(social_image: image)

        patch update_page_subforem_path(subforem, page_id: subforem_page.id), params: {
          page: { social_image: fixture_file_upload("800x600.jpg", "image/jpeg"), remove_social_image: "1" }
        }

        expect(subforem_page.reload.social_image).to be_present
      end

      it "shows the checkbox on the edit form only when an image is stored" do
        get edit_page_subforem_path(subforem, page_id: subforem_page.id)
        expect(response.body).not_to include("page[remove_social_image]")

        subforem_page.update!(social_image: image)
        get edit_page_subforem_path(subforem, page_id: subforem_page.id)
        expect(response.body).to include("page[remove_social_image]")
      end
    end

    context "when page belongs to different subforem" do
      let(:other_subforem) { create(:subforem, domain: "other.com") }
      let(:other_regular_page) do
        create(:page, subforem: other_subforem, title: "Other", slug: "other",
                      description: "Test", body_markdown: "# Test", is_top_level_path: false)
      end
      let(:other_top_level_page) do
        create(:page, subforem: other_subforem, title: "Other Top", slug: "other-top",
                      description: "Test", body_markdown: "# Test", is_top_level_path: true)
      end

      before { sign_in moderator_user }

      it "prevents updating regular and top-level pages from other subforems", :aggregate_failures do
        patch update_page_subforem_path(subforem, page_id: other_regular_page.id), params: {
          page: { title: "Hacked" }
        }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.not_found"))
        expect(other_regular_page.reload.title).to eq("Other")

        patch update_page_subforem_path(subforem, page_id: other_top_level_page.id), params: {
          page: { title: "Hacked Top Level" }
        }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.not_found"))
        expect(other_top_level_page.reload.title).to eq("Other Top")
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        patch update_page_subforem_path(subforem, page_id: subforem_page.id), params: {
          page: { title: "Hacked" }
        }

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "DELETE /subforems/:id/destroy_page/:page_id" do
    let(:subforem_page) do
      create(:page, subforem: subforem, title: "To Delete", slug: "to-delete",
                    description: "Test", body_markdown: "# Test", is_top_level_path: false)
    end
    let(:top_level_page) do
      create(:page, subforem: subforem, title: "Top Level", slug: "top-level",
                    description: "Test", body_markdown: "# Test", is_top_level_path: true)
    end

    context "when user is admin" do
      before { sign_in admin_user }

      it "deletes a subforem page and prevents deleting top-level pages", :aggregate_failures do
        subforem_page_id = subforem_page.id
        top_level_page_id = top_level_page.id

        expect do
          delete destroy_page_subforem_path(subforem, page_id: subforem_page_id)
        end.to change { Page.count }.by(-1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.pages.deleted"))

        expect do
          delete destroy_page_subforem_path(subforem, page_id: top_level_page_id)
        end.not_to change { Page.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.cannot_delete"))
      end
    end

    context "when user is subforem moderator" do
      before { sign_in moderator_user }

      it "deletes a subforem page and prevents deleting top-level pages", :aggregate_failures do
        subforem_page_id = subforem_page.id
        top_level_page_id = top_level_page.id

        expect do
          delete destroy_page_subforem_path(subforem, page_id: subforem_page_id)
        end.to change { Page.count }.by(-1)

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:success]).to eq(I18n.t("views.subforems.pages.deleted"))

        expect do
          delete destroy_page_subforem_path(subforem, page_id: top_level_page_id)
        end.not_to change { Page.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.cannot_delete"))
      end
    end

    context "when page belongs to different subforem" do
      let(:other_subforem) { create(:subforem, domain: "other.com") }
      let(:other_regular_page) do
        create(:page, subforem: other_subforem, title: "Other", slug: "other",
                      description: "Test", body_markdown: "# Test", is_top_level_path: false)
      end
      let(:other_top_level_page) do
        create(:page, subforem: other_subforem, title: "Other Top", slug: "other-top",
                      description: "Test", body_markdown: "# Test", is_top_level_path: true)
      end

      before { sign_in moderator_user }

      it "prevents deleting regular and top-level pages from other subforems", :aggregate_failures do
        regular_id = other_regular_page.id
        top_level_id = other_top_level_page.id

        expect do
          delete destroy_page_subforem_path(subforem, page_id: regular_id)
        end.not_to change { Page.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.cannot_delete"))

        expect do
          delete destroy_page_subforem_path(subforem, page_id: top_level_id)
        end.not_to change { Page.count }

        expect(response).to redirect_to(manage_subforem_path)
        expect(flash[:error]).to eq(I18n.t("views.subforems.pages.cannot_delete"))
      end
    end

    context "when user is not authorized" do
      before { sign_in regular_user }

      it "returns forbidden" do
        delete destroy_page_subforem_path(subforem, page_id: subforem_page.id)
        expect(response).to have_http_status(:forbidden)
      end
    end
  end
end
# rubocop:enable Layout/LineLength, Layout/TrailingWhitespace, RSpec/AnyInstance, RSpec/ContextWording, RSpec/ExpectChange, RSpec/MultipleExpectations, Rails/ResponseParsedBody, Style/TrailingCommaInArguments
