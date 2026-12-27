require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ResponseTemplatePolicy, type: :policy do
  subject(:response_template_policy) { described_class.new(user, response_template) }

  let_it_be(:regular_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:tag_moderator_user) { create(:user, :tag_moderator, :without_profile, profile_image: nil) }
  let_it_be(:admin_user) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:super_moderator_user) { create(:user, :super_moderator, :without_profile, profile_image: nil) }
  let_it_be(:trusted_user) { create(:user, :trusted, :without_profile, profile_image: nil) }

  def valid_attributes
    ResponseTemplatePolicy::PERMITTED_ATTRIBUTES
  end

  context "when user is not signed in" do
    let(:user) { nil }
    let(:response_template) { build_stubbed(:response_template, type_of: "personal_comment", user: nil) }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user is not the author" do
    let(:user) { regular_user }
    let(:second_user) { build_stubbed(:user, :without_profile, profile_image: nil) }
    let(:response_template) { build_stubbed(:response_template, type_of: "personal_comment", user: second_user) }

    it "permits create and mass assignment while forbidding modification and moderator/admin actions",
       :aggregate_failures do
      expect(response_template_policy).to permit_actions(%i[create])
      expect(response_template_policy).to forbid_actions(
        %i[update destroy admin_index moderator_index moderator_create],
      )
      expect(response_template_policy).to permit_mass_assignment_of(valid_attributes).for_action(:create)
      expect(response_template_policy).to permit_mass_assignment_of(valid_attributes).for_action(:update)
    end
  end

  context "when user is the author" do
    let(:user) { regular_user }
    let(:response_template) { build_stubbed(:response_template, type_of: "personal_comment", user: user) }

    it "permits create, update, destroy, and mass assignment while forbidding moderator/admin actions",
       :aggregate_failures do
      expect(response_template_policy).to permit_actions(%i[create update destroy])
      expect(response_template_policy).to forbid_actions(%i[admin_index moderator_index moderator_create])
      expect(response_template_policy).to permit_mass_assignment_of(valid_attributes).for_action(:create)
      expect(response_template_policy).to permit_mass_assignment_of(valid_attributes).for_action(:update)
    end
  end

  context "when user is a tag moderator" do
    let(:user) { tag_moderator_user }
    let(:response_template) { build_stubbed(:response_template, type_of: "mod_comment", user: nil) }

    it "permits moderator actions while forbidding admin_index, update, and destroy", :aggregate_failures do
      expect(response_template_policy).to permit_actions(%i[moderator_index create moderator_create])
      expect(response_template_policy).to forbid_actions(%i[admin_index update destroy])
    end
  end

  context "when user is an admin" do
    let(:user) { admin_user }
    let(:response_template) { build_stubbed(:response_template, type_of: "mod_comment", user: nil) }

    it { is_expected.to permit_actions(%i[moderator_index create moderator_create admin_index update destroy]) }
  end

  context "when user is an super_moderator" do
    let(:user) { super_moderator_user }
    let(:response_template) { build_stubbed(:response_template, type_of: "mod_comment", user: nil) }

    it { is_expected.to permit_actions(%i[moderator_index create moderator_create update destroy]) }
  end

  context "when user is trusted" do
    let(:user) { trusted_user }
    let(:response_template) { build_stubbed(:response_template, type_of: "mod_comment", user: nil) }

    it "permits moderator_index and moderator_create while forbidding admin_create, update, and destroy",
       :aggregate_failures do
      expect(response_template_policy).to permit_actions(%i[moderator_index moderator_create])
      expect(response_template_policy).to forbid_actions(%i[admin_create update destroy])
    end
  end

  describe ResponseTemplatePolicy::Scope do
    subject(:resolved_scope) { described_class.new(user, ResponseTemplate.all).resolve }

    let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:other_personal_template) { create(:response_template, user: other_user, type_of: "personal_comment") }
    let_it_be(:mod_template) { create(:response_template, user: nil, type_of: "mod_comment") }
    let_it_be(:tag_adjustment_template) { create(:response_template, user: nil, type_of: "tag_adjustment") }
    let_it_be(:email_reply_template) do
      create(:response_template, user: nil, type_of: "email_reply", content_type: "html")
    end
    let_it_be(:abuse_report_template) do
      create(:response_template, user: nil, type_of: "abuse_report_email_reply", content_type: "html")
    end
    let!(:personal_template) { create(:response_template, user: user, type_of: "personal_comment") }

    context "when user is a regular user" do
      let(:user) { regular_user }

      it "returns only the user's personal templates" do
        expect(resolved_scope).to contain_exactly(personal_template)
      end
    end

    context "when user is trusted" do
      let(:user) { trusted_user }

      it "returns personal and moderator templates without admin email templates" do
        expect(resolved_scope).to contain_exactly(personal_template, mod_template, tag_adjustment_template)
        expect(resolved_scope).not_to include(other_personal_template, email_reply_template, abuse_report_template)
      end
    end

    context "when user is a tag moderator" do
      let(:user) { tag_moderator_user }

      it "returns personal and moderator templates without admin email templates" do
        expect(resolved_scope).to contain_exactly(personal_template, mod_template, tag_adjustment_template)
        expect(resolved_scope).not_to include(other_personal_template, email_reply_template, abuse_report_template)
      end
    end

    context "when user is a super moderator" do
      let(:user) { super_moderator_user }

      it "returns personal and moderator templates without admin email templates" do
        expect(resolved_scope).to contain_exactly(personal_template, mod_template, tag_adjustment_template)
        expect(resolved_scope).not_to include(other_personal_template, email_reply_template, abuse_report_template)
      end
    end

    context "when user is an admin" do
      let(:user) { admin_user }

      it "returns personal, moderator, and admin email templates" do
        expect(resolved_scope).to contain_exactly(
          personal_template,
          mod_template,
          tag_adjustment_template,
          email_reply_template,
          abuse_report_template,
        )
        expect(resolved_scope).not_to include(other_personal_template)
      end
    end
  end
end
