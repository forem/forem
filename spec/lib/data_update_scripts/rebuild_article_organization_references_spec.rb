require "rails_helper"
require Rails.root.join(
  "lib/data_update_scripts/20261217150000_rebuild_article_organization_references.rb",
)

RSpec.describe DataUpdateScripts::RebuildArticleOrganizationReferences do
  it "enqueues Articles::BackfillOrganizationReferencesWorker" do
    sidekiq_assert_enqueued_with(job: Articles::BackfillOrganizationReferencesWorker, args: []) do
      described_class.new.run
    end
  end

  it "also resyncs older indexed articles once each, across batch boundaries" do
    stub_const("#{described_class}::BATCH_SIZE", 1)
    articles = create_list(:published_article, 2, :past, past_published_at: 2.years.ago)
    organization = create(:organization)
    articles.product(%w[link mention]).each do |article, source|
      article.organization_references.create!(organization: organization, source: source)
    end
    worker = Articles::SyncOrganizationReferencesWorker
    worker.clear

    described_class.new.run

    expect(worker.jobs.pluck("args")).to match_array(articles.map { |article| [article.id] })
  end
end
