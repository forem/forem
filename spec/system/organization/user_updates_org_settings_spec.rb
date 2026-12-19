require "rails_helper"

RSpec.describe "Organization settings" do
  def fill_in_org_form
    fill_in "organization[name]", with: "Organization Name"
    fill_in "organization[slug]", with: "Organization"
    attach_file(
      "organization_profile_image",
      Rails.root.join("app/assets/images/android-icon-36x36.png"),
    )
    fill_in "organization[url]", with: "http://company.com"
    fill_in "organization[summary]", with: "Summary"
    fill_in "organization[proof]", with: "Proof"
  end

  let(:user) { create(:user) }
  let(:organization) { create(:organization) }

  before do
    sign_in user
  end

  def join_org(user, organization, type_of_user)
    create(
      :organization_membership,
      user: user,
      organization: organization,
      type_of_user: type_of_user,
    )
  end

  it "user creates an organization" do
    visit "/settings/organization"
    fill_in_org_form
    find_button("Create Organization").click

    expect(page).to have_text("Your organization was successfully created and you are an admin.")
  end

  it "promotes a member, revokes their admin status, and removes them from the organization", :aggregate_failures do
    join_org(user, organization, :admin)
    member = create(:user, username: "newuser")
    membership = join_org(member, organization, :member)

    visit "/#{organization.slug}/settings"
    expect(page).to have_button("Remove from org")

    find_button("Make admin").click
    expect(page).to have_text("#{member.name} is now an admin.")
    expect(membership.reload.type_of_user).to eq("admin")

    find_button("Revoke admin status").click
    expect(page).to have_text("#{member.name} is no longer an admin.")
    expect(membership.reload.type_of_user).to eq("member")

    find_button("Remove from org").click
    expect(page).to have_text("#{member.name} is no longer part of your organization.")
    expect(OrganizationMembership.exists?(user: member, organization: organization)).to be(false)
  end

  it "uses the update page when an update error occurs" do
    join_org(user, organization, :admin)

    visit "/#{organization.slug}/settings"
    fill_in "organization[name]", with: ""
    find_button("Save page").click
    expect(page).to have_text("Organization details")
  end
end
