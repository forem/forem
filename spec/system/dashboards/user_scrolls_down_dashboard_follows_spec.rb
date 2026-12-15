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

  def scroll_and_assert_all_loaded(path, expected_follow_id:)
    visit path
    page.execute_script("window.scrollTo(0, 100000)")
    expect(page).to have_css("#follows-#{expected_follow_id}")
    page.assert_selector('div[id^="follows"]', count: total_records)
  end

  it "scrolls through followers and followed tags, users, organizations, and podcasts in one session",
     :aggregate_failures do
    users.first.update!(name: '<b class="formatted-name">Ada & Co</b>')
    older_follow = create(:follow, follower: users.first, followable: user, created_at: 1.day.ago)
    users.drop(1).each { |u| create(:follow, follower: u, followable: user) }

    # Simulate both entity-encoded text from strip_tags and raw HTML that sanitize would permit
    tags.first.update_columns(short_summary: 'HTML &amp; CSS <b class="injected-tag">tips</b>')
    older_tag_follow = create(:follow, follower: user, followable: tags.first, created_at: 1.day.ago,
                                       explicit_points: 0)
    tags.drop(1).each { |tag| create(:follow, follower: user, followable: tag) }

    older_user_follow = create(:follow, follower: user, followable: users.first, created_at: 1.day.ago)
    users.drop(1).each { |u| create(:follow, follower: user, followable: u) }

    older_org_follow = create(:follow, follower: user, followable: organizations.first, created_at: 1.day.ago)
    organizations.drop(1).each { |organization| create(:follow, follower: user, followable: organization) }

    older_podcast_follow = create(:follow, follower: user, followable: podcasts.first, created_at: 1.day.ago)
    podcasts.drop(1).each { |podcast| create(:follow, follower: user, followable: podcast) }

    scroll_and_assert_all_loaded(
      "/dashboard/user_followers?per_page=#{default_per_page}",
      expected_follow_id: older_follow.id,
    )
    within("#follows-#{older_follow.id}") do
      expect(page).to have_text('<b class="formatted-name">Ada & Co</b>')
      expect(page).to have_no_css("b.formatted-name")
    end

    scroll_and_assert_all_loaded(
      dashboard_following_tags_path(per_page: default_per_page),
      expected_follow_id: older_tag_follow.id,
    )
    within("#follows-#{older_tag_follow.id}") do
      expect(page).to have_text('HTML & CSS <b class="injected-tag">tips</b>')
      expect(page).to have_no_text("HTML &amp; CSS")
      expect(page).to have_no_css("b.injected-tag")
    end

    scroll_and_assert_all_loaded(
      dashboard_following_users_path(per_page: default_per_page),
      expected_follow_id: older_user_follow.id,
    )
    scroll_and_assert_all_loaded(
      dashboard_following_organizations_path(per_page: default_per_page),
      expected_follow_id: older_org_follow.id,
    )
    scroll_and_assert_all_loaded(
      dashboard_following_podcasts_path(per_page: default_per_page),
      expected_follow_id: older_podcast_follow.id,
    )
    podcasts.each do |podcast|
      expect(page).to have_link(nil, href: "/#{podcast.path}")
    end
  end
end
