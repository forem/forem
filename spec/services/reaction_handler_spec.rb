require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ReactionHandler, type: :service do
  # existing reaction by other user
  # existing reaction by same user, other category
  # no existing reaction = create
  # existing reaction = no-op
  # existing contradictory mod reaction

  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article_author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:moderator, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: article_author, with_tags: false, with_main_image: false)
  end
  let_it_be(:comment, refind: true) { create(:comment, commentable: article, user: article_author) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:org_author, refind: true) do
    create(:user, :without_profile, profile_image: nil).tap do |author|
      create(:organization_membership, user: author, organization: organization, type_of_user: "member")
    end
  end
  let_it_be(:org_article, refind: true) do
    create(:article, organization: organization, user: org_author, with_tags: false, with_main_image: false)
  end
  let(:category) { "like" }

  let(:other_category) { article.reactions.create! user: user, category: "hands" }
  let(:other_existing) { article.reactions.create! user: other_user, category: "like" }
  let(:contradictory_mod) { article.reactions.create! user: moderator, category: "thumbsup" }

  let(:params) do
    {
      reactable_id: article.id,
      reactable_type: article.class.polymorphic_name,
      category: category
    }
  end

  let(:reactable_data) do
    {
      reactable_id: article.id,
      reactable_type: "Article",
      reactable_user_id: article.user.id,
      reactable_subforem_id: article.subforem_id
    }
  end

  describe "#create" do
    subject(:result) { described_class.new(params, current_user: user).create }

    context "when no existing/matching reaction by user" do
      it "creates the reaction, ignores other existing reactions, and notifies the author", :aggregate_failures do
        other_category
        other_existing
        contradictory_mod
        receiver = { klass: "User", id: article.user.id }
        sidekiq_assert_enqueued_with(job: Notifications::NewReactionWorker, args: [reactable_data, receiver]) do
          expect(result).to be_success
        end
        expect(result.action).to eq("create")
        expect(Reaction.ids).to include(other_category.id, other_existing.id, contradictory_mod.id)
      end

      it "records a feed event for articles reached through a feed" do
        create(:feed_event, category: :click, article: article, user: user)

        expect { result }.to change(FeedEvent, :count).by(1)
        expect(user.feed_events.last).to have_attributes(
          category: "reaction",
          article_id: article.id,
          user_id: user.id,
        )
      end

      it "does not record a feed event for articles that were not reached through a feed" do
        # activity by a different user!
        create(:feed_event, category: :click, article: article, user: moderator)

        expect { result }.not_to change(FeedEvent, :count)
        expect(user.feed_events).to be_empty
      end
    end

    context "when the article is written for an organization" do
      let(:article) { org_article }

      it "sends a notification to both the author and the organization" do
        author = { klass: "User", id: article.user.id }
        org = { klass: "Organization", id: organization.id }

        expect(result).to be_success
        sidekiq_assert_enqueued_with(job: Notifications::NewReactionWorker, args: [reactable_data, author])
        sidekiq_assert_enqueued_with(job: Notifications::NewReactionWorker, args: [reactable_data, org])
      end
    end

    context "when the reaction is not a public reaction or bookmark" do
      let(:user) { moderator }
      let(:category) { "vomit" }

      it "does not record a feed event" do
        click = create(:feed_event, category: :click, article: article, user: moderator)

        expect { result }.not_to change(FeedEvent, :count)
        expect(moderator.feed_events).to contain_exactly(click)
      end
    end

    context "when there's an existing/matching reaction by user" do
      let!(:existing) { article.reactions.create! user: user, category: "like" }

      it "does nothing, ignores other existing reactions, and does not notify the author", :aggregate_failures do
        other_category
        other_existing
        contradictory_mod
        sidekiq_assert_no_enqueued_jobs(only: Notifications::NewReactionWorker) do
          expect(result).to be_success
        end
        expect(result.action).to eq("none")
        expect(Reaction.ids).to include(other_category.id, other_existing.id, contradictory_mod.id, existing.id)
      end
    end

    context "when the reaction is a bookmark" do
      let(:category) { "readinglist" }

      it "does not send a notification to the author" do
        sidekiq_assert_no_enqueued_jobs(only: Notifications::NewReactionWorker) do
          expect(result).to be_success
          expect(result.action).to eq("create")
        end
      end

      it "records a feed event if reached through a feed" do
        create(:feed_event, category: :click, article: article, user: user)

        expect { result }.to change(FeedEvent, :count).by(1)
        expect(user.feed_events.last).to have_attributes(
          category: "reaction",
          article_id: article.id,
          user_id: user.id,
        )
      end
    end

    context "when there's an existing, contradictory mod reaction" do
      let(:user) { moderator }
      let(:category) { "vomit" }

      it "creates the reaction and destroys the other reaction as a side-effect", :aggregate_failures do
        contradictory_mod
        expect(result).to be_success
        expect(result.action).to eq("create")
        expect(Reaction.ids).not_to include(contradictory_mod.id)
      end
    end

    it "updates the last_reacted_at field" do
      Timecop.freeze(Time.current) do
        reaction_handler = described_class.new(params, current_user: user).create
        expect(reaction_handler.reaction.user.last_reacted_at).to eq Time.current
      end
    end

    context "when the category is not a known reaction category" do
      let(:category) { "not_a_category" }

      it "returns a failed result instead of raising", :aggregate_failures do
        expect(result).not_to be_success
        expect(result.reaction).not_to be_persisted
        expect(result.errors_as_sentence).to include("Category")
      end
    end

    context "when the reactable is a comment" do
      let(:user) { moderator }
      let!(:contradictory_mod) { comment.reactions.create! user: moderator, category: "thumbsup" }
      let(:params) do
        {
          reactable_id: comment.id,
          reactable_type: comment.class.polymorphic_name,
          category: "vomit"
        }
      end

      it "destroys contradictory mod reactions and does not record a feed event", :aggregate_failures do
        click = create(:feed_event, category: :click, article: comment.commentable, user: moderator)

        expect { result }.not_to change(FeedEvent, :count)
        expect(result).to be_success
        expect(result.action).to eq("create")
        expect(Reaction.ids).not_to include(contradictory_mod.id)
        expect(moderator.feed_events).to contain_exactly(click)
      end
    end
  end

  describe "#toggle" do
    subject(:result) { described_class.new(params, current_user: user).toggle }

    context "when no existing/matching reaction by user" do
      it "creates the reaction, ignores other existing reactions, and notifies the author", :aggregate_failures do
        other_category
        other_existing
        contradictory_mod
        receiver = { klass: "User", id: article.user.id }
        sidekiq_assert_enqueued_with(job: Notifications::NewReactionWorker, args: [reactable_data, receiver]) do
          expect(result).to be_success
        end
        expect(result.action).to eq("create")
        expect(Reaction.ids).to include(other_category.id, other_existing.id, contradictory_mod.id)
      end

      it "records a feed event for articles reached through a feed" do
        create(:feed_event, category: :click, article: article, user: user)

        expect { result }.to change(FeedEvent, :count).by(1)
        expect(user.feed_events.last).to have_attributes(
          category: "reaction",
          article_id: article.id,
          user_id: user.id,
        )
      end

      it "does not record a feed event for articles that were not reached through a feed" do
        # activity by a different user!
        create(:feed_event, category: :click, article: article, user: moderator)

        expect { result }.not_to change(FeedEvent, :count)
        expect(user.feed_events).to be_empty
      end
    end

    context "when the reaction is not in a notifiable category" do
      let(:category) { "readinglist" }

      it "does not send a notification to the author" do
        sidekiq_assert_no_enqueued_jobs(only: Notifications::NewReactionWorker) do
          expect(result).to be_success
          expect(result.action).to eq("create")
        end
      end

      it "reuses current_user and skips loading the article author or organization when notification is skipped",
         :aggregate_failures do
        bookmark_params = { reactable_id: org_article.id, reactable_type: "Article", category: "readinglist" }
        user

        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          res = described_class.new(bookmark_params, current_user: user).toggle
          expect(res.reaction.association(:user)).to be_loaded
          expect(res.reaction.user).to equal(user)
          expect(res.reaction.reactable.association(:user)).not_to be_loaded
          expect(res.reaction.reactable.association(:organization)).not_to be_loaded
        end

        expect(queries.grep(/\ASELECT "users"\.\* FROM "users"/i)).to be_empty
        expect(queries.grep(/\ASELECT "organizations"\.\* FROM "organizations"/i)).to be_empty
        expect(queries.grep(/super_moderator/i)).to be_empty
      end
    end

    context "when there's an existing/matching reaction by user" do
      let!(:existing) { article.reactions.create! user: user, category: "like" }

      it "un-likes, ignores other existing reactions, and immediately notifies the author", :aggregate_failures do
        other_category
        other_existing
        contradictory_mod
        allow(Notifications::Reactions::Send).to receive(:call)

        expect(result).to be_success
        expect(result.action).to eq("destroy")
        expect(Reaction.ids).not_to include(existing.id)
        expect(Reaction.ids).to include(other_category.id, other_existing.id, contradictory_mod.id)
        expect(Notifications::Reactions::Send).to have_received(:call).with(reactable_data, article.user)
      end
    end

    context "when the article is written for an organization" do
      let(:article) { org_article }

      it "sends a notification to both the author and the organization" do
        author = { klass: "User", id: article.user.id }
        org = { klass: "Organization", id: organization.id }

        expect(result).to be_success
        sidekiq_assert_enqueued_with(job: Notifications::NewReactionWorker, args: [reactable_data, author])
        sidekiq_assert_enqueued_with(job: Notifications::NewReactionWorker, args: [reactable_data, org])
      end

      it "sends the notifications immediately if there was an existing reaction" do
        allow(Notifications::Reactions::Send).to receive(:call)

        article.reactions.create! user: user, category: "like"
        expect(result).to be_success

        expect(Notifications::Reactions::Send).to have_received(:call).with(reactable_data, org_author)
        expect(Notifications::Reactions::Send).to have_received(:call).with(reactable_data, organization)
      end
    end

    context "when there's an existing, contradictory mod reaction" do
      let(:user) { moderator }
      let(:category) { "vomit" }

      it "creates the reaction and destroys the other reaction as a side-effect", :aggregate_failures do
        contradictory_mod
        expect(result).to be_success
        expect(result.action).to eq("create")
        expect(Reaction.ids).not_to include(contradictory_mod.id)
      end
    end

    context "when the reactable is a comment" do
      let(:user) { moderator }
      let!(:contradictory_mod) { comment.reactions.create! user: moderator, category: "thumbsup" }
      let(:params) do
        {
          reactable_id: comment.id,
          reactable_type: comment.class.polymorphic_name,
          category: "vomit"
        }
      end

      it "also destroys contradictory mod reactions" do
        expect(result).to be_success
        expect(result.action).to eq("create")
        expect(Reaction.ids).not_to include(contradictory_mod.id)
      end
    end

    # Regression test for https://github.com/forem/forem/issues/22803
    context "when repeatedly toggling reactions on own post" do
      let(:author) { article_author }
      let(:own_article) { article }
      let(:params) do
        {
          reactable_id: own_article.id,
          reactable_type: "Article",
          category: "like"
        }
      end

      # rubocop:disable RSpec/MultipleExpectations
      it "never allows public_reactions_count to become negative during rapid toggles" do
        # Verify initial state
        own_article.reload
        expect(own_article.public_reactions_count).to eq(0)

        # Simulate rapid like/unlike cycles (3 times)
        3.times do |iteration|
          # Add reaction
          result = described_class.new(params, current_user: author).toggle
          expect(result).to be_success
          expect(result.action).to eq("create")

          own_article.reload
          expect(own_article.public_reactions_count).to be >= 0
          expect(own_article.public_reactions_count).to eq(1),
                                                        "After like #{iteration + 1}: count should be 1, " \
                                                        "got #{own_article.public_reactions_count}"

          # Remove reaction
          result = described_class.new(params, current_user: author).toggle
          expect(result).to be_success
          expect(result.action).to eq("destroy")

          own_article.reload
          expect(own_article.public_reactions_count).to be >= 0
          expect(own_article.public_reactions_count).to eq(0),
                                                        "After unlike #{iteration + 1}: count should be 0, " \
                                                        "got #{own_article.public_reactions_count}"
        end

        # Verify final state consistency
        own_article.reload
        actual_db_count = own_article.reactions.public_category.count
        expect(own_article.public_reactions_count).to eq(0)
        expect(actual_db_count).to eq(0)
      end
      # rubocop:enable RSpec/MultipleExpectations

      it "maintains accurate counter matching actual reaction count" do
        # Execute multiple toggle cycles
        2.times do
          described_class.new(params, current_user: author).toggle # create
          described_class.new(params, current_user: author).toggle # destroy
        end

        # Add one final reaction
        result = described_class.new(params, current_user: author).toggle
        expect(result).to be_success
        expect(result.action).to eq("create")

        # Verify counter matches actual database count
        own_article.reload
        actual_db_count = own_article.reactions.public_category.count

        expect(own_article.public_reactions_count).to eq(actual_db_count)
        expect(own_article.public_reactions_count).to eq(1)
      end

      it "prevents negative counters with validation constraints" do
        # Verify validation prevents negative values at the model level
        own_article.public_reactions_count = -1
        expect(own_article).not_to be_valid
        expect(own_article.errors[:public_reactions_count]).to be_present

        # Verify database check constraint exists
        check_constraints = ActiveRecord::Base.connection.check_constraints(:articles)
        constraint = check_constraints.detect do |c|
          c.name == "check_articles_public_reactions_count_non_negative"
        end
        expect(constraint).to be_present
        expect(constraint.expression).to include("public_reactions_count >= 0")
      end

      it "handles concurrent toggle attempts gracefully" do
        # Simulate concurrent toggles from same user
        results = Array.new(3) do
          described_class.new(params, current_user: author).toggle
        end

        # All should succeed
        expect(results).to all(be_success)

        # Final count should be deterministic (odd number of toggles = 1)
        own_article.reload
        expect(own_article.public_reactions_count).to be >= 0
        expect(own_article.public_reactions_count).to eq(1)

        # Verify database consistency
        actual_db_count = own_article.reactions.public_category.count
        expect(own_article.public_reactions_count).to eq(actual_db_count)
      end

      it "short-circuits destruction safely if reaction is deleted concurrently via race condition" do
        handler = described_class.new(params, current_user: author)
        handler.toggle # Initial creation

        # Simulate race condition: reaction exists when queried, but by the time the
        # pessimistic lock evaluates it within the transaction, another thread destroyed it.
        locked_relation = instance_double(ActiveRecord::Relation)
        allow(Reaction).to receive(:lock).and_return(locked_relation)
        allow(locked_relation).to receive(:find_by).and_return(nil)
        allow(handler).to receive(:send_notifications_without_delay)
        allow(handler).to receive(:sink_articles)

        result = handler.toggle

        # Safely completes with a destroy payload having bypassed actual secondary destruction + callbacks
        expect(handler).not_to have_received(:send_notifications_without_delay)
        expect(handler).not_to have_received(:sink_articles)
        expect(result.action).to eq("destroy")
        expect(result).to be_success
      end

      it "recalculates correct count when out of sync" do
        # Create reactions directly (bypassing counter_culture)
        create(:reaction, reactable: own_article, user: author, category: "like")
        create(:reaction, reactable: own_article, user: user, category: "like")

        # Manually set incorrect counter value
        own_article.update_column(:public_reactions_count, 0)

        # Sync should fix the counter
        own_article.sync_reactions_count
        own_article.reload

        actual_db_count = own_article.reactions.public_category.count
        expect(own_article.public_reactions_count).to eq(2)
        expect(own_article.public_reactions_count).to eq(actual_db_count)
      end
    end

    context "when reaction save hits a PostgreSQL deadlock" do
      let(:params) { { reactable_id: comment.id, reactable_type: "Comment", category: "like" } }

      it "retries transient deadlocks with a fresh reaction and re-raises once exhausted", :aggregate_failures do
        saved_instances = []
        fail_until = 1
        allow(Reaction).to receive(:new).and_wrap_original do |new_method, *new_args, &new_block|
          new_method.call(*new_args, &new_block).tap do |instance|
            allow(instance).to receive(:save).and_wrap_original do |save_method, *save_args|
              saved_instances << instance
              raise ActiveRecord::Deadlocked, "PG::TRDeadlockDetected" if saved_instances.size <= fail_until

              save_method.call(*save_args)
            end
          end
        end

        handler = described_class.new(params, current_user: user)
        allow(handler).to receive(:sleep)
        outcome = handler.toggle
        expect(saved_instances.size).to eq(2)
        expect(saved_instances.last).not_to equal(saved_instances.first)
        expect(outcome.reaction).to equal(saved_instances.last)
        expect(outcome).to be_success
        expect(outcome.reaction).to be_persisted
        expect(comment.reload.public_reactions_count).to eq(1)

        outcome.reaction.destroy!
        saved_instances.clear
        fail_until = described_class::MAX_DEADLOCK_RETRIES + 1
        retry_handler = described_class.new(params, current_user: user)
        allow(retry_handler).to receive(:sleep)
        expect { retry_handler.toggle }.to raise_error(ActiveRecord::Deadlocked)
        expect(saved_instances.size).to eq(described_class::MAX_DEADLOCK_RETRIES + 1)
        expect(saved_instances.map(&:object_id).uniq.size).to eq(described_class::MAX_DEADLOCK_RETRIES + 1)
      end
    end
  end
end
