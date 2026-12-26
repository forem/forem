require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Spam::DomainDetector, type: :service do
  include ActiveJob::TestHelper

  def create_user(*traits, registered_at: 1.week.ago, **attrs)
    create(:user, :without_profile, *traits,
           profile_image: nil, registered_at: registered_at, created_at: registered_at, **attrs)
  end

  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create_user(email: "test@example.com")
  end
  let_it_be(:note_author, refind: true) { create_user(email: "mod@example.org") }
  let_it_be(:admin_author, refind: true) { create_user(:admin, email: "admin@example.org") }
  let(:detector) { described_class.new(user) }

  describe "#check_and_block_domain!" do
    let_it_be(:spam_user1, refind: true) { create_user(:spam, email: "user1@example.com") }
    let_it_be(:spam_user2, refind: true) { create_user(:spam, email: "user2@example.com") }
    let_it_be(:spam_user3, refind: true) { create_user(:spam, email: "user3@example.com") }

    context "when domain should be skipped" do
      let(:user) { build_stubbed(:user, email: "test@#{described_class::POPULAR_SHARED_DOMAINS.first}") }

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
      it "enqueues background job to block domain and suspend users with the detected domain", :aggregate_failures do
        expect { detector.check_and_block_domain! }.to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)

        last_job = Spam::BlockDomainAndSuspendUsersWorker.jobs.last
        expect(last_job["args"]).to eq(["example.com"])
      end

      it "does not count delegated UserModeration marks toward domain-wide suspension of bystanders",
         :aggregate_failures do
        bystander = create_user(:trusted, email: "trusted@example.com")
        Note.create!(
          noteable: spam_user3,
          author: note_author,
          reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON,
          content: "Delegated mark",
        )

        expect { detector.check_and_block_domain! }.not_to change(Spam::BlockDomainAndSuspendUsersWorker.jobs, :size)
        expect(bystander.reload.suspended?).to be(false)

        Note.create!(
          noteable: spam_user3,
          author: admin_author,
          reason: "Spam",
          content: "Confirmed by admin",
        )
        expect { detector.check_and_block_domain! }
          .to change { Spam::BlockDomainAndSuspendUsersWorker.jobs.size }.by(1)
      end

      it "preserves delegated exclusion even after the delegated actor and authored notes are deleted",
         :aggregate_failures do
        delegated_actor = create_user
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
          author: admin_author,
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
          author: note_author,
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
          acct = create_user(:spam, email: "delegated#{idx}@example.com")
          Note.create!(
            noteable: acct,
            author: note_author,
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
      before do
        create_user(email: "legitimate@example.com", registered_at: 1.month.ago)
      end

      it "does not block the domain when legitimate users exist" do
        expect(detector.check_and_block_domain!).to be false
        expect(BlockedEmailDomain.where(domain: "example.com")).to be_empty
      end
    end

    context "when there are not enough spam users" do
      before { spam_user3.remove_role(:spam) }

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
      before do
        [spam_user1, spam_user2, spam_user3].each do |spam_user|
          spam_user.update_columns(registered_at: 1.month.ago, created_at: 1.month.ago)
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
        user = build_stubbed(:user, email: "test@#{domain}")
        detector = described_class.new(user)
        expect(detector.__send__(:should_skip_domain?)).to be true
      end
    end

    it "does not skip custom domains" do
      user = build_stubbed(:user, email: "test@example.org")
      detector = described_class.new(user)
      expect(detector.__send__(:should_skip_domain?)).to be false
    end
  end

  describe "#extract_domain" do
    it "extracts domain from email" do
      user = build_stubbed(:user, email: "test@example.com")
      detector = described_class.new(user)
      expect(detector.__send__(:extract_domain, "test@example.com")).to eq("example.com")
    end

    it "handles uppercase emails" do
      user = build_stubbed(:user, email: "TEST@EXAMPLE.COM")
      detector = described_class.new(user)
      expect(detector.__send__(:extract_domain, "TEST@EXAMPLE.COM")).to eq("example.com")
    end

    it "returns nil for blank emails" do
      user = build_stubbed(:user, email: nil)
      detector = described_class.new(user)
      expect(detector.__send__(:extract_domain, "")).to be_nil
      expect(detector.__send__(:extract_domain, nil)).to be_nil
    end
  end
end
