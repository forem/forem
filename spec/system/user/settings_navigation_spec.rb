require "rails_helper"

RSpec.describe "Finding settings", :js do
  let(:user) { create(:user, name: "Jordan Lee") }

  before { sign_in user }

  it "excludes field values from search and keeps the draft when jumping to Branding", :aggregate_failures do
    visit user_settings_path

    expect(page).to have_field("user[email]", with: user.email)
    fill_in "settings-search", with: user.email
    expect(page).to have_css("#settings-results", text: "No settings found")
    find_by_id("settings-search").send_keys(:escape)
    expect(page).to have_field("settings-search", with: "")
    expect(page).to have_no_css("#settings-results")
    expect(page).to have_css(".settings-nav__link", text: "Customization")

    fill_in "user[name]", with: "Temporary name"
    expect(page).to have_css(".save-footer.sticky", text: "Unsaved changes")

    fill_in "settings-search", with: "branding"
    find("#settings-results a", text: "Branding").click
    expect(page).to have_css("#branding:target")
    expect(page).to have_field("user[name]", with: "Temporary name")
    expect(page).to have_field("settings-search", with: "")

    fill_in "user[name]", with: user.name
    expect(page).to have_no_css(".save-footer.sticky")
  end

  it "finds another tab and saves notification changes on mobile", :aggregate_failures do
    page.current_window.resize_to(390, 844)
    visit user_settings_path
    fill_in "settings-search", with: "email notifications"
    find_by_id("settings-search").send_keys(:enter)
    expect(page).to have_select("mobile-page-selector", selected: "Notifications")
    checkbox = find_by_id("users_notification_setting_email_newsletter")
    original = checkbox.checked?
    checkbox.click
    within(".save-footer.sticky") { click_on "Save" }
    expect(page).to have_text(I18n.t("users_controller.notifications_settings_updated"))
    expect(user.notification_setting.reload.email_newsletter).to eq(!original)
  ensure
    page.current_window.resize_to(1200, 800)
  end

  it "loads public GitHub repositories only when the integration comes into view" do
    omniauth_mock_github_payload
    create(:identity, user: user, provider: "github")
    allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
    client = Class.new do
      def repositories(visibility:)
        raise unless visibility == :public

        []
      end
    end.new
    allow(Github::OauthClient).to receive(:for_user).with(user).and_return(client)
    page.current_window.resize_to(390, 500)
    visit user_settings_path(:extensions)
    expect(page).to have_css("#github-repos-container [role='status']")
    expect(Github::OauthClient).not_to have_received(:for_user)
    scroll_to(find_by_id("github"))
    expect(page).to have_text(I18n.t("views.settings.extensions.github.repositories.empty"))
    expect(Github::OauthClient).to have_received(:for_user).once
  ensure
    page.current_window.resize_to(1200, 800)
  end

  it "retries member pagination in place and keeps the unsaved organization name" do
    organization = create(:organization)
    create(:organization_membership, organization: organization, user: user, type_of_user: "admin")
    other = create(:organization_membership, organization: organization)
    stub_const("OrganizationSettingsController::MEMBERS_PER_PAGE", 1)
    visit organization_settings_path(organization.slug)
    fill_in "organization_name", with: "Work in progress"
    fill_in "settings-search", with: "members"
    find("#settings-results a", text: "Organization Members").click
    expect(page).to have_css("#section-members:target")
    page.execute_script(<<~JS)
      const original = window.fetch;
      window.fetch = function(url, ...args) {
        if (new URL(url, location.href).searchParams.get('mode') === 'members') {
          window.fetch = original;
          return Promise.resolve(new Response('', { status: 503 }));
        }
        return original.call(this, url, ...args);
      };
    JS
    click_on "Next members"
    expect(page).to have_css("[data-members-error]")
    click_on "Try again"
    expect(page).to have_css(".settings-member", text: other.user.username)
    expect(page).to have_field("organization_name", with: "Work in progress")
    click_on "Previous members"
    expect(page).to have_css(".settings-member", text: user.username)
    fill_in "organization_name", with: organization.name
  end
end
