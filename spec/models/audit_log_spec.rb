require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AuditLog do
  let(:audit_log) { build(:audit_log) }

  describe "validations" do
    describe "builtin validations" do
      subject { audit_log }

      it { is_expected.to belong_to(:user).optional }

      it { is_expected.to validate_presence_of(:data) }
    end
  end

  describe ".on_user" do
    before_all { RequestStore.clear! }

    let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:admin) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }

    it "finds logs where user is the explicit target (integer)" do
      log = create(:audit_log, user: admin, data: { "action" => "user_status", "target_user_id" => user.id })
      expect(described_class.on_user(user)).to include(log)
    end

    it "finds logs where user is the explicit target (string)" do
      log = create(:audit_log, user: admin, data: { "action" => "mark_as_spam", "target_user_id" => user.id.to_s })
      expect(described_class.on_user(user)).to include(log)
    end

    it "finds logs where user is the reactable target (string reactable_id)" do
      log = create(:audit_log, user: admin,
                               data: { "action" => "create", "controller" => "reactions",
                                       "reactable_type" => "User", "reactable_id" => user.id.to_s })
      expect(described_class.on_user(user)).to include(log)
    end

    it "finds logs where user is the reactable target (integer reactable_id)" do
      log = create(:audit_log, user: admin,
                               data: { "action" => "create", "controller" => "reactions",
                                       "reactable_type" => "User", "reactable_id" => user.id })
      expect(described_class.on_user(user)).to include(log)
    end

    it "does not match reactable_type User with a different reactable_id" do
      log = create(:audit_log, user: admin,
                               data: { "action" => "create", "controller" => "reactions",
                                       "reactable_type" => "User", "reactable_id" => other_user.id.to_s })
      expect(described_class.on_user(user)).not_to include(log)
    end

    it "does not match reactable_id without reactable_type User" do
      log = create(:audit_log, user: admin,
                               data: { "action" => "create", "controller" => "reactions",
                                       "reactable_type" => "Article", "reactable_id" => user.id.to_s })
      expect(described_class.on_user(user)).not_to include(log)
    end

    it "finds admin/users moderator actions on the user, such as banish" do
      log = create(:audit_log, user: admin, category: described_class::MODERATOR_AUDIT_LOG_CATEGORY,
                               data: { "action" => "banish", "controller" => "admin/users", "id" => user.id.to_s })
      expect(described_class.on_user(user)).to include(log)
    end

    it "does not match an id from another controller" do
      log = create(:audit_log, user: admin,
                               data: { "action" => "update", "controller" => "admin/articles", "id" => user.id.to_s })
      expect(described_class.on_user(user)).not_to include(log)
    end

    it "does not include unrelated logs" do
      log = create(:audit_log, user: other_user,
                               data: { "action" => "test", "target_user_id" => other_user.id })
      expect(described_class.on_user(user)).not_to include(log)
    end
  end
end
