require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Page do
  before_all { RequestStore.clear! }

  describe "organization tab visibility" do
    it "defaults to visible" do
      expect(build(:page).show_in_navigation?).to be(true)
    end

    it "rejects a hidden site page" do
      page = build(:page, show_in_navigation: false)

      expect(page).not_to be_valid
      expect(page.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_organization_only"))
    end

    it "rejects a null value with a validation error instead of a database error" do
      page = build(:page, organization: build_stubbed(:organization), position: 2, show_in_navigation: nil)

      expect(page).not_to be_valid
      expect(page.errors[:show_in_navigation]).to be_present
    end

    it "adds an error instead of raising when the organization no longer exists" do
      page = build(:page, organization_id: 0, show_in_navigation: false)

      expect { page.valid? }.not_to raise_error
      expect(page.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_showcase_required"))
    end

    it "keeps a hidden page editable after its organization is deleted" do
      organization = create(:organization)
      create(:page, organization: organization, position: 0)
      hidden = create(:page, organization: organization, position: 1, show_in_navigation: false)

      organization.destroy!

      expect(hidden.reload.organization_id).to be_nil
      expect(hidden.update(title: "Renamed")).to be(true)
    end

    it "rejects moving a hidden organization page out of its organization" do
      organization = create(:organization)
      create(:page, organization: organization, position: 0)
      hidden = create(:page, organization: organization, position: 1, show_in_navigation: false)

      expect(hidden.update(organization_id: nil)).to be(false)
      expect(hidden.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_organization_only"))
    end

    it "rejects a hidden subforem page" do
      page = build(:page, subforem: build_stubbed(:subforem), show_in_navigation: false)

      expect(page).not_to be_valid
      expect(page.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_organization_only"))
    end

    context "with an organization" do
      let_it_be(:organization, refind: true) { create(:organization) }

      it "rejects a hidden first page" do
        page = build(:page, organization: organization, show_in_navigation: false)

        expect(page).not_to be_valid
        expect(page.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_showcase_required"))
      end

      it "rejects hiding the Showcase by id, even without the readme slug" do
        page = create(:page, organization: organization, position: 0)
        page.show_in_navigation = false

        expect(page).not_to be_valid
        expect(page.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_showcase_required"))
      end

      it "allows a new or existing custom page to be hidden without changing its position" do
        create(:page, organization: organization, position: 0)
        page = build(:page, organization: organization, position: 2, show_in_navigation: false)

        expect(page).to be_valid
        page.save!
        expect(page.reload).to have_attributes(show_in_navigation: false, position: 2)
        expect(page).to be_valid
      end

      it "keeps a hidden page editable after the Showcase is deleted and it becomes the Showcase" do
        showcase = create(:page, organization: organization, position: 0)
        hidden = create(:page, organization: organization, position: 1, show_in_navigation: false)

        showcase.destroy!

        expect(organization.reload.main_page).to eq(hidden)
        expect(hidden.reload.update(title: "Renamed")).to be(true)
      end

      it "keeps a hidden page editable when it is moved to the first position" do
        create(:page, organization: organization, position: 0)
        hidden = create(:page, organization: organization, position: 1, show_in_navigation: false)

        expect(hidden.update(position: -1)).to be(true)
        expect(organization.reload.main_page).to eq(hidden)
        expect(hidden.update(title: "Renamed")).to be(true)
      end
    end
  end

  describe "organization embed page cap" do
    let_it_be(:organization, refind: true) { create(:organization) }
    let_it_be(:existing_embed, refind: true) do
      create(:page, organization: organization, template: "embed_html", body_markdown: nil,
                    body_html: "<p>first</p>", slug: "#{organization.slug}/embed/first")
    end

    def build_org_embed(suffix)
      build(:page, organization: organization, template: "embed_html", body_markdown: nil,
                   body_html: "<p>#{suffix}</p>", slug: "#{organization.slug}/embed/#{suffix}")
    end

    before do
      stub_const("Page::MAX_ORGANIZATION_EMBED_PAGES", 1)
    end

    it "rejects another embed page once the organization reaches the cap", :aggregate_failures do
      page = build_org_embed("second")

      expect(page).not_to be_valid
      expect(page.errors[:base]).to include(I18n.t("models.page.organization_embed_pages_limit_reached", max: 1))
    end

    it "rechecks the cap under a lock when validations are skipped", :aggregate_failures do
      page = build_org_embed("second")

      expect(page.save(validate: false)).to be(false)
      expect(page.errors[:base]).to include(I18n.t("models.page.organization_embed_pages_limit_reached", max: 1))
    end

    it "still allows Markdown pages and edits to existing embed pages", :aggregate_failures do
      expect(build(:page, organization: organization, slug: "#{organization.slug}/about")).to be_valid
      expect(organization.pages.embed_html.first.update(body_html: "<p>edited</p>")).to be(true)
    end
  end

  describe ".from_subforem" do
    let_it_be(:page_subforem_1) { create(:page, subforem_id: 1) }
    let_it_be(:page_subforem_2) { create(:page, subforem_id: 2) }
    let_it_be(:page_no_subforem) { create(:page, subforem_id: nil) }

    after do
      # Clean up to avoid polluting other specs
      RequestStore.store[:subforem_id] = nil
    end

    context "when subforem_id is not explicitly passed" do
      before do
        # Setting RequestStore so scope can detect it
        RequestStore.store[:subforem_id] = 1
      end

      it "defaults to RequestStore.store[:subforem_id]" do
        expect(described_class.from_subforem).to contain_exactly(page_subforem_1, page_no_subforem)
      end
    end

    context "when subforem_id is explicitly passed" do
      it "uses the passed subforem_id" do
        expect(described_class.from_subforem(2)).to contain_exactly(page_subforem_2, page_no_subforem)
      end
    end

    context "when RequestStore.store[:subforem_id] is nil" do
      it "returns records where subforem_id is nil if no argument is passed" do
        # subforem_id in store remains nil by default here
        expect(described_class.from_subforem).to contain_exactly(page_no_subforem)
      end
    end

    context "when ENV['NO_SUBFOREM_FILTER'] is true" do
      around do |example|
        orig_val = ENV.fetch("NO_SUBFOREM_FILTER", nil)
        ENV["NO_SUBFOREM_FILTER"] = "true"
        example.run
      ensure
        ENV["NO_SUBFOREM_FILTER"] = orig_val
      end

      it "returns all records, including those with subforem_id present and nil" do
        expect(described_class.from_subforem(1))
          .to contain_exactly(page_subforem_1, page_subforem_2, page_no_subforem)
      end
    end

    context "when Subforem.disabled_by_env? is true" do
      before do
        allow(Subforem).to receive(:disabled_by_env?).and_return(true)
      end

      it "returns all records without adding a subforem_id condition" do
        relation = described_class.from_subforem(1)
        expect(relation.where_clause).to be_empty
        expect(relation).to contain_exactly(page_subforem_1, page_subforem_2, page_no_subforem)
      end
    end
  end

  describe ".render_safe_html_for" do
    let(:slug) { "the-given-slug" }

    context "when no matching slug in Page database" do
      specify { expect { |b| described_class.render_safe_html_for(slug: slug, &b) }.to yield_control }
    end

    context "when no matching slug and the caller didn't pass a block" do
      # Instead of raising an exception we could "silently" do nothing.  That too might be
      # reasonable.  But this seems like a good enough test.
      it "raises an exception" do
        expect { described_class.render_safe_html_for(slug: slug) }.to raise_error(LocalJumpError)
      end
    end

    context "when there's a matching slug" do
      subject(:rendered_html) { described_class.render_safe_html_for(slug: page.slug) }

      let_it_be(:page) { create(:page, slug: "the-given-slug") }

      it { is_expected.to be_html_safe }

      it "returns the html safe version of the processed_html" do
        expect(rendered_html).to eq(page.processed_html)
      end

      specify { expect { |b| described_class.render_safe_html_for(slug: slug, &b) }.not_to yield_control }
    end
  end

  describe "#validations" do
    it "requires either body_markdown, body_html, body_json or body_css" do
      page = build(:page)
      page.body_html = nil
      page.body_markdown = nil
      page.body_json = nil
      page.body_css = nil
      expect(page).not_to be_valid
    end

    it "does not require body when redirect_to_url is set" do
      page = build(:page, redirect_to_url: "https://example.com", body_html: nil, body_markdown: nil,
                          body_json: nil, body_css: nil)
      expect(page).to be_valid
    end

    describe "redirect_to_url" do
      it "allows a full https URL" do
        page = build(:page, redirect_to_url: "https://example.com/path")
        expect(page).to be_valid
      end

      it "allows a full http URL" do
        page = build(:page, redirect_to_url: "http://example.com")
        expect(page).to be_valid
      end

      it "allows a valid app path" do
        page = build(:page, redirect_to_url: "/about")
        expect(page).to be_valid
      end

      it "rejects a value that is neither a URL nor a path" do
        page = build(:page, redirect_to_url: "not-a-url-or-path")
        expect(page).not_to be_valid
        expect(page.errors[:redirect_to_url]).to be_present
      end

      it "is valid when blank" do
        page = build(:page, redirect_to_url: "")
        expect(page).to be_valid
      end
    end

    it "takes organization slug into account" do
      create(:organization, slug: "benandfriends")
      page = build(:page, slug: "benandfriends")
      expect(page).not_to be_valid
      expect(page.errors[:slug].to_s.include?("taken")).to be true
    end

    it "takes podcast slug into account" do
      create(:podcast, slug: "benmeetsworld")
      page = build(:page, slug: "benmeetsworld")
      expect(page).not_to be_valid
      expect(page.errors[:slug].to_s.include?("taken")).to be true
    end

    it "takes user username into account" do
      create(:user, :without_profile, profile_image: nil, username: "bennybenben")
      page = build(:page, slug: "bennybenben")
      expect(page).not_to be_valid
      expect(page.errors[:slug].to_s.include?("taken")).to be true
    end

    it "takes sitemap into account" do
      page = build(:page, slug: "sitemap-hey")
      expect(page).not_to be_valid
      expect(page.errors[:slug].to_s.include?("taken")).to be true
    end

    it "circumnavigates ReservedWords check" do
      page = build(:page, slug: "code-of-conduct")
      expect(page).to be_valid
    end

    it "allows / in slug" do
      page = build(:page, slug: "heyhey/hey")
      expect(page).to be_valid
    end

    it "disallows 6+ directories via /" do
      page = build(:page, slug: "heyhey/hey/hey/hey/hey/hey/hey")
      expect(page).not_to be_valid
      expect(page.errors[:slug].to_s.include?("subdirectories")).to be true
    end
  end

  context "when callbacks are triggered before save" do
    let_it_be(:page, refind: true) { create(:page) }

    describe "#processed_html" do
      it "accepts body markdown and turns it into html" do
        page.update(body_markdown: "Hello `heyhey`")
        expect(page.processed_html).to include("<code>")
      end

      it "accepts body html without changing it" do
        html = "Hello `heyhey`"
        page.update(body_html: html, body_markdown: "")
        expect(page.processed_html).to eq(html)
      end

      it "adds a validation error when Liquid content cannot be rendered" do
        organization = create(:organization)
        other_form = create(:organization_lead_form)
        page = build(
          :page,
          organization: organization,
          body_markdown: "{% org_lead_form #{other_form.id} %}",
        )

        expect(page).not_to be_valid
        expect(page.errors[:base]).to include(I18n.t("liquid_tags.org_lead_form_tag.wrong_organization"))
      end

      it "preserves descriptive errors from invalid Liquid tag references" do
        organization = build_stubbed(:organization)
        invalid_tags = {
          "{% podcast /missing-podcast/missing-episode %}" =>
            I18n.t("liquid_tags.podcast_tag.invalid_podcast_link"),
          "{% agent_session missing-session %}" =>
            I18n.t("liquid_tags.agent_session_tag.not_found"),
          "{% event 999999999 %}" => I18n.t("liquid_tags.event_tag.not_found")
        }

        aggregate_failures do
          invalid_tags.each do |body_markdown, error_message|
            page = build(:page, organization: organization, body_markdown: body_markdown)

            expect(page).not_to be_valid
            expect(page.errors[:base]).to include(error_message)
          end
        end
      end
    end
  end

  context "when callbacks are triggered after commit" do
    let(:page) { create(:page) }

    it "triggers cache busting on save" do
      sidekiq_assert_enqueued_with(job: Pages::BustCacheWorker, args: [page.slug]) do
        page.save
      end
    end

    it "passes the organization id to the cache bust worker for organization pages" do
      organization = create(:organization)
      org_page = create(:page, organization: organization, slug: "#{organization.slug}/readme")

      sidekiq_assert_enqueued_with(job: Pages::BustCacheWorker, args: [org_page.slug, organization.id]) do
        org_page.save
      end
    end

    it "enqueues cache busts for both the new and previous slug when slug changes" do
      page = create(:page, slug: "old-page-slug")
      allow(Pages::BustCacheWorker).to receive(:perform_async)

      page.update!(slug: "new-page-slug")

      expect(Pages::BustCacheWorker).to have_received(:perform_async).with("new-page-slug")
      expect(Pages::BustCacheWorker).to have_received(:perform_async).with("old-page-slug")
    end

    it "ensures only one page can be a landing page on create" do
      p1 = create(:page, landing_page: true)
      create(:page, landing_page: true)

      expect(p1.reload.landing_page).to be(false)
    end

    it "ensures only one page can be a landing page on update" do
      p1 = create(:page, landing_page: true)
      p2 = create(:page, landing_page: false)

      p2.update(landing_page: true)

      expect(p1.reload.landing_page).to be(false)
    end
  end

  describe "slug uniqueness across models" do
    let_it_be(:subforem) { create(:subforem, domain: "d0.com") }
    let_it_be(:other_subforem) { create(:subforem, domain: "d1.com") }
    let_it_be(:existing_page) { create(:page, slug: "existing-slug", subforem: subforem) }

    context "when a Page with the same slug exists in the same subforem scope" do
      it "does not check uniqueness across other models" do
        allow(CrossModelSlugValidator).to receive(:new).and_call_original

        new_page = build(:page, slug: "existing-slug", subforem: subforem)
        expect(new_page).not_to be_valid
        expect(new_page.errors[:slug]).to include("has already been taken")
        expect(CrossModelSlugValidator).not_to have_received(:new)
      end
    end

    context "when a Page with the same slug exists in a different subforem" do
      it "allows page to exist if unique within scope" do
        new_page = build(:page, slug: "existing-slug", subforem: other_subforem)
        expect(new_page).to be_valid
      end
    end

    context "when no Page with the same slug exists" do
      let_it_be(:user) { create(:user, :without_profile, profile_image: nil, username: "unique-slug") }

      it "checks uniqueness across other models" do
        new_page = build(:page, slug: "unique-slug", subforem: other_subforem)
        expect(new_page).not_to be_valid
        expect(new_page.errors[:slug]).to include("is already taken by another entity")
      end

      it "allows the slug if no conflicts exist" do
        new_page = build(:page, slug: "completely-unique-slug", subforem: other_subforem)
        expect(new_page).to be_valid
      end
    end
  end

  describe "event-owned pages and showcase" do
    let_it_be(:event, refind: true) { create(:event, event_name_slug: "ruby-conf", event_variation_slug: "2026") }

    it "rejects assigning multiple owners to a page" do
      org = build_stubbed(:organization)
      page = build(:page, organization: org, event: event, slug: event.page_slug_for("about"))

      expect(page).not_to be_valid
      expect(page.errors[:base]).to include(I18n.t("models.page.multiple_owners_not_allowed"))
    end

    it "allows non-showcase event pages to be hidden from tabs, but requires readme showcase pages to stay visible" do
      hidden = create(:page, event: event, slug: event.page_slug_for("secret"), show_in_navigation: false)
      expect(hidden).to be_valid

      hidden.slug = event.page_slug_for("readme")
      expect(hidden).not_to be_valid
      expect(hidden.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_showcase_required"))

      hidden_showcase = build(:page, event: event, slug: event.page_slug_for("readme"), show_in_navigation: false)
      expect(hidden_showcase).not_to be_valid
      expect(hidden_showcase.errors[:show_in_navigation]).to include(I18n.t("models.page.navigation_showcase_required"))
    end

    it "identifies readme event pages as event_showcase? and excludes embed_html pages" do
      readme = create(:page, event: event, slug: event.page_slug_for("readme"))
      custom = create(:page, event: event, slug: event.page_slug_for("agenda"))
      embed = create(
        :page,
        event: event,
        template: Page::EMBED_HTML_TEMPLATE,
        slug: event.embed_page_slug_for("readme"),
        body_markdown: nil,
        body_html: "<p>Embed</p>",
      )

      expect(readme.event_showcase?).to be(true)
      expect(custom.event_showcase?).to be(false)
      expect(embed.event_showcase?).to be(false)
    end

    it "validates event non-embed and embed_html slug formats" do
      invalid_non_embed = build(:page, event: event, slug: "schedule")
      expect(invalid_non_embed).not_to be_valid
      expect(invalid_non_embed.errors[:slug]).to be_present

      multi_segment_non_embed = build(:page, event: event, slug: "#{event.page_slug_prefix}/nested/schedule")
      expect(multi_segment_non_embed).not_to be_valid
      expect(multi_segment_non_embed.errors[:slug]).to be_present

      invalid_embed = build(
        :page,
        event: event,
        template: Page::EMBED_HTML_TEMPLATE,
        slug: "wrong-prefix/embed/widget",
        body_markdown: nil,
        body_html: "<p>Widget</p>",
      )
      expect(invalid_embed).not_to be_valid
      expect(invalid_embed.errors[:slug]).to be_present
    end

    it "resolves canonical Page#path for event embed, showcase, and custom pages" do
      valid_embed = create(
        :page,
        event: event,
        template: Page::EMBED_HTML_TEMPLATE,
        slug: event.embed_page_slug_for("widget"),
        body_markdown: nil,
        body_html: "<p>Widget</p>",
      )
      showcase_page = create(:page, event: event, slug: event.page_slug_for("readme"))
      custom_page = create(:page, event: event, slug: event.page_slug_for("speakers"))

      expect(valid_embed.path).to eq("/events/ruby-conf/2026/embed/widget")
      expect(showcase_page.path).to eq("/events/ruby-conf/2026")
      expect(custom_page.path).to eq("/events/ruby-conf/2026/p/speakers")
    end
  end
end
