require "rails_helper"

RSpec.describe Moderator::MergeUser, type: :service do
  let!(:keep_user) { create(:user) }
  let!(:delete_user) { create(:user) }
  let(:delete_user_id) { delete_user.id }
  let(:admin) { create(:user, :super_admin) }

  describe "#merge" do
    let(:article) { create(:article, user: delete_user) }
    let(:comment) { create(:comment, user: delete_user) }
    let(:reaction) { create(:reaction, user: delete_user, category: "readinglist") }
    let(:article_reaction) { create(:reaction, reactable: article, category: "readinglist") }
    let(:related_records) { [article, comment, reaction, article_reaction] }

    before { sidekiq_perform_enqueued_jobs }

    it "deletes delete_user_id, keeps keep_user, and busts keep_user profile keys", :aggregate_failures do
      allow(EdgeCache::BustUser).to receive(:call).and_call_original
      sidekiq_perform_enqueued_jobs do
        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)
      end
      expect(User.find_by(id: delete_user_id)).to be_nil
      expect(User.find_by(id: keep_user.id)).not_to be_nil
      expect(EdgeCache::BustUser).to have_received(:call).with(keep_user)
    end

    it "deletes the merged-away user in the background as a merge (not GDPR) deletion" do
      sidekiq_assert_enqueued_with(job: Users::DeleteWorker, args: [delete_user_id, true, "merge"]) do
        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)
      end
      expect(User.exists?(delete_user_id)).to be(true)
    end

    it "moves the content to keep_user before the merged-away user is deleted", :aggregate_failures do
      related_records

      described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

      expect(article.reload.user_id).to eq(keep_user.id)
      expect(comment.reload.user_id).to eq(keep_user.id)
      expect(reaction.reload.user_id).to eq(keep_user.id)
      expect(keep_user.reload.articles_count).to eq(1)
      expect(keep_user.comments_count).to eq(1)
      expect(keep_user.reactions_count).to eq(1)

      sidekiq_perform_enqueued_jobs(only: Users::DeleteWorker)

      expect(User.exists?(delete_user_id)).to be(false)
      expect(Article.exists?(article.id)).to be(true)
      expect(Comment.exists?(comment.id)).to be(true)
      expect(Reaction.exists?(reaction.id)).to be(true)
      expect(GDPRDeleteRequest.where(user_id: delete_user_id)).to be_empty
    end

    describe "locking the merged-away account until it's deleted" do
      before do
        delete_user.update!(password: "password-123", password_confirmation: "password-123")
        create(:api_secret, user: delete_user)
      end

      def merge
        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)
        delete_user.reload
      end

      it "locks the account" do
        merge

        expect(delete_user).to be_access_locked
        expect(delete_user).not_to be_active_for_authentication
      end

      it "stops the old password from working" do
        merge

        expect(delete_user.valid_password?("password-123")).to be(false)
      end

      it "invalidates existing sessions and remember-me cookies" do
        session_salt = delete_user.authenticatable_salt
        expect(User.serialize_from_session(delete_user.id, session_salt)).to eq(delete_user)

        merge

        expect(User.serialize_from_session(delete_user.id, session_salt)).to be_nil
      end

      it "revokes the account's API keys" do
        expect { merge }.to change { delete_user.api_secrets.count }.from(1).to(0)
      end

      it "leaves the account alone when the merge is rejected", :aggregate_failures do
        omniauth_mock_github_payload
        omniauth_mock_twitter_payload
        create(:identity, user: delete_user, provider: "github")
        create(:identity, user: delete_user, provider: "twitter")

        expect { merge }.to raise_error(StandardError)

        delete_user.reload
        expect(delete_user).not_to be_access_locked
        expect(delete_user.valid_password?("password-123")).to be(true)
        expect(delete_user.api_secrets.count).to eq(1)
      end

      it "leaves keep_user alone" do
        keep_user.update!(password: "password-456", password_confirmation: "password-456")

        merge

        expect(keep_user.reload).not_to be_access_locked
        expect(keep_user.valid_password?("password-456")).to be(true)
      end
    end

    it "updates badge_achievements_count" do
      create_list(:badge_achievement, 2, user: delete_user)

      sidekiq_perform_enqueued_jobs do
        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)
      end

      expect(keep_user.reload.badge_achievements_count).to eq(2)
    end

    describe "deduplicating conflicting records" do
      it "deduplicates overlapping reactions while moving unique ones", :aggregate_failures do
        target_article = create(:article)
        target_comment = create(:comment, commentable: target_article)
        keep_like = create(:reaction, user: keep_user, reactable: target_comment, category: "like")
        duplicate_like = create(:reaction, user: delete_user, reactable: target_comment, category: "like")
        unique_reaction = create(:reaction, user: delete_user, reactable: target_article, category: "readinglist")

        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(Reaction.exists?(duplicate_like.id)).to be(false)
        expect(keep_like.reload.user_id).to eq(keep_user.id)
        expect(unique_reaction.reload.user_id).to eq(keep_user.id)
        expect(delete_user.reactions.count).to eq(0)
        expect(keep_user.reload.reactions_count).to eq(2)
        expect(keep_user.reactions.count).to eq(2)
      end

      it "deduplicates follows, drops self-follows, and updates follow counter caches", :aggregate_failures do
        shared_user = create(:user)
        delete_only_user = create(:user)
        mutual_follower = create(:user)
        delete_only_follower = create(:user)
        shared_tag = create(:tag)
        delete_only_tag = create(:tag)
        delete_only_org = create(:organization)

        keep_user.follow(shared_user)
        delete_user.follow(shared_user)
        delete_user.follow(delete_only_user)
        keep_user.follow(shared_tag)
        delete_user.follow(shared_tag)
        delete_user.follow(delete_only_tag)
        delete_user.follow(delete_only_org)
        delete_user.follow(keep_user)
        keep_user.follow(delete_user)
        mutual_follower.follow(keep_user)
        mutual_follower.follow(delete_user)
        delete_only_follower.follow(delete_user)

        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(Follow.where(follower: keep_user, followable: keep_user)).to be_empty
        expect(keep_user.follows.where(followable_type: "User").pluck(:followable_id))
          .to contain_exactly(shared_user.id, delete_only_user.id)
        expect(keep_user.follows.where(followable_type: "ActsAsTaggableOn::Tag").pluck(:followable_id))
          .to contain_exactly(shared_tag.id, delete_only_tag.id)
        expect(keep_user.follows.where(followable_type: "Organization").pluck(:followable_id))
          .to contain_exactly(delete_only_org.id)
        expect(Follow.followable_user(keep_user.id).pluck(:follower_id))
          .to contain_exactly(mutual_follower.id, delete_only_follower.id)
        expect(delete_user.follows.count).to eq(0)
        expect(Follow.followable_user(delete_user.id).count).to eq(0)

        keep_user.reload
        expect(keep_user.following_users_count).to eq(2)
        expect(keep_user.following_tags_count).to eq(2)
        expect(keep_user.following_orgs_count).to eq(1)
      end

      it "deduplicates overlapping mentions while moving unique ones", :aggregate_failures do
        shared_article = create(:article)
        other_article = create(:article)
        keep_mention = create(:mention, user: keep_user, mentionable: shared_article)
        duplicate_mention = create(:mention, user: delete_user, mentionable: shared_article)
        unique_mention = create(:mention, user: delete_user, mentionable: other_article)

        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(Mention.exists?(duplicate_mention.id)).to be(false)
        expect(keep_mention.reload.user_id).to eq(keep_user.id)
        expect(unique_mention.reload.user_id).to eq(keep_user.id)
        expect(delete_user.mentions.count).to eq(0)
      end

      it "skips colliding duplicate reply comments and moves non-duplicate comments", :aggregate_failures do
        target_article = create(:article)
        parent_comment = create(:comment, commentable: target_article)
        keep_reply = create(:comment, user: keep_user, commentable: target_article,
                                      ancestry: parent_comment.id.to_s, body_markdown: "Same reply")
        duplicate_reply = create(:comment, user: delete_user, commentable: target_article,
                                           ancestry: parent_comment.id.to_s, body_markdown: "Same reply")
        unique_comment = create(:comment, user: delete_user, commentable: target_article,
                                          body_markdown: "Different comment")

        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(keep_reply.reload.user_id).to eq(keep_user.id)
        expect(unique_comment.reload.user_id).to eq(keep_user.id)
        expect(keep_user.reload.comments_count).to eq(2)

        sidekiq_perform_enqueued_jobs(only: Users::DeleteWorker)

        expect(Comment.exists?(duplicate_reply.id)).to be(false)
        expect(Comment.exists?(keep_reply.id)).to be(true)
        expect(Comment.exists?(unique_comment.id)).to be(true)
      end

      it "disambiguates conflicting article slugs instead of failing or dropping articles", :aggregate_failures do
        keep_article = create(:article, user: keep_user)
        colliding_article = create(:article, user: delete_user)
        unique_article = create(:article, user: delete_user)
        keep_article.update_column(:slug, "shared-slug")
        colliding_article.update_column(:slug, "shared-slug")

        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(keep_article.reload.slug).to eq("shared-slug")
        expect(colliding_article.reload.user_id).to eq(keep_user.id)
        expect(colliding_article.slug).to eq("shared-slug-#{colliding_article.id}")
        expect(unique_article.reload.user_id).to eq(keep_user.id)
        expect(keep_user.reload.articles_count).to eq(3)
      end

      it "deduplicates single-award badges while preserving multi-award badges", :aggregate_failures do
        single_badge = create(:badge, allow_multiple_awards: false)
        multi_badge = create(:badge, allow_multiple_awards: true)
        delete_only_badge = create(:badge, allow_multiple_awards: false)

        keep_single = create(:badge_achievement, user: keep_user, badge: single_badge)
        dup_single = create(:badge_achievement, user: delete_user, badge: single_badge)
        keep_multi = create(:badge_achievement, user: keep_user, badge: multi_badge)
        delete_multi = create(:badge_achievement, user: delete_user, badge: multi_badge)
        unique_single = create(:badge_achievement, user: delete_user, badge: delete_only_badge)

        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(BadgeAchievement.exists?(dup_single.id)).to be(false)
        expect(keep_user.badge_achievements.ids)
          .to contain_exactly(keep_single.id, keep_multi.id, delete_multi.id, unique_single.id)
        expect(keep_user.reload.badge_achievements_count).to eq(4)
      end
    end

    it "rolls back all changes if an error occurs mid-merge", :aggregate_failures do
      omniauth_mock_github_payload
      identity = create(:identity, user: delete_user, provider: "github")
      delete_user.update!(password: "password-123", password_confirmation: "password-123")
      create(:api_secret, user: delete_user)

      allow(Follow).to receive(:followable_user).and_raise(ActiveRecord::StatementInvalid, "simulated failure")

      expect do
        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)
      end.to raise_error(ActiveRecord::StatementInvalid, "simulated failure")

      expect(identity.reload.user_id).to eq(delete_user.id)
      expect(delete_user.reload).not_to be_access_locked
      expect(delete_user.valid_password?("password-123")).to be(true)
      expect(delete_user.api_secrets.count).to eq(1)
      expect(Users::DeleteWorker.jobs).to be_empty
    end

    describe "DEV → Core sync events" do
      before do
        allow(Trackable::Registry).to receive(:active_names).and_return([:any])
        allow(Trackable::DispatchWorker).to receive(:perform_async)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync)
      end

      after { FeatureFlag.remove(:dev_core_user_sync) }

      around { |ex| with_trackable_events { ex.run } }

      it "emits user_merged for the kept user carrying the merged-away forem user id" do
        described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)

        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_merged", [keep_user.id],
                hash_including("merged_forem_user_id" => delete_user_id), anything)
      end

      # A merge deletes the merged-away row via Users::DeleteWorker, but it is
      # not a GDPR erasure — the person's content now lives on keep_user, and
      # Core must merge rather than erase.
      it "does not emit user_gdpr_deleted for the merged-away account" do
        sidekiq_perform_enqueued_jobs(only: Users::DeleteWorker) do
          described_class.call(admin: admin, keep_user: keep_user, delete_user_id: delete_user.id)
        end
        expect(User.exists?(delete_user_id)).to be(false)

        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_gdpr_deleted", anything, anything, anything)
      end
    end
  end
end
