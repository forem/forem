require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::UpdatePageViewsWorker, type: :worker do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:unpublished_article, refind: true) do
    create(:article, user: author, published: false, published_at: nil, with_tags: false, with_main_image: false)
  end

  let(:worker) { described_class.new }

  context "when the article is unpublished" do
    subject(:perform) { worker.perform(article_id: unpublished_article.id) }

    it "does not create a page view" do
      expect { perform }.not_to change(PageView, :count)
    end
  end

  context "when the article is published and written by the given user" do
    subject(:perform) { worker.perform(article_id: article.id, user_id: article.user_id) }

    it "does not create a page view" do
      expect { perform }.not_to change(PageView, :count)
    end
  end

  context "when the article id is invalid" do
    let(:article_id) { :no_article_with_this_id }

    it "exits gracefully" do
      expect { worker.perform(article_id: article_id) }.not_to raise_error
    end

    it "does not attempt to create a page view for an invalid article" do
      allow(PageView).to receive(:create!)

      worker.perform(article_id: article_id)

      expect(PageView).not_to have_received(:create!)
    end
  end

  context "when the article exists" do
    context "when the referrer is Google" do
      let(:referrer) { "https://www.google.com/" }

      it "creates a page view" do
        expect do
          worker.perform("article_id" => article.id,
                         "user_id" => user.id,
                         "referrer" => referrer)
        end.to change(PageView, :count).by(1)
      end

      it "calls UpdateOrganicPageViewsWorker" do
        allow(Articles::UpdateOrganicPageViewsWorker).to receive(:perform_at)

        worker.perform("article_id" => article.id,
                       "user_id" => user.id,
                       "referrer" => referrer)

        expect(Articles::UpdateOrganicPageViewsWorker).to have_received(:perform_at).with(
          be_within(2.seconds).of(25.minutes.from_now), article.id
        )
      end
    end

    context "when the referrer is not Google" do
      let(:referrer) { "https://www.otherwebsite.com/" }

      it "creates a page view" do
        expect do
          worker.perform("article_id" => article.id,
                         "user_id" => user.id,
                         "referrer" => referrer)
        end.to change(PageView, :count).by(1)
      end

      it "does not call UpdateOrganicPageViewsWorker" do
        allow(Articles::UpdateOrganicPageViewsWorker).to receive(:perform_at)

        worker.perform("article_id" => article.id,
                       "user_id" => user.id,
                       "referrer" => referrer)

        expect(Articles::UpdateOrganicPageViewsWorker).not_to have_received(:perform_at)
      end
    end

    it "selects only required article columns instead of loading full article text" do
      allow(Article).to receive(:select).and_call_original
      worker.perform("article_id" => article.id, "user_id" => user.id)
      expect(Article).to have_received(:select).with(:id, :published, :published_at, :user_id)
    end

    it "increments page_views_count atomically without summing historical page_views", :aggregate_failures do
      queries = []
      callback = lambda { |_name, _started, _finished, _unique_id, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        worker.perform("article_id" => article.id, "user_id" => user.id)
        worker.perform("article_id" => article.id, "counts_for_number_of_views" => 10)
      end

      expect(article.reload.page_views_count).to eq(11)
      expect(queries).to all(satisfy { |sql| !(sql.include?('"page_views"') && sql.match?(/SUM\s*\(/i)) })
      expect(queries).to include(
        a_string_matching(/UPDATE "articles" SET "page_views_count" = COALESCE\("page_views_count", 0\) \+/),
      )
    end

    it "does not change page_views_count when counts_for_number_of_views is non-positive", :aggregate_failures do
      article.update_column(:page_views_count, 5)
      allow(Articles::UpdateOrganicPageViewsWorker).to receive(:perform_at)

      worker.perform("article_id" => article.id, "counts_for_number_of_views" => 0,
                     "referrer" => described_class::GOOGLE_REFERRER)
      worker.perform("article_id" => article.id, "counts_for_number_of_views" => nil)

      expect(article.reload.page_views_count).to eq(5)
      expect(Articles::UpdateOrganicPageViewsWorker).to have_received(:perform_at).once
    end

    it "does not increment page_views_count when page view creation fails with RecordNotUnique" do
      allow(PageView).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique)

      expect { worker.perform("article_id" => article.id, "user_id" => user.id) }
        .not_to change { article.reload.page_views_count }
    end

    it "rolls back page view creation when updating page_views_count fails", :aggregate_failures do
      allow(Articles::UpdateOrganicPageViewsWorker).to receive(:perform_at)
      allow(Article).to receive(:update_counters).and_raise(ActiveRecord::QueryCanceled, "statement timeout")

      expect do
        worker.perform("article_id" => article.id,
                       "counts_for_number_of_views" => 10,
                       "referrer" => described_class::GOOGLE_REFERRER)
      end.to raise_error(ActiveRecord::QueryCanceled)

      expect(article.page_views.count).to eq(0)
      expect(article.reload.page_views_count).to eq(0)
      expect(Articles::UpdateOrganicPageViewsWorker).not_to have_received(:perform_at)

      allow(Article).to receive(:update_counters).and_call_original
      worker.perform("article_id" => article.id, "user_id" => user.id)

      expect(article.reload.page_views_count).to eq(1)
      expect(article.page_views.sum(:counts_for_number_of_views)).to eq(1)
    end
  end

  context "when filtering bot user agents" do
    it "does not create a page view for a crawler whose UA contains 'bot'" do
      expect do
        worker.perform("article_id" => article.id, "user_agent" => "Mozilla/5.0 (compatible; GPTBot/1.2)")
      end.not_to change(PageView, :count)
    end

    it "does not create a page view for a crawler whose UA lacks 'bot'" do
      expect do
        worker.perform("article_id" => article.id,
                       "user_agent" => "Mozilla/5.0 (compatible; Bytespider; spider-feedback@bytedance.com)")
      end.not_to change(PageView, :count)
    end

    it "does not create a page view for a crawler whose name only ends in 'bot'" do
      expect do
        worker.perform("article_id" => article.id,
                       "user_agent" => "Mozilla/5.0 (compatible; AhrefsBot/7.0; +http://ahrefs.com/robot/)")
      end.not_to change(PageView, :count)
    end

    it "creates a page view for a human on a CUBOT phone" do
      cubot_ua = "Mozilla/5.0 (Linux; Android 7.0; CUBOT KING KONG Build/NRD90M; wv) " \
                 "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/83.0.4103.96 Mobile Safari/537.36"
      expect do
        worker.perform("article_id" => article.id, "user_agent" => cubot_ua)
      end.to change(PageView, :count).by(1)
    end

    it "creates a page view for a human browser UA" do
      human_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " \
                 "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
      expect do
        worker.perform("article_id" => article.id, "user_agent" => human_ua)
      end.to change(PageView, :count).by(1)
    end
  end

  context "when no article id is provided (global page view)" do
    let(:region) { "US-CA" }

    it "creates a page view with viewable and region" do
      expect do
        worker.perform("viewable_type" => "User",
                       "viewable_id" => user.id,
                       "region" => region)
      end.to change(PageView, :count).by(1)

      page_view = PageView.last
      expect(page_view.viewable).to eq(user)
      expect(page_view.region).to eq(region)
      expect(page_view.article_id).to be_nil
    end
  end
end
