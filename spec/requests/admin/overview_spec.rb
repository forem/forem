require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin" do
  before_all { RequestStore.clear! }

  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  before do
    sign_in super_admin
    allow(FeatureFlag).to receive(:enabled?).and_call_original
  end

  describe "Notices" do
    it "hides the drift notice when deployed recently and renders activity statistics cards", :aggregate_failures do
      allow(ForemInstance).to receive(:deployed_at).and_return(9.days.ago)
      get admin_path

      expect(response.body).not_to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("Activity Statistics", "Published Posts", "Comments", "Public Reactions",
                                       "New Users")
    end

    it "shows neutral notice if deployed at is over 10 days ago" do
      allow(ForemInstance).to receive(:deployed_at).and_return(11.days.ago)
      get admin_path

      expect(response.body).to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("this deployment is starting to drift")
      expect(response.body).not_to include("crayons-notice--warning")
      expect(response.body).not_to include("crayons-notice--danger")
    end

    it "shows warning notice if deployed at is over three weeks ago" do
      allow(ForemInstance).to receive(:deployed_at).and_return(4.weeks.ago)
      get admin_path

      expect(response.body).to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("If you stay out of date for too long")
      expect(response.body).to include("crayons-notice--warning")
    end

    it "shows danger notice if deployed at is over six weeks ago" do
      allow(ForemInstance).to receive(:deployed_at).and_return(7.weeks.ago)
      get admin_path

      expect(response.body).to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("If you stay out of date for too long")
      expect(response.body).to include("crayons-notice--danger")
    end

    it "shows major drift caution notice if deployed at is over 12 weeks ago" do
      allow(ForemInstance).to receive(:deployed_at).and_return(13.weeks.ago)
      get admin_path

      expect(response.body).to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("Caution: Major deployment drift detected.")
      expect(response.body).to include("as soon as possible")
      expect(response.body).to include("crayons-notice--danger")
    end

    it "parses string ISO8601 timestamps from ForemInstance.deployed_at" do
      allow(ForemInstance).to receive(:deployed_at).and_return(4.weeks.ago.iso8601)
      get admin_path

      expect(response.body).to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("crayons-notice--warning")
    end

    it "renders the drift notice across other admin pages" do
      allow(ForemInstance).to receive(:deployed_at).and_return(4.weeks.ago)
      get admin_config_path

      expect(response.body).to include('data-testid="deployment-drift-notice"')
      expect(response.body).to include("crayons-notice--warning")
    end
  end

  describe "Last deployed and Latest Commit ID card" do
    before do
      ForemInstance.instance_variable_set(:@deployed_at, nil)
    end

    after do
      ForemInstance.instance_variable_set(:@deployed_at, nil)
    end

    it "shows the correct value if the Last deployed time is available" do
      stub_const("ENV", ENV.to_h.merge("HEROKU_RELEASE_CREATED_AT" => "Some date"))

      get admin_path

      expect(response.body).to include(ENV.fetch("HEROKU_RELEASE_CREATED_AT", nil))
    end
  end

  describe "GET /admin/stats" do
    it "returns stats for 7, 30, 90 days and defaults to 7 days for invalid period values", :aggregate_failures do
      super_admin.update_columns(created_at: 100.days.ago, registered_at: 100.days.ago)

      user = create(:user, :without_profile, profile_image: nil, created_at: 10.days.ago, registered_at: 10.days.ago)
      article_opts = { user: user, with_tags: false, with_main_image: false }

      article1 = create(:article, :past, past_published_at: 3.days.ago, **article_opts)
      article2 = create(:article, :past, past_published_at: 5.days.ago, **article_opts)
      create(:article, :past, past_published_at: 15.days.ago, **article_opts)
      create(:article, :past, past_published_at: 50.days.ago, **article_opts)
      create(:article, :past, past_published_at: 100.days.ago, **article_opts)
      create(:comment, commentable: article1, created_at: 2.days.ago, user: user)
      create(:reaction, reactable: article2, created_at: 4.days.ago, user: user)
      create(:user, :without_profile, profile_image: nil, created_at: 1.day.ago, registered_at: 1.day.ago)

      get admin_stats_path
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "published_posts" => 2, "comments" => 1, "public_reactions" => 1, "new_users" => 1, "period" => 7,
      )

      get admin_stats_path, params: { period: 30 }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("published_posts" => 3, "period" => 30)

      get admin_stats_path, params: { period: 90 }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("published_posts" => 4, "period" => 90)

      get admin_stats_path, params: { period: 999 }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("published_posts" => 2, "period" => 7)
    end

    it "caches stats per period to avoid repeating aggregate count queries", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stats_service = instance_double(Admin::StatsData, call: {
                                        published_posts: 4,
                                        comments: 9,
                                        public_reactions: 12,
                                        new_users: 3,
                                        period: 7
                                      })
      allow(Admin::StatsData).to receive(:new).with(7).and_return(stats_service)

      get admin_stats_path
      get admin_stats_path

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["published_posts"]).to eq(4)
      expect(Admin::StatsData).to have_received(:new).with(7).once
    end
  end
end
