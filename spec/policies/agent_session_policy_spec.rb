require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AgentSessionPolicy do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:curated_data) do
    {
      "messages" => [
        { "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Hello" }] },
      ],
      "metadata" => { "tool_name" => "claude_code", "total_messages" => 1 }
    }
  end
  let_it_be(:agent_session) do
    AgentSession.create!(user: user, title: "Test", tool_name: "claude_code", curated_data: curated_data)
  end

  describe "#show?" do
    context "when session is published" do
      let_it_be(:agent_session) do
        AgentSession.create!(user: user, title: "Test", tool_name: "claude_code", curated_data: curated_data,
                             published: true)
      end

      it "allows nil user (public)" do
        policy = described_class.new(nil, agent_session)
        expect(policy.show?).to be true
      end

      it "allows random user" do
        policy = described_class.new(other_user, agent_session)
        expect(policy.show?).to be true
      end

      it "allows owner" do
        policy = described_class.new(user, agent_session)
        expect(policy.show?).to be true
      end

      it "allows admin" do
        policy = described_class.new(admin, agent_session)
        expect(policy.show?).to be true
      end
    end

    context "when session is unpublished" do
      it "raises UserRequiredError for nil user" do
        policy = described_class.new(nil, agent_session)
        expect { policy.show? }.to raise_error(ApplicationPolicy::UserRequiredError)
      end

      it "denies random user" do
        policy = described_class.new(other_user, agent_session)
        expect(policy.show?).to be false
      end

      it "allows owner" do
        policy = described_class.new(user, agent_session)
        expect(policy.show?).to be true
      end

      it "allows admin" do
        policy = described_class.new(admin, agent_session)
        expect(policy.show?).to be true
      end
    end
  end

  describe "#edit?" do
    it "raises UserRequiredError for nil user" do
      policy = described_class.new(nil, agent_session)
      expect { policy.edit? }.to raise_error(ApplicationPolicy::UserRequiredError)
    end

    it "denies random user" do
      policy = described_class.new(other_user, agent_session)
      expect(policy.edit?).to be false
    end

    it "allows owner" do
      policy = described_class.new(user, agent_session)
      expect(policy.edit?).to be true
    end
  end

  describe "#update?" do
    it "raises UserRequiredError for nil user" do
      policy = described_class.new(nil, agent_session)
      expect { policy.update? }.to raise_error(ApplicationPolicy::UserRequiredError)
    end

    it "allows owner" do
      policy = described_class.new(user, agent_session)
      expect(policy.update?).to be true
    end
  end

  describe "#destroy?" do
    it "raises UserRequiredError for nil user" do
      policy = described_class.new(nil, agent_session)
      expect { policy.destroy? }.to raise_error(ApplicationPolicy::UserRequiredError)
    end

    it "allows owner" do
      policy = described_class.new(user, agent_session)
      expect(policy.destroy?).to be true
    end

    it "allows admin" do
      policy = described_class.new(admin, agent_session)
      expect(policy.destroy?).to be true
    end
  end
end
