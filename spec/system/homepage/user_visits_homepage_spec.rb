require "rails_helper"

RSpec.describe "User visits a homepage" do
  def visit_initialized_homepage
    visit "/"
    # Broadcasts are rendered after the base data arrives.
    expect(page).to have_css("body[data-loaded='true'][data-page-initialized='true']", wait: 30)
  end

  def expect_and_dismiss_announcement
    expect(page).to have_css(".broadcast-wrapper .broadcast-data", text: "Hello, World!")
    find(".close-announcement-button").click
    expect(page).to have_no_css(".broadcast-wrapper .broadcast-data")
  end

  context "when user hasn't logged in" do
    it "shows the sign-in block, tags block, and search link", :aggregate_failures do
      create(:tag, name: "ruby")
      create(:tag, name: "webdev")

      visit "/"

      within "#sidebar-wrapper-left" do
        expect(page).to have_text(I18n.t("views.main.header.login"))
        expect(page).to have_text(I18n.t("views.main.header.create_account"))
      end

      within("#sidebar-nav-default-tags") do
        Tag.supported.limit(30).each do |tag|
          expect(page).to have_link("##{tag.name}", href: "/t/#{tag.name}")
        end
      end
      expect(page).to have_text("Popular Tags")

      expect(page).to have_css("link[rel='search'][title='#{community_name}']", visible: :hidden)
    end

    it "omits inactive announcements and renders and dismisses active announcements", :aggregate_failures, :js do
      broadcast = create(:announcement_broadcast, active: false)
      visit_initialized_homepage
      expect(page).to have_no_css(".broadcast-wrapper .broadcast-data")

      broadcast.update!(active: true)
      visit_initialized_homepage
      expect_and_dismiss_announcement
    end

    describe "navigation_links" do
      before do
        create(:navigation_link,
               name: "Listings",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :logged_in,
               position: 1)
        create(:navigation_link,
               name: "Shop",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :all,
               position: 2)
        create(:navigation_link,
               :other_section_link,
               name: "Podcasts",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :all,
               position: nil)
        create(:navigation_link,
               :other_section_link,
               name: "Privacy Policy",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :all,
               position: 1)
      end

      it "shows expected signed-out links, toggles the Other section, and orders links", :aggregate_failures do
        visit "/"

        within("nav[data-testid='main-nav']", match: :first) do
          expect(page).to have_css(".sidebar-navigation-link", count: 2)
          expect(page).to have_css(".default-navigation-links .sidebar-navigation-link", count: 2)
        end

        within("nav[data-testid='other-nav']", match: :first) do
          expect(page).to have_css(".sidebar-navigation-link", count: 2)
          expect(page).to have_css(".other-navigation-links")
        end

        NavigationLink.other_section.destroy_all
        create(:navigation_link,
               name: "Mock",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :all,
               position: 3)
        visit "/"

        expect(page).to have_no_css("nav[data-testid='other-nav']")
        within("nav[data-testid='main-nav']", match: :first) do
          expect(page).to have_css(".default-navigation-links li:nth-child(1)", text: "Shop")
          expect(page).to have_css(".default-navigation-links li:nth-child(2)", text: "Mock")
        end
      end
    end
  end

  context "when the user is signed in" do
    let(:user) { create(:user, saw_onboarding: true) }

    before do
      sign_in(user)
    end

    it "orders followed tags, remembers onboarding dismissal and honors announcement preferences",
       :aggregate_failures, :js do
      ruby_tag = create(:tag, name: "ruby")
      ruby_tag.update_column(:hotness_score, 99)
      user.follows.create!(followable: ruby_tag)
      user.follows.create!(followable: create(:tag, name: "go"))
      user.follows.create!(followable: create(:tag, name: "javascript"), explicit_points: 3)
      user.update!(following_tags_count: 3)
      expect(user.setting.display_announcements).to be(true)
      user.setting.update!(display_announcements: false)
      create(:announcement_broadcast, active: true)

      visit_initialized_homepage
      wait_for_javascript
      expect(page).to have_css("body[data-broadcast]")
      expect(page).to have_no_css(".broadcast-wrapper .broadcast-data")

      expect(page).to have_text("My Tags")
      expect(page).to have_css("#sidebar-nav-followed-tags a", text: "#ruby")
      expect(page).to have_css("#sidebar-nav-followed-tags .c-link--block", count: 3)
      expect(all("#sidebar-nav-followed-tags .c-link--block").map(&:text)).to eq(%w[#javascript #ruby #go])

      expect(page).to have_css(".onboarding-task-card .task-card-action.js-policy-article-create")
      find(".onboarding-task-card .close").click
      expect(page).to have_no_css(".onboarding-task-card")

      user.setting.update!(display_announcements: true)
      visit_initialized_homepage
      expect(page).to have_no_css(".onboarding-task-card")
      expect_and_dismiss_announcement
    end

    it "shows the onboarding card without a create-post action when only admins can post", :aggregate_failures, :js do
      allow(FeatureFlag).to receive(:enabled?).with(:limit_post_creation_to_admins).and_return(true)
      visit "/"
      wait_for_javascript

      expect(page).to have_css(".onboarding-task-card")
      expect(page).to have_no_css(".onboarding-task-card .task-card-action.js-policy-article-create")
    end

    describe "navigation_links" do
      let!(:navigation_link_1) do
        create(:navigation_link,
               name: "Reading List",
               url: app_url("readinglist").to_s,
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :all,
               position: 1)
      end
      let!(:navigation_link_2) do
        create(:navigation_link,
               :other_section_link,
               name: "Podcasts",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :all,
               position: nil)
      end
      let!(:navigation_link_3) do
        create(:navigation_link,
               name: "Beauty",
               icon: "<svg xmlns='http://www.w3.org/2000/svg'/> </svg>",
               display_to: :logged_in,
               position: nil)
      end

      it "shows the correct navigation_links, urls, and logged_in links", :aggregate_failures do
        visit "/"

        within("nav[data-testid='main-nav']", match: :first) do
          expect(page).to have_text(navigation_link_1.name)
          expect(page).to have_text(navigation_link_3.name)
          expect(page).to have_link(href: navigation_link_1.url)
          expect(page).to have_link(href: navigation_link_3.url)
          expect(page).to have_css(".sidebar-navigation-link", count: 3) # it's count: 2 when signed in
          expect(page).to have_css(".default-navigation-links li:nth-child(2)", text: "Beauty")
        end

        within("nav[data-testid='other-nav']", match: :first) do
          expect(page).to have_text(navigation_link_2.name)
          expect(page).to have_link(href: navigation_link_2.url)
        end
      end
    end
  end
end
