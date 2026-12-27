require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Destroyer, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:reactor, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization) { create(:organization) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:org_article, refind: true) do
    create(:article, user: author, organization: organization, hotness_score: 1_000_000,
                     with_tags: false, with_main_image: false)
  end
  let(:event_dispatcher) { double }

  it "destroys an article" do
    described_class.call(article)
    expect(Article.find_by(id: article.id)).to be_nil
  end

  it "destroys an article whose public_reactions_count has drifted below its reactions" do
    create(:reaction, reactable: article, user: reactor, category: "like")
    create(:reaction, reactable: article, user: reactor, category: "unicorn")
    create(:reaction, reactable: article, user: reactor, category: "readinglist")
    article.update_columns(public_reactions_count: 1)

    expect { described_class.call(article) }.to change { reactor.reload.reactions_count }.by(-3)
    expect(Article.find_by(id: article.id)).to be_nil
  end

  it "aggregates counter updates and skips per-reaction reactable cache purges" do
    allow(CounterCulture).to receive(:aggregate_counter_updates).and_call_original
    allow(Reactions::BustReactableCacheWorker).to receive(:new)
    create(:reaction, reactable: article, user: reactor, category: "like")

    described_class.call(article)

    expect(CounterCulture).to have_received(:aggregate_counter_updates)
    expect(Reactions::BustReactableCacheWorker).not_to have_received(:new)
  end

  it "schedules removing notifications if there are comments" do
    create(:comment, commentable: article, user: reactor)
    sidekiq_assert_enqueued_with(job: Notifications::RemoveAllWorker) do
      described_class.call(article)
    end
  end

  it "enqueues a delayed deleted-article cache bust and home-page purge for top articles", :aggregate_failures do
    expected_attrs = Articles::BustDeletedArticleCacheWorker.attributes_for(org_article)

    described_class.call(org_article)

    expect(Articles::BustDeletedArticleCacheWorker.jobs).to include(
      hash_including("args" => [expected_attrs]),
    )
    expect(EdgeCache::PurgeByKeyWorker.jobs).to include(
      hash_including("args" => Users::DeleteArticles::HOME_PAGE_PURGE_ARGS),
    )
  end
end
