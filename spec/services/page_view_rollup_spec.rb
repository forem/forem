require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe PageViewRollup, type: :service do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article1, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:article2, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:user1, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }

  def days_ago_as_range(num)
    (Date.current - num.days).all_day
  end

  it "fails if new attributes would be lost" do
    attributes_considered = described_class::ATTRIBUTES_PRESERVED + described_class::ATTRIBUTES_DESTROYED
    expect(PageView.column_names.map(&:to_sym)).to match_array(attributes_considered)
  end

  context "when compacting many rows" do
    it "does not compact signed-in user's views" do
      user_view1 = create(:page_view, article: article1, user: user1, created_at: 2.days.ago)
      user_view2 = create(:page_view, article: article1, user: user1, created_at: 2.days.ago)
      rando_view1 = create(:page_view, article: article1, user: nil, created_at: 2.days.ago)
      rando_view2 = create(:page_view, article: article1, user: nil, created_at: 2.days.ago)

      expect do
        described_class.rollup(2.days.ago)
      end.to change(PageView, :count).from(4).to(3)

      expect(user_view1.reload).to be_persisted
      expect(user_view2.reload).to be_persisted
      expect(PageView.where(id: [rando_view1.id, rando_view2.id])).to be_empty
    end

    it "compacts by the hour" do
      [[1, 59], [1, 0], [3, 0], [3, 1], [3, 2]].each do |hour, min|
        create(:page_view, article: article1, user: nil, created_at: 2.days.ago.change(hour: hour, min: min))
      end

      expect do
        described_class.rollup(2.days.ago)
      end.to change(PageView, :count).from(5).to(2)

      results_plucked = PageView.where(created_at: days_ago_as_range(2))
        .pluck(:article_id, :user_id, :counts_for_number_of_views, :time_tracked_in_seconds)

      expect(results_plucked).to contain_exactly(
        [article1.id, nil, 2, 30],
        [article1.id, nil, 3, 45],
      )
    end

    it "does not compact views outside of the same hour" do
      now = Time.current
      PageView.insert_all!(
        Array.new(24) do |hour|
          { article_id: article1.id, user_id: nil, created_at: 2.days.ago.change(hour: hour), updated_at: now }
        end,
      )

      expect do
        described_class.rollup(2.days.ago)
      end.not_to change(PageView, :count)
    end

    it "does not compact views with different viewable attributes" do
      create(:page_view, article: article1, user: nil, created_at: 2.days.ago,
                         viewable_type: "User", viewable_id: user1.id)
      create(:page_view, article: article1, user: nil, created_at: 2.days.ago,
                         viewable_type: "User", viewable_id: user1.id)
      create(:page_view, article: article1, user: nil, created_at: 2.days.ago,
                         viewable_type: "User", viewable_id: user2.id)

      expect do
        described_class.rollup(2.days.ago)
      end.to change(PageView, :count).from(3).to(2)
    end
  end

  it "only compacts views of the same article" do
    create(:page_view, article: article1, user: nil, created_at: 2.days.ago)
    create(:page_view, article: article1, user: nil, created_at: 2.days.ago)
    create(:page_view, article: article2, user: nil, created_at: 2.days.ago)
    create(:page_view, article: article2, user: nil, created_at: 2.days.ago)

    expect do
      described_class.rollup(2.days.ago)
    end.to change(PageView, :count).from(4).to(2)
    expect(PageView.pluck(:article_id,
                          :counts_for_number_of_views)).to contain_exactly([article1.id, 2], [article2.id, 2])
  end

  it "returns newly compacted records, is idempotent on reruns, and returns [] for empty dates" do
    target_date = 2.days.ago
    create(:page_view, article: article1, user: nil, created_at: target_date.change(hour: 4, min: 10))
    create(:page_view, article: article1, user: nil, created_at: target_date.change(hour: 4, min: 20))

    compacted = described_class.rollup(target_date)
    expect(compacted.size).to eq(1)
    expect(compacted.first).to be_a(PageView)
    expect(compacted.first.counts_for_number_of_views).to eq(2)

    expect(described_class.rollup(target_date)).to eq([])
    expect(described_class.rollup(5.days.ago)).to eq([])
  end

  it "acquires a per-hour pg_advisory_xact_lock during rollup" do
    target_date = 2.days.ago
    expected_hour = target_date.to_datetime.beginning_of_day.change(hour: 0)
    expected_key = Zlib.crc32("page_view_rollup:#{expected_hour.to_i}")

    allow(PageView.connection).to receive(:execute).and_call_original

    described_class.rollup(target_date)

    expect(PageView.connection).to have_received(:execute)
      .with("SELECT pg_advisory_xact_lock(#{expected_key})")
  end

  it "does not enqueue UpdateArticleActivityWorker during compaction" do
    create(:page_view, article: article1, user: nil, created_at: 2.days.ago)
    create(:page_view, article: article1, user: nil, created_at: 2.days.ago)
    allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)

    described_class.rollup(2.days.ago)

    expect(Articles::UpdateArticleActivityWorker).not_to have_received(:perform_async)
  end

  it "deletes compacted source rows in bounded batches" do
    stub_const("PageViewRollup::DELETE_BATCH_SIZE", 2)
    target_hour = 2.days.ago.change(hour: 6, min: 15)
    3.times { create(:page_view, article: article1, user: nil, created_at: target_hour) }
    2.times { create(:page_view, article: article2, user: nil, created_at: target_hour) }

    delete_queries = []
    callback = lambda do |*, payload|
      delete_queries << payload[:sql] if payload[:sql].start_with?('DELETE FROM "page_views"')
    end

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      described_class.rollup(target_hour)
    end

    expect(delete_queries.size).to eq(3)
    expect(PageView.pluck(:article_id, :counts_for_number_of_views))
      .to contain_exactly([article1.id, 3], [article2.id, 2])
  end
end
