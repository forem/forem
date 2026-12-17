require "rails_helper"

RSpec.describe Articles::BackfillOrganizationReferencesWorker, type: :worker do
  let(:organization) { create(:organization, articles_count: 1) }

  include_examples "#enqueues_on_correct_queue", "low_priority", 1

  it "rebuilds references for recent articles and continues after a full batch" do
    stub_const("#{described_class}::BATCH_SIZE", 1)
    older, newer = Array.new(2) { create(:published_article, body_markdown: "Thanks @#{organization.slug}") }

    sidekiq_assert_enqueued_with(job: described_class, args: [newer.id, 180]) do
      described_class.new.perform
    end

    expect(newer.organization_references.pluck(:organization_id)).to eq([organization.id])
    expect(older.organization_references).to be_empty
  end

  it "skips articles published before the window" do
    article = create(:published_article, body_markdown: "Thanks @#{organization.slug}")
    article.update_column(:published_at, 2.years.ago)

    described_class.new.perform

    expect(article.organization_references).to be_empty
  end
end
