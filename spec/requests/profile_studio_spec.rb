require "rails_helper"

RSpec.describe "Suggested homepages" do
  let(:user) { create(:user) }

  before do
    FeatureFlag.enable(:profile_studio, FeatureFlag::Actor[user])
    sign_in user
  end

  after { FeatureFlag.remove(:profile_studio) }

  def editor
    get profile_draft_path
    JSON.parse(Nokogiri::HTML(response.body).at_css("#profile-studio")["data-studio"])
  end

  it "gives new members a stable page without claiming posts, work or awards", :aggregate_failures do
    result = editor
    starter = result.fetch("starter")
    expect(result["fresh"]).to be(true)
    expect(starter["stickers"]).to match_array(ProfileDraft::STARTER_STICKERS)
    expect(result.fetch("decorations")).to include("duck", "mug", "sprout", "disk")
    expect(starter["sections"]).to eq(%w[lid first])
    expect(starter["story"]).to include(user.created_at.year.to_s)
    expect(starter["article_id"]).to be_nil
    expect(result["projects"]).to be_empty
    expect(result["badges"]).to be_empty
    expect(editor["starter"]).to eq(starter)
    expect(ProfileDraft.count).to eq(0)
  end

  it "prefers a pinned post and only suggests the owner's own badges", :aggregate_failures do
    article = create(:published_article, user: user)
    create(:profile_pin, profile: user, pinnable: article)
    create_list(:published_article, 2, user: user)
    badge = create(:badge_achievement, user: user).badge
    create(:badge_achievement)
    starter = editor.fetch("starter")
    expect(starter["theme"]).to eq("journal")
    expect(starter["article_id"]).to eq(article.id)
    expect(starter["sections"]).to include("article", "writing")
    expect(starter["stickers"].grep(/^badge-/)).to eq(["badge-#{badge.id}"])
  end

  it "limits project suggestions to the member's featured repositories", :aggregate_failures do
    repo = create(:github_repo, user: user)
    create(:github_repo, user: user, featured: false)
    create(:github_repo)
    result = editor
    expect(result["projects"].pluck("name")).to eq([repo.name])
    expect(result["starter"]["theme"]).to eq("terminal")
    expect(result["starter"]["sections"].first).to eq("projects")
  end

  it "only suggests populated display fields, without markup", :aggregate_failures do
    field = create(:profile_field, label: "Learning", display_area: :left_sidebar)
    user.profile.update!(summary: "I draw maps.", data: { field.attribute_name => "<em>GIS</em>", "other" => "Extra" })
    result = editor
    expect(result["about"]).to eq([%w[Learning GIS]])
    expect(result["starter"]["sections"]).to include("about")
    expect(result["starter"]["intro"]).to eq("I draw maps.")
  end

  it "returns plain text for display fields and badge captions", :aggregate_failures do
    field = create(:profile_field, label: "Learning", display_area: :left_sidebar)
    user.profile.update!(data: { field.attribute_name => "<em>HTML &amp; CSS</em>" })
    badge = create(:badge, description: "<strong>R&D</strong> &lt;3")
    create(:badge_achievement, user: user, badge: badge)
    result = editor
    expect(result["about"]).to eq([["Learning", "HTML & CSS"]])
    expect(result["badges"].sole.last).to eq("R&D <3")
  end

  it "stops suggesting a withdrawn post or badge without changing a saved draft", :aggregate_failures do
    article = create(:published_article, user: user)
    award = create(:badge_achievement, user: user)
    draft = ProfileDraft.create!(user: user, article: article, stickers: ["badge-#{award.badge_id}"])
    article.update!(published: false)
    award.destroy!
    result = editor
    expect(result["articles"]).to be_empty
    expect(result["badges"]).to be_empty
    expect(result["draft"]["stickers"]).to eq(draft.stickers)
    expect(draft.reload.article_id).to eq(article.id)
  end

  it "does not use archived or future posts", :aggregate_failures do
    create(:published_article, user: user, archived: true)
    create(:published_article, user: user).update_column(:published_at, 1.day.from_now)
    expect(editor["articles"]).to be_empty
    expect(editor["details"]).to be_empty
  end

  it "does not overwrite the newer version from another tab", :aggregate_failures do
    patch profile_draft_path, params: { revision: "new", profile_draft: { intro: "Original" } }
    previous = ProfileDraft.sole.revision
    patch profile_draft_path, params: { revision: previous, profile_draft: { intro: "New copy" } }
    patch profile_draft_path, params: { revision: previous, profile_draft: { intro: "Other tab" } }
    expect(response).to have_http_status(:conflict)
    expect(response.body).to include("Other tab")
    expect(ProfileDraft.sole.intro).to eq("New copy")
  end

  it "keeps a saved blank layout even when new work appears", :aggregate_failures do
    patch profile_draft_path, params: { profile_draft: { sections: [""], intro: "", cover: "hills" } }
    create(:published_article, user: user)
    result = editor
    expect(result["fresh"]).to be(false)
    expect(result["draft"]).to include("sections" => [], "intro" => "", "cover" => "hills", "article_id" => nil)
  end
end
