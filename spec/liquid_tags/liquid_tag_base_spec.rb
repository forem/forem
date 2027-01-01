require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe LiquidTagBase, type: :liquid_tag do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }

  let(:article) { build_stubbed(:article, user: user, with_tags: false, with_main_image: false) }

  # #new and #initialize are both private methods in Liquid::Tag, which is what
  # LiquidTagBase inherits from, so we treat this class as a liquid tag itself.
  before { Liquid::Template.register_tag("liquid_tag_base", described_class) }

  context "when context includes a policy" do
    let(:policy_klass) do
      Class.new(ApplicationPolicy) do
        def initialize?
          false
        end
      end
    end

    it "is used by Pundit for authorization" do
      expect do
        liquid_tag_options = { source: article, user: article.user, policy: policy_klass }
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  context "when VALID_CONTEXTS are defined" do
    before { stub_const("#{described_class}::VALID_CONTEXTS", %w[Article]) }

    it "raises an error for invalid contexts" do
      source = build_stubbed(:comment, user: user, commentable: article)
      expect do
        liquid_tag_options = { source: source, user: source.user }
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.to raise_error(LiquidTags::Errors::InvalidParseContext)
    end

    it "doesn't raise an error for valid contexts" do
      expect do
        liquid_tag_options = { source: article, user: article.user }
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.not_to raise_error
    end
  end

  context "when VALID_CONTEXTS aren't defined" do
    it "does not validate contexts" do
      liquid_tag_options = { source: article, user: article.user }
      expect do
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.not_to raise_error
    end
  end

  context "when .user_authorization_method_name is not nil" do
    it "raises an error for invalid roles" do
      liquid_tag_options = { source: article, user: article.user }
      allow(described_class).to receive(:user_authorization_method_name).and_return(:admin?)
      expect do
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.to raise_error(Pundit::NotAuthorizedError)
    end

    it "doesn't raise an error for valid roles" do
      source = build_stubbed(:article, user: admin, with_tags: false, with_main_image: false)
      liquid_tag_options = { source: source, user: source.user }
      allow(described_class).to receive(:user_authorization_method_name).and_return(:admin?)
      expect do
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.not_to raise_error
    end
  end

  context "when .user_authorization_method_name is nil" do
    it "doesn't validate roles" do
      liquid_tag_options = { source: article, user: article.user }
      allow(described_class).to receive(:user_authorization_method_name).and_return(nil)
      expect do
        Liquid::Template.parse("{% liquid_tag_base %}", liquid_tag_options)
      end.not_to raise_error
    end
  end
end
