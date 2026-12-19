require "rails_helper"
require "requests/shared_examples/article_for_notices"

RSpec.describe "Organization article notices", :proper_status do
  include_context "with a published article for notices", with_organization: true

  # Memberships and suspension belong to each example. The membership factory
  # disables the model's after_create callback globally, so use the association.
  let_it_be(:org_admin, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:manage_path) { "#{article.path}/manage" }
  let(:notice_path) { "#{manage_path}/organization_notice" }
  let(:moderator_audits) { AuditLog.where(category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY) }
  let(:notice_attributes) { { body_markdown: "The API has [moved](https://example.com/migration).", placement: "body" } }

  def create_organization_notice(owner: organization, **attributes)
    article.article_notices.create!(owner: owner, **notice_attributes, **attributes)
  end

  shared_examples "denied organization notice mutations" do
    it "blocks saving and removing the organization's notice without auditing", :aggregate_failures do
      Audit::Subscribe.listen(:moderator)
      notice = create_organization_notice

      patch notice_path, params: { article_notice: { body_markdown: "Different notice" } }
      expect(response).to have_http_status(:not_found)
      expect(notice.reload.body_markdown).to eq(notice_attributes[:body_markdown])

      expect { delete notice_path }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
      expect(moderator_audits).to be_empty
    ensure
      Audit::Subscribe.forget(:moderator)
    end
  end

  context "when signed in as an organization admin" do
    before do
      org_admin.organization_memberships.create!(organization: organization, type_of_user: "admin")
      sign_in org_admin
    end

    it "audits only completed changes using actor and object IDs, not notice content", :aggregate_failures do
      Audit::Subscribe.listen(:moderator)
      patch notice_path, params: { article_notice: notice_attributes }
      notice_id = article.article_notices.organization_owned.pick(:id)
      patch notice_path, params: { article_notice: notice_attributes }
      patch notice_path, params: { article_notice: { body_markdown: "" } }
      expect(response).to have_http_status(:unprocessable_entity)
      patch notice_path, params: { article_notice: { placement: "discussion" } }
      delete notice_path
      delete notice_path

      expected = %w[create_organization_notice update_organization_notice remove_organization_notice].map do |action|
        [org_admin.id, { "action" => action, "article_id" => article.id,
                         "article_notice_id" => notice_id, "organization_id" => organization.id }]
      end
      expect(moderator_audits.order(:id).pluck(:user_id, :data)).to eq(expected)
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "adds, edits, moves, and removes one organization notice without changing the site notice",
       :aggregate_failures do
      site_notice = article.article_notices.create!(body_markdown: "From the site", placement: "body")
      original_site_notice = site_notice.attributes
      other_org = create(:organization)
      get manage_path
      expect(response).to have_http_status(:ok)
      form = Nokogiri::HTML(response.body).at_css("#section-organization-notice")
      expect(form.at_css("form[action='#{notice_path}']")).to be_present
      expect(form.at_css("#organization-notice-placement-body[checked]")).to be_present

      proposed_notice = notice_attributes.merge(owner_type: "Organization", owner_id: other_org.id)
      expect do
        patch notice_path, params: { article_notice: proposed_notice }
      end.to change(ArticleNotice, :count).by(1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to("#{manage_path}#section-organization-notice")
      notice = article.article_notices.organization_owned.sole
      expect(notice).to have_attributes(owner: organization, **notice_attributes)
      expect(Nokogiri::HTML5.fragment(notice.processed_html).at_css("a")["rel"].split).to include("nofollow", "ugc")

      changes = { body_markdown: "Follow the new API guide.", placement: "discussion" }
      expect do
        patch notice_path, params: { article_notice: changes }
      end.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:see_other)
      expect(notice.reload).to have_attributes(**changes)

      follow_redirect!
      form = Nokogiri::HTML(response.body).at_css("#section-organization-notice")
      expect(form.at_css("#organization-notice-placement-discussion[checked]")).to be_present
      expect(form.at_css("input[name='_method'][value='delete']")).to be_present
      expect { delete notice_path }.to change(ArticleNotice, :count).by(-1)
      expect(response).to redirect_to("#{manage_path}#section-organization-notice")
      expect(site_notice.reload.attributes).to eq(original_site_notice)
    end

    it "shows the organization's notice to readers under the organization's name", :aggregate_failures do
      patch notice_path, params: { article_notice: notice_attributes }
      sign_out org_admin
      get article.path

      banner = Nokogiri::HTML(response.body).at_css("aside.article-notice--organization")
      expect(banner.at_css("h2").text).to eq("Notice from #{organization.name}")
      expect(banner.at_css("a")["href"]).to eq("https://example.com/migration")
      expect(banner.at_css("a")["rel"].split).to include("nofollow", "ugc")
    end

    it "preserves invalid form values without saving them", :aggregate_failures do
      invalid_notice = { body_markdown: "Revised ![image](https://example.com/a.png)", placement: "discussion" }
      expect do
        patch notice_path, params: { article_notice: invalid_notice }
      end.not_to change(ArticleNotice, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      form = Nokogiri::HTML(response.body).at_css("#section-organization-notice")
      field = form.at_css("#organization-notice-body-markdown[aria-invalid='true']")
      expect(field.text.strip).to eq(invalid_notice[:body_markdown])
      expect(form.at_css("#organization-notice-placement-discussion[checked]")).to be_present
    end

    it "rejects stale forms after transfer even if the admin manages both organizations", :aggregate_failures do
      old_notice_path = notice_path
      other_org = create(:organization)
      org_admin.organization_memberships.create!(organization: other_org, type_of_user: "admin")
      article.update!(organization: other_org)
      new_notice = create_organization_notice(owner: other_org)

      patch old_notice_path, params: { article_notice: { body_markdown: "Changed from the old form" } }
      expect(response).to have_http_status(:not_found)
      expect(new_notice.reload.body_markdown).to eq(notice_attributes[:body_markdown])

      expect { delete old_notice_path }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "denies mutation while the article is a draft or scheduled", :aggregate_failures do
      article.update_columns(published: false, published_at: nil)
      expect do
        patch notice_path, params: { article_notice: notice_attributes }
      end.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)

      article.update_columns(published: true, published_at: 1.day.from_now)
      expect do
        patch notice_path, params: { article_notice: notice_attributes }
      end.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end

    context "when the article is an independent post" do
      let(:article) { create(:article, user: org_admin, with_tags: false, with_main_image: false) }

      it "does not offer or accept an organization notice", :aggregate_failures do
        get manage_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include('id="section-organization-notice"')

        expect do
          patch notice_path, params: { article_notice: notice_attributes }
        end.not_to change(ArticleNotice, :count)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "when signed in as an admin of a different organization" do
    before do
      org_admin.organization_memberships.create!(organization: create(:organization), type_of_user: "admin")
      sign_in org_admin
    end

    it_behaves_like "denied organization notice mutations"
  end

  context "when signed in as an ordinary organization member" do
    before do
      org_admin.organization_memberships.create!(organization: organization, type_of_user: "member")
      sign_in org_admin
    end

    it_behaves_like "denied organization notice mutations"
  end

  context "when signed in as a suspended organization admin" do
    before do
      org_admin.organization_memberships.create!(organization: organization, type_of_user: "admin")
      org_admin.add_role(:suspended)
      sign_in org_admin
    end

    it_behaves_like "denied organization notice mutations"
  end

  context "when the article author lacks organization admin rights" do
    before { sign_in author }

    it_behaves_like "denied organization notice mutations"

    it "hides notice controls even though the author can manage the post", :aggregate_failures do
      get manage_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('id="section-organization-notice"')
    end
  end

  context "when signed in as a site admin without organization admin rights" do
    before { sign_in create(:user, :admin, :without_profile, profile_image: nil) }

    it_behaves_like "denied organization notice mutations"

    it "hides organization notice controls on the manage page", :aggregate_failures do
      get manage_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('id="section-organization-notice"')
    end
  end
end
