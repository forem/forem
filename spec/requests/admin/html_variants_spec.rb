require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/customization/html_variants" do
  before_all { RequestStore.clear! }

  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:single_resource_admin, refind: true) do
    create(:user, :single_resource_admin, :without_profile, resource: HtmlVariant, profile_image: nil)
  end
  let_it_be(:wrong_single_resource_admin, refind: true) do
    create(:user, :single_resource_admin, :without_profile, resource: Article, profile_image: nil)
  end

  let(:get_resource) { get admin_html_variants_path }
  let(:params) do
    { name: "Banner", html: "<h1>Hello HTML Variants!</h1>", group: "campaign",
      approved: true, published: true }
  end
  let(:post_resource) { post admin_html_variants_path, params: params }

  it_behaves_like "an InternalPolicy dependant request", HtmlVariant do
    let(:user) { regular_user }
    let(:request) { get_resource }
  end

  context "when the user is not an admin" do
    before { sign_in regular_user }

    describe "GET /admin/customization/html_variants" do
      it "blocks the request" do
        expect { get_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    describe "POST /admin/customization/html_variants" do
      it "blocks the request" do
        expect { post_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  context "when the user is a super admin" do
    before { sign_in super_admin }

    describe "GET /admin/customization/html_variants" do
      it "allows the request" do
        get_resource
        expect(response).to have_http_status(:ok)
      end
    end

    describe "POST /admin/customization/html_variants" do
      it "creates a new html_variant" do
        expect do
          post_resource
        end.to change(HtmlVariant, :count).by(1)
      end
    end

    describe "PUT /admin/customization/html_variants" do
      let!(:html_variant) { create(:html_variant, user: regular_user, approved: false) }

      it "updates HtmlVariant's approved value" do
        Timecop.freeze(Time.current) do
          expect do
            put admin_html_variant_path(html_variant.id), params: params
          end.to change { html_variant.reload.approved }.from(false).to(true)
        end
      end
    end

    describe "DELETE /admin/customization/html_variants/:id" do
      let!(:html_variant) { create(:html_variant, user: regular_user) }

      it "deletes the Billboard" do
        expect do
          delete admin_html_variant_path(html_variant.id)
        end.to change(HtmlVariant, :count).by(-1)
        expect(response.body).to redirect_to admin_html_variants_path
      end
    end
  end

  context "when the user is a single resource admin" do
    before { sign_in single_resource_admin }

    describe "GET /admin/customization/html_variants" do
      it "allows the request" do
        get_resource
        expect(response).to have_http_status(:ok)
      end
    end

    describe "POST /admin/customization/html_variants" do
      it "creates a new html_variant" do
        expect do
          post_resource
        end.to change(HtmlVariant, :count).by(1)
      end
    end

    describe "PUT /admin/customization/html_variants" do
      let!(:html_variant) { create(:html_variant, user: regular_user, approved: false) }

      it "updates HtmlVariant's approved value" do
        Timecop.freeze(Time.current) do
          expect do
            put admin_html_variant_path(html_variant.id), params: params
          end.to change { html_variant.reload.approved }.from(false).to(true)
        end
      end
    end

    describe "DELETE /admin/customization/html_variants/:id" do
      let!(:html_variant) { create(:html_variant, user: regular_user) }

      it "deletes the Billboard" do
        expect do
          delete admin_html_variant_path(html_variant.id)
        end.to change(HtmlVariant, :count).by(-1)
        expect(response.body).to redirect_to admin_html_variants_path
      end
    end
  end

  context "when the user is the wrong single resource admin" do
    before { sign_in wrong_single_resource_admin }

    describe "GET /admin/customization/html_variants" do
      it "blocks the request" do
        expect { get_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    describe "POST /admin/customization/html_variants" do
      it "blocks the request" do
        expect { post_resource }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  context "with filters" do
    let_it_be(:other_admin) { create(:user, :admin, :without_profile, profile_image: nil) }

    before_all do
      create(:html_variant, user: super_admin, name: "Ruby Variant", group: "article_show_below_article_cta",
                            published: true, approved: true)
      create(:html_variant, user: other_admin, name: "Python Variant", group: "badge_landing_page", published: true)
      create(:html_variant, user: super_admin, name: "Java Variant", group: "campaign")
      create(:html_variant, user: super_admin, name: "Linux Variant", group: "campaign", published: true)
      create(:html_variant, user: other_admin, name: "Go Variant", group: "campaign", published: true, approved: true)
    end

    before { sign_in super_admin }

    describe "GET /admin/customization/html_variants" do
      it "returns only published and approved variants" do
        get_resource
        expect(response).to have_http_status(:ok)

        expect(response.body).to include("Ruby Variant")
        expect(response.body).to include("Go Variant")

        expect(response.body).not_to include("Linux Variant")
        expect(response.body).not_to include("Python Variant")
        expect(response.body).not_to include("Java Variant")
      end
    end

    describe "GET /admin/customization/html_variants?state=mine" do
      it "returns all of a user's variants whether published, approved or not" do
        get admin_html_variants_path, params: { state: "mine" }
        expect(response).to have_http_status(:ok)

        expect(response.body).to include("Ruby Variant")
        expect(response.body).to include("Java Variant")
        expect(response.body).to include("Linux Variant")

        expect(response.body).not_to include("Python Variant")
        expect(response.body).not_to include("Go Variant")
      end
    end

    describe "GET /admin/customization/html_variants?state=admin" do
      it "returns only published but not approved variants" do
        get admin_html_variants_path, params: { state: "admin" }
        expect(response).to have_http_status(:ok)

        expect(response.body).to include("Python Variant")
        expect(response.body).to include("Linux Variant")

        expect(response.body).not_to include("Ruby Variant")
        expect(response.body).not_to include("Java Variant")
        expect(response.body).not_to include("Go Variant")
      end
    end

    describe "GET /admin/customization/html_variants?state=[:group]" do
      it "returns only published and approved variants in the group" do
        get admin_html_variants_path, params: { state: "campaign" }
        expect(response).to have_http_status(:ok)

        expect(response.body).to include("Go Variant")

        expect(response.body).not_to include("Ruby Variant")
        expect(response.body).not_to include("Python Variant")
        expect(response.body).not_to include("Java Variant")
        expect(response.body).not_to include("Linux Variant")
      end
    end
  end
end
