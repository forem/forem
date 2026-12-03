require "rails_helper"

RSpec.describe "Organization article notices", :proper_status do
  let(:organization) { create(:organization) }
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:org_admin) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: author, organization: organization, with_tags: false, with_main_image: false) }
  let(:manage_path) { "#{article.path}/manage" }
  let(:notice_path) { "#{manage_path}/organization_notice" }
  let(:moderator_audits) { AuditLog.where(category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY) }
  let(:notice_attributes) do
    { message: "The API has moved.", placement: "body", link_url: "https://example.com/migration" }
  end

  shared_examples "denied organization notice mutations" do
    it "blocks saving and removing the organization's notice without auditing", :aggregate_failures do
      Audit::Subscribe.listen(:moderator)
      notice = article.create_organization_notice!(organization: organization, **notice_attributes)

      patch notice_path, params: { organization_article_notice: { message: "Different notice" } }
      expect(response).to have_http_status(:not_found)
      expect(notice.reload.message).to eq(notice_attributes[:message])

      expect { delete notice_path }.not_to change(OrganizationArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
      expect(moderator_audits).to be_empty
    ensure
      Audit::Subscribe.forget(:moderator)
    end
  end

  context "when signed in as an organization admin" do
    before do
      create(:organization_membership, organization: organization, user: org_admin, type_of_user: "admin")
      sign_in org_admin
    end

    it "audits only completed changes using actor and object IDs, not notice content", :aggregate_failures do
      Audit::Subscribe.listen(:moderator)
      patch notice_path, params: { organization_article_notice: notice_attributes }
      patch notice_path, params: { organization_article_notice: notice_attributes }
      patch notice_path, params: { organization_article_notice: { message: "" } }
      expect(response).to have_http_status(:unprocessable_entity)
      patch notice_path, params: { organization_article_notice: { placement: "discussion" } }
      delete notice_path
      delete notice_path

      expected = %w[create_organization_notice update_organization_notice remove_organization_notice].map do |action|
        [org_admin.id, { "action" => action, "article_id" => article.id, "organization_id" => organization.id }]
      end
      expect(moderator_audits.order(:id).pluck(:user_id, :data)).to eq(expected)
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "adds, edits, moves, and removes an organization notice without changing the site notice", :aggregate_failures do
      site_notice = article.create_site_notice!(message: "From the site", placement: "body")
      original_site_notice = site_notice.attributes
      other_org = create(:organization)
      get manage_path
      expect(response).to have_http_status(:ok)
      form = Nokogiri::HTML(response.body).at_css("#section-organization-notice")
      expect(form.at_css("form[action='#{notice_path}']")).to be_present
      expect(form.at_css("#organization-notice-placement-body[checked]")).to be_present

      proposed_notice = notice_attributes.merge(organization_id: other_org.id)
      expect do
        patch notice_path, params: { organization_article_notice: proposed_notice }
      end.to change(OrganizationArticleNotice, :count).by(1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to("#{manage_path}#section-organization-notice")
      notice = article.reload.organization_notice
      expect(notice).to have_attributes(organization: organization, **notice_attributes)

      changes = { message: "Follow the new API guide.", placement: "discussion", link_url: "" }
      expect do
        patch notice_path, params: { organization_article_notice: changes }
      end.not_to change(OrganizationArticleNotice, :count)
      expect(response).to have_http_status(:see_other)
      expect(notice.reload).to have_attributes(message: changes[:message], placement: "discussion")
      expect(notice.link_url).to be_blank

      follow_redirect!
      form = Nokogiri::HTML(response.body).at_css("#section-organization-notice")
      expect(form.at_css("#organization-notice-placement-discussion[checked]")).to be_present
      expect(form.at_css("input[name='_method'][value='delete']")).to be_present
      expect { delete notice_path }.to change(OrganizationArticleNotice, :count).by(-1)
      expect(response).to redirect_to("#{manage_path}#section-organization-notice")
      expect(site_notice.reload.attributes).to eq(original_site_notice)
    end

    it "preserves invalid form values without saving them", :aggregate_failures do
      invalid_notice = { message: "Revised message.", placement: "discussion", link_url: "not a URL" }
      expect do
        patch notice_path, params: { organization_article_notice: invalid_notice }
      end.not_to change(OrganizationArticleNotice, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      form = Nokogiri::HTML(response.body).at_css("#section-organization-notice")
      expect(form.at_css("#organization-notice-message").text.strip).to eq(invalid_notice[:message])
      expect(form.at_css("#organization-notice-placement-discussion[checked]")).to be_present
      expect(form.at_css("#organization-notice-link[aria-invalid='true']")["value"]).to eq(invalid_notice[:link_url])
    end

    it "rejects stale forms after transfer even if the admin manages both organizations", :aggregate_failures do
      old_notice_path = notice_path
      other_org = create(:organization)
      create(:organization_membership, organization: other_org, user: org_admin, type_of_user: "admin")
      article.update!(organization: other_org)
      new_notice = article.create_organization_notice!(organization: other_org, **notice_attributes)

      patch old_notice_path, params: { organization_article_notice: { message: "Changed from the old form" } }
      expect(response).to have_http_status(:not_found)
      expect(new_notice.reload.message).to eq(notice_attributes[:message])

      expect { delete old_notice_path }.not_to change(OrganizationArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "denies mutation while the article is a draft or scheduled", :aggregate_failures do
      article.update_columns(published: false, published_at: nil)
      expect do
        patch notice_path, params: { organization_article_notice: notice_attributes }
      end.not_to change(OrganizationArticleNotice, :count)
      expect(response).to have_http_status(:not_found)

      article.update_columns(published: true, published_at: 1.day.from_now)
      expect do
        patch notice_path, params: { organization_article_notice: notice_attributes }
      end.not_to change(OrganizationArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end

    context "when the article is an independent post" do
      let(:article) { create(:article, user: org_admin, with_tags: false, with_main_image: false) }

      it "does not offer or accept an organization notice", :aggregate_failures do
        get manage_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include('id="section-organization-notice"')

        expect do
          patch notice_path, params: { organization_article_notice: notice_attributes }
        end.not_to change(OrganizationArticleNotice, :count)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "when signed in as an admin of a different organization" do
    before do
      create(:organization_membership, organization: create(:organization), user: org_admin, type_of_user: "admin")
      sign_in org_admin
    end

    it_behaves_like "denied organization notice mutations"
  end

  context "when signed in as an ordinary organization member" do
    before do
      create(:organization_membership, organization: organization, user: org_admin, type_of_user: "member")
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
