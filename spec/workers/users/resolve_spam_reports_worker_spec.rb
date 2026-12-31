require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::ResolveSpamReportsWorker, type: :worker do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "#perform" do
    let(:worker) { subject }

    it "calls spam reports resolver when the user is marked spam or suspended" do
      user.add_role(:suspended)
      allow(Users::ResolveSpamReports).to receive(:call).with(user)

      worker.perform(user.id)
      expect(Users::ResolveSpamReports).to have_received(:call).with(user)
    end

    it "skips resolution when the user has been reinstated before the job runs" do
      user.add_role(:suspended)
      user.remove_role(:suspended)
      report = create(:feedback_message, category: "spam", status: "Open", offender: user, reported_url: user.path)

      worker.perform(user.id)

      expect(report.reload.status).to eq("Open")
    end

    it "doesn't fail with invalid url" do
      worker.perform(-1)
    end
  end
end
