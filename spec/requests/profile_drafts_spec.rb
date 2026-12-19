require "rails_helper"

RSpec.describe "Profile studio" do
  let(:user) { create(:user) }
  let(:article) { create(:published_article, user: user) }
  let(:badge) { create(:badge_achievement, user: user).badge }
  let(:attributes) do
    { theme: "journal", milestone: "First demo", story: "We made it work!",
      article_id: article.id, stickers: ["", "code", "badge-#{badge.id}"], sections: %w[article lid first] }
  end

  def studio
    JSON.parse(Nokogiri::HTML(response.body).at_css("#profile-studio")["data-studio"])
  end

  before { FeatureFlag.add(:profile_studio) }
  after { FeatureFlag.remove(:profile_studio) }

  it "requires a signed-in user" do
    get profile_draft_path
    expect(response).to have_http_status(:redirect)
  end

  it "gates both reading and writing", :aggregate_failures do
    sign_in user
    get profile_draft_path
    expect(response).to have_http_status(:not_found)
    patch profile_draft_path, params: { profile_draft: attributes }
    expect(response).to have_http_status(:not_found)
    expect(ProfileDraft.count).to eq(0)
  end

  context "with access" do
    before do
      FeatureFlag.enable(:profile_studio, FeatureFlag::Actor[user])
      sign_in user
    end

    it "offers only the owner's published work and earned badges without creating a draft", :aggregate_failures do
      create(:unpublished_article, user: user)
      create(:published_article)
      create(:badge_achievement)
      article
      badge
      get profile_draft_path
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(studio["articles"]).to eq([[article.id, article.title]])
      expect(studio["badges"].map(&:first)).to eq(["badge-#{badge.id}"])
      expect(ProfileDraft.count).to eq(0)
    end

    it "removes unavailable options on the next edit", :aggregate_failures do
      patch profile_draft_path, params: { profile_draft: attributes }
      article.update!(published: false)
      user.badge_achievements.destroy_all
      get profile_draft_path
      expect(studio["articles"]).to be_empty
      expect(studio["badges"]).to be_empty
      patch profile_draft_path, params: { profile_draft: attributes }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "persists the owner's choices, not the supplied user id or public profile", :aggregate_failures do
      other = create(:user)
      patch profile_draft_path, params: { profile_draft: attributes.merge(user_id: other.id) }
      expect(response).to redirect_to(profile_draft_path)
      follow_redirect!
      expect(studio["draft"]).to include("theme" => "journal", "article_id" => article.id,
                                         "sections" => %w[article lid first],
                                         "stickers" => ["code", "badge-#{badge.id}"])
      expect(ProfileDraft.sole.user).to eq(user)
      get "/#{user.username}"
      expect(response.body).not_to include(attributes[:story])
      sign_out user
      sign_in other
      FeatureFlag.enable(:profile_studio, FeatureFlag::Actor[other])
      get profile_draft_path
      expect(studio["draft"]["story"]).to be_nil
    end

    it "can clear the last section, sticker and post", :aggregate_failures do
      patch profile_draft_path, params: { profile_draft: attributes }
      patch profile_draft_path, params: { profile_draft: { sections: [""], stickers: [""], article_id: "" } }
      expect(ProfileDraft.sole).to have_attributes(sections: [], stickers: [], article_id: nil)
    end

    it "rejects another person's post and unearned badges independently", :aggregate_failures do
      patch profile_draft_path, params: { profile_draft: { article_id: create(:published_article).id } }
      expect(response).to have_http_status(:unprocessable_entity)
      patch profile_draft_path, params: { profile_draft: { stickers: ["badge-#{create(:badge).id}"] } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ProfileDraft.count).to eq(0)
    end

    it "rejects invalid settings without overwriting the last save", :aggregate_failures do
      patch profile_draft_path, params: { profile_draft: attributes }
      patch profile_draft_path, params: { profile_draft: { theme: "other", story: "x" * 281, sections: %w[lid lid] } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ProfileDraft.sole.story).to eq(attributes[:story])
    end
  end
end
