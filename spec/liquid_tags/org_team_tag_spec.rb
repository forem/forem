require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe OrgTeamTag, type: :liquid_tag do
  before_all { RequestStore.clear! }

  let_it_be(:organization) { create(:organization) }
  let_it_be(:members, refind: true) { create_list(:user, 5, :without_profile, profile_image: nil) }
  let(:liquid_tag_options) { { source: organization, user: nil } }

  def parse_tag(input, options = liquid_tag_options)
    Liquid::Template.parse("{% org_team #{input} %}", options)
  end

  def rendered_user_pics(rendered)
    rendered.scan("org-sidebar-widget-user-pic").size
  end

  before do
    Liquid::Template.register_tag("org_team", described_class)
  end

  context "when given a valid organization slug" do
    it "renders team members" do
      member = members.first
      create(:organization_membership, organization: organization, user: member, type_of_user: "member")
      liquid = parse_tag(organization.slug)
      rendered = liquid.render
      expect(rendered).to include(member.username)
    end

    it "renders without error when no members exist" do
      liquid = parse_tag(organization.slug)
      rendered = liquid.render
      expect(rendered).to include("ltag-org-team")
    end
  end

  context "when given an invalid slug" do
    it "raises an error" do
      expect do
        parse_tag("nonexistent-org-slug")
      end.to raise_error(StandardError, /Invalid organization slug/)
    end
  end

  context "when used outside Organization context" do
    it "raises an InvalidParseContext error" do
      expect do
        parse_tag(organization.slug, { source: Article.new, user: nil })
      end.to raise_error(LiquidTags::Errors::InvalidParseContext)
    end
  end

  describe "limit option" do
    it "limits the number of members returned" do
      members.each do |user|
        create(:organization_membership, organization: organization, user: user, type_of_user: "member")
      end
      liquid = parse_tag("#{organization.slug} limit=3")
      rendered = liquid.render
      expect(rendered_user_pics(rendered)).to eq(3)
    end

    it "defaults to 50 members" do
      members.first(2).each do |user|
        create(:organization_membership, organization: organization, user: user, type_of_user: "member")
      end
      liquid = parse_tag(organization.slug)
      rendered = liquid.render
      expect(rendered_user_pics(rendered)).to eq(2)
    end

    it "raises an error for limit above 50" do
      expect do
        parse_tag("#{organization.slug} limit=51")
      end.to raise_error(StandardError, /Limit must be between 1 and 50/)
    end

    it "raises an error for limit of 0" do
      expect do
        parse_tag("#{organization.slug} limit=0")
      end.to raise_error(StandardError, /Limit must be between 1 and 50/)
    end

    it "raises an error for non-integer limit" do
      expect do
        parse_tag("#{organization.slug} limit=abc")
      end.to raise_error(StandardError, /Limit must be between 1 and 50/)
    end
  end

  describe "role option" do
    let(:admin_user) { members[0] }
    let(:member_user) { members[1] }
    let(:guest_user) { members[2] }

    before do
      create(:organization_membership, organization: organization, user: admin_user, type_of_user: "admin")
      create(:organization_membership, organization: organization, user: member_user, type_of_user: "member")
      create(:organization_membership, organization: organization, user: guest_user, type_of_user: "guest")
    end

    it "does not expose membership roles through filtering" do
      %w[admins members all].each do |role|
        rendered = parse_tag("#{organization.slug} role=#{role}").render

        expect(rendered).to include(admin_user.username)
        expect(rendered).to include(member_user.username)
        expect(rendered).to include(guest_user.username)
      end
    end

    it "defaults to all active users" do
      liquid = parse_tag(organization.slug)
      rendered = liquid.render
      expect(rendered).to include(admin_user.username)
      expect(rendered).to include(member_user.username)
      expect(rendered).to include(guest_user.username)
    end

    it "raises an error for invalid role value" do
      expect do
        parse_tag("#{organization.slug} role=invalid")
      end.to raise_error(StandardError, /Role must be one of/)
    end
  end

  describe "combined options" do
    it "applies limit without filtering by role even when a non-admin sorts first" do
      member = members[0].tap { |u| u.update_columns(badge_achievements_count: 10) }
      create(:organization_membership, organization: organization, user: member, type_of_user: "member")
      admin = members[1].tap { |u| u.update_columns(badge_achievements_count: 1) }
      create(:organization_membership, organization: organization, user: admin, type_of_user: "admin")

      liquid = parse_tag("#{organization.slug} role=admins limit=1")
      rendered = liquid.render
      expect(rendered_user_pics(rendered)).to eq(1)
      expect(rendered).to include(member.username)
      expect(rendered).not_to include(admin.username)
    end
  end

  describe "invalid options" do
    it "raises an error for unknown option key" do
      expect do
        parse_tag("#{organization.slug} foo=bar")
      end.to raise_error(StandardError, /Invalid option 'foo'/)
    end

    it "raises an error for malformed option" do
      expect do
        parse_tag("#{organization.slug} notanoption")
      end.to raise_error(StandardError, /Invalid option/)
    end
  end
end
