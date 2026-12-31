require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Favorites::Create, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:leader, refind: true) do
    create(:user, :community_leader_level_1, :without_profile, profile_image: nil)
  end
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  it "favorites an article, triggers score calc, audits, awards badge, emails, purges cache, and grants credit",
     :aggregate_failures do
    allow(article).to receive(:async_score_calc)
    allow(article).to receive(:purge)
    allow(Audit::Logger).to receive(:log).and_call_original
    allow(Badges::AwardCommunityFavorite).to receive(:call)
    allow(Favorites::SendGemReceivedEmailWorker).to receive(:perform_async)

    result = nil
    expect { result = described_class.call(favoritable: article, user: leader) }
      .to change { author.reload.earned_favorites_count }.by(1)

    expect(result.success?).to be true
    expect(article.reload.favorited_by_user_id).to eq(leader.id)
    expect(article.favorited_at).to be_present
    expect(article).to have_received(:async_score_calc)
    expect(article).to have_received(:purge)
    expect(Audit::Logger).to have_received(:log).with(
      :moderator, leader, hash_including("action" => "favorite", "target_user_id" => author.id)
    )
    expect(Badges::AwardCommunityFavorite)
      .to have_received(:call).with(favoritable: article, favoriter: leader)
    expect(Favorites::SendGemReceivedEmailWorker).to have_received(:perform_async).with("Article", article.id)
  end

  it "favorites a comment, triggers score calc, busts and expires comment caches, and grants credit",
     :aggregate_failures do
    root = create(:comment, commentable: article, user: author)
    reply = create(:comment, commentable: article, user: author, parent: root)
    Comment.where(id: [root.id, reply.id]).update_all(updated_at: 1.day.ago)
    allow(reply).to receive(:async_score_calc)
    allow(Comments::BustCacheWorker).to receive(:perform_async)

    result = nil
    expect { result = described_class.call(favoritable: reply, user: leader) }
      .to change { author.reload.earned_favorites_count }.by(1)

    expect(result.success?).to be true
    expect(reply.reload.favorited_by_user_id).to eq(leader.id)
    expect(reply).to have_received(:async_score_calc)
    expect(Comments::BustCacheWorker).to have_received(:perform_async).with(reply.id)
    expect(root.reload.updated_at).to be > 1.minute.ago
    expect(reply.reload.updated_at).to be > 1.minute.ago
  end

  it "rejects an already-favorited record without emailing or granting credit", :aggregate_failures do
    other_leader = create(:user, :community_leader_level_2)
    article.update!(favorited_by_user_id: other_leader.id, favorited_at: Time.current)
    allow(Favorites::SendGemReceivedEmailWorker).to receive(:perform_async)

    result = nil
    expect { result = described_class.call(favoritable: article, user: leader) }
      .not_to change { author.reload.earned_favorites_count }

    expect(result.error).to eq(:already_favorited)
    expect(article.reload.favorited_by_user_id).to eq(other_leader.id)
    expect(Favorites::SendGemReceivedEmailWorker).not_to have_received(:perform_async)
  end

  it "rejects a user favoriting their own content without busting caches", :aggregate_failures do
    own_article = create(:article, user: leader)
    allow(own_article).to receive(:purge)

    result = described_class.call(favoritable: own_article, user: leader)

    expect(result.error).to eq(:self_favorite)
    expect(own_article).not_to have_received(:purge)
  end

  it "rejects ineligible targets (unpublished articles and deleted comments)", :aggregate_failures do
    draft = create(:article, user: author, published: false)
    comment = create(:comment, commentable: article, user: author, deleted: true)

    expect(described_class.call(favoritable: draft, user: leader).error).to eq(:ineligible)
    expect(described_class.call(favoritable: comment, user: leader).error).to eq(:ineligible)
  end

  describe "favoriting by community leaders" do
    before do
      allow(Settings::UserExperience)
        .to receive(:community_leader_l1_favorite_allowance).and_return(2)
    end

    it "allows spending up to the leader budget and rejects favoriting past it", :aggregate_failures do
      described_class.call(favoritable: create(:article, user: author), user: leader)

      result = described_class.call(favoritable: article, user: leader)
      expect(result.success?).to be true
      expect(article.reload.favorited_by_user_id).to eq(leader.id)

      third_article = create(:article, user: author)
      over_budget = described_class.call(favoritable: third_article, user: leader)
      expect(over_budget.error).to eq(:no_allowance)
      expect(third_article.reload.favorited_by_user_id).to be_nil
      expect(third_article.favorited_at).to be_nil
    end
  end

  describe "favoriting by admin curators" do
    let(:admin_curator) { create(:user, :admin, :community_leader_level_1) }

    before do
      allow(Settings::UserExperience)
        .to receive(:community_leader_l1_favorite_allowance).and_return(1)
    end

    it "lets admin curators favorite past the leader budget while keeping non-curating admins metered",
       :aggregate_failures do
      admin = create(:user, :admin)
      metered = described_class.call(favoritable: article, user: admin)
      expect(metered.error).to eq(:no_allowance)
      expect(article.reload.favorited_by_user_id).to be_nil

      described_class.call(favoritable: create(:article, user: author), user: admin_curator)

      result = described_class.call(favoritable: article, user: admin_curator)
      expect(result.success?).to be true
      expect(article.reload.favorited_by_user_id).to eq(admin_curator.id)
    end
  end

  describe "favoriting by regular users" do
    it "lets the user spend earned credits and rejects once credits run out", :aggregate_failures do
      spender = create(:user, earned_favorites_count: 1)

      result = described_class.call(favoritable: article, user: spender)
      expect(result.success?).to be true
      expect(article.reload.favorited_by_user_id).to eq(spender.id)
      expect(spender.reload.earned_favorites_count).to eq(0)

      over_budget = described_class.call(favoritable: create(:article, user: author), user: spender)
      expect(over_budget.error).to eq(:no_allowance)
      expect(spender.reload.earned_favorites_count).to eq(0)
    end

    # The in-memory record still looks free, so this exercises the claim losing
    # the race rather than the precheck rejecting it.
    it "does not spend a credit when the claim loses the race" do
      spender = create(:user, earned_favorites_count: 1)
      stale = Article.find(article.id)
      Article.where(id: article.id)
        .update_all(favorited_by_user_id: leader.id, favorited_at: Time.current)

      result = described_class.call(favoritable: stale, user: spender)

      expect(result.error).to eq(:already_favorited)
      expect(spender.reload.earned_favorites_count).to eq(1)
    end
  end
end
