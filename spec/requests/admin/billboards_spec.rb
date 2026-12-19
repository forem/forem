require "rails_helper"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/customization/billboards" do
  let(:get_resource) { get admin_billboards_path }
  let(:org) { create(:organization) }
  let(:geolocations) { "US-NY, US-ME, CA-ON" }
  let(:params) do
    { organization_id: org.id, body_markdown: "[Click here!](https://example.com)",
      target_geolocations: geolocations, placement_area: "sidebar_left",
      approved: true, published: true, priority: true }
  end
  let(:post_resource) { post admin_billboards_path, params: params }

  it_behaves_like "an InternalPolicy dependant request", Billboard do
    let(:request) { get_resource }
  end

  context "when the user is not an admin" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }

    before { sign_in user }

    it "blocks billboard previews" do
      expect { post preview_admin_billboards_path }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "blocks audience option searches" do
      expect { get audience_options_admin_billboards_path }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "blocks access to recent engagements" do
      billboard = create(:billboard, organization: nil)
      expect { get admin_billboard_path(billboard, mode: "events") }.to raise_error(Pundit::NotAuthorizedError)
    end

    describe "GET /admin/customization/billboards" do
      it "blocks the request" do
        expect { get_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    describe "POST /admin/customization/billboards" do
      it "blocks the request" do
        expect { post_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  context "when the user is a super admin" do
    let(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }

    before { sign_in super_admin }

    describe "audience selection" do
      let(:member) { create(:user, :without_profile, profile_image: nil) }
      let(:approved) do
        create(:audience_segment, name: "Workshop", review_state: :draft).tap do |segment|
          segment.segmented_users.create!(user: member)
          segment.approve!(review_token: segment.reload.review_token)
        end
      end

      it "offers automatic and approved audiences without reading membership" do
        automatic = create(:audience_segment, type_of: :trusted)
        legacy = create(:audience_segment)
        draft = create(:audience_segment, review_state: :draft)
        approved
        queries = []
        subscriber = ->(*, payload) { queries << payload[:sql] }

        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get new_admin_billboard_path }

        options = Nokogiri::HTML(response.body).css("#audience_segment_id option")
        expect(options.map(&:text)).to include("Are trusted", "Workshop (1 member)")
        expect(options.pluck("value")).to include(automatic.id.to_s, approved.id.to_s)
        expect(options.pluck("value")).not_to include(legacy.id.to_s, draft.id.to_s)
        expect(response.body).not_to include(member.username)
        expect(queries.grep(/segmented_users/i)).to be_empty
      end

      it "limits the initial list and the search while keeping the current selection" do
        stub_const("Admin::BillboardsController::AUDIENCE_OPTION_LIMIT", 1)
        first = create(:audience_segment, name: "Alpha team", review_state: :approved)
        first.update_column(:members_count, 1_250_000)
        create(:audience_segment, name: "Workshop draft", review_state: :draft)
        create(:audience_segment, name: "Workshop legacy")
        billboard = create(:billboard, audience_segment: approved)

        get new_admin_billboard_path
        names = Nokogiri::HTML(response.body).css("#approved-audience-options option").map(&:text)
        expect(names).to eq(["Alpha team (1,250,000 members)"])

        get edit_admin_billboard_path(billboard)
        option = Nokogiri::HTML(response.body).at_css("#approved-audience-options option[selected]")
        expect(option["value"]).to eq(approved.id.to_s)

        get audience_options_admin_billboards_path, params: { filter: "wORk" }
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
        expect(response.parsed_body).to eq([["Workshop (1 member)", approved.id]])

        get audience_options_admin_billboards_path
        expect(response.parsed_body).to eq([["Alpha team (1,250,000 members)", first.id]])
      end

      it "keeps an existing legacy assignment read-only when editing other fields" do
        legacy = create(:audience_segment)
        billboard = create(:billboard, audience_segment: legacy)

        get edit_admin_billboard_path(billboard)
        option = Nokogiri::HTML(response.body).at_css("#audience_segment_id[disabled] option[selected]")
        expect(option["value"]).to eq(legacy.id.to_s)

        put admin_billboard_path(billboard), params: { name: "Renamed" }
        expect(billboard.reload).to have_attributes(name: "Renamed", audience_segment_id: legacy.id)
      end

      it "does not turn a deleted assignment on an inactive billboard into all users on edit" do
        legacy = create(:audience_segment)
        billboard = create(:billboard, audience_segment: legacy, published: false)
        legacy.destroy!

        get edit_admin_billboard_path(billboard)
        option = Nokogiri::HTML(response.body).at_css("#audience_segment_id option[selected]")
        expect(option["value"]).to eq(legacy.id.to_s)
        expect(option.text).to eq(I18n.t("models.audience_segment.unavailable_for_targeting"))
      end

      it "keeps the billboard inactive until published and approved, then serves only members" do
        post admin_billboards_path, params: params.merge(display_to: "logged_in", audience_segment_id: approved.id,
                                                         approved: false, published: false, target_geolocations: "")
        billboard = Billboard.last
        expect(response).to redirect_to(edit_admin_billboard_path(billboard))
        expect(billboard).to have_attributes(audience_segment_id: approved.id, approved: false, published: false)
        eligible = lambda do |viewer|
          Billboards::FilteredAdsQuery.call(area: billboard.placement_area, user_signed_in: viewer.present?,
                                            user_id: viewer&.id).exists?(billboard.id)
        end
        expect(eligible.call(member)).to be(false)

        put admin_billboard_path(billboard),
            params: { approved: true, published: true, audience_segment_id: approved.id }
        expect(eligible.call(member)).to be(true)
        expect(eligible.call(super_admin)).to be(false)
        expect(eligible.call(nil)).to be(false)
      end

      it "rejects unavailable or malformed selections without creating or broadening a billboard" do
        billboard = create(:billboard, audience_segment: approved)
        legacy = create(:audience_segment)
        invalid_ids = [
          legacy.id, AudienceSegment.maximum(:id) + 1, "#{approved.id}invalid", [approved.id], "-1", (2**63).to_s
        ]
        invalid_ids.each do |invalid|
          expect do
            post admin_billboards_path, params: params.merge(audience_segment_id: invalid)
          end.not_to change(Billboard, :count)
          expect(response).to have_http_status(:unprocessable_entity)

          put admin_billboard_path(billboard), params: { audience_segment_id: invalid }
          expect(response).to have_http_status(:unprocessable_entity)
          expect(billboard.reload.audience_segment_id).to eq(approved.id)
        end
      end

      it "lets a restricted Billboard admin pick approved audiences for drafts while blocking approved edits",
         :aggregate_failures do
        approved
        restricted = create(:user, :single_resource_admin, resource: Billboard)
        SubPermissions.update_grant(user: restricted, resource_type: "Billboard",
                                    sub_permissions: SubPermissions.build(allow: []))
        live_billboard = create(:billboard, approved: true, published: true)
        sign_in restricted

        get audience_options_admin_billboards_path, params: { filter: "Work" }
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([["Workshop (1 member)", approved.id]])

        post admin_billboards_path, params: params.merge(audience_segment_id: approved.id,
                                                         approved: false, published: false, target_geolocations: "")
        draft_billboard = Billboard.last
        expect(response).to redirect_to(edit_admin_billboard_path(draft_billboard))
        expect(draft_billboard.audience_segment_id).to eq(approved.id)

        put admin_billboard_path(live_billboard), params: { audience_segment_id: approved.id }
        expect(response).to have_http_status(:forbidden)
        expect(live_billboard.reload.audience_segment_id).to be_nil
      end
    end

    describe "GET /admin/customization/billboards" do
      it "uses without_count pagination, selects summary columns, and supports numeric ID and page search",
         :aggregate_failures do
        target = create(:billboard, name: "Target Billboard", body_markdown: "Heavy markdown", organization: nil)
        create(:billboard, name: "Unrelated Unit", organization: nil)

        queries = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          next if payload[:name] == "SCHEMA" || payload[:cached]

          queries << payload[:sql]
        end
        get admin_billboards_path, params: { search: "Target" }
        ActiveSupport::Notifications.unsubscribe(subscriber)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Target Billboard")
        count_queries = queries.grep(/SELECT COUNT\(\*\) FROM "display_ads"/i)
        expect(count_queries).to be_empty

        select_query = queries.detect { |sql| sql.include?('FROM "display_ads"') }
        expect(select_query).to be_present
        expect(select_query).not_to include("body_markdown")
        expect(select_query).not_to include('"display_ads"."processed_html"')

        get admin_billboards_path, params: { search: "##{target.id}" }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Target Billboard")
        expect(response.body).not_to include("Unrelated Unit")

        get admin_billboards_path, params: { page: 2, search: "Billboard" }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('rel="prev"')
      end

      it "filters by campaign, status, placement area, tag, render mode, sorts by impressions, " \
         "and preserves an older selected campaign", :aggregate_failures do
        campaign = BillboardCampaign.create!(name: "Spring Promo")
        other_campaign = BillboardCampaign.create!(name: "Other Promo")

        matching = create(:billboard, name: "Matched Live", placement_area: "post_sidebar",
                                      type_of: :external, display_to: :logged_in, priority: true,
                                      render_mode: :raw, isolate_content: true, tag_list: "ruby",
                                      approved: true, published: true, billboard_campaign: campaign,
                                      organization: org)
        matching.update_columns(impressions_count: 900, clicks_count: 45)

        unmatched = create(:billboard, name: "Other Draft", placement_area: "feed_first",
                                       approved: false, published: false, billboard_campaign: other_campaign,
                                       organization: nil)
        unmatched.update_columns(impressions_count: 1_500)

        get admin_billboards_path, params: {
          billboard_campaign_id: campaign.id,
          status: "live",
          placement_area: "post_sidebar",
          type_of: "external",
          display_to: "logged_in",
          priority: "true",
          render_mode: "isolated",
          tag: "ruby",
          organization_id: org.id,
          sort: "impressions"
        }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Matched Live", "Spring Promo")
        expect(response.body).not_to include("Other Draft")

        get admin_billboards_path, params: { billboard_campaign_id: "none" }
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Matched Live")

        stub_const("Admin::BillboardsController::CAMPAIGN_FILTER_LIMIT", 1)
        get admin_billboards_path, params: { billboard_campaign_id: campaign.id }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Spring Promo (##{campaign.id})")
        expect(response.body).to include("selected=\"selected\" value=\"#{campaign.id}\"")
      end
    end

    describe "GET /admin/customization/billboards/new" do
      it "pre-selects billboard_campaign_id when passed in query params", :aggregate_failures do
        campaign = BillboardCampaign.create!(name: "Preselected Campaign")

        get new_admin_billboard_path(billboard_campaign_id: campaign.id)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Preselected Campaign (##{campaign.id})")
        expect(response.body).to include("selected=\"selected\" value=\"#{campaign.id}\"")
      end
    end

    describe "GET /admin/customization/billboards/:id/edit" do
      let!(:billboard) { create(:billboard, organization: nil) }

      it "renders the edit form with campaign assignment and individual cap fields", :aggregate_failures do
        get edit_admin_billboard_path(billboard.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("isolate_content")
        expect(response.body).to include('name="billboard_campaign_id"', 'name="max_impressions_count"',
                                         'name="max_clicks_count"')
      end
    end

    describe "GET /admin/customization/billboards/:id" do
      let!(:billboard) { create(:billboard, organization: nil) }
      let(:events_path) { admin_billboard_path(billboard, mode: "events") }

      def queries_for_get(path)
        queries = []
        subscriber = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get path }
        queries
      end

      it "links to recent engagements without querying events by default", :aggregate_failures do
        queries = queries_for_get(admin_billboard_path(billboard))

        expect(response).to have_http_status(:ok)
        expect(queries.grep(/FROM "display_ad_events"/i)).to be_empty
        expect(Nokogiri::HTML(response.body).at_css("#recent-events a")["href"]).to eq("#{events_path}#recent-events")
        expect(response.body).not_to include(I18n.t("views.admin.billboards.show.no_recent_events"))
      end

      it "shows the empty state when there are only impressions and anonymous clicks" do
        create(:billboard_event, billboard: billboard, user: super_admin, category: "impression")
        create(:billboard_event, billboard: billboard, user: nil, category: "click")

        get events_path

        expect(response.body).to include(I18n.t("views.admin.billboards.show.no_recent_events"))
      end

      it "keeps the dashboard available when the engagement query times out", :aggregate_failures do
        allow(Billboard).to receive(:find).with(billboard.to_param).and_return(billboard)
        allow(billboard).to receive(:billboard_events).and_raise(ActiveRecord::QueryCanceled)

        get events_path

        document = Nokogiri::HTML(response.body)
        expect(response).to have_http_status(:ok)
        expect(document.text).to include(I18n.t("views.admin.billboards.show.config_heading"))
        expect(document.at_css("#recent-events").text).to include(I18n.t("views.admin.billboards.kpis.unavailable"))
        expect(response.body).not_to include(I18n.t("views.admin.billboards.show.no_recent_events"))
      end

      it "bounds billboard events to the recent 30-day window and preloads event users", :aggregate_failures do
        recent_user_one = create(:user, :without_profile, profile_image: nil)
        recent_user_two = create(:user, :without_profile, profile_image: nil)
        stale_user = create(:user, :without_profile, profile_image: nil)
        create(:billboard_event, billboard: billboard, user: recent_user_one, category: "click", created_at: 2.days.ago)
        create(:billboard_event, billboard: billboard, user: recent_user_two, category: "click", created_at: 3.days.ago)
        create(:billboard_event, billboard: billboard, user: stale_user, category: "click", created_at: 45.days.ago)

        queries = queries_for_get(events_path)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("@#{recent_user_one.username}")
        expect(response.body).to include("@#{recent_user_two.username}")
        expect(response.body).not_to include("@#{stale_user.username}")
        expect(queries.grep(/FROM "display_ad_events"/i).size).to eq(1)
        expect(queries.count { |sql| sql.include?('SELECT "users"."id", "users"."username" FROM "users"') }).to eq(1)
      end
    end

    describe "POST /admin/customization/billboards" do
      it "creates billboards with creator, campaign caps, special behavior, and optional geolocations",
         :aggregate_failures do
        campaign = BillboardCampaign.create!(name: "Launch")

        expect do
          post admin_billboards_path, params: params.merge(
            billboard_campaign_id: campaign.id, max_impressions_count: 200, max_clicks_count: 10,
            special_behavior: "persistent", minimized_body_markdown: "Minimized content"
          )
        end.to change(Billboard, :count).by(1)

        expect(response).to have_http_status(:redirect)
        expect(Billboard.last).to have_attributes(
          creator_id: super_admin.id, billboard_campaign_id: campaign.id, max_impressions_count: 200,
          max_clicks_count: 10, special_behavior: "persistent", minimized_body_markdown: "Minimized content"
        )
        expect(Billboard.last.minimized_processed_html).to include("Minimized content")

        expect { post admin_billboards_path, params: params.merge(target_geolocations: nil) }
          .to change(Billboard, :count).by(1)
      end

      it "rejects nonexistent campaigns and invalid target geolocations", :aggregate_failures do
        expect { post admin_billboards_path, params: params.merge(billboard_campaign_id: -1) }
          .not_to change(Billboard, :count)
        expect(response.body).to include("Billboard campaign")

        expect { post admin_billboards_path, params: params.merge(target_geolocations: "US-UM, CA-UH") }
          .not_to change(Billboard, :count)
      end
    end

    describe "PUT /admin/customization/billboards" do
      let!(:billboard) { create(:billboard, approved: false, organization: nil) }

      it "keeps the previous audience when a draft is submitted" do
        segment = create(:audience_segment)
        draft = create(:audience_segment, review_state: :draft)
        billboard.update!(audience_segment: segment)

        put admin_billboard_path(billboard), params: { audience_segment_id: draft.id }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(billboard.reload.audience_segment_id).to eq(segment.id)
        expect(response.body).not_to include("All users")
      end

      it "updates campaign assignment, approval, priority, and special behavior", :aggregate_failures do
        campaign = BillboardCampaign.create!(name: "Launch")
        billboard.update!(billboard_campaign: campaign, max_clicks_count: 10)

        put admin_billboard_path(billboard), params: { billboard_campaign_id: "" }
        expect(response).to redirect_to(edit_admin_billboard_path(billboard))
        expect(billboard.reload).to have_attributes(billboard_campaign_id: nil, max_clicks_count: 10)

        Timecop.freeze(Time.current) do
          put admin_billboard_path(billboard.id),
              params: params.merge(special_behavior: "persistent", minimized_body_markdown: "Updated minimized content")
          expect(billboard.reload).to have_attributes(
            approved: true, priority: true, special_behavior: "persistent",
            minimized_body_markdown: "Updated minimized content"
          )
          expect(billboard.minimized_processed_html).to include("Updated minimized content")
          expect(response.body).to redirect_to edit_admin_billboard_path(billboard.id)
        end
      end
    end

    describe "DELETE /admin/billboards/:id" do
      let!(:billboard) { create(:billboard, organization: nil) }

      it "deletes the Billboard" do
        expect do
          delete admin_billboard_path(billboard.id)
        end.to change(Billboard, :count).by(-1)
      end
    end
  end

  context "when the user is a single resource admin" do
    let(:single_resource_admin) do
      create(:user, :single_resource_admin, :without_profile, profile_image: nil, resource: Billboard)
    end

    before { sign_in single_resource_admin }

    it "allows viewing, creating, updating, and deleting billboards", :aggregate_failures do
      get_resource
      expect(response).to have_http_status(:ok)

      expect { post admin_billboards_path, params: params.merge(approved: false) }.to change(Billboard, :count).by(1)
      billboard = Billboard.last
      expect(billboard.creator_id).to eq(single_resource_admin.id)

      Timecop.freeze(Time.current) do
        expect { put admin_billboard_path(billboard.id), params: params }
          .to change { billboard.reload.approved }.from(false).to(true)
      end

      expect { delete admin_billboard_path(billboard.id) }.to change(Billboard, :count).by(-1)
    end
  end

  context "when the user is a Billboard admin with restricted sub-permissions" do
    let(:restricted_admin) do
      create(:user, :single_resource_admin, :without_profile, profile_image: nil, resource: Billboard)
    end
    let(:draft_params) { params.merge(approved: false, published: false) }

    before do
      SubPermissions.update_grant(user: restricted_admin, resource_type: "Billboard",
                                  sub_permissions: SubPermissions.build(allow: []))
      sign_in restricted_admin
    end

    it "renders the stored survey and its script on a draft member preview", :aggregate_failures do
      survey = create(:survey)
      create(:poll, survey: survey)
      draft = create(:billboard, approved: false, published: false, creator: restricted_admin,
                                 placement_area: "post_body_bottom", body_markdown: "{% survey #{survey.id} %}")

      expect { get preview_admin_billboard_path(draft) }.not_to change(BillboardEvent, :count)

      expect(response).to have_http_status(:ok)
      html = Nokogiri::HTML.fragment(response.body)
      expect(html.at_css(".body-billboard #survey_#{survey.id}")).to be_present
      expect(html.css("script").map(&:text)).to include(SurveyTag.script)
      expect(response.headers["Content-Security-Policy"]).to include("sandbox allow-scripts")
      expect(html.at_css(".long-bb-body")).to be_nil
      expect(response.headers["Cache-Control"]).to include("private", "no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end

    it "renders an unsaved draft with a missing organization and placement", :aggregate_failures do
      expect do
        post preview_admin_billboards_path, params: { billboard: { organization_id: -1, type_of: "community",
                                                                   color: "#abcdef", body_markdown: "**Draft**" } }
      end.to not_change(Billboard, :count).and not_change(BillboardEvent, :count)

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML.fragment(response.body).at_css(".bb-placement strong").text).to eq("Draft")
    end

    it "rejects invalid Liquid and unknown render modes", :aggregate_failures do
      post preview_admin_billboards_path, params: { body_markdown: "{% link invalid_link_that_does_not_exist %}" }
      expect(response).to have_http_status(:unprocessable_entity)
      post preview_admin_billboards_path, params: { body_markdown: "{% unknown_preview_tag %}" }
      expect(response).to have_http_status(:unprocessable_entity)
      post preview_admin_billboards_path, params: { render_mode: "unknown" }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "manages unapproved billboards while refusing live creation, approval, and joining a live campaign",
       :aggregate_failures do
      expect { post admin_billboards_path, params: draft_params }.to change(Billboard, :count).by(1)
      draft = Billboard.last
      expect(draft).to have_attributes(approved: false, published: false, creator_id: restricted_admin.id)

      expect { post_resource }.not_to change(Billboard, :count)
      expect(response).to have_http_status(:forbidden)
      expect(response.body).to include(CGI.escapeHTML("Your Billboard admin access does not include: " \
                                                      "approve billboards and publish billboards."))

      put admin_billboard_path(draft.id), params: { name: "Renamed" }
      expect(draft.reload.name).to eq("Renamed")

      put admin_billboard_path(draft.id), params: { approved: true }
      expect(response).to have_http_status(:forbidden)
      expect(draft.reload).not_to be_approved

      campaign = BillboardCampaign.create!(name: "Live campaign")
      create(:billboard, billboard_campaign: campaign, approved: true, organization: nil)
      put admin_billboard_path(draft), params: { billboard_campaign_id: campaign.id }
      expect(response).to have_http_status(:forbidden)
      expect(draft.reload.billboard_campaign_id).to be_nil

      expect { delete admin_billboard_path(draft.id) }.to change(Billboard, :count).by(-1)
    end

    it "refuses editing or deleting an approved billboard while letting it be taken down", :aggregate_failures do
      live = create(:billboard, approved: true, published: true, organization: nil)

      put admin_billboard_path(live.id), params: { body_markdown: "Swapped after approval" }
      expect(response).to have_http_status(:forbidden)
      expect(live.reload.body_markdown).not_to eq("Swapped after approval")

      expect { delete admin_billboard_path(live.id) }.not_to change(Billboard, :count)
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include("change or delete approved billboards")

      put admin_billboard_path(live.id), params: { published: false }
      expect(live.reload).not_to be_published
    end

    it "refuses editing or deleting a billboard another request approved after it was loaded", :aggregate_failures do
      draft = create(:billboard, approved: false, organization: nil)
      allow(Billboard).to receive(:find).and_wrap_original do |original, *args|
        original.call(*args).tap { |loaded| Billboard.where(id: loaded.id).update_all(approved: true) }
      end

      put admin_billboard_path(draft.id), params: { body_markdown: "Swapped after approval" }
      expect(response).to have_http_status(:forbidden)
      expect(draft.reload.body_markdown).not_to eq("Swapped after approval")

      draft.update_column(:approved, false)
      expect { delete admin_billboard_path(draft.id) }.not_to change(Billboard, :count)
      expect(response).to have_http_status(:forbidden)
    end
  end

  context "when the user is the wrong single resource admin" do
    let(:single_resource_admin) do
      create(:user, :single_resource_admin, :without_profile, profile_image: nil, resource: Article)
    end

    before { sign_in single_resource_admin }

    describe "GET /admin/customization/billboards" do
      it "blocks the request" do
        expect { get_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    describe "POST /admin/customization/billboards" do
      it "blocks the request" do
        expect { post_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end
end
