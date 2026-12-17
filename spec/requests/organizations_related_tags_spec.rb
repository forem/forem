require "rails_helper"

RSpec.describe "Organization related tags in settings" do
  let(:user) { create(:user, :org_admin) }
  let(:organization) { user.organizations.first }

  before { sign_in user }

  def make_pro
    FeatureFlag.add(:org_readme)
    FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
  end

  def save_tags(names)
    patch "/#{organization.slug}/settings", params: { organization: { related_tag_names: names } }
  end

  it "lets a Pro organization's admins pick related tags", :aggregate_failures do
    make_pro
    get "/#{organization.slug}/settings"
    expect(response.body).to include("organization_related_tag_names")

    save_tags("#Observability, tracing")
    expect(organization.reload.related_tag_names).to eq(%w[observability tracing])

    save_tags(nil)
    expect(organization.reload.related_tag_names).to be_empty
  end

  it "limits a Pro organization's admins to #{Organization::PRO_RELATED_TAG_NAMES_MAX} tags" do
    make_pro
    save_tags("one, two, three, four")

    expect(organization.reload.related_tag_names).to be_empty
    expect(response.body).to include("can have at most 3 tags")
  end

  it "keeps a longer list a site admin set while the organization edits other fields" do
    make_pro
    organization.update!(related_tag_names: %w[one two three four five])
    patch "/#{organization.slug}/settings", params: { organization: { text_color_hex: "#111111" } }

    expect(organization.reload).to have_attributes(text_color_hex: "#111111",
                                                   related_tag_names: %w[one two three four five])
  end

  it "ignores related tags from organizations that aren't Pro", :aggregate_failures do
    get "/#{organization.slug}/settings"
    expect(response.body).not_to include("organization_related_tag_names")

    save_tags("observability")
    expect(organization.reload.related_tag_names).to be_empty
  end
end
