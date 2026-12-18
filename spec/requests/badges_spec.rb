require "rails_helper"

RSpec.describe "Badges" do
  let(:user) { create(:user) }

  describe "GET /badges" do
    let!(:badges) { create_list(:badge, 3) }
    let(:catalogue) { response.parsed_body.at_css(".badges-page") }
    let(:visible_slugs) { catalogue.css(".badge-container").pluck("id") }

    context "when logged in" do
      before { sign_in user }

      it "loads the first five badge images eagerly and prioritizes only the first" do
        create_list(:badge, 6 - badges.size)

        get badges_path

        images = catalogue.css(".badge-container .badge-image")
        expect(images.pluck("loading")).to eq(%w[eager eager eager eager eager lazy])
        expect(images.pluck("fetchpriority")).to eq(%w[high auto auto auto auto auto])
      end

      it "counts a repeatable badge once in the collection and shows its award count on the card" do
        repeatable = create(:badge, allow_multiple_awards: true)
        create_list(:badge_achievement, 2, user: user, badge: repeatable)

        get badges_path

        expect(catalogue.css("nav a").map(&:text)).to eq(["All (4)", "Earned (1)", "Not earned (3)"])
        expect(catalogue.at_css("nav [aria-current=page]")["href"]).to eq(badges_path)
        expect(catalogue.css(".c-indicator").map(&:text)).to eq(["Earned 2 times"])
        expect(response.headers["Surrogate-Control"]).to be_nil
      end

      it "shows only the viewer's earned badges and keeps their details accessible" do
        create(:badge_achievement, user: user, badge: badges.second)
        create(:badge_achievement, badge: badges.first)

        get badges_path(filter: "earned")

        expect(visible_slugs).to eq([badges.second.slug])
        expect(catalogue.at_css("nav [aria-current=page]")["href"]).to eq(badges_path(filter: "earned"))
        expect(catalogue.at_css("button.badge-container .c-indicator").text).to eq("Earned")
        details = catalogue.at_css("template#badge-#{badges.second.id}")
        expect(details.text).to include(badges.second.description)
        expect(details.at_css("button").text.strip).to eq(I18n.t("views.badges.back"))
      end

      it "keeps the catalogue order when browsing badges still to earn" do
        create(:badge_achievement, user: user, badge: badges.second)

        get badges_path(filter: "unearned")

        expect(visible_slugs).to eq([badges.first.slug, badges.last.slug])
        expect(catalogue.css(".c-indicator")).to be_empty
      end

      it "offers a way back to the catalogue before the first award" do
        get badges_path(filter: "earned")

        expect(visible_slugs).to be_empty
        expect(catalogue.text).to include(I18n.t("views.badges.empty.earned"))
        expect(catalogue.at_css("nav a")["href"]).to eq(badges_path)
      end

      %w[fr pt].each do |locale|
        it "keeps the #{locale} locale when switching filters" do
          path = "/locale/#{locale}/badges"
          get path

          get catalogue.at_css("nav a[href$='?filter=earned']")["href"]

          filtered = response.parsed_body.at_css(".badges-page")
          expect(filtered.text).to include(I18n.t("views.badges.empty.earned", locale: locale))
          expect(filtered.css("nav a").pluck("href")).to eq([path, "#{path}?filter=earned", "#{path}?filter=unearned"])
        end
      end

      it "celebrates a complete collection" do
        badges.each { |badge| create(:badge_achievement, user: user, badge: badge) }

        get badges_path(filter: "unearned")

        expect(visible_slugs).to be_empty
        expect(catalogue.text).to include(I18n.t("views.badges.empty.unearned"))
      end

      it "falls back to all badges for an unknown filter" do
        get badges_path(filter: "unknown")

        expect(visible_slugs).to eq(badges.map(&:slug))
        expect(catalogue.at_css("nav [aria-current=page]")["href"]).to eq(badges_path)
      end

      it "shows all the badges" do
        get "/badges"
        expect(response.body).to include "Badges"
        badges.each do |badge|
          expect(response.body).to include CGI.escapeHTML(badge.badge_image_url)
          expect(response.body).to match(%r{<template id="badge-#{badge.id}">.*?</template>}m)
        end
        card_images = response.parsed_body.css(
          ".badges-page .sticker-book .badge-container > .badge-image-container > .badge-image",
        )
        modal_images = response.parsed_body.css(".badge_details > .badge-image-container > .badge-image")
        expect(card_images.size).to eq(badges.size)
        expect(modal_images.size).to eq(badges.size)
      end
    end

    context "when the community has no badges" do
      let(:badges) { [] }

      it "shows the community empty state even on a personal filter link" do
        sign_in user
        get badges_path(filter: "unearned")

        expect(catalogue.text).to include(I18n.t("views.badges.empty.all"))
        expect(catalogue.css("nav")).to be_empty
      end
    end

    context "when logged out" do
      it "keeps the full public catalogue without personal controls on a shared filter link" do
        get badges_path(filter: "earned")

        expect(visible_slugs).to eq(badges.map(&:slug))
        expect(catalogue.css("nav, .c-indicator")).to be_empty
      end

      it "shows all the badges" do
        get "/badges"
        expect(response.body).to include "Badges"
        badges.each do |badge|
          expect(response.body).to include CGI.escapeHTML(badge.badge_image_url)
          expect(response.body).to match(%r{<template id="badge-#{badge.id}">.*?</template>}m)
        end
      end

      it "gives each badge an anchor so Badge#path lands on it" do
        get "/badges"
        badges.each do |badge|
          expect(response.body).to include(%(id="#{badge.slug}"))
        end
      end
    end
  end

  describe "GET /badge/:slug" do
    it "redirects to the badge on the badges page" do
      create(:badge, slug: "beloved-comment")

      get "/badge/beloved-comment"

      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to("/badges#beloved-comment")
    end
  end
end
