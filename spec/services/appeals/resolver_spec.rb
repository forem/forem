require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Appeals::Resolver do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { insert_user("appellant") }
  let_it_be(:admin, refind: true) { insert_user("admin") }
  let_it_be(:mascot, refind: true) { insert_user("mascot") }
  let_it_be(:article, refind: true) { insert_article(owner: user) }
  let_it_be(:appeal_record, refind: true) { create(:flag_appeal, user: user, appealable: article) }
  let(:appeal) do
    appeal_record.tap do |record|
      record.association(:user).target = user
      record.association(:appealable).target = article
    end
  end

  before { allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id) }

  def insert_user(prefix = "user")
    now = Time.current
    token = SecureRandom.hex(4)
    username = "#{prefix}_#{token}"
    id = User.insert_all!(
      [{
        name: "User #{token}",
        username: username,
        email: "#{username}@example.com",
        registered: true,
        registered_at: now,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.first.first
    User.find(id)
  end

  def insert_article(owner: user, published: true, published_at: Time.current,
                     automod_label: "clear_and_obvious_spam", marked_as_spam_at: nil)
    now = Time.current
    token = SecureRandom.hex(4)
    id = Article.insert_all!(
      [{
        user_id: owner.id,
        title: "Article #{token}",
        slug: "article-#{token}",
        published: published,
        published_at: published_at,
        automod_label: automod_label,
        marked_as_spam_at: marked_as_spam_at,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.first.first
    Article.find(id)
  end

  def insert_comment(owner: user, commentable: article, parent: nil, score: 0)
    now = Time.current
    id = Comment.insert_all!(
      [{
        user_id: owner.id,
        commentable_id: commentable.id,
        commentable_type: commentable.class.name,
        ancestry: parent&.id&.to_s,
        body_markdown: "Test comment",
        processed_html: "<p>Test comment</p>",
        score: score,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.first.first
    Comment.find(id)
  end

  def insert_vomit_reaction(reactor:, reactable:)
    now = Time.current
    id = Reaction.insert_all!(
      [{
        user_id: reactor.id,
        reactable_id: reactable.id,
        reactable_type: reactable.class.name,
        category: "vomit",
        status: "valid",
        points: -100.0,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.first.first
    Reaction.find(id)
  end

  describe ".approve" do
    before_all do
      user.add_role(:suspended)
      user.add_role(:spam)
      insert_vomit_reaction(reactor: mascot, reactable: article)
    end

    it "removes suspended/spam roles from user, clears article automod_label, and leaves an approval note",
       :aggregate_failures do
      expect(user.spam_or_suspended?).to be true

      described_class.approve(appeal: appeal, admin: admin)

      user.reload
      article.reload
      appeal.reload

      expect(user.spam_or_suspended?).to be false
      expect(article.automod_label).to eq("no_moderation_label")
      expect(appeal.status).to eq("approved")
      expect(appeal.resolved_by).to eq(admin)
      expect(Reaction.exists?(user_id: mascot.id, reactable: article, category: "vomit")).to be false

      note = Note.find_by(noteable: user, reason: "flag_appeal_approved")
      expect(note.author).to eq(admin)
      expect(note.content).to include("##{appeal.id}", admin.username)
    end

    it "approves appeal when appealable target is a User profile" do
      user_appeal = create(:flag_appeal, user: user, appealable: user)
      described_class.approve(appeal: user_appeal, admin: admin)

      user.reload
      user_appeal.reload

      expect(user.spam_or_suspended?).to be false
      expect(user_appeal.status).to eq("approved")
    end

    it "approves appeal when appealable target is a Comment and cleans up vomit reactions" do
      comment = insert_comment(score: -196)
      insert_vomit_reaction(reactor: mascot, reactable: comment)
      comment_appeal = create(:flag_appeal, user: user, appealable: comment)
      allow(Comments::CalculateScoreWorker).to receive(:perform_async)

      described_class.approve(appeal: comment_appeal, admin: admin)

      comment_appeal.reload

      expect(comment_appeal.status).to eq("approved")
      expect(Reaction.exists?(user_id: mascot.id, reactable: comment, category: "vomit")).to be false
      expect(Comments::CalculateScoreWorker).to have_received(:perform_async).with(comment.id)
    end

    context "with the author's wider flagged history" do
      let(:other_flagged) { insert_article(automod_label: "likely_spam") }
      let!(:high_quality) { insert_article(automod_label: "great_and_on_topic") }

      before do
        allow(Articles::BustMultipleCachesWorker).to receive(:perform_async)
        allow(Users::BustCacheWorker).to receive(:perform_async)
        insert_vomit_reaction(reactor: mascot, reactable: other_flagged)
        insert_vomit_reaction(reactor: mascot, reactable: user)
      end

      it "resets flagged labels, clears mascot vomit, restores score, purges caches, and preserves others' state",
         :aggregate_failures do
        human_vomit = insert_vomit_reaction(reactor: admin, reactable: other_flagged)
        bystander = insert_user("bystander")
        bystander_article = insert_article(owner: bystander)
        insert_vomit_reaction(reactor: mascot, reactable: bystander_article)

        user.calculate_score
        expect(user.reload.score).to be < 0

        described_class.approve(appeal: appeal, admin: admin)

        expect(other_flagged.reload.automod_label).to eq("no_moderation_label")
        expect(high_quality.reload.automod_label).to eq("great_and_on_topic")
        expect(Reaction.where(user_id: mascot.id, reactable: [article, other_flagged, user], category: "vomit"))
          .to be_empty
        expect(Reaction.exists?(human_vomit.id)).to be true
        expect(bystander_article.reload.automod_label).to eq("clear_and_obvious_spam")
        expect(Reaction.exists?(user_id: mascot.id, reactable: bystander_article, category: "vomit")).to be true
        expect(user.reload.score).to eq(0)
        expect(Users::BustCacheWorker).to have_received(:perform_async).with(user.id).at_least(:once)
        expect(Articles::BustMultipleCachesWorker).to have_received(:perform_async)
          .with(array_including(article.id, other_flagged.id))
      end
    end

    it "stops the author from being treated as a repeat auto-flagged offender" do
      Array.new(3) { insert_article }.each do |flagged|
        insert_vomit_reaction(reactor: mascot, reactable: flagged)
      end
      expect(Spam::Handler.__send__(:repeat_auto_flagged_author?, user: user)).to be true

      described_class.approve(appeal: appeal, admin: admin)

      expect(Spam::Handler.__send__(:repeat_auto_flagged_author?, user: user.reload)).to be false
    end

    it "is idempotent: a second approval returns false and does not re-run side effects" do
      expect(described_class.approve(appeal: appeal, admin: admin)).to be true

      user.add_role(:suspended)
      allow(Articles::ScoreCalcWorker).to receive(:perform_async)
      replay = FlagAppeal.find(appeal.id)

      expect(described_class.approve(appeal: replay, admin: admin)).to be false
      expect(user.reload.suspended?).to be true
      expect(Articles::ScoreCalcWorker).not_to have_received(:perform_async)
    end

    it "does not re-approve an appeal that was already rejected" do
      described_class.reject(appeal: appeal, admin: admin)

      expect(described_class.approve(appeal: FlagAppeal.find(appeal.id), admin: admin)).to be false
      expect(appeal.reload.status).to eq("rejected")
      expect(user.reload.spam_or_suspended?).to be true
    end

    it "recalculates the scores of all the author's content once the restriction is lifted" do
      other_article = insert_article(automod_label: "no_moderation_label")
      comment = insert_comment
      allow(Articles::ScoreCalcWorker).to receive(:perform_async)
      allow(Comments::CalculateScoreWorker).to receive(:perform_async)

      described_class.approve(appeal: appeal, admin: admin)

      # The spam role took 500 points off every one of these, and nothing else would restore them.
      expect(Articles::ScoreCalcWorker).to have_received(:perform_async).with(article.id).at_least(:once)
      expect(Articles::ScoreCalcWorker).to have_received(:perform_async).with(other_article.id).at_least(:once)
      expect(Comments::CalculateScoreWorker).to have_received(:perform_async).with(comment.id)
    end

    it "only recalculates and unflags the appealed content when the author was not restricted" do
      user.remove_role(:suspended)
      user.remove_role(:spam)
      other_flagged_article = insert_article(automod_label: "likely_spam")
      insert_vomit_reaction(reactor: mascot, reactable: other_flagged_article)
      other_comment = insert_comment
      parent_comment = insert_comment(owner: admin)
      comment = insert_comment(parent: parent_comment)
      insert_vomit_reaction(reactor: mascot, reactable: comment)
      comment_appeal = create(:flag_appeal, user: user, appealable: comment)
      allow(Comments::CalculateScoreWorker).to receive(:perform_async)

      described_class.approve(appeal: comment_appeal, admin: admin)

      expect(Comments::CalculateScoreWorker).to have_received(:perform_async).with(comment.id)
      expect(Comments::CalculateScoreWorker).not_to have_received(:perform_async).with(other_comment.id)
      expect(Reaction.exists?(user_id: mascot.id, reactable: comment, category: "vomit")).to be false
      expect(other_flagged_article.reload.automod_label).to eq("likely_spam")
      expect(Reaction.exists?(user_id: mascot.id, reactable: other_flagged_article, category: "vomit")).to be true
    end

    it "still reinstates the user when the appealed content was deleted" do
      appeal_id = appeal.id
      article.delete

      expect(described_class.approve(appeal: FlagAppeal.find(appeal_id), admin: admin)).to be true
      expect(user.reload.spam_or_suspended?).to be false
    end
  end

  describe "automated approval (no admin)" do
    def automatic_block!(at:, slug: "automatic_suspended", **data)
      create(:audit_log, user_id: mascot.id, category: "spam.automatic_block", slug: slug,
                         data: { action: slug, target_user_id: user.id, reason: "test", **data }, created_at: at)
    end

    def human_note!(reason, at:)
      Note.create!(noteable: user, author: admin, reason: reason, content: "by a moderator", created_at: at)
    end

    before_all { user.add_role(:suspended) }

    it "approves when only the automation restricted the user" do
      automatic_block!(at: 1.day.ago)

      expect(described_class.auto_approvable?(appeal)).to be true
      expect(described_class.approve(appeal: appeal)).to be true
      expect(user.reload.suspended?).to be false
    end

    it "refuses without an automatic block or when a moderator banned the user, but still allows admin approval",
       :aggregate_failures do
      expect(described_class.approve(appeal: appeal)).to be false
      expect(user.reload.suspended?).to be true

      human_note!("Spam", at: 2.days.ago)
      automatic_block!(at: 1.day.ago)
      expect(described_class.approve(appeal: appeal)).to be false
      expect(user.reload.suspended?).to be true

      Note.where(noteable: user).delete_all
      AuditLog.where(user_id: mascot.id).delete_all
      automatic_block!(at: 2.days.ago)
      human_note!("Suspended", at: 1.day.ago)
      expect(described_class.approve(appeal: appeal)).to be false
      expect(user.reload.suspended?).to be true
      expect(appeal.reload.status).to eq("open")

      expect(described_class.approve(appeal: appeal, admin: admin)).to be true
      expect(user.reload.suspended?).to be false
    end

    it "ignores a manual ban from a restriction that was already lifted" do
      human_note!("Suspended", at: 3.days.ago)
      human_note!("Good standing", at: 2.days.ago)
      automatic_block!(at: 1.day.ago)

      expect(described_class.approve(appeal: appeal)).to be true
      expect(user.reload.suspended?).to be false
    end

    it "accepts legacy mascot automatic_spam notes when no human ban exists, and refuses human overrides",
       :aggregate_failures do
      user.remove_role(:suspended)
      user.add_role(:spam)
      Note.create!(noteable: user, author: mascot, reason: "automatic_spam",
                   content: "Auto flagged", created_at: 2.days.ago)

      expect(described_class.auto_approvable?(appeal)).to be true

      # A later human confirmation must override the earlier mascot automatic_spam note.
      human_note!("Suspended", at: 1.day.ago)
      expect(described_class.auto_approvable?(appeal)).to be false

      # A later delegated_spam mark must also override an earlier mascot automatic_spam note.
      Note.where(noteable: user, reason: "Suspended").delete_all
      Note.create!(noteable: user, author: admin, reason: "delegated_spam",
                   content: "Delegated mark", created_at: 1.day.ago)
      expect(described_class.auto_approvable?(appeal)).to be false

      # A mascot automatic_spam note predating a prior reinstatement must not qualify a new restriction.
      Note.where(noteable: user).delete_all
      Note.create!(noteable: user, author: mascot, reason: "automatic_spam",
                   content: "Old auto flag", created_at: 4.days.ago)
      human_note!("Good standing", at: 2.days.ago)
      expect(described_class.auto_approvable?(appeal)).to be false

      # A human-authored note with reason "automatic_spam" must never count as automated.
      Note.where(noteable: user).delete_all
      Note.create!(noteable: user, author: admin, reason: "automatic_spam",
                   content: "Manual note", created_at: 1.day.ago)
      expect(described_class.auto_approvable?(appeal)).to be false

      # Mascot vomit alone (with no audit log and no automatic_spam note) still fails closed.
      Note.where(noteable: user).delete_all
      insert_vomit_reaction(reactor: mascot, reactable: user)
      expect(described_class.auto_approvable?(appeal)).to be false
    end

    it "evaluates unrestricted users by auto-flag status, publish state, spam mark, ownership, and moderator vomits",
       :aggregate_failures do
      user.remove_role(:suspended)
      expect(described_class.auto_approvable?(appeal)).to be true

      automatic_block!(at: 1.day.ago, unpublished_article_ids: [article.id])
      article.update_columns(published: false, marked_as_spam_at: Time.current)
      expect(described_class.auto_approvable?(appeal)).to be false

      article.update_columns(marked_as_spam_at: nil)
      expect(described_class.auto_approvable?(appeal)).to be true

      AuditLog.where(user_id: mascot.id).delete_all
      expect(described_class.auto_approvable?(appeal)).to be false

      article.update_columns(published: true)
      other_article = insert_article(owner: insert_user("other_owner"))
      mismatched_appeal = create(:flag_appeal, user: user, appealable: other_article)
      expect(described_class.auto_approvable?(mismatched_appeal)).to be false

      insert_vomit_reaction(reactor: admin, reactable: article)
      expect(described_class.auto_approvable?(appeal)).to be false
    end
  end

  describe "republishing on approval" do
    before_all { user.add_role(:suspended) }

    before do
      allow(Articles::BustMultipleCachesWorker).to receive(:perform_async)
    end

    def unpublished_article(**attrs)
      insert_article(published: false, **attrs)
    end

    def suspension_log!(ids, at: 1.day.ago)
      create(:audit_log, user_id: mascot.id, category: "spam.automatic_block", slug: "automatic_suspended",
                         data: { target_user_id: user.id, unpublished_article_ids: ids }, created_at: at)
    end

    context "when the target is an Article" do
      it "republishes it without re-running the spam checks when recorded by an automatic suspension" do
        article.update_columns(published: false)
        suspension_log!([article.id])

        # update_all skips the publish callbacks that would re-run the spam checks.
        sidekiq_assert_no_enqueued_jobs(only: Articles::HandleSpamWorker) do
          described_class.approve(appeal: appeal, admin: admin)
        end

        expect(article.reload.published).to be true
        expect(Articles::BustMultipleCachesWorker).to have_received(:perform_async).with(array_including(article.id))
      end

      it "does not republish an article that was unpublished by a moderator or the author" do
        article.update_columns(published: false)

        described_class.approve(appeal: appeal, admin: admin)

        expect(article.reload.published).to be false
      end

      it "does not republish an article a moderator marked as spam" do
        article.update_columns(published: false, marked_as_spam_at: Time.current)
        suspension_log!([article.id])

        described_class.approve(appeal: appeal, admin: admin)

        expect(article.reload.published).to be false
      end

      it "leaves a never-published draft unpublished" do
        article.update_columns(published: false, published_at: nil)
        suspension_log!([article.id])

        described_class.approve(appeal: appeal, admin: admin)

        expect(article.reload.published).to be false
      end
    end

    context "when the target is the User" do
      let(:user_appeal) { create(:flag_appeal, user: user, appealable: user) }
      let!(:hidden) { unpublished_article }
      let(:also_hidden) { unpublished_article }
      let(:author_unpublished) { unpublished_article }
      let(:draft) { unpublished_article(published_at: nil) }

      it "restores only the posts recorded by the automatic suspensions" do
        author_unpublished
        suspension_log!([hidden.id], at: 2.days.ago)
        suspension_log!([also_hidden.id, draft.id])

        sidekiq_assert_no_enqueued_jobs(only: Articles::HandleSpamWorker) do
          described_class.approve(appeal: user_appeal, admin: admin)
        end

        expect(hidden.reload.published).to be true
        expect(also_hidden.reload.published).to be true
        expect(author_unpublished.reload.published).to be false
        expect(draft.reload.published).to be false
        expect(Articles::BustMultipleCachesWorker).to have_received(:perform_async)
          .with(array_including(hidden.id, also_hidden.id))
      end

      it "ignores suspensions that an earlier approved appeal already resolved" do
        suspension_log!([author_unpublished.id], at: 3.days.ago)
        create(:flag_appeal, user: user, appealable: hidden, status: :approved, updated_at: 2.days.ago)
        suspension_log!([hidden.id])

        described_class.approve(appeal: user_appeal, admin: admin)

        expect(hidden.reload.published).to be true
        expect(author_unpublished.reload.published).to be false
      end

      it "republishes nothing when the suspension recorded no posts" do
        described_class.approve(appeal: user_appeal, admin: admin)

        expect(hidden.reload.published).to be false
        expect(user.reload.suspended?).to be false
      end
    end
  end

  describe ".reject" do
    it "marks the appeal as rejected, does not leave a reinstatement note, and keeps restrictions",
       :aggregate_failures do
      user.add_role(:spam)

      expect(described_class.reject(appeal: appeal, admin: admin)).to be true

      appeal.reload
      expect(appeal.status).to eq("rejected")
      expect(appeal.resolved_by).to eq(admin)
      expect(Note.where(noteable: user, reason: "flag_appeal_approved")).to be_empty
      expect(user.reload.spam?).to be true
      expect(article.reload.automod_label).to eq("clear_and_obvious_spam")
    end

    it "does not overwrite an appeal that was already approved" do
      appeal.update!(status: :approved, resolved_by: admin)

      expect(described_class.reject(appeal: FlagAppeal.find(appeal.id), admin: insert_user("other_admin"))).to be false
      expect(appeal.reload.status).to eq("approved")
      expect(appeal.resolved_by).to eq(admin)
    end
  end

  describe ".auto_approvable? with delegated spam marks" do
    it "refuses auto-approval even after the delegated actor and its authored note are deleted",
       :aggregate_failures do
      allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id)
      AuditLog.create!(
        category: described_class::AUTOMATIC_BLOCK_CATEGORY,
        slug: "automatic_spam",
        data: { action: "automatic_spam", target_user_id: user.id },
        created_at: 2.minutes.ago,
      )
      AuditLog.create!(
        category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY,
        slug: "api_user_spam",
        data: { action: "api_user_spam", target_user_id: user.id, delegated: true },
        created_at: 1.minute.ago,
      )
      user.add_role(:spam)
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(Note.where(noteable: user, reason: Users::MarkAsSpam::DELEGATED_NOTE_REASON)).to be_empty
      expect(described_class.auto_approvable?(user_appeal)).to be(false)
    end
  end

  describe ".auto_approvable? with legacy automatic_spam notes and confirmed article flags" do
    before_all do
      Note.create!(
        author_id: mascot.id,
        noteable: user,
        reason: described_class::AUTOMATIC_SPAM_NOTE_REASON,
        content: "Marked as spam automatically",
        created_at: 2.minutes.ago,
      )
      user.add_role(:spam)
    end

    it "allows auto-approval for a legacy spam-only account appeal" do
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(user_appeal)).to be(true)
    end

    it "refuses auto-approval when the user is also suspended without a surviving note" do
      user.add_role(:suspended)
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(user_appeal)).to be(false)
      expect(described_class.approve(appeal: user_appeal)).to be(false)
      expect(user.reload.suspended?).to be(true)
    end

    it "refuses auto-approval when an in-window manual status audit exists without a note", :aggregate_failures do
      api_log = AuditLog.create!(
        category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY,
        slug: "update_user_status",
        data: { target_user_id: user.id, old_status: "Good standing", new_status: "Spam", note: "" },
        created_at: 1.minute.ago,
      )
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(user_appeal)).to be(false)

      api_log.destroy!
      AuditLog.create!(
        category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY,
        slug: "user_status",
        data: {
          controller: "admin/users",
          action: "user_status",
          id: user.id.to_s,
          user: { user_status: "Spam", note_for_current_role: "" }
        },
        created_at: 1.minute.ago,
      )

      expect(described_class.auto_approvable?(user_appeal)).to be(false)
    end

    it "advances the restriction window on a note-less API reinstatement audit", :aggregate_failures do
      AuditLog.create!(
        category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY,
        slug: "update_user_status",
        data: { target_user_id: user.id, old_status: "Good standing", new_status: "Spam", note: "" },
        created_at: 10.minutes.ago,
      )
      AuditLog.create!(
        category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY,
        slug: "update_user_status",
        data: { target_user_id: user.id, old_status: "Spam", new_status: "Good standing", note: "" },
        created_at: 5.minutes.ago,
      )
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(user_appeal)).to be(true)
    end

    it "ignores invalidated article vomit reactions when checking moderator article flags" do
      invalid_vomit = insert_vomit_reaction(reactor: admin, reactable: article)
      invalid_vomit.update_columns(status: "invalid")
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(user_appeal)).to be(true)
    end

    it "refuses automated approval and preserves role and reaction when an article has a confirmed mascot vomit",
       :aggregate_failures do
      confirmed_vomit = insert_vomit_reaction(reactor: mascot, reactable: article)
      confirmed_vomit.update_columns(status: "confirmed")
      user_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.approve(appeal: user_appeal)).to be(false)
      expect(user_appeal.reload.status).to eq("open")
      expect(user.reload.spam?).to be(true)
      expect(Reaction.exists?(confirmed_vomit.id)).to be(true)
    end
  end

  describe ".auto_approvable? once-per-account cap" do
    before_all do
      user.add_role(:spam)
      AuditLog.create!(
        category: "spam.automatic_block",
        slug: "automatic_spam",
        data: { action: "automatic_spam", target_user_id: user.id, reason: "profile_moderation" },
        created_at: 2.minutes.ago,
      )
    end

    it "returns false when the user already has a prior automatically approved appeal" do
      create(:flag_appeal, user: user, appealable: user, status: :approved, resolved_by: nil,
                           created_at: 2.days.ago, updated_at: 2.days.ago)
      second_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(second_appeal)).to be(false)
      expect(described_class.approve(appeal: second_appeal)).to be(false)
      expect(second_appeal.reload.status).to eq("open")
    end

    it "still allows manual admin approval after a prior automatic approval" do
      create(:flag_appeal, user: user, appealable: user, status: :approved, resolved_by: nil,
                           created_at: 2.days.ago, updated_at: 2.days.ago)
      second_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.approve(appeal: second_appeal, admin: admin)).to be(true)
      expect(second_appeal.reload.status).to eq("approved")
      expect(user.reload.spam?).to be(false)
    end

    it "still allows automated approval when the only prior approved appeal was resolved by an admin" do
      create(:flag_appeal, user: user, appealable: user, status: :approved, resolved_by: admin,
                           created_at: 2.days.ago, updated_at: 2.days.ago)
      second_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(second_appeal)).to be(true)
    end

    it "skips the system repeat cap when check_repeat_cap is false (delegated actors)" do
      create(:flag_appeal, user: user, appealable: user, status: :approved, resolved_by: nil,
                           created_at: 2.days.ago, updated_at: 2.days.ago)
      second_appeal = create(:flag_appeal, user: user, appealable: user)

      expect(described_class.auto_approvable?(second_appeal)).to be(false)
      expect(described_class.auto_approvable?(second_appeal, check_repeat_cap: false)).to be(true)
    end

    it "fails closed to human review if a prior approving admin was deleted and resolved_by_id was nullified" do
      deleted_admin = insert_user("deleted_admin")
      prior = create(:flag_appeal, user: user, appealable: user, status: :approved, resolved_by: deleted_admin,
                                   created_at: 2.days.ago, updated_at: 2.days.ago)
      User.where(id: deleted_admin.id).delete_all
      expect(prior.reload.resolved_by_id).to be_nil

      second_appeal = create(:flag_appeal, user: user, appealable: user)
      expect(described_class.auto_approvable?(second_appeal)).to be(false)
    end
  end
end
