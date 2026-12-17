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
end
