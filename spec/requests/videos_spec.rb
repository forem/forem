require "rails_helper"

RSpec.describe "Videos" do
  let(:unauthorized_user) { create(:user) }
  let(:authorized_user)   { create(:user, created_at: 1.month.ago) }

  before { allow(Settings::General).to receive(:enable_video_upload).and_return(true) }

  describe "GET /videos" do
    it "treats a non-scalar page param as the first page" do
      get "/videos", params: { page: [2] }

      expect(response).to have_http_status(:ok)
    end

    it "shows the video page and only includes articles with video", :aggregate_failures do
      not_video_article = create(:article, user: authorized_user)
      video_article     = create(:article, user: authorized_user)
      video_article.update_columns(
        video: "video",
        video_thumbnail_url: "https://dummyimage.com/240x180.jpg",
        title: "this video",
      )

      get "/videos"
      expect(response.body).to include "#{community_name} on Video"
      expect(response.body).to include video_article.title
      expect(response.body).not_to include not_video_article.title
    end
  end

  describe "GET /t/:tag/videos" do
    it "shows only videos tagged with the specified tag" do
      # Article tagged with javascript should appear
      js_article = create(:article, user: authorized_user, tag_list: ["javascript"])
      js_article.update_columns(
        video: "video",
        video_thumbnail_url: "https://dummyimage.com/240x180.jpg",
        title: "JS video",
      )

      # Article tagged with ruby should not appear
      ruby_article = create(:article, user: authorized_user, tag_list: ["ruby"])
      ruby_article.update_columns(
        video: "video",
        video_thumbnail_url: "https://dummyimage.com/240x180.jpg",
        title: "Ruby video",
      )

      get "/t/javascript/videos"
      expect(response.body).to include js_article.title
      expect(response.body).not_to include ruby_article.title
    end
  end

  describe "GET /videos/new" do
    context "when not authorized" do
      it "redirects non-logged in users" do
        expect { get "/videos/new" }.to raise_error(Pundit::NotAuthorizedError)
      end

      it "redirects logged in users" do
        sign_in unauthorized_user
        expect { get "/videos/new" }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when authorized" do
      it "allows authorized users and exposes client-side max file size validation attributes", :aggregate_failures do
        sign_in authorized_user
        get "/videos/new"
        expect(response.body).to include "Upload Video File"
        expect(response.body).to include 'data-max-file-size-mb="6000"'
        expect(response.body).to include 'data-permitted-file-types="[&quot;video&quot;]"'
      end

      it "exposes a larger max file size for super admins" do
        super_admin = create(:user, :super_admin, created_at: 1.month.ago)
        sign_in super_admin
        get "/videos/new"
        expect(response.body).to include 'data-max-file-size-mb="20000"'
      end
    end
  end

  describe "POST /videos" do
    context "when not authorized" do
      it "redirects non-logged in users" do
        expect { post "/videos" }.to raise_error(Pundit::NotAuthorizedError)
      end

      it "redirects logged in users" do
        sign_in unauthorized_user
        expect { post "/videos" }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when authorized" do
      before { sign_in authorized_user }

      it "redirects to the article's edit page for the logged in user" do
        stub_request(:get, %r{dw71fyauz7yz9\.cloudfront\.net/})
          .to_return(status: 200, body: "", headers: {})

        post "/videos", params: { article: { video: "https://www.something.com/something.mp4" } }
        expect(response).to have_http_status(:found)
      end
    end
  end
end
