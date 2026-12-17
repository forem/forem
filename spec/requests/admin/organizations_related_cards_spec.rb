require "rails_helper"

RSpec.describe "/admin/content_manager/organizations related cards" do
  let(:admin) { create(:user, :super_admin) }
  let(:organization) { create(:organization) }

  before { sign_in(admin) }

  it "shows the related card settings" do
    organization.update!(related_tag_names: %w[observability tracing])
    get admin_organization_path(organization)

    expect(response.body).to include("observability, tracing", "Hide related cards")
  end

  it "saves related tags written with hashes, commas and capitals", :aggregate_failures do
    expect do
      patch update_related_cards_admin_organization_path(organization),
            params: { related_tag_names: "#Observability, tracing  tracing" }
    end.to change(Note, :count).by(1)

    expect(organization.reload.related_tag_names).to eq(%w[observability tracing])
    expect(organization.related_cards_hidden).to be(false)
    expect(response).to redirect_to(admin_organization_path(organization))
  end

  it "refuses tags that aren't tag names", :aggregate_failures do
    patch update_related_cards_admin_organization_path(organization), params: { related_tag_names: "c++" }

    expect(organization.reload.related_tag_names).to be_empty
    expect(flash[:danger]).to be_present
  end

  it "hides and shows the organization's related cards without touching its tags", :aggregate_failures do
    organization.update!(related_tag_names: ["tracing"])

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }
    expect(organization.reload).to have_attributes(related_cards_hidden: true, related_tag_names: ["tracing"])

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "false" }
    expect(organization.reload.related_cards_hidden).to be(false)
  end

  it "is not available to non-admins" do
    sign_in(create(:user))

    expect do
      patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }
    end.to raise_error(Pundit::NotAuthorizedError)
  end
end
