require "rails_helper"

RSpec.describe "Designing a private homepage", :js do
  let(:member) { create(:user) }

  before do
    FeatureFlag.enable(:profile_studio, FeatureFlag::Actor[member])
    sign_in member
  end

  after { FeatureFlag.remove(:profile_studio) }

  it "saves multiline text at each browser character limit", :aggregate_failures do
    visit profile_draft_path
    click_on "Customize"
    check "Build with me"
    intro = "A\n".ljust(200, "b")
    invitation = "C\n".ljust(160, "d")
    story = "E\n".ljust(280, "f")
    fill_in "Bio", with: intro
    fill_in "What would you like help with?", with: invitation
    fill_in "What happened?", with: story
    click_on "Save private draft"
    expect(page).to have_text("Private draft saved.")
    expect(ProfileDraft.sole).to have_attributes(intro: intro, invitation: invitation, story: story)
  end

  it "lets a new member keep the complete suggestion with one click", :aggregate_failures do
    visit profile_draft_path
    expect(page).to have_css(".studio-pass", text: "@#{member.username}")
    expect(page).to have_no_css(".studio-controls")
    within(".studio-lid") { click_on match: :first }
    expect(page).to have_css(".studio-caption", text: "Decorative sticker")
    click_on "Save private draft"
    expect(page).to have_text("Private draft saved.")
    expect(ProfileDraft.sole.stickers).to match_array(ProfileDraft::STARTER_STICKERS)
    expect(page).to have_css(".studio-pass")
  end

  it "preserves custom text, style and sticker order after a reload", :aggregate_failures do
    visit profile_draft_path
    click_on "Customize"
    find("label", text: "Terminal").click
    find("label", text: "Island sunset").click
    fill_in "Bio", with: "Making synthesizers"
    check "Build with me"
    fill_in "What would you like help with?", with: "Help me tune a filter"
    first_sticker = first(".studio-lid button")[:title]
    find("summary", text: "Selected stickers").click
    find("button[aria-label='Move right: #{first_sticker}']").click
    click_on "Save private draft"
    expect(page).to have_text("Private draft saved.")
    visit profile_draft_path
    expect(page).to have_css(".studio-terminal .studio-intro", text: "Making synthesizers")
    expect(page).to have_css(".studio-block-invite", text: "Help me tune a filter")
    expect(all(".studio-lid button")[1][:title]).to eq(first_sticker)
    expect(ProfileDraft.sole.cover).to eq("coast")
    expect(member.profile.reload.summary).not_to eq("Making synthesizers")
  end

  it "starts with a member's published work and saves their edits privately", :aggregate_failures do
    article = create(:published_article, user: member)
    visit profile_draft_path
    expect(page).to have_css(".studio-preview", text: article.title)
    expect(page).to have_css(".studio-lid > button", count: 6)
    expect(ProfileDraft.count).to eq(0)

    click_on "Customize"
    fill_in "Milestone", with: "First live demo"
    fill_in "What happened?", with: "I made a tiny robot dance."
    find("button[aria-label='Move up: My firsts']").click
    click_on "Save private draft"
    expect(page).to have_text("Private draft saved.")
    visit profile_draft_path
    expect(page).to have_css(".studio-preview", text: "I made a tiny robot dance.")
    expect(ProfileDraft.sole.sections).to eq(%w[article first lid])

    visit "/#{member.username}"
    expect(page).to have_no_text("I made a tiny robot dance.")
  end

  it "does not restore deliberately cleared choices on the next visit", :aggregate_failures do
    visit profile_draft_path
    expect(page).to have_css(".studio-block-first", text: member.created_at.year.to_s)
    expect(page).to have_css(".studio-lid")
    click_on "Customize"
    uncheck "Laptop lid"
    uncheck "My firsts"
    click_on "Save private draft"
    expect(page).to have_text("Private draft saved.")
    visit profile_draft_path
    expect(page).to have_css(".studio-preview")
    expect(page).to have_no_css(".studio-preview .studio-block")
  end
end
