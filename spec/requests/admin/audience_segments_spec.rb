require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/audience_segments" do
  let(:regular_user) { create(:user) }
  let(:manual_segment) { create(:audience_segment, name: "Alpha Testers") }
  let(:system_segment) { create(:audience_segment, type_of: :trusted, name: nil) }

  def create(name, *traits, **options)
    if name == :user
      options[:profile_image] = nil unless options.key?(:profile_image)
      return super(:user, :without_profile, *traits, **options)
    elsif name == :billboard
      options[:organization] = nil unless options.key?(:organization)
    end

    super
  end

  context "when unauthorized" do
    it "raises unauthorized error for unauthenticated and non-admin users", :aggregate_failures do
      expect { get admin_audience_segments_path }.to raise_error(Pundit::NotAuthorizedError)

      sign_in regular_user
      expect { get admin_audience_segments_path }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "does not allow reviewing or approving a draft", :aggregate_failures do
      FeatureFlag.enable(:audience_segment_drafts)
      draft = create(:audience_segment, name: "Staff only", review_state: :draft)
      expect { get review_admin_audience_segment_path(draft) }.to raise_error(Pundit::NotAuthorizedError)
      expect { post approve_admin_audience_segment_path(draft) }.to raise_error(Pundit::NotAuthorizedError)

      sign_in regular_user
      expect { get review_admin_audience_segment_path(draft) }.to raise_error(Pundit::NotAuthorizedError)
      expect { post approve_admin_audience_segment_path(draft) }.to raise_error(Pundit::NotAuthorizedError)
      expect(draft.reload).to be_draft
    end
  end

  context "when signed in as admin" do
    let_it_be(:admin_user, refind: true) do
      RequestStore.clear!
      create(:user, :admin)
    end

    before do
      # Match the :admin factory's loaded roles so authorization adds no COUNT queries.
      admin_user.roles.load
      sign_in admin_user
    end

    describe "manual audience drafts" do
      let_it_be(:member, refind: true) { create(:user) }
      let(:draft) { create(:audience_segment, name: "Workshop audience", review_state: :draft) }

      before do
        FeatureFlag.enable(:audience_segment_drafts)
        Audit::Subscribe.listen(:internal)
      end

      after { Audit::Subscribe.forget(:internal) }

      it "labels new segments as drafts and does not accept a submitted review state" do
        get new_admin_audience_segment_path
        expect(response.body).to include("Create draft")
        expect(response.body).not_to include('name="user_identifiers"', 'name="user_query_id"')

        post admin_audience_segments_path, params: {
          audience_segment: { name: "Review me", review_state: "approved" }
        }

        created = AudienceSegment.find_by!(name: "Review me")
        expect(created).to be_manual.and be_draft
        expect(created.user_count).to eq(0)
        follow_redirect!
        expect(response.body).to include("0 members", add_users_api_segment_path(created))
        expect(response.body).not_to include(new_admin_email_path(audience_segment_id: created.id))
      end

      it "approves the reviewed membership and displays it without mutation controls" do
        draft.segmented_users.create!(user: member)
        get review_admin_audience_segment_path(draft)
        expect(response.body).to include("1 member", users_api_segment_path(draft, per_page: 100))
        expect(response.body).not_to include("@#{member.username}")
        token = Nokogiri::HTML(response.body).at_css("input[name='review_token']")["value"]

        expect do
          post approve_admin_audience_segment_path(draft), params: { review_token: token }
        end.to change(AuditLog, :count).by(1)
        expect(AuditLog.last).to have_attributes(
          user_id: admin_user.id,
          slug: "audience_segment_approve",
          data: { "action" => "audience_segment_approve", "audience_segment_id" => draft.id },
        )
        expect(draft.reload).to be_approved
        expect(response).to redirect_to(admin_audience_segment_path(draft))
        follow_redirect!
        expect(response.body).to include("1 member", new_admin_email_path(audience_segment_id: draft.id))
        expect(response.body).not_to include(add_users_admin_audience_segment_path(draft),
                                             edit_admin_audience_segment_path(draft),
                                             approve_admin_audience_segment_path(draft), "@#{member.username}")
      end

      it "asks staff to review again when the list changes after review" do
        draft.segmented_users.create!(user: member)
        get review_admin_audience_segment_path(draft)
        token = Nokogiri::HTML(response.body).at_css("input[name='review_token']")["value"]
        SegmentedUsers::BulkDelete.call(draft, user_ids: [member.id])
        SegmentedUsers::BulkUpsert.call(draft, user_ids: [regular_user.id])

        expect do
          post approve_admin_audience_segment_path(draft), params: { review_token: token }
        end.not_to change(AuditLog, :count)
        expect(draft.reload).to be_draft
        expect(flash[:danger]).to include(I18n.t("models.audience_segment.stale_review"))
      end

      it "renders draft and approved summaries without querying membership, even for a deep page or search" do
        SegmentedUsers::BulkUpsert.call(draft, user_ids: [member.id])
        queries = []
        capture = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
        read_summary = lambda do |path|
          ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
            get path, params: { page: 40_000, search: member.username }
          end
          expect(response).to have_http_status(:ok)
          expect(response.body).to include("1 member")
          expect(response.body).not_to include("@#{member.username}", "Search members", "Remove Selected")
        end
        read_summary.call(admin_audience_segment_path(draft))
        read_summary.call(review_admin_audience_segment_path(draft))
        draft.approve!(review_token: draft.reload.review_token)
        read_summary.call(admin_audience_segment_path(draft))
        expect(queries.grep(/(?:FROM|JOIN) "segmented_users"/i)).to be_empty
      end

      it "rejects synchronous draft imports before parsing the supplied identifiers or saved query" do
        allow(SegmentedUsers::UserIdentifierParser).to receive(:call).and_call_original
        attributes = { audience_segment: { name: "Import" } }
        [{ user_identifiers: "123," * 10_001 }, { user_query_id: 1 }].each do |input|
          expect do
            post admin_audience_segments_path, params: attributes.merge(input)
          end.not_to change(AudienceSegment, :count)
          expect(response).to have_http_status(:unprocessable_entity)
          expect(response.body).to include(I18n.t("admin.audience_segments_controller.use_membership_api"))
        end
        expect(SegmentedUsers::UserIdentifierParser).not_to have_received(:call)
      end

      it "routes draft membership edits to the API and refuses to destroy a populated draft" do
        draft.segmented_users.create!(user: member)
        allow(SegmentedUsers::UserIdentifierParser).to receive(:call).and_call_original
        post add_users_admin_audience_segment_path(draft), params: { user_query_id: 1 }
        expect(flash[:danger]).to eq(I18n.t("admin.audience_segments_controller.use_membership_api"))
        put remove_users_admin_audience_segment_path(draft), params: { user_ids: [member.id] }
        delete remove_user_admin_audience_segment_path(draft), params: { user_id: member.id }
        patch admin_audience_segment_path(draft), params: {
          audience_segment: { name: "Renamed", user_ids: [member.id] }
        }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(draft.reload.name).to eq("Workshop audience")
        expect { delete admin_audience_segment_path(draft) }.not_to change(AudienceSegment, :count)
        expect(flash[:danger]).to be_present
        expect(draft.users).to contain_exactly(member)
        expect(SegmentedUsers::UserIdentifierParser).not_to have_received(:call)
      end

      it "can delete an empty draft" do
        draft
        expect { delete admin_audience_segment_path(draft) }.to change(AudienceSegment, :count).by(-1)
      end

      it "does not offer approval for an empty draft or a legacy segment" do
        get review_admin_audience_segment_path(draft)
        expect(response.body).not_to include(approve_admin_audience_segment_path(draft))
        expect(response.body).to include("Add at least one member")
        post approve_admin_audience_segment_path(draft), params: { review_token: draft.review_token }
        expect(draft.reload).to be_draft

        post approve_admin_audience_segment_path(manual_segment)
        expect(response).to have_http_status(:not_found)
        expect(manual_segment.reload).to be_legacy
      end

      it "preserves approval even if an edit request is sent directly" do
        draft.segmented_users.create!(user: member)
        draft.approve!(review_token: draft.reload.review_token)
        FeatureFlag.disable(:audience_segment_drafts)

        patch admin_audience_segment_path(draft), params: { audience_segment: { name: "Renamed" } }
        delete remove_user_admin_audience_segment_path(draft), params: { user_id: member.id }
        put remove_users_admin_audience_segment_path(draft), params: { user_ids: [member.id] }
        post add_users_admin_audience_segment_path(draft), params: { user_identifiers: regular_user.username }
        delete admin_audience_segment_path(draft)

        expect(draft.reload.name).to eq("Workshop audience")
        expect(draft.users).to contain_exactly(member)
        expect(flash[:danger]).to be_present
      end

      it "does not approve existing drafts or convert an open draft form to legacy when disabled" do
        draft.segmented_users.create!(user: member)
        FeatureFlag.disable(:audience_segment_drafts)

        post approve_admin_audience_segment_path(draft), params: { review_token: draft.review_token }
        expect(response).to have_http_status(:not_found)
        expect(draft.reload).to be_draft
        expect do
          post admin_audience_segments_path, params: { create_draft: "1", audience_segment: { name: "No fallback" } }
        end.not_to change(AudienceSegment, :count)
      end
    end

    describe "GET /admin/audience_segments" do
      it "renders manual and system segments and filters custom segments by search term", :aggregate_failures do
        manual_segment
        system_segment
        create(:audience_segment, name: "Beta Testers")

        get admin_audience_segments_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Alpha Testers", "Beta Testers", system_segment.display_name)

        get admin_audience_segments_path, params: { search: "Alpha" }
        expect(response.body).to include("Alpha Testers")
        expect(response.body).not_to include("Beta Testers")
      end

      it "batches email counts and caches system segment user counts without N+1 queries", :aggregate_failures do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        system_segment
        second_manual = create(:audience_segment, name: "Beta Testers")
        create(:email, status: "draft", audience_segment: manual_segment)
        create(:email, status: "draft", audience_segment: second_manual)

        queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql].to_s
          next if payload[:name] == "SCHEMA" || sql.match?(/\A(?:BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

          queries << sql
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_audience_segments_path
        end

        email_count_queries = queries.grep(/FROM "emails"/i)
        left_join_segmented_users_queries = queries.grep(/LEFT OUTER JOIN "segmented_users"/i)
        expect(email_count_queries.size).to eq(1)
        expect(left_join_segmented_users_queries).to be_empty
        expect(Rails.cache.read(AudienceSegment::SYSTEM_USER_COUNTS_CACHE_KEY)).to be_a(Hash)

        system_segment.touch
        expect(Rails.cache.read(AudienceSegment::SYSTEM_USER_COUNTS_CACHE_KEY)).to be_nil
      end
    end

    describe "GET /admin/audience_segments/new" do
      it "renders the new template" do
        get new_admin_audience_segment_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('name="audience_segment[name]"')
        expect(response.body).to include('name="user_identifiers"')
      end
    end

    describe "POST /admin/audience_segments" do
      let(:user1) { create(:user, username: "devuser1") }
      let(:user2) { create(:user, username: "devuser2") }

      it "creates manual segments with optional initial users, query results, warnings, and blank-name validation",
         :aggregate_failures do
        expect do
          post admin_audience_segments_path, params: {
            audience_segment: { name: "New Segment" }
          }
        end.to change(AudienceSegment, :count).by(1)

        created = AudienceSegment.last
        expect(created.name).to eq("New Segment")
        expect(created).to be_manual
        expect(created).to be_legacy
        expect(response).to redirect_to(admin_audience_segment_path(created))
        follow_redirect!
        expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.created"))

        user1
        expect do
          post admin_audience_segments_path, params: {
            audience_segment: { name: "Segment with Users" },
            user_identifiers: "@devuser1, #{user2.email}"
          }
        end.to change(AudienceSegment, :count).by(1)

        created = AudienceSegment.last
        expect(created.users).to contain_exactly(user1, user2)
        expect(flash[:success]).to include("Segment created with 2 user(s).")

        expect do
          post admin_audience_segments_path, params: {
            audience_segment: { name: "Segment with Bad Users" },
            user_identifiers: "non_existent_username_123"
          }
        end.to change(AudienceSegment, :count).by(1)

        expect(flash[:warning]).to eq(I18n.t("admin.audience_segments_controller.no_valid_users_found"))

        query = create(:user_query, name: "Dev Users Query", created_by: admin_user,
                                    query: "SELECT id FROM users WHERE username = 'devuser1'")
        post admin_audience_segments_path, params: {
          audience_segment: { name: "Segment from Query" },
          user_query_id: query.id
        }

        created = AudienceSegment.last
        expect(created.users).to contain_exactly(user1)

        expect do
          post admin_audience_segments_path, params: {
            audience_segment: { name: "" }
          }
        end.not_to change(AudienceSegment, :count)

        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    describe "GET /admin/audience_segments/:id" do
      let_it_be(:member_user, refind: true) { create(:user, username: "member1", email: "member1@example.com") }

      it "shows segment details, searches members, normalizes malformed pages, and hides Next at MAX_PAGE",
         :aggregate_failures do
        manual_segment.segmented_users.create!(user: member_user)
        other_user = create(:user, username: "other_member")
        manual_segment.segmented_users.create!(user: other_user)

        get admin_audience_segment_path(manual_segment)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Alpha Testers", "member1", "other_member")

        get admin_audience_segment_path(manual_segment), params: { search: "member1" }
        expect(response.body).to include("member1")
        expect(response.body).not_to include("other_member")

        ["abc", -5, %w[2], { nested: "2" }].each do |malformed|
          get admin_audience_segment_path(manual_segment), params: { page: malformed }
          expect(response).to have_http_status(:ok)
          expect(response.body).to include("member1")
        end

        stub_const("Admin::AudienceSegmentsController::MEMBERS_PER_PAGE", 1)
        stub_const("Admin::AudienceSegmentsController::MAX_PAGE", 1)
        get admin_audience_segment_path(manual_segment), params: { page: 999_999_999 }
        doc = Nokogiri::HTML(response.body)
        expect(response).to have_http_status(:ok)
        expect(doc.at_css('nav.admin-pagination a[rel="next"]')).to be_nil
      end

      it "avoids duplicate segmented_users or emails COUNT(*) queries and unused profile preloads",
         :aggregate_failures do
        manual_segment.segmented_users.create!(user: member_user)
        create(:email, status: "draft", subject: "Segment Newsletter", audience_segment: manual_segment)

        queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql].to_s
          next if payload[:name] == "SCHEMA" || sql.match?(/\A(?:BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

          queries << sql
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_audience_segment_path(manual_segment)
        end

        expect(response.body).to include("Segment Newsletter")
        expect(queries.grep(/SELECT COUNT\(\*\) FROM "segmented_users"/i)).to be_empty
        expect(queries.grep(/SELECT COUNT\(\*\) FROM "emails"/i)).to be_empty
        expect(queries.grep(/FROM "profiles"/i)).to be_empty
        expect(queries.grep(/ORDER BY segmented_users\.user_id DESC/i).size).to eq(1)
        expect(queries.grep(/ORDER BY segmented_users\.created_at DESC/i)).to be_empty
        expect(queries.grep(/SELECT "users"\."id", "users"\."username", "users"\."name"/i).size).to eq(1)
      end

      it "caches summary counts across pagination and refreshes them on controller and bulk mutations",
         :aggregate_failures do
        manual_segment.segmented_users.create!(user: member_user)
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)

        get admin_audience_segment_path(manual_segment)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Segment Members (1)")

        warm_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql].to_s
          next if payload[:name] == "SCHEMA" || sql.match?(/\A(?:BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

          warm_queries << sql
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_audience_segment_path(manual_segment), params: { page: 2 }
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("views.pagination.aria_previous"))
        expect(warm_queries.grep(/SELECT COUNT\(\*\)/i)).to be_empty

        new_member = create(:user, username: "cache_bust_member")
        post add_users_admin_audience_segment_path(manual_segment), params: { user_identifiers: new_member.username }
        expect(memory_cache.read("admin/#{manual_segment.reload.cache_key_with_version}/summary_counts")).to be_nil

        get admin_audience_segment_path(manual_segment)
        expect(response.body).to include("Segment Members (2)")

        delete remove_user_admin_audience_segment_path(manual_segment), params: { user_id: new_member.id }
        expect(memory_cache.read("admin/#{manual_segment.reload.cache_key_with_version}/summary_counts")).to be_nil

        get admin_audience_segment_path(manual_segment)
        expect(response.body).to include("Segment Members (1)")

        SegmentedUsers::BulkUpsert.call(manual_segment, user_ids: [new_member.id])
        get admin_audience_segment_path(manual_segment)
        expect(response.body).to include("Segment Members (2)")

        SegmentedUsers::BulkDelete.call(manual_segment, user_ids: [new_member.id])
        get admin_audience_segment_path(manual_segment)
        expect(response.body).to include("Segment Members (1)")
      end

      it "still queries email_eligible_users when a system segment has a stale cached total of zero" do
        memory_cache = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_cache)

        eligible_user = create(:user)
        eligible_user.notification_setting.update!(email_newsletter: true)
        system_segment.segmented_users.create!(user: eligible_user)
        memory_cache.write(AudienceSegment::SYSTEM_USER_COUNTS_CACHE_KEY, { system_segment.id => 0 })

        get admin_audience_segment_path(system_segment), params: { page: 2 }

        expect(response).to have_http_status(:ok)
        cached = memory_cache.read("admin/#{system_segment.cache_key_with_version}/summary_counts")
        expect(cached[:email_eligible]).to eq(1)
      end
    end

    describe "PATCH /admin/audience_segments/:id" do
      it "updates manual segment name, rejects blank names, and protects system segments", :aggregate_failures do
        patch admin_audience_segment_path(manual_segment), params: {
          audience_segment: { name: "Updated Alpha" }
        }
        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(manual_segment.reload.name).to eq("Updated Alpha")

        patch admin_audience_segment_path(manual_segment), params: {
          audience_segment: { name: "" }
        }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(manual_segment.reload.name).to eq("Updated Alpha")

        patch admin_audience_segment_path(system_segment), params: {
          audience_segment: { name: "Try to override" }
        }
        expect(response).to redirect_to(admin_audience_segments_path)
        expect(flash[:danger]).to eq(I18n.t("admin.audience_segments_controller.system_segment_protected"))
      end
    end

    describe "POST /admin/audience_segments/:id/add_users" do
      it "adds users, reports duplicates and unresolved identifiers, and surfaces query errors",
         :aggregate_failures do
        create(:user, username: "new_recruit")

        expect do
          post add_users_admin_audience_segment_path(manual_segment), params: {
            user_identifiers: "new_recruit"
          }
        end.to change(manual_segment.segmented_users, :count).by(1)

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:success]).to include("1 user(s) successfully added")

        post add_users_admin_audience_segment_path(manual_segment), params: {
          user_identifiers: "new_recruit, missing_person_404"
        }

        expect(flash[:success]).to include("1 user(s) were already in this segment.")
        expect(flash[:success]).to include("Could not resolve: missing_person_404.")

        broken_query = create(:user_query, name: "Broken Query", created_by: admin_user)
        executor = instance_double(UserQueryExecutor)
        allow(UserQueryExecutor).to receive(:new).with(broken_query).and_return(executor)
        allow(executor).to receive(:each_id_batch).and_raise(StandardError.new("Execution failed"))

        post add_users_admin_audience_segment_path(manual_segment), params: {
          user_query_id: broken_query.id
        }

        expect(flash[:danger]).to include("Failed to execute user query: Execution failed")
      end
    end

    describe "DELETE /admin/audience_segments/:id/remove_user" do
      it "warns when removing a non-member and removes an existing member", :aggregate_failures do
        member = create(:user)
        manual_segment.segmented_users.create!(user: member)

        delete remove_user_admin_audience_segment_path(manual_segment), params: {
          user_id: admin_user.id
        }

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:warning]).to eq(I18n.t("admin.audience_segments_controller.user_not_in_segment"))

        expect do
          delete remove_user_admin_audience_segment_path(manual_segment), params: {
            user_id: member.id
          }
        end.to change(manual_segment.segmented_users, :count).by(-1)

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.user_removed"))
      end
    end

    describe "PUT /admin/audience_segments/:id/remove_users" do
      it "warns on empty or non-member selections and removes multiple members in bulk", :aggregate_failures do
        member1 = create(:user)
        member2 = create(:user)
        manual_segment.segmented_users.create!(user: member1)
        manual_segment.segmented_users.create!(user: member2)

        put remove_users_admin_audience_segment_path(manual_segment), params: {
          user_ids: []
        }

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:warning]).to eq(I18n.t("admin.audience_segments_controller.no_users_selected"))

        put remove_users_admin_audience_segment_path(manual_segment), params: {
          user_ids: [admin_user.id]
        }

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:warning]).to eq(I18n.t("admin.audience_segments_controller.no_users_removed"))

        expect do
          put remove_users_admin_audience_segment_path(manual_segment), params: {
            user_ids: [member1.id, member2.id]
          }
        end.to change(manual_segment.segmented_users, :count).by(-2)

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.users_removed", count: 2))
      end
    end

    describe "DELETE /admin/audience_segments/:id" do
      it "enforces deletion guards for system, email-linked, and active-billboard segments and deletes eligible ones",
         :aggregate_failures do
        system_segment
        manual_segment

        expect do
          delete admin_audience_segment_path(system_segment)
        end.not_to change(AudienceSegment, :count)

        expect(response).to redirect_to(admin_audience_segments_path)
        expect(flash[:danger]).to eq(I18n.t("admin.audience_segments_controller.system_segment_protected"))

        email = create(:email, status: "draft", audience_segment: manual_segment)
        expect do
          delete admin_audience_segment_path(manual_segment)
        end.not_to change(AudienceSegment, :count)

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:danger]).to be_present
        email.destroy!

        active_billboard = create(:billboard, audience_segment: manual_segment, approved: true, published: true)
        expect do
          delete admin_audience_segment_path(manual_segment)
        end.not_to change(AudienceSegment, :count)

        expect(response).to redirect_to(admin_audience_segment_path(manual_segment))
        expect(flash[:danger]).to be_present
        active_billboard.destroy!

        expect do
          delete admin_audience_segment_path(manual_segment)
        end.to change(AudienceSegment, :count).by(-1)

        expect(response).to redirect_to(admin_audience_segments_path)
        expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.deleted"))

        segment_with_draft_billboard = create(:audience_segment, name: "Draft Billboard Segment")
        create(:billboard, audience_segment: segment_with_draft_billboard, approved: false, published: false)
        expect do
          delete admin_audience_segment_path(segment_with_draft_billboard)
        end.to change(AudienceSegment, :count).by(-1)

        expect(response).to redirect_to(admin_audience_segments_path)
        expect(flash[:success]).to eq(I18n.t("admin.audience_segments_controller.deleted"))
      end
    end
  end
end
