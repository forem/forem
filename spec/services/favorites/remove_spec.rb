require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Favorites::Remove, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:leader) { create(:user, :community_leader_level_1, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false,
                     favorited_by_user: leader, favorited_at: Time.current)
  end
  let_it_be(:comment, refind: true) do
    create(:comment, user: author, commentable: article, favorited_by_user: leader, favorited_at: Time.current)
  end

  it "clears the favorite from an article" do
    result = described_class.call(favoritable: article, admin: admin)

    expect(result.success?).to be true
    expect(article.reload.favorited_by_user_id).to be_nil
    expect(article.favorited_at).to be_nil
  end

  it "clears the favorite from a comment" do
    described_class.call(favoritable: comment, admin: admin)

    expect(comment.reload.favorited_by_user_id).to be_nil
  end

  it "audit-logs the removal" do
    allow(Audit::Logger).to receive(:log).and_call_original

    described_class.call(favoritable: article, admin: admin)

    expect(Audit::Logger).to have_received(:log).with(
      :moderator, admin, hash_including("action" => "unfavorite", "previous_favoriter_id" => leader.id)
    )
  end
end
