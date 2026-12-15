require "rails_helper"

RSpec.describe "admin/settings/forms/_smtp.html.erb" do
  let(:credentials) { { address: "smtp.gmail.com", user_name: "jane_doe", password: "abc123456" } }

  before do
    # Resolve the shared update button as it is rendered by Admin::SettingsController.
    view.lookup_context.prefixes << "admin/settings"
    allow(view).to receive(:current_user).and_return(instance_double(User, super_admin?: true))
  end

  def render_form(sendgrid:, smtp:)
    allow(ForemInstance).to receive(:sendgrid_enabled?).and_return(sendgrid)
    allow(Settings::SMTP).to receive_messages(smtp)

    render partial: "admin/settings/forms/smtp"
    form = Capybara.string(rendered).find("form[data-testid='emailServerSettings']")
    # Open the disclosure as a RackTest summary click would, preserving the fields' own visibility.
    form.find("details#smtp-section:not([open])").native["open"] = "open"
    form
  end

  def expect_custom_fields(form, address:)
    expect(form).to have_css("#smtp-section > summary", text: "Email Server Settings (SMTP)")
    expect(form).to have_css(".js-custom-smtp-section")
    expect(form).to have_no_css(".js-custom-smtp-section.hidden")
    expect(form.find_field("Address").value.to_s).to eq(address)
  end

  it "shows empty fields without an override when neither provider is configured", :aggregate_failures do
    form = render_form(sendgrid: false, smtp: { address: nil, user_name: nil, password: nil })

    expect(form).to have_no_text(:all, "Use my own email server")
    expect(form).to have_no_field("settings_smtp_own_email_server", type: "checkbox", visible: :all)
    expect_custom_fields(form, address: "")
  end

  it "shows saved fields without an override when only SMTP is configured", :aggregate_failures do
    form = render_form(sendgrid: false, smtp: credentials)

    expect(form).to have_no_text(:all, "Use my own email server")
    expect(form).to have_no_field("settings_smtp_own_email_server", type: "checkbox", visible: :all)
    expect_custom_fields(form, address: credentials[:address])
  end

  it "checks the override and shows saved fields when both providers are configured", :aggregate_failures do
    form = render_form(sendgrid: true, smtp: credentials)

    expect(form).to have_text(:all, "Use my own email server")
    expect(form).to have_field("Use my own email server", type: "checkbox", checked: true)
    expect_custom_fields(form, address: credentials[:address])
  end
end
