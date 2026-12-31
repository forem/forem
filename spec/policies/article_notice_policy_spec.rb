require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ArticleNoticePolicy do
  let_it_be(:author) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let(:site_notice) { article.article_notices.build(body_markdown: "Site guidance.", placement: "body") }

  it "permits admins and super admins to manage site notices on published articles", :aggregate_failures do
    [admin, super_admin].each do |actor|
      policy = described_class.new(actor, site_notice)
      expect(policy.create?).to be(true)
      expect(policy.update?).to be(true)
      expect(policy.destroy?).to be(true)
    end
  end

  it "blocks single_resource_admin, authors, suspended admins, and anonymous users", :aggregate_failures do
    single_resource = create(:user, :without_profile, profile_image: nil)
    single_resource.add_role(:single_resource_admin, Article)
    suspended_admin = create(:user, :admin, :without_profile, profile_image: nil)
    suspended_admin.add_role(:suspended)

    [single_resource, author, suspended_admin, nil].each do |actor|
      policy = described_class.new(actor, site_notice)
      expect(policy.create?).to be(false)
      expect(policy.update?).to be(false)
      expect(policy.destroy?).to be(false)
    end
  end

  it "blocks creating or updating on drafts while allowing admins to destroy stale site notices",
     :aggregate_failures do
    draft = build(:unpublished_article, user: author)
    draft_notice = draft.article_notices.build(body_markdown: "Old notice.", placement: "body")
    policy = described_class.new(admin, draft_notice)

    expect(policy.index?).to be(false)
    expect(policy.show?).to be(false)
    expect(policy.create?).to be(false)
    expect(policy.update?).to be(false)
    expect(policy.destroy?).to be(true)
  end

  it "blocks managing organization-owned or user-owned notices through site-notice policy rules", :aggregate_failures do
    org_notice = article.article_notices.build(
      owner: build_stubbed(:organization), body_markdown: "Org notice.", placement: "body",
    )
    user_notice = article.article_notices.build(
      owner: author, body_markdown: "User notice.", placement: "body",
    )

    [org_notice, user_notice].each do |non_site_notice|
      policy = described_class.new(admin, non_site_notice)
      expect(policy.create?).to be(false)
      expect(policy.update?).to be(false)
      expect(policy.destroy?).to be(false)
    end
  end

  describe "organization notices" do
    let_it_be(:organization) { create(:organization) }
    let_it_be(:other_org) { create(:organization) }
    let_it_be(:org_admin, refind: true) do
      create(:user, :without_profile, profile_image: nil).tap do |u|
        create(:organization_membership, organization: organization, user: u, type_of_user: "admin")
      end
    end
    let_it_be(:org_article, refind: true) do
      create(:article, user: author, organization: organization, with_tags: false, with_main_image: false)
    end
    let(:org_notice) do
      org_article.article_notices.build(owner: organization, body_markdown: "Org guidance.", placement: "body")
    end

    it "lets an admin of the publishing organization manage its notice but not site notices", :aggregate_failures do
      policy = described_class.new(org_admin, org_notice)
      expect(policy.manage_as_organization?).to be(true)
      expect(policy.destroy_as_organization?).to be(true)
      expect(policy.create?).to be(false)
      expect(described_class.new(org_admin, site_notice).manage_as_organization?).to be(false)
    end

    it "blocks members, other organizations' admins, site admins, and suspended admins", :aggregate_failures do
      member = create(:user, :without_profile, profile_image: nil)
      create(:organization_membership, organization: organization, user: member, type_of_user: "member")
      outsider = create(:user, :without_profile, profile_image: nil)
      create(:organization_membership, organization: other_org, user: outsider, type_of_user: "admin")
      suspended = create(:user, :without_profile, profile_image: nil)
      create(:organization_membership, organization: organization, user: suspended, type_of_user: "admin")
      suspended.add_role(:suspended)

      [member, outsider, admin, suspended, nil].each do |actor|
        policy = described_class.new(actor, org_notice)
        expect(policy.manage_as_organization?).to be(false)
        expect(policy.destroy_as_organization?).to be(false)
      end
    end

    it "blocks a notice issued for an organization that does not publish the article", :aggregate_failures do
      create(:organization_membership, organization: other_org, user: org_admin, type_of_user: "admin")
      foreign = org_article.article_notices.build(owner: other_org, body_markdown: "Hello.", placement: "body")

      expect(described_class.new(org_admin, foreign).manage_as_organization?).to be(false)
      expect(described_class.new(org_admin, foreign).destroy_as_organization?).to be(false)
    end

    it "allows removal but not edits once the article is unpublished", :aggregate_failures do
      org_notice.save!
      org_article.update_columns(published: false)
      policy = described_class.new(org_admin, org_notice.reload)

      expect(policy.manage_as_organization?).to be(false)
      expect(policy.destroy_as_organization?).to be(true)
    end
  end
end
