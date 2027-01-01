require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SyncWebpageReferencesWorker do
  describe "#perform" do
    subject(:worker) { described_class.new }

    let_it_be(:article, refind: true) do
      RequestStore.clear!
      create(:article, body_markdown: "---\ntitle: My article\n---\n\nA link to https://example.com/page")
    end

    before do
      allow(WebpageExtractor).to receive(:extract).and_return(["https://example.com/page", "https://test.com/other"])
      allow(LinkedDomains::UpdateScoreWorker).to receive(:perform_async)
    end

    it "creates domains and references for extracted URLs" do
      expect do
        worker.perform("Article", article.id)
      end.to change(LinkedDomain, :count).by(2)
        .and change(WebpageReference, :count).by(2)

      expect(LinkedDomain.pluck(:host)).to include("example.com", "test.com")
    end

    it "clears old references before inserting new ones" do
      # Setup old reference
      domain = LinkedDomain.create!(host: "old.com")
      WebpageReference.create!(record: article, linked_domain: domain, url: "https://old.com/page")

      expect do
        worker.perform("Article", article.id)
      end.to change(WebpageReference, :count).from(1).to(2)

      expect(article.webpage_references.pluck(:url)).not_to include("https://old.com/page")
    end

    it "triggers LinkedDomains::UpdateScoreWorker for old and new domains" do
      domain_old = LinkedDomain.create!(host: "old.com")
      WebpageReference.create!(record: article, linked_domain: domain_old, url: "https://old.com/page")

      worker.perform("Article", article.id)

      domain_new1 = LinkedDomain.find_by(host: "example.com")
      domain_new2 = LinkedDomain.find_by(host: "test.com")

      expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(domain_old.id)
      expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(domain_new1.id)
      expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(domain_new2.id)
    end

    it "skips invalid or blank URLs without failing" do
      allow(WebpageExtractor).to receive(:extract).and_return(["https://", "https://example.com/page"])

      expect do
        worker.perform("Article", article.id)
      end.to change(LinkedDomain, :count).by(1)
        .and change(WebpageReference, :count).by(1)

      expect(LinkedDomain.pluck(:host)).to include("example.com")
      expect(LinkedDomain.pluck(:host)).not_to include("")
    end

    it "does nothing if the record does not exist" do
      expect do
        worker.perform("Article", -1)
      end.not_to change(WebpageReference, :count)
    end

    it "resolves existing and duplicate hosts in bulk without redundant inserts" do
      article_id = article.id
      existing = LinkedDomain.create!(host: "example.com")
      urls = ["https://example.com/a", "https://EXAMPLE.COM/b", "https://example.com/c"]
      allow(WebpageExtractor).to receive(:extract).and_return(urls)

      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        queries << payload[:sql] if payload[:name] != "SCHEMA" && payload[:sql].include?('"linked_domains"')
      end

      expect do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.new.perform("Article", article_id)
        end
      end.not_to change(LinkedDomain, :count)

      expect(queries.size).to eq(1)
      expect(queries.first).to start_with("SELECT")
      expect(article.webpage_references.pluck(:linked_domain_id, :url)).to match_array(
        urls.map { |url| [existing.id, url] },
      )
      expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(existing.id).once
    end

    it "resolves hosts created concurrently when insert_all skips a conflict" do
      allow(WebpageExtractor).to receive(:extract).and_return(["https://raced.example.com/page"])
      raced_domain = nil
      allow(LinkedDomain).to receive(:insert_all) do |_rows, **_kwargs|
        raced_domain = LinkedDomain.create!(host: "raced.example.com")
        ActiveRecord::Result.empty
      end

      described_class.new.perform("Article", article.id)

      expect(article.webpage_references.pluck(:linked_domain_id)).to eq([raced_domain.id])
      expect(LinkedDomains::UpdateScoreWorker).to have_received(:perform_async).with(raced_domain.id)
    end
  end
end
