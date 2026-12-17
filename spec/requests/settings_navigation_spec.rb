require "rails_helper"

RSpec.describe "Settings navigation" do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }

  def document
    Nokogiri::HTML(response.body)
  end

  def uncached_queries(&block)
    queries = []
    capture = lambda do |*, payload|
      queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached]
    end
    ActiveSupport::Notifications.subscribed(capture, "sql.active_record", &block)
    queries
  end

  before { sign_in user }

  it "serves matching navigation and real search targets without fetching the other tabs", :aggregate_failures do
    get user_settings_path
    sections = JSON.parse(document.at_css("#settings-results")["data-sections"])
    expect(sections.keys).to match_array(Constants::Settings::TAB_LIST.map(&:parameterize))

    sections.each do |tab, targets|
      get user_settings_path(tab)
      expect(response.headers["Cache-Control"]).to include("no-store")
      nav = document.at_css("#user-settings-nav")
      expect(nav.css("a[aria-current=page]").pluck("href")).to eq([user_settings_path(tab)])
      expect(nav.css("option[selected]").pluck("value")).to eq([user_settings_path(tab)])
      expect(nav.css("a").pluck("href")).to eq(nav.css("option").pluck("value"))
      expect(document.css(".settings-content [id]").pluck("id")).to include(*targets.keys)
      expect(document.css("main h1").size).to eq(1)
    end
  end

  it "keeps a parent tab selected on standalone pages", :aggregate_failures do
    get user_settings_path("response-templates")
    expect(document.at_css("option[selected]")["value"]).to eq("/settings/extensions")
    expect(document.at_css("#user-settings-nav [aria-current]")["href"]).to eq("/settings/extensions")

    user.update_column(:stripe_id_code, "special")
    allow(Payments::Customer).to receive(:get)
    get user_settings_path(:billing)
    expect(Payments::Customer).not_to have_received(:get)
    expect(document.at_css("#user-settings-nav [aria-current]")["href"]).to eq("/settings/account")
    expect(document.at_css("#credit-card-form")).to be_nil
  end

  it "loads saved cards only on the billing page and keeps card actions scoped to the customer" do
    user.update_column(:stripe_id_code, "cus_settings")
    source = Struct.new(:id, :brand, :last4, :exp_month, :exp_year).new("card_settings", "Visa", "1234", 4, 2030)
    customer = Struct.new(:sources, :default_source).new([source], source.id)
    allow(Payments::Customer).to receive(:get).with("cus_settings").and_return(customer)
    get user_settings_path(:account)
    expect(Payments::Customer).not_to have_received(:get)
    get user_settings_path(:billing)
    expect(document.at_css("#billing").text).to include("1234")
    expect(document.css("#billing form").pluck("action")).to include("/stripe_active_cards/card_settings")
  end

  it "keeps subscribers on Extensions after updating content preferences" do
    user.add_role(:base_subscriber)
    get user_settings_path(:extensions)
    form = document.at_css("#content-preferences form")
    tab = form.at_css('input[name="users_setting[tab]"]')["value"]
    patch form["action"], params: { users_setting: { content_preferences_input: "More Ruby", tab: tab } }
    expect(response).to redirect_to(user_settings_path(:extensions))
    expect(user.setting.reload.content_preferences_input).to eq("More Ruby")
  end

  it "uses one membership lookup for the list and offers actions for the correct role", :aggregate_failures do
    create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
    member = create(:organization_membership, user: user).organization
    pending = create(:organization_membership, user: user, type_of_user: "pending").organization
    queries = uncached_queries { get user_settings_path(:organization) }

    expect(queries.grep(/FROM "organization_memberships"/).size).to eq(1)
    list = document.at_css("#memberships")
    expect(list.css("a").pluck("href")).to include(organization_settings_path(organization.slug))
    expect(list.css("a").pluck("href")).not_to include(organization_settings_path(member.slug), pending.path)
    expect(list.css("form").pluck("action")).to eq([users_leave_org_path(member)])
  end

  describe "organization administration" do
    let(:path) { organization_settings_path(organization.slug) }

    before do
      create(:organization_membership, organization: organization, user: user, type_of_user: "admin")
    end

    it "only links to available sections and keeps the editor separate from member actions", :aggregate_failures do
      get path
      expect(document.css("#org-settings-nav a").pluck("href")).not_to include("#section-verification")
      %i[org_verification org_readme org_lead_forms].each do |flag|
        FeatureFlag.enable(flag, FeatureFlag::Actor[organization])
      end
      get path
      links = document.css("#org-settings-nav a").pluck("href")
      expect(links).to include("#section-verification", "#section-pages-list",
                               organization_lead_forms_path(organization.slug))
      sections = document.css(".settings-content [id^='section-']").map { |el| "##{el['id']}" }
      expect(links.grep(/^#/)).to match_array(sections)
      expect(document.at_css("#org-settings-form .save-footer")).to be_present
      expect(document.at_css("#org-settings-form #section-members")).to be_nil
    end

    it "keeps links and the form on the saved organization after a rejected rename" do
      FeatureFlag.enable(:org_lead_forms, FeatureFlag::Actor[organization])
      patch path, params: { organization: { slug: "", name: "Unsaved name" } }

      expect(document.at_css("#org-settings-form")["action"]).to eq(path)
      expect(document.at_css("#organization_name")["value"]).to eq("Unsaved name")
      expect(document.at_css("#org-settings-nav [data-section=leads]")["href"]).to eq(
        organization_lead_forms_path(organization.slug),
      )
    end

    it "preserves the filtering of social links and header dropdowns when saving the editor" do
      patch path, params: {
        organization: {
          social_links: { youtube: " https://youtube.com/channel ", discord: "" },
          header_cta: {
            text: " <b>Resources</b> ",
            links: [{ text: " <b>Docs</b> ", url: "https://example.org/docs" }, { text: "Incomplete", url: "" }]
          }
        }
      }

      expect(organization.reload.social_links).to eq("youtube" => "https://youtube.com/channel")
      expect(organization.header_cta).to eq("text" => "Resources", "links" => [
                                              { "text" => "Docs", "url" => "https://example.org/docs" },
                                            ])
      patch path, params: { organization: { header_cta: { text: "" } } }
      expect(organization.reload.header_cta).to be_empty
    end

    it "limits member pages and keeps the entire organization in the deletion check", :aggregate_failures do
      stub_const("OrganizationSettingsController::MEMBERS_PER_PAGE", 1)
      invite = create(:organization_membership, organization: organization, type_of_user: "pending")
      get path
      expect(document.css(".settings-member").size).to eq(1)
      expect(document.at_css("#section-members").text).not_to include(invite.user.username)
      expect(document.at_css("#section-danger form")).to be_nil

      get document.at_css("[data-members-page]")["href"].split("#").first
      expect(document.at_css("#section-members").text).to include(invite.user.username)
      expect(document.at_css("#section-danger form")).to be_nil

      get path, params: { page: 2, mode: "members" }, xhr: true
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(document.at_css("[data-member-list]")["data-member-list"]).to eq(organization.id.to_s)
      expect(document.css("form").pluck("action")).to eq(["/users/remove_from_org"])
      expect(response.body).not_to include(organization.secret, "org-settings-form")
    end

    it "checks permissions again for a member fragment" do
      membership = organization.organization_memberships.find_by!(user: user)
      membership.update!(type_of_user: "member")
      expect { get path, params: { mode: "members" }, xhr: true }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "counts submissions once and only links to populated exports", :aggregate_failures do
      FeatureFlag.enable(:org_lead_forms, FeatureFlag::Actor[organization])
      form = create(:organization_lead_form, organization: organization)
      create(:organization_lead_form, organization: organization)
      create(:lead_submission, organization_lead_form: form)
      queries = uncached_queries { get organization_lead_forms_path(organization.slug) }

      expect(queries.grep(/FROM "lead_submissions"/).size).to eq(1)
      expect(document.css("a[href$='.csv']").pluck("href")).to eq(
        [organization_lead_form_submissions_path(organization.slug, form, format: :csv)],
      )
    end
  end
end
