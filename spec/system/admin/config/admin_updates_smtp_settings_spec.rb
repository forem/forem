require "rails_helper"

RSpec.describe "Admin updates SMTP Settings" do
  it "shows the managed email settings and hides custom fields with SendGrid alone", :aggregate_failures do
    sign_in create(:user, :super_admin)
    allow(ForemInstance).to receive_messages(sendgrid_enabled?: true, email: "yo@example.com")
    allow(Settings::SMTP).to receive_messages(address: nil, user_name: nil, password: nil)

    visit admin_config_path

    within("form[data-testid='emailServerSettings']") do
      find("summary", text: "Email Server Settings (SMTP)").click
      expect(page).to have_content("Use my own email server")
      expect(page).to have_field("Use my own email server", type: "checkbox", checked: false)
      expect(page).to have_content(
        "As a Forem Cloud client, we provide an email server managed by the Forem team. " \
        "All settings are managed by us and the from and reply email addresses are set as yo@example.com. " \
        "However, you can override this to use your own email server.",
      )
      expect(page).to have_css(".js-custom-smtp-section.hidden")
    end
  end
end
