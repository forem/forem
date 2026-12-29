require "rails_helper"

RSpec.describe ReactionHandler do
  include DatabaseLockHelpers

  self.use_transactional_tests = false

  let!(:author) { create(:user, :without_profile, profile_image: nil) }
  let!(:replier) { create(:user, :without_profile, profile_image: nil) }
  let!(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let!(:root_comment) { create(:comment, commentable: article, user: author) }

  after do
    Reaction.where(reactable_type: "Comment", reactable_id: root_comment.id).delete_all
    Comment.where(commentable: article).delete_all
    article.destroy!
    replier.destroy!
    author.destroy!
  end

  it "does not deadlock when replying to and liking a root comment concurrently", :aggregate_failures do
    stub_const("ReactionHandler::MAX_DEADLOCK_RETRIES", 0)
    root_comment.update_column(:updated_at, 1.hour.ago)
    previous_updated_at = root_comment.reload.updated_at
    reply = build(:comment, commentable: article, user: replier, parent: root_comment, body_markdown: "Great point!")
    reaction_thread = nil

    allow(replier).to receive(:touch).with(:last_comment_at).and_wrap_original do |method, *args|
      method.call(*args).tap do
        reaction_thread = start_blocked_query do
          described_class.toggle(
            { reactable_id: root_comment.id, reactable_type: "Comment", category: "like" },
            current_user: User.find(replier.id),
          )
        end
      end
    end

    reply.save!
    reaction_result = reaction_thread.value

    expect(reaction_result).to be_success
    expect(reaction_result.action).to eq("create")
    expect(root_comment.reload.public_reactions_count).to eq(1)
    expect(root_comment.updated_at).to be > previous_updated_at
    expect(replier.reload.reactions_count).to eq(1)
    expect(replier.comments_count).to eq(1)

    root_comment.update_column(:updated_at, 1.hour.ago)
    before_touch = root_comment.reload.updated_at
    root_comment.touch_by_reaction
    expect(root_comment.reload.updated_at).to be > before_touch
  ensure
    reaction_thread&.join(10) || reaction_thread&.kill
  end
end
