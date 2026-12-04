require "rails_helper"

RSpec.describe "Infinite scroll on dashboard", :js do
  let(:default_per_page) { 2 }
  let(:total_records) { default_per_page + 1 }
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:users) { create_list(:user, total_records, :without_profile, profile_image: nil) }
  let(:tags) { create_list(:tag, total_records) }
  let(:organizations) { create_list(:organization, total_records) }
  let(:podcasts) { create_list(:podcast, total_records) }

  before do
    sign_in user
  end

  context "when /dashboard/user_followers is visited" do
    let(:older_follow) do
      users.first.update!(name: '<b class="formatted-name">Ada & Co</b>')
      create(:follow, follower: users.first, followable: user, created_at: 1.day.ago)
    end

    before do
      older_follow
      users.drop(1).each { |u| create(:follow, follower: u, followable: user) }

      visit "/dashboard/user_followers?per_page=#{default_per_page}"
    end

    it "scrolls through all followers and escapes HTML characters in follower names", :aggregate_failures do
      page.execute_script("window.scrollTo(0, 100000)")
      page.assert_selector('div[id^="follows"]', count: total_records)
      within("#follows-#{older_follow.id}") do
        expect(page).to have_text('<b class="formatted-name">Ada & Co</b>')
        expect(page).to have_no_css("b.formatted-name")
      end
    end
  end

  context "when /dashboard/following_tags is visited" do
    let(:older_tag_follow) do
      # Simulate both entity-encoded text from strip_tags and raw HTML that sanitize would permit
      tags.first.update_columns(short_summary: 'HTML &amp; CSS <b class="injected-tag">tips</b>')
      create(:follow, follower: user, followable: tags.first, created_at: 1.day.ago, explicit_points: 0)
    end

    before do
      older_tag_follow
      tags.drop(1).each { |tag| create(:follow, follower: user, followable: tag) }

      visit dashboard_following_tags_path(per_page: default_per_page)
    end

    it "scrolls through all tags and renders summaries without double-escaping or executing HTML",
       :aggregate_failures do
      page.execute_script("window.scrollTo(0, 100000)")
      page.assert_selector('div[id^="follows"]', count: total_records)
      within("#follows-#{older_tag_follow.id}") do
        expect(page).to have_text('HTML & CSS <b class="injected-tag">tips</b>')
        expect(page).to have_no_text("HTML &amp; CSS")
        expect(page).to have_no_css("b.injected-tag")
      end
    end
  end

  context "when /dashboard/following_users is visited" do
    before do
      users.each do |u|
        create(:follow, follower: user, followable: u)
      end

      visit dashboard_following_users_path(per_page: default_per_page)
    end

    it "scrolls through all users" do
      page.execute_script("window.scrollTo(0, 100000)")
      page.assert_selector('div[id^="follows"]', count: total_records)
    end
  end

  context "when /dashboard/following_organizations is visited" do
    before do
      organizations.each do |organization|
        create(:follow, follower: user, followable: organization)
      end

      visit dashboard_following_organizations_path(per_page: default_per_page)
    end

    it "scrolls through all organizations" do
      page.execute_script("window.scrollTo(0, 100000)")
      page.assert_selector('div[id^="follows"]', count: total_records)
    end
  end

  context "when /dashboard/following_podcasts is visited" do
    before do
      podcasts.each do |podcast|
        create(:follow, follower: user, followable: podcast)
      end
      visit dashboard_following_podcasts_path(per_page: default_per_page)

      page.execute_script("window.scrollTo(0, 100000)")
    end

    it "scrolls through all podcasts and shows working links", :aggregate_failures do
      page.assert_selector('div[id^="follows"]', count: total_records)
      podcasts.each do |podcast|
        expect(page).to have_link(nil, href: "/#{podcast.path}")
      end
    end
  end
end
