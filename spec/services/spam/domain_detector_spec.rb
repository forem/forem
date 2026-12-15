require "rails_helper"

RSpec.describe Spam::DomainDetector, type: :service do
  include ActiveJob::TestHelper
  let(:user) { create(:user, email: "test@example.com") }
  let(:detector) { described_class.new(user) }

  describe "#check_and_block_domain!" do
    context "when domain should be skipped" do
      let(:user) { create(:user, email: "test@gmail.com") }

      it "returns false and does not block domain" do
        expect(detector.check_and_block_domain!).to be false
        expect(BlockedEmailDomain.where(domain: "gmail.com")).to be_empty
      end
    end

    context "when domain is already blocked" do
      before { BlockedEmailDomain.create!(domain: "example.com") }

      it "returns false without enqueuing another block job" do
        expect { detector.check_and_block_domain! }.not_to change(Spam::BlockDomainAndSuspendUsersWorker.jobs, :size)
      end
    end

    context "when spam pattern is detected" do
      let!(:spam_user1) { create(:user, email: "user1@example.com") }
      let!(:spam_user2) { create(:user, email: "user2@example.com") }
      let!(:spam_user3) { create(:user, email: "user3@example.com") }

      before do
        # Make the spam users have spam/suspended roles and register them recently
        [spam_user1, spam_user2, spam_user3].each do |spam_user|
          spam_user.add_role(:spam)
          spam_user.update!(registered_at: 1.week.ago, created_at: 1.week.ago)
        end
        
        # Make sure the current user is also registered recently
        user.update!(registered_at: 1.week.ago, created_at: 1.week.ago)
      end

      it "enqueues background job to block domain and suspend users" do
        expect { detector.check_and_block_domain! }.to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
        
        # Check that the job was enqueued with correct arguments
        last_job = Spam::BlockDomainAndSuspendUsersWorker.jobs.last
        expect(last_job["args"]).to eq(["example.com"])
      end

      it "enqueues job with correct domain" do
        expect { detector.check_and_block_domain! }.to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
        
        # Check that the job was enqueued with correct arguments
        last_job = Spam::BlockDomainAndSuspendUsersWorker.jobs.last
        expect(last_job["args"]).to eq(["example.com"])
      end

      it "does not count delegated UserModeration marks toward domain-wide suspension of bystanders",
         :aggregate_failures do
        bystander = create(:user, :trusted, email: "trusted@example.com")
        bystander.update!(registered_at: 1.week.ago, created_at: 1.week.ago)
        Note.create!(
          noteable: spam_user3,
          author: create(:user),
          reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON,
          content: "Delegated mark",
        )

        expect { detector.check_and_block_domain! }.not_to change(Spam::BlockDomainAndSuspendUsersWorker.jobs, :size)
        expect(bystander.reload.suspended?).to be(false)

        Note.create!(
          noteable: spam_user3,
          author: create(:user, :admin),
          reason: "Spam",
          content: "Confirmed by admin",
        )
        expect { detector.check_and_block_domain! }
          .to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
      end

      it "preserves delegated exclusion even after the delegated actor and authored notes are deleted",
         :aggregate_failures do
        delegated_actor = create(:user)
        delegated_actor.add_role(:single_resource_admin, UserModeration)
        Audit::Subscribe.listen(:admin_api)

        spam_user3.remove_role(:spam)
        Users::MarkAsSpam.call(actor: delegated_actor, target_user: spam_user3, audit_channel: :admin_api)
        delegated_actor.authored_notes.delete_all
        delegated_actor.destroy!

        expect(Note.where(noteable: spam_user3, reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON)).to be_empty
        expect { detector.check_and_block_domain! }.not_to change(Spam::BlockDomainAndSuspendUsersWorker.jobs, :size)

        Note.create!(
          noteable: spam_user3,
          author: create(:user, :admin),
          reason: "Spam",
          content: "Independent admin confirmation",
        )
        expect { detector.check_and_block_domain! }
          .to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
      ensure
        Audit::Subscribe.forget(:admin_api)
      end

      it "still counts an account with an active suspension even if it later receives a delegated spam mark",
         :aggregate_failures do
        spam_user3.remove_role(:spam)
        spam_user3.add_role(:suspended)
        Note.create!(
          noteable: spam_user3,
          author: create(:user),
          reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON,
          content: "Later delegated spam mark",
          created_at: 1.minute.from_now,
        )
        spam_user3.add_role(:spam)

        expect { detector.check_and_block_domain! }
          .to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
      end

      it "batches confirmation lookups in constant queries and only confirms newer automatic blocks",
         :aggregate_failures do
        extra_delegated = Array.new(4) do |idx|
          acct = create(:user, email: "delegated#{idx}@example.com")
          acct.add_role(:spam)
          acct.update!(registered_at: 1.week.ago, created_at: 1.week.ago)
          Note.create!(
            noteable: acct,
            author: create(:user),
            reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON,
            content: "Delegated mark #{idx}",
            created_at: 10.minutes.ago,
          )
          acct
        end
        # Keep two independently confirmed spam users (spam_user1, spam_user2); remove the third.
        spam_user3.remove_role(:spam)

        # Older automatic block (before delegated mark) should not confirm, leaving only 2 confirmed users.
        AuditLog.create!(
          category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY,
          slug: "automatic_spam",
          data: { action: "automatic_spam", target_user_id: extra_delegated[0].id },
          created_at: 1.hour.ago,
        )

        audit_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          audit_queries << payload[:sql] if payload[:sql].include?('"audit_logs"')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          expect(detector.check_and_block_domain!).to be(false)
        end
        expect(audit_queries.size).to eq(2)
        expect(Spam::BlockDomainAndSuspendUsersWorker.jobs).to be_empty

        # Newer automatic block (after delegated mark) confirms a 3rd user and triggers the domain block.
        AuditLog.create!(
          category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY,
          slug: "automatic_spam",
          data: { action: "automatic_spam", target_user_id: extra_delegated[1].id },
          created_at: 1.minute.ago,
        )

        expect { detector.check_and_block_domain! }
          .to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
      end
    end

    context "when there are legitimate users with the same email" do
      let!(:spam_user1) { create(:user, email: "user1@example.com") }
      let!(:spam_user2) { create(:user, email: "user2@example.com") }
      let!(:spam_user3) { create(:user, email: "user3@example.com") }
      let!(:legitimate_user) { create(:user, email: "legitimate@example.com") }

      before do
        # Make the spam users have spam/suspended roles
        [spam_user1, spam_user2, spam_user3].each do |spam_user|
          spam_user.add_role(:spam)
          spam_user.update!(registered_at: 1.week.ago, created_at: 1.week.ago)
        end
        
        # Make the legitimate user older
        legitimate_user.update!(registered_at: 1.month.ago, created_at: 1.month.ago)
      end

      it "does not block the domain when legitimate users exist" do
        expect(detector.check_and_block_domain!).to be false
        expect(BlockedEmailDomain.where(domain: "example.com")).to be_empty
      end
    end

    context "when there are not enough spam users" do
      let!(:spam_user1) { create(:user, email: "user1@example.com") }
      let!(:spam_user2) { create(:user, email: "user2@example.com") }

      before do
        [spam_user1, spam_user2].each do |spam_user|
          spam_user.add_role(:spam)
          spam_user.update!(registered_at: 1.week.ago, created_at: 1.week.ago)
        end
      end

      it "does not block the domain when there are only 2 spam users" do
        expect(detector.check_and_block_domain!).to be false
        expect(BlockedEmailDomain.where(domain: "example.com")).to be_empty
      end

      it "skips the full-table older-users scan" do
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          detector.check_and_block_domain!
        end

        expect(queries.grep(/registered_at </)).to be_empty
      end
    end

    context "when spam users are older than 2 weeks" do
      let!(:spam_user1) { create(:user, email: "user1@example.com") }
      let!(:spam_user2) { create(:user, email: "user2@example.com") }
      let!(:spam_user3) { create(:user, email: "user3@example.com") }

      before do
        [spam_user1, spam_user2, spam_user3].each do |spam_user|
          spam_user.add_role(:spam)
          spam_user.update!(registered_at: 1.month.ago, created_at: 1.month.ago)
        end
      end

      it "does not block the domain when spam users are too old" do
        expect(detector.check_and_block_domain!).to be false
        expect(BlockedEmailDomain.where(domain: "example.com")).to be_empty
      end
    end
  end

  describe "#should_skip_domain?" do
    it "skips popular shared domains" do
      popular_domains = %w[gmail.com yahoo.com hotmail.com outlook.com]
      
      popular_domains.each do |domain|
        user = create(:user, email: "test@#{domain}")
        detector = described_class.new(user)
        expect(detector.send(:should_skip_domain?)).to be true
      end
    end

    it "does not skip custom domains" do
      user = create(:user, email: "test@customdomain.com")
      detector = described_class.new(user)
      expect(detector.send(:should_skip_domain?)).to be false
    end
  end

  describe "#extract_domain" do
    it "extracts domain from email" do
      user = create(:user, email: "test@example.com")
      detector = described_class.new(user)
      expect(detector.send(:extract_domain, "test@example.com")).to eq("example.com")
    end

    it "handles uppercase emails" do
      user = create(:user, email: "TEST@EXAMPLE.COM")
      detector = described_class.new(user)
      expect(detector.send(:extract_domain, "TEST@EXAMPLE.COM")).to eq("example.com")
    end

    it "returns nil for blank emails" do
      user = create(:user, email: nil)
      detector = described_class.new(user)
      expect(detector.send(:extract_domain, "")).to be_nil
      expect(detector.send(:extract_domain, nil)).to be_nil
    end
  end
end
