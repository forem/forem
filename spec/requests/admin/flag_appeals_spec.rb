require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Admin::FlagAppeals" do
  # Group setup runs before the per-example subforem reset. Re-fetch the
  # records after each rollback so resolutions and cached roles stay local.
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user)
  end
  let_it_be(:appeal, refind: true) { create(:flag_appeal, user: user, appealable: user) }
  let_it_be(:admin, refind: true) { create(:user, :super_admin) }

  def sign_in_admin
    # The :super_admin factory leaves roles loaded for authorization.
    admin.roles.load
    sign_in admin
  end

  describe "GET /admin/moderation/flag_appeals" do
    it "renders the index queue page" do
      sign_in_admin
      get admin_flag_appeals_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Flag Appeals Queue")
      expect(response.body).to include("Flag Appeal ##{appeal.id}")
    end
  end

  describe "GET /admin/moderation/flag_appeals/:id" do
    it "renders the show appeal details page" do
      sign_in_admin
      get admin_flag_appeal_path(appeal)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Flag Appeal ##{appeal.id}")
    end
  end

  describe "PATCH /admin/moderation/flag_appeals/:id" do
    before { sign_in_admin }

    it "approves the appeal when resolution=approve" do
      patch admin_flag_appeal_path(appeal), params: { resolution: "approve" }

      expect(response).to redirect_to(admin_flag_appeals_path(status: "approved"))
      expect(appeal.reload.approved?).to be true
    end

    it "creates a moderator audit log for the resolution" do
      Audit::Subscribe.listen(:moderator)

      expect do
        patch admin_flag_appeal_path(appeal), params: { resolution: "approve" }
      end.to change(AuditLog, :count).by(1)
      expect(AuditLog.last.data).to include("id" => appeal.id.to_s, "resolution" => "approve")
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "rejects the appeal when resolution=reject" do
      patch admin_flag_appeal_path(appeal), params: { resolution: "reject" }

      expect(response).to redirect_to(admin_flag_appeals_path(status: "rejected"))
      expect(appeal.reload.rejected?).to be true
    end

    it "blocks re-resolution when the appeal is already resolved" do
      appeal.update!(status: :approved, resolved_by: admin)
      allow(Appeals::Resolver).to receive(:approve)
      allow(Appeals::Resolver).to receive(:reject)

      patch admin_flag_appeal_path(appeal), params: { resolution: "reject" }

      expect(Appeals::Resolver).not_to have_received(:approve)
      expect(Appeals::Resolver).not_to have_received(:reject)
      expect(response).to redirect_to(admin_flag_appeals_path(status: "approved"))
      expect(flash[:alert]).to eq(I18n.t("admin.flag_appeals_controller.already_resolved"))
      expect(appeal.reload.approved?).to be true
    end

    it "reports already-resolved when another resolution wins the race after the status check" do
      allow(Appeals::Resolver).to receive(:approve).and_return(false)

      patch admin_flag_appeal_path(appeal), params: { resolution: "approve" }

      expect(response).to redirect_to(admin_flag_appeals_path(status: "pending"))
      expect(flash[:alert]).to eq(I18n.t("admin.flag_appeals_controller.already_resolved"))
      expect(flash[:notice]).to be_nil
    end

    it "rejects unknown resolutions without resolving the appeal" do
      patch admin_flag_appeal_path(appeal), params: { resolution: "delete_everything" }

      expect(flash[:alert]).to eq(I18n.t("admin.flag_appeals_controller.invalid_action"))
      expect(appeal.reload.open?).to be true
    end
  end

  describe "authorization" do
    it "does not let a regular user view the queue" do
      sign_in create(:user)
      expect { get admin_flag_appeals_path }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "does not let a regular user resolve an appeal" do
      sign_in create(:user)
      expect do
        patch admin_flag_appeal_path(appeal), params: { resolution: "approve" }
      end.to raise_error(Pundit::NotAuthorizedError)

      expect(appeal.reload.open?).to be true
    end

    it "allows a FlagAppeal single_resource_admin to view and resolve appeals" do
      resource_admin = create(:user)
      resource_admin.add_role(:single_resource_admin, FlagAppeal)
      sign_in resource_admin

      get admin_flag_appeals_path
      expect(response).to have_http_status(:ok)

      patch admin_flag_appeal_path(appeal), params: { resolution: "approve" }
      expect(appeal.reload.approved?).to be true
      expect(appeal.resolved_by).to eq(resource_admin)
    end

    it "enforces restricted FlagAppeal sub-permissions on admin UI endpoints", :aggregate_failures do
      reject_bot = create(:user)
      reject_bot.add_role(:single_resource_admin, FlagAppeal)
      SubPermissions.update_grant(
        user: reject_bot,
        resource_type: "FlagAppeal",
        sub_permissions: SubPermissions.build(allow: %w[reject]),
      )
      sign_in reject_bot

      expect { get admin_flag_appeals_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { get admin_flag_appeal_path(appeal) }.to raise_error(Pundit::NotAuthorizedError)
      expect do
        patch admin_flag_appeal_path(appeal), params: { resolution: "approve" }
      end.to raise_error(Pundit::NotAuthorizedError)

      Audit::Subscribe.listen(:moderator)
      begin
        expect do
          patch admin_flag_appeal_path(appeal), params: { resolution: "reject" }
        end.to change { AuditLog.where(user_id: reject_bot.id, slug: "admin_flag_appeal_reject").count }.by(1)
        expect(response).to redirect_to(root_path)
        expect(appeal.reload.rejected?).to be true

        approve_bot = create(:user)
        approve_bot.add_role(:single_resource_admin, FlagAppeal)
        SubPermissions.update_grant(
          user: approve_bot,
          resource_type: "FlagAppeal",
          sub_permissions: SubPermissions.build(allow: %w[approve]),
        )
        sign_in approve_bot

        human_banned = create(:user, :suspended)
        human_ban_appeal = create(:flag_appeal, user: human_banned, appealable: human_banned)
        expect do
          patch admin_flag_appeal_path(human_ban_appeal), params: { resolution: "approve" }
        end.not_to change(AuditLog, :count)
        expect(flash[:alert]).to eq(I18n.t("admin.flag_appeals_controller.restricted_refused"))
        expect(human_ban_appeal.reload.open?).to be true

        own_article = create(:article, user: approve_bot, automod_label: "clear_and_obvious_spam")
        self_appeal = create(:flag_appeal, user: approve_bot, appealable: own_article)
        expect do
          patch admin_flag_appeal_path(self_appeal), params: { resolution: "approve" }
        end.not_to change(AuditLog, :count)
        expect(flash[:alert]).to eq(I18n.t("admin.flag_appeals_controller.restricted_refused"))
        expect(self_appeal.reload.open?).to be true
      ensure
        Audit::Subscribe.forget(:moderator)
      end
    end
  end

  describe "when the appealed content was deleted" do
    it "still renders the queue" do
      sign_in_admin
      article = create(:article, user: user)
      create(:flag_appeal, user: user, appealable: article)
      article.delete

      get admin_flag_appeals_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Deleted from database")
    end
  end

  describe "query efficiency and countless pagination on index" do
    before { sign_in_admin }

    it "batches commentable/author preloads and trims heavy columns without N+1 or COUNT queries" do
      article_a = create(:article, user: create(:user))
      article_b = create(:article, user: create(:user))
      comment_a = create(:comment, user: create(:user), commentable: article_a)
      comment_b = create(:comment, user: create(:user), commentable: article_b)
      create(:flag_appeal, user: comment_a.user, appealable: comment_a)
      create(:flag_appeal, user: comment_b.user, appealable: comment_b)
      create(:flag_appeal, user: article_a.user, appealable: article_a)

      queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_flag_appeals_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(article_a.title, article_b.title, comment_a.path, comment_b.path)
      expect(queries.grep(/COUNT\(\*\).*flag_appeals/i)).to be_empty
      expect(queries.grep(/"articles"\.\*/)).to be_empty
      expect(queries.grep(/"users"\.\*.*WHERE "users"\."id"/)).to be_empty
      expect(queries.grep(/"comments"\.\*/)).to be_empty
      expect(queries.grep(/FROM "articles"/).size).to eq(2)
    end

    it "paginates without COUNT(*) and preserves status across pages" do
      stub_const("Admin::FlagAppealsController::PER_PAGE", 2)
      resolver = create(:user, :super_admin)
      3.times do
        u = create(:user)
        create(:flag_appeal, user: u, appealable: u, status: :approved, resolved_by: resolver)
      end

      get admin_flag_appeals_path(status: "approved")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(resolver.name))
      expect(response.body).to include("page=2")
      expect(response.body).to include("status=approved")

      get admin_flag_appeals_path(status: "approved", page: 2)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("views.pagination.aria_previous"))
    end

    it "handles non-scalar page params safely and hides the next link at MAX_PAGE" do
      stub_const("Admin::FlagAppealsController::PER_PAGE", 1)
      stub_const("Admin::FlagAppealsController::MAX_PAGE", 2)
      2.times do
        u = create(:user)
        create(:flag_appeal, user: u, appealable: u)
      end

      get admin_flag_appeals_path(page: ["1"])
      expect(response).to have_http_status(:ok)

      get admin_flag_appeals_path(page: 99)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("views.pagination.aria_previous"))
      expect(response.body).not_to include(I18n.t("views.pagination.aria_next"))
    end

    it "filters by allowlisted ai_recommendation values and preserves the filter across pagination",
       :aggregate_failures do
      stub_const("Admin::FlagAppealsController::PER_PAGE", 2)
      u_auto = create(:user)
      u_confirm1 = create(:user)
      u_confirm2 = create(:user)
      u_confirm3 = create(:user)
      auto_appeal = create(:flag_appeal, user: u_auto, appealable: u_auto, ai_recommendation: :auto_unflag)
      confirm1 = create(:flag_appeal, user: u_confirm1, appealable: u_confirm1, ai_recommendation: :confirm_flag)
      confirm2 = create(:flag_appeal, user: u_confirm2, appealable: u_confirm2, ai_recommendation: :confirm_flag)
      confirm3 = create(:flag_appeal, user: u_confirm3, appealable: u_confirm3, ai_recommendation: :confirm_flag)

      get admin_flag_appeals_path(ai_recommendation: "auto_unflag")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Flag Appeal ##{auto_appeal.id}")
      expect(response.body).not_to include("Flag Appeal ##{confirm1.id}")

      get admin_flag_appeals_path(ai_recommendation: "confirm_flag")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Flag Appeal ##{confirm3.id}", "Flag Appeal ##{confirm2.id}")
      expect(response.body).not_to include("Flag Appeal ##{auto_appeal.id}")
      next_href = Nokogiri::HTML(response.body).at_css('a[rel="next"]')&.[]("href")
      expect(next_href).to include("ai_recommendation=confirm_flag", "page=2")

      get admin_flag_appeals_path(ai_recommendation: "confirm_flag", page: 2)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Flag Appeal ##{confirm1.id}")
      prev_href = Nokogiri::HTML(response.body).at_css('a[rel="prev"]')&.[]("href")
      expect(prev_href).to include("ai_recommendation=confirm_flag")

      get admin_flag_appeals_path(ai_recommendation: "invalid_value")
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("invalid_value")
      expect(response.body).to include("Flag Appeal ##{confirm3.id}")
    end

    it "normalizes invalid and nested status parameters without raising", :aggregate_failures do
      get admin_flag_appeals_path, params: { status: { a: "b" } }
      expect(response).to have_http_status(:ok)

      get admin_flag_appeals_path(status: "invalid_status")
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("invalid_status")
    end
  end
end
