require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Organizations::SaveArticleWorker do
  describe "perform" do
    before_all { RequestStore.clear! }

    let_it_be(:organization, refind: true) { create(:organization) }
    let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:article_ids) do
      create_list(
        :article, 3, user: author, organization: organization, with_tags: false, with_main_image: false
      ).map(&:id)
    end

    let(:worker) { subject }
    let(:articles) { Article.where(id: article_ids).order(:id).to_a }

    describe "save articles with worker" do
      it "refreshes every article's cached organization on a slug change", :aggregate_failures do
        new_slug = "newSlug"
        organization.update!(slug: new_slug)

        expect(described_class.jobs.pluck("args")).to match_array(articles.map { |article| [article.id] })

        sidekiq_perform_enqueued_jobs(only: described_class)

        articles.each do |article|
          article.reload
          expect(article.created_at).not_to eq(article.updated_at)
          expect(article.cached_organization.slug).to eq(organization.slug)
        end
      end

      it "refreshes invalid legacy articles and invalidates caches without outbound video fetches",
         :aggregate_failures do
        legacy_article = articles.first
        long_title = "a" * 200
        legacy_article.update_columns(
          title: long_title,
          body_markdown: "---\ntitle: #{long_title}\npublished: true\n---\n\nBody",
          video: "https://example.com/video.m3u8",
          video_source_url: "https://example.com/video.m3u8",
          video_duration_in_seconds: 0,
        )
        expect(Article.find(legacy_article.id)).not_to be_valid

        allow(HTTParty).to receive(:get)
        allow(EdgeCache::PurgeByKey).to receive(:call)

        organization.update!(slug: "renamed-org")
        sidekiq_perform_enqueued_jobs(only: described_class)

        legacy_article.reload
        expect(legacy_article.path).to eq("/renamed-org/#{legacy_article.slug}")
        expect(legacy_article.cached_organization.slug).to eq("renamed-org")
        expect(legacy_article.created_at).not_to eq(legacy_article.updated_at)
        expect(EdgeCache::PurgeByKey).to have_received(:call).with(legacy_article.record_key)
        expect(Articles::BustCacheWorker.jobs.pluck("args")).to include([legacy_article.id])
        expect(HTTParty).not_to have_received(:get)
      end

      it "ignores missing articles cleanly" do
        expect { worker.perform(-1) }.not_to raise_error
      end
    end
  end
end
