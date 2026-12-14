require "rails_helper"

RSpec.describe Billboards::FilteredAdsQuery, type: :query do
  let(:placement_area) { "post_sidebar" }

  def create_billboard(**options)
    now = Time.current
    attrs = {
      approved: true,
      published: true,
      placement_area: placement_area,
      display_to: :all,
      cached_tag_list: "",
      created_at: now,
      updated_at: now
    }.merge(options)

    %i[organization audience_segment event billboard_campaign].each do |assoc|
      attrs[:"#{assoc}_id"] = attrs.delete(assoc)&.id if attrs.key?(assoc)
    end
    { display_to: Billboard.display_tos, type_of: Billboard.type_ofs,
      browser_context: Billboard.browser_contexts }.each do |col, mapping|
      attrs[col] = mapping.fetch(attrs[col].to_s) if attrs[col].is_a?(Symbol) || attrs[col].is_a?(String)
    end
    if (ids = attrs[:exclude_article_ids]).is_a?(String)
      attrs[:exclude_article_ids] = ids.split(",").map(&:to_i)
    end
    if attrs[:target_geolocations].is_a?(String)
      attrs[:target_geolocations] = Billboard.type_for_attribute(:target_geolocations).cast(attrs[:target_geolocations])
    end

    id = Billboard.insert_all!([attrs], returning: %i[id]).rows.first.first
    Billboard.find(id)
  end

  def filter_billboards(**options)
    defaults = {
      billboards: Billboard, area: placement_area, user_signed_in: false
    }
    described_class.call(**options.reverse_merge(defaults))
  end

  context "when ads are not approved or published" do
    let!(:unapproved) { create_billboard approved: false }
    let!(:unpublished) { create_billboard published: false }
    let!(:billboard) { create_billboard }

    it "does not display unapproved or unpublished ads" do
      filtered = filter_billboards
      expect(filtered).not_to include(unapproved)
      expect(filtered).not_to include(unpublished)
      expect(filtered).to include(billboard)
    end
  end

  context "when considering article_tags" do
    let!(:no_tags) { create_billboard cached_tag_list: "" }
    let!(:mismatched) { create_billboard cached_tag_list: "career" }

    it "shows untagged and matching-tag billboards while excluding mismatched tags", :aggregate_failures do
      expect(filter_billboards(article_id: 11, article_tags: %w[javascript])).to include(no_tags)
        .and exclude(mismatched)
      expect(filter_billboards(article_id: 11, article_tags: [])).to include(no_tags)
        .and exclude(mismatched)

      matching = create_billboard(cached_tag_list: "linux, git, go")
      expect(filter_billboards(article_id: 11, article_tags: %w[linux productivity])).to include(matching, no_tags)
        .and exclude(mismatched)
    end
  end

  context "when considering user_tags" do
    let!(:no_tags) { create_billboard placement_area: "feed_first", cached_tag_list: "" }
    let!(:mismatched) { create_billboard placement_area: "feed_first", cached_tag_list: "career" }

    it "shows untagged and matching-tag billboards while excluding mismatched tags", :aggregate_failures do
      expect(filter_billboards(area: "feed_first", user_tags: %w[javascript])).to include(no_tags)
        .and exclude(mismatched)
      expect(filter_billboards(area: "feed_first", user_tags: [])).to include(no_tags)
        .and exclude(mismatched)

      matching = create_billboard(placement_area: "feed_first", cached_tag_list: "linux, git, go")
      expect(filter_billboards(area: "feed_first", user_tags: %w[linux productivity])).to include(matching, no_tags)
        .and exclude(mismatched)
    end
  end

  context "when considering users_signed_in" do
    let!(:for_logged_in) { create_billboard display_to: :logged_in }
    let!(:for_logged_out) { create_billboard display_to: :logged_out }
    let!(:for_all_users) { create_billboard display_to: :all }

    it "always shows :all, only shows -in/-out appropriately" do
      filtered = filter_billboards user_signed_in: true
      expect(filtered).to contain_exactly(for_logged_in, for_all_users)

      filtered = filter_billboards user_signed_in: false
      expect(filtered).to contain_exactly(for_logged_out, for_all_users)
    end
  end

  context "when considering article_exclude_ids" do
    let!(:ex_article1) { create_billboard exclude_article_ids: "11,12" }
    let!(:another_ex_article2) { create_billboard exclude_article_ids: "12,13" }
    let!(:no_excludes) { create_billboard }

    it "shows billboards that exclude articles appropriately" do
      filtered = filter_billboards article_id: 11
      expect(filtered).to contain_exactly(another_ex_article2, no_excludes)

      filtered = filter_billboards article_id: 12
      expect(filtered).to contain_exactly(no_excludes)

      filtered = filter_billboards article_id: 13
      expect(filtered).to contain_exactly(ex_article1, no_excludes)

      filtered = filter_billboards article_id: 14
      expect(filtered).to contain_exactly(ex_article1, another_ex_article2, no_excludes)
    end
  end

  context "when considering audience segmentation" do
    let!(:in_segment) { create(:user, :without_profile, profile_image: nil) }
    let!(:audience_segment) { create(:audience_segment, type_of: :no_posts_yet) }
    let!(:targets_segment) { create_billboard audience_segment: audience_segment }
    let!(:no_targets) { create_billboard display_to: :all }
    let(:not_in_segment) { create(:user, :without_profile, profile_image: nil) } # won't be in any segment

    before do
      audience_segment.refresh!
      _targets_other = create_billboard audience_segment: create(:audience_segment)
    end

    it "targets users in/out of segment appropriately" do
      filtered = filter_billboards user_signed_in: true, user_id: in_segment
      expect(filtered).to contain_exactly(targets_segment, no_targets)

      filtered = filter_billboards user_signed_in: true, user_id: not_in_segment
      expect(filtered).to contain_exactly(no_targets)

      filtered = filter_billboards user_signed_in: false
      expect(filtered).to contain_exactly(no_targets)
    end

    it "only serves a reviewed manual audience to its members, on both query paths" do
      segment = create(:audience_segment, review_state: :draft)
      segment.segmented_users.create!(user: in_segment)
      reviewed = create_billboard
      reviewed.update_column(:audience_segment_id, segment.id)

      query = ->(user) { filter_billboards(user_signed_in: true, user_id: user.id).to_a }
      expect(query.call(in_segment)).not_to include(reviewed)
      expect(filter_billboards(user_signed_in: true, user_id: in_segment)).not_to include(reviewed)

      segment.approve!(review_token: segment.reload.review_token)
      expect(query.call(in_segment)).to include(reviewed)
      expect(query.call(not_in_segment)).not_to include(reviewed)
      expect(filter_billboards(user_signed_in: true, user_id: in_segment)).to include(reviewed)
    end
  end

  context "when the placement area is fully cached" do
    let!(:untargeted) { create_billboard }

    it "only offers request-independent billboards while respecting signed-in state", :aggregate_failures do
      tagged = create_billboard(cached_tag_list: "ruby")
      excludes_article = create_billboard(exclude_article_ids: "11")
      for_segment = create_billboard(audience_segment: create(:audience_segment))
      for_page = create_billboard(page_id: create(:page).id)
      for_role = create_billboard(target_role_names: ["editor"])
      excludes_role = create_billboard(exclude_role_names: ["editor"])
      excludes_survey_takers = create_billboard(exclude_survey_completions: true, exclude_survey_ids: [1])
      desktop_only = create_billboard(browser_context: :desktop)
      logged_out_only = create_billboard(display_to: :logged_out)

      expect(filter_billboards(user_signed_in: true, fully_cached: true)).to contain_exactly(untargeted)
      expect(filter_billboards(user_signed_in: false, fully_cached: true)).to contain_exactly(
        untargeted, logged_out_only
      )

      # Without that filtering, a response shared by every signed-in visitor would include these
      expect(filter_billboards(user_signed_in: true)).to include(
        tagged, excludes_article, for_page, excludes_role, excludes_survey_takers, desktop_only
      )
      expect(filter_billboards(user_signed_in: true)).not_to include(for_segment, for_role, logged_out_only)
    end
  end

  context "when considering page_id" do
    let(:page) { create(:page) }
    let(:page_bb) { create_billboard page_id: page.id }
    let(:non_page_bb) { create_billboard page_id: nil }

    it "shows page billboard if page is passed" do
      filtered = filter_billboards page_id: page.id
      expect(filtered).to contain_exactly(page_bb)
      expect(filtered).not_to include(non_page_bb)
    end
  end

  context "when considering ads with organization_id" do
    let!(:in_house_ad) { create_billboard type_of: :in_house }

    let(:organization) { create(:organization) }
    let(:other_org) { create(:organization) }
    let(:no_ads_org) { create(:organization) }
    let!(:community_ad) { create_billboard organization_id: organization.id, type_of: :community }
    let!(:other_community) { create_billboard organization_id: other_org.id, type_of: :community }

    let!(:external_ad) { create_billboard organization_id: organization.id, type_of: :external }
    let!(:other_external) { create_billboard organization_id: other_org.id, type_of: :external }

    it "prioritizes matching community ads, respects permit_adjacent_sponsors, and avoids extra queries",
       :aggregate_failures do
      no_ads_org_id = no_ads_org.id
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
      with_community = nil
      without_community = nil
      nil_org_results = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        with_community = filter_billboards(organization_id: organization.id).to_a
        without_community = filter_billboards(organization_id: no_ads_org_id).to_a
        nil_org_results = filter_billboards(organization_id: nil).to_a
      end

      expect(with_community).to contain_exactly(community_ad).and exclude(other_community)
      expect(without_community).to contain_exactly(in_house_ad, external_ad, other_external)
        .and exclude(other_community)
      expect(nil_org_results).to contain_exactly(in_house_ad, external_ad, other_external)
        .and exclude(community_ad, other_community)
      expect(queries.grep(/FROM "display_ads"/).size).to eq(3)
      expect(queries.grep(/SELECT 1 AS one FROM "display_ads"/)).to be_empty
      expect(queries.grep(/FROM "organizations"/)).to be_empty
      expect(nil_org_results.detect { |bb| bb.id == external_ad.id }.organization).to eq(organization)

      expect(filter_billboards(organization_id: organization.id, permit_adjacent_sponsors: false))
        .to contain_exactly(community_ad)
      expect(filter_billboards(organization_id: nil, permit_adjacent_sponsors: false))
        .to contain_exactly(in_house_ad)
    end
  end

  context "when considering home hero ads" do
    let!(:in_house_ad) { create_billboard placement_area: "home_hero", type_of: :in_house }

    let(:organization) { create(:organization) }
    let(:other_org) { create(:organization) }
    let!(:community_ad) { create_billboard organization_id: organization.id, type_of: :community }
    let!(:other_community) { create_billboard organization_id: other_org.id, type_of: :community }

    it "always shows home hero ads only" do
      filtered = filter_billboards(area: "home_hero")
      expect(filtered).to contain_exactly(in_house_ad)
      expect(filtered).not_to include(other_community)
      expect(filtered).not_to include(community_ad)
    end
  end

  context "with target geolocations" do
    let!(:no_targets) { create_billboard }
    let!(:targets_canada) { create_billboard(target_geolocations: "CA") }
    let!(:targets_new_york_and_canada) { create_billboard(target_geolocations: "US-NY, CA") }
    let!(:targets_california_and_texas) { create_billboard(target_geolocations: "US-CA, US-TX") }
    let!(:targets_quebec_and_newfoundland) { create_billboard(target_geolocations: "CA-QC, CA-NL") }
    let!(:targets_maine_alberta_and_ontario) { create_billboard(target_geolocations: "US-ME, CA-AB, CA-ON") }

    context "when location targeting feature is enabled" do
      before do
        allow(FeatureFlag).to receive(:enabled?).with(:billboard_location_targeting).and_return(true)
      end

      it "filters billboards by no location, region match, country match, and unsupported country, " \
         "and ignores targeting once the feature is disabled", :aggregate_failures do
        expect(filter_billboards).to include(no_targets).and exclude(
          targets_canada, targets_new_york_and_canada, targets_california_and_texas,
          targets_quebec_and_newfoundland, targets_maine_alberta_and_ontario
        )

        # User is in Newfoundland, Canada
        expect(filter_billboards(location: "CA-NL")).to include(
          no_targets, targets_canada, targets_new_york_and_canada, targets_quebec_and_newfoundland
        ).and exclude(targets_california_and_texas, targets_maine_alberta_and_ontario)

        # User is in California, USA
        expect(filter_billboards(location: "US-CA")).to include(
          no_targets, targets_california_and_texas
        ).and exclude(
          targets_canada, targets_new_york_and_canada,
          targets_quebec_and_newfoundland, targets_maine_alberta_and_ontario
        )

        # User is in "Canada" (country only, no region)
        expect(filter_billboards(location: "CA")).to include(
          no_targets, targets_canada, targets_new_york_and_canada
        ).and exclude(
          targets_california_and_texas, targets_quebec_and_newfoundland, targets_maine_alberta_and_ontario
        )

        # User is in an unsupported country
        expect(filter_billboards(location: "FR-BRE")).to include(no_targets).and exclude(
          targets_canada, targets_new_york_and_canada, targets_california_and_texas,
          targets_quebec_and_newfoundland, targets_maine_alberta_and_ontario
        )

        # FeatureFlag.enabled? is read per call, so disabling it switches targeting off
        allow(FeatureFlag).to receive(:enabled?).with(:billboard_location_targeting).and_return(false)
        expect(filter_billboards(location: "CA-NL")).to include(
          no_targets, targets_canada, targets_new_york_and_canada, targets_california_and_texas,
          targets_quebec_and_newfoundland, targets_maine_alberta_and_ontario
        )
      end

      it "correctly shows targeted billboards if country but not region targeting is enabled" do
        allow(Settings::General).to receive(:billboard_enabled_countries).and_return(
          "FR" => :without_regions,
          "US" => :with_regions,
          "CA" => :with_regions,
        )

        targets_france_and_canada = create_billboard(target_geolocations: "CA, FR")

        filtered = filter_billboards(location: "FR-BRE")
        expect(filtered).to include(no_targets, targets_france_and_canada)
        expect(filtered).not_to include(
          targets_canada,
          targets_new_york_and_canada,
          targets_california_and_texas,
          targets_quebec_and_newfoundland,
          targets_maine_alberta_and_ontario,
        )
      end
    end
  end

  context "when considering cookie requirements" do
    let!(:requires_cookies_ad) { create_billboard(requires_cookies: true) }
    let!(:no_cookies_required_ad) { create_billboard(requires_cookies: false) }

    it "includes cookie-requiring ads only when cookies are allowed", :aggregate_failures do
      expect(filter_billboards(cookies_allowed: true)).to include(requires_cookies_ad, no_cookies_required_ad)
      expect(filter_billboards(cookies_allowed: false)).to include(no_cookies_required_ad)
        .and exclude(requires_cookies_ad)
    end
  end

  context "when considering browser context" do
    let!(:all_browsers_ad) { create_billboard browser_context: :all_browsers }
    let!(:mobile_in_app_ad) { create_billboard browser_context: :mobile_in_app }
    let!(:mobile_web_ad) { create_billboard browser_context: :mobile_web }
    let!(:desktop_ad) { create_billboard browser_context: :desktop }

    it "filters ads based on user_agent string across mobile in-app, mobile web, desktop, and unknown contexts",
       :aggregate_failures do
      %w[DEV-Native-ios DEV-Native-android].each do |ua|
        filtered = filter_billboards(user_agent: ua)
        expect(filtered).to include(all_browsers_ad, mobile_in_app_ad)
        expect(filtered).not_to include(mobile_web_ad, desktop_ad)
      end

      mobile_web_filtered = filter_billboards(user_agent: "Mobile Safari")
      expect(mobile_web_filtered).to include(all_browsers_ad, mobile_web_ad)
      expect(mobile_web_filtered).not_to include(mobile_in_app_ad, desktop_ad)

      desktop_filtered = filter_billboards(user_agent: "Windows NT 10.0; Win64; x64")
      expect(desktop_filtered).to include(all_browsers_ad, desktop_ad)
      expect(desktop_filtered).not_to include(mobile_in_app_ad, mobile_web_ad)

      unknown_filtered = filter_billboards(user_agent: "SomeUnknownBrowser/1.0")
      expect(unknown_filtered).to include(all_browsers_ad, mobile_in_app_ad, mobile_web_ad, desktop_ad)
    end
  end

  context "when considering subforem ads" do
    let(:subforem) { create(:subforem) }
    let(:subforem_2) { create(:subforem) }
    let(:subforem_3) { create(:subforem) }
    let!(:no_subforem) { create_billboard(include_subforem_ids: nil) }
    let!(:subforem_first) { create_billboard(include_subforem_ids: [subforem.id]) }
    let!(:subforem_2_and_3) { create_billboard(include_subforem_ids: [subforem_2.id, subforem_3.id]) }

    before do
      RequestStore.store[:subforem_id] = nil
    end

    it "filters billboards by explicit subforem_id, missing subforem_id, or RequestStore fallback",
       :aggregate_failures do
      expect(filter_billboards(subforem_id: subforem.id)).to include(no_subforem, subforem_first)
        .and exclude(subforem_2_and_3)

      expect(filter_billboards(subforem_id: 9_999)).to include(no_subforem)
        .and exclude(subforem_first, subforem_2_and_3)

      expect(filter_billboards(subforem_id: subforem_3.id)).to include(no_subforem, subforem_2_and_3)
        .and exclude(subforem_first)

      expect(filter_billboards).to include(no_subforem)
        .and exclude(subforem_first, subforem_2_and_3)

      RequestStore.store[:subforem_id] = subforem_2.id
      expect(filter_billboards).to include(no_subforem, subforem_2_and_3)
        .and exclude(subforem_first)
    end
  end

  context "when considering paused promotional billboards" do
    let(:paused_organization) { create(:organization) }
    let(:active_organization) { create(:organization) }
    # Use let! to ensure billboards are created before filter_billboards is called
    # This prevents issues with ActiveRecord::Relation caching results
    let!(:no_org_billboard) { create_billboard organization: nil }
    let!(:paused_org_billboard) { create_billboard organization: paused_organization }
    let!(:active_org_billboard) { create_billboard organization: active_organization }

    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      # Use memory store for tests to ensure cache operations work
      # Store in a variable so the same instance is returned for all calls
      allow(Rails).to receive(:cache).and_return(memory_store)
      memory_store.clear
    end

    it "excludes billboards only for paused organizations across empty, single, multiple, and nil cache states",
       :aggregate_failures do
      cache_key = Organizations::TrackPromotionalBillboardImpressionsWorker::CACHE_KEY

      Rails.cache.write(cache_key, [], expires_in: 15.minutes)
      MemoryFirstCache.clear
      expect(filter_billboards).to include(no_org_billboard, paused_org_billboard, active_org_billboard)

      Rails.cache.write(cache_key, [paused_organization.id], expires_in: 15.minutes)
      MemoryFirstCache.clear
      expect(filter_billboards).to include(no_org_billboard, active_org_billboard).and exclude(paused_org_billboard)

      another_paused_organization = create(:organization)
      another_paused_billboard = create_billboard(organization: another_paused_organization)
      Rails.cache.write(cache_key, [paused_organization.id, another_paused_organization.id], expires_in: 15.minutes)
      MemoryFirstCache.clear
      expect(filter_billboards).to include(no_org_billboard, active_org_billboard)
        .and exclude(paused_org_billboard, another_paused_billboard)

      Rails.cache.delete(cache_key)
      MemoryFirstCache.clear
      expect(filter_billboards).to include(no_org_billboard, paused_org_billboard, active_org_billboard)
    end
  end

  context "when considering active event broadcasts" do
    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }
    let!(:standard_bb) { create_billboard(placement_area: "feed_first", event_id: nil) }

    before do
      allow(Rails).to receive(:cache).and_return(memory_store)
      memory_store.clear
    end

    context "with an active global broadcast" do
      let(:event) do
        create(:event, start_time: 5.minutes.ago, end_time: 1.hour.from_now,
                       broadcast_config: "global_broadcast", published: true)
      end
      let!(:event_bb) { create_billboard(placement_area: "feed_first", event: event) }

      it "overrides feed_first placements while leaving sidebar placements untouched", :aggregate_failures do
        filtered = filter_billboards(area: "feed_first")
        expect(filtered).to include(event_bb)
        expect(filtered).not_to include(standard_bb)

        expect(filter_billboards(area: "sidebar_left")).not_to include(event_bb)
      end
    end

    context "with an active tagged broadcast" do
      let(:event) do
        create(:event, start_time: 5.minutes.ago, end_time: 1.hour.from_now,
                       broadcast_config: "tagged_broadcast", published: true, tags_array: ["javascript"])
      end
      let!(:event_bb) { create_billboard(placement_area: "feed_first", event: event) }

      it "overrides feed only when user tags overlap the event tags", :aggregate_failures do
        filtered = filter_billboards(area: "feed_first", user_tags: %w[ruby javascript])
        expect(filtered).to include(event_bb)
        expect(filtered).not_to include(standard_bb)

        non_overlapping = filter_billboards(area: "feed_first", user_tags: %w[ruby python])
        expect(non_overlapping).not_to include(event_bb)
        expect(non_overlapping).to include(standard_bb)
      end
    end
  end

  context "when considering survey completion exclusion" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }
    let(:survey) { create(:survey) }
    let!(:survey_bb) do
      create_billboard(exclude_survey_completions: true, exclude_survey_ids: [survey.id])
    end

    it "includes or excludes the billboard based on survey completion in a single SQL query", :aggregate_failures do
      uid = user.id
      queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql].to_s
        if !payload[:cached] && sql.match?(/FROM "(display_ads|segmented_users|survey_completions)"/)
          queries << sql
        end
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(filter_billboards(user_signed_in: true, user_id: uid).to_a).to include(survey_bb)
      end
      expect(queries.size).to eq(1)

      create(:survey_completion, user: user, survey: survey)
      expect(filter_billboards(user_signed_in: true, user_id: uid)).not_to include(survey_bb)
    end
  end

  context "when considering throttled billboard campaigns" do
    let(:throttled_campaign) { BillboardCampaign.create!(name: "Throttled", ideal_daily_impressions: 5_000) }
    let(:active_campaign) { BillboardCampaign.create!(name: "Active", ideal_daily_impressions: 5_000) }
    let!(:throttled_bb) { create_billboard(billboard_campaign: throttled_campaign) }
    let!(:active_bb) { create_billboard(billboard_campaign: active_campaign) }
    let!(:uncampaigned_bb) { create_billboard(billboard_campaign: nil) }

    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      Rails.cache.clear
      MemoryFirstCache.clear
    end

    it "excludes excluded campaigns on native and legacy paths and includes all when none are excluded",
       :aggregate_failures do
      allow(Billboards::CampaignPacing).to receive(:excluded_campaign_ids).and_return([throttled_campaign.id])

      native_results = filter_billboards.to_a
      expect(native_results).not_to include(throttled_bb)
      expect(native_results).to include(active_bb, uncampaigned_bb)

      legacy_results = described_class.new(area: "post_sidebar", user_signed_in: false).__send__(:legacy_call).to_a
      expect(legacy_results).not_to include(throttled_bb)
      expect(legacy_results).to include(active_bb, uncampaigned_bb)

      allow(Billboards::CampaignPacing).to receive(:excluded_campaign_ids).and_return([])
      expect(filter_billboards.to_a).to include(throttled_bb, active_bb, uncampaigned_bb)
    end
  end

  context "when considering expired billboard campaigns" do
    let(:expired_campaign) { BillboardCampaign.create!(name: "Ended", expires_at: 1.minute.ago) }
    let(:active_campaign) { BillboardCampaign.create!(name: "Ongoing", expires_at: 1.day.from_now) }
    let!(:expired_campaign_bb) do
      create_billboard.tap { |bb| bb.update_column(:billboard_campaign_id, expired_campaign.id) }
    end
    let!(:active_campaign_bb) { create_billboard(billboard_campaign: active_campaign) }
    let!(:uncampaigned_bb) { create_billboard(billboard_campaign: nil) }

    it "excludes billboards in expired campaigns on both native and legacy paths", :aggregate_failures do
      native_results = filter_billboards.to_a
      expect(native_results).not_to include(expired_campaign_bb)
      expect(native_results).to include(active_campaign_bb, uncampaigned_bb)

      legacy_results = described_class.new(area: placement_area, user_signed_in: false).__send__(:legacy_call).to_a
      expect(legacy_results).not_to include(expired_campaign_bb)
      expect(legacy_results).to include(active_campaign_bb, uncampaigned_bb)
    end

    it "does not let an expired community billboard suppress standard ads for an organization", :aggregate_failures do
      organization = create(:organization)
      expired_community = create_billboard(type_of: :community, organization: organization)
      expired_community.update_column(:billboard_campaign_id, expired_campaign.id)

      native_results = filter_billboards(organization_id: organization.id).to_a
      legacy_results = described_class.new(
        area: placement_area, user_signed_in: false, organization_id: organization.id,
      ).__send__(:legacy_call).to_a

      expect(native_results).not_to include(expired_community)
      expect(native_results).to include(active_campaign_bb, uncampaigned_bb)
      expect(legacy_results.map(&:id)).to eq(native_results.map(&:id))
    end
  end
end
