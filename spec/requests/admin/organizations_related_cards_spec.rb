require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/content_manager/organizations related cards" do
  let_it_be(:admin, refind: true) do
    RequestStore.clear!
    create(:user, :super_admin, :without_profile, profile_image: nil)
  end
  let_it_be(:organization, refind: true) { create(:organization) }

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

  it "rejects a bare hash but still accepts a deliberate clear", :aggregate_failures do
    organization.update!(related_tag_names: ["tracing"])
    patch update_related_cards_admin_organization_path(organization), params: { related_tag_names: "#" }
    expect(flash[:danger]).to be_present
    expect(organization.reload.related_tag_names).to eq(["tracing"])

    patch update_related_cards_admin_organization_path(organization), params: { related_tag_names: "" }
    expect(organization.reload.related_tag_names).to be_empty
  end

  it "rejects oversized tag fields without changing the saved list", :aggregate_failures do
    organization.update!(related_tag_names: ["tracing"])
    patch update_related_cards_admin_organization_path(organization), params: { related_tag_names: "ruby " * 6000 }
    expect(flash[:danger]).to be_present
    expect(organization.reload.related_tag_names).to eq(["tracing"])
  end

  it "hides and shows the organization's related cards without touching its tags", :aggregate_failures do
    organization.update!(related_tag_names: ["tracing"])

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }
    expect(organization.reload).to have_attributes(related_cards_hidden: true, related_tag_names: ["tracing"])

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "false" }
    expect(organization.reload.related_cards_hidden).to be(false)
  end

  it "is not available to non-admins" do
    sign_in(create(:user, :without_profile, profile_image: nil))

    expect do
      patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }
    end.to raise_error(Pundit::NotAuthorizedError)
  end

  it "reads JSON booleans as booleans", :aggregate_failures do
    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: true }, as: :json
    expect(organization.reload.related_cards_hidden).to be(true)

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: false }, as: :json
    expect(organization.reload.related_cards_hidden).to be(false)
  end

  it "leaves the settings alone when a value has an unexpected type", :aggregate_failures do
    organization.update!(related_cards_hidden: true, related_tag_names: ["tracing"])

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "yes" }
    patch update_related_cards_admin_organization_path(organization), params: { related_tag_names: 5 }, as: :json

    expect(organization.reload).to have_attributes(related_cards_hidden: true, related_tag_names: ["tracing"])
    expect(flash[:danger]).to be_present
  end

  it "records nothing when the input normalizes to the saved tags" do
    organization.update!(related_tag_names: %w[observability tracing])

    expect do
      patch update_related_cards_admin_organization_path(organization),
            params: { related_tag_names: "#Observability, tracing tracing" }
    end.not_to change(Note, :count)
  end

  it "hides an organization whose saved profile no longer passes validation", :aggregate_failures do
    long_url = "https://example.com/#{'a' * 200}"
    organization.update_column(:verification_url, long_url)
    allow(Organizations::BustCacheWorker).to receive(:perform_async)

    patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }

    expect(organization.reload).to have_attributes(related_cards_hidden: true, verification_url: long_url)
    expect(Note.where(noteable: organization).count).to eq(1)
    expect(Organizations::BustCacheWorker).to have_received(:perform_async).with(organization.id, organization.slug)
  end

  it "records one transition when two hides loaded the organization before either saved" do
    stale = [Organization.find(organization.id), Organization.find(organization.id)]
    allow(Organization).to receive(:find).and_call_original
    allow(Organization).to receive(:find).with(organization.id.to_s).and_return(*stale)

    2.times do
      patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }
    end

    expect(Note.where(noteable: organization).count).to eq(1)
  end

  context "with the moderator audit log on" do
    before { Audit::Subscribe.listen(:moderator) }
    after { Audit::Subscribe.forget(:moderator) }

    it "records the saved change once, in a note and an audit entry", :aggregate_failures do
      patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }

      expect(Note.where(noteable: organization).pluck(:content))
        .to eq(['Related cards changed: {"related_cards_hidden":true}'])
      expect(AuditLog.where(user: admin).pluck(:data)).to contain_exactly(
        include("target_organization_id" => organization.id, "related_cards_hidden" => true),
      )
    end

    it "undoes the change when the audit entry can't be written", :aggregate_failures do
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

      expect do
        patch update_related_cards_admin_organization_path(organization), params: { related_cards_hidden: "true" }
      end.to raise_error(ActiveRecord::RecordInvalid)
      expect(organization.reload.related_cards_hidden).to be(false)
      expect(Note.where(noteable: organization)).to be_empty
    end
  end
end
