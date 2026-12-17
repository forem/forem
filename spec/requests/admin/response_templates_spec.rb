require "rails_helper"

RSpec.describe "/admin/advanced/response_templates" do
  let(:admin) { create(:user, :admin) }

  before { sign_in admin }

  describe "GET /admin/advanced/response_templates" do
    it "renders with status 200" do
      get admin_response_templates_path
      expect(response).to have_http_status :ok
    end

    context "when there are response templates to render" do
      it "renders with status 200" do
        create(:response_template)
        get admin_response_templates_path
        expect(response).to have_http_status :ok
      end

      it "batch-preloads users, trims content, and avoids COUNT(*) queries", :aggregate_failures do
        authors = create_list(:user, 3)
        templates = authors.map.with_index do |author, idx|
          create(
            :response_template,
            user: author,
            type_of: "personal_comment",
            content_type: "body_markdown",
            title: "Template #{idx}",
            content: "Body #{idx}",
          )
        end

        queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA" || payload[:cached]

          queries << payload[:sql]
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_response_templates_path
        end

        expect(response).to have_http_status(:ok)
        authors.each { |author| expect(response.body).to include("@#{author.username}") }
        expect(response.body.index(templates.last.title)).to be < response.body.index(templates.first.title)

        rt_queries = queries.select { |sql| sql.include?('"response_templates"') }
        expect(rt_queries.size).to eq(1)
        expect(rt_queries.first).not_to include('"content"', '"response_templates".*', "SELECT *")
        expect(rt_queries.first).to include(
          'SELECT "response_templates"."id", "response_templates"."title", ' \
          '"response_templates"."type_of", "response_templates"."user_id" FROM',
        )
        expect(rt_queries.first).not_to include("COUNT(*)")

        preload_user_queries = queries.select do |sql|
          sql.include?('"users"."id", "users"."username"') && sql.include?('"users"."id" IN')
        end
        expect(preload_user_queries.size).to eq(1)
      end

      it "filters by type_of and renders countless pagination links", :aggregate_failures do
        stub_const("Admin::ResponseTemplatesController::PER_PAGE", 1)
        first_template = create(:response_template, user: nil, type_of: "mod_comment", title: "First Mod Template")
        second_template = create(:response_template, user: nil, type_of: "mod_comment", title: "Second Mod Template")
        create(:response_template, user: nil, type_of: "email_reply", content_type: "plain_text",
                                   title: "Email Template")

        get admin_response_templates_path(filter: "mod_comment")
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(second_template.title)
        expect(response.body).not_to include(first_template.title, "Email Template")
        expect(response.body).to include("page=2")

        get admin_response_templates_path(filter: "mod_comment", page: 2)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(first_template.title)
        expect(response.body).not_to include(second_template.title)
        expect(response.body).to include('rel="prev"')
        expect(response.body).not_to include("page=1")
      end

      it "keeps a filtered Previous link on an empty later page but not on page 1", :aggregate_failures do
        stub_const("Admin::ResponseTemplatesController::PER_PAGE", 1)
        create(:response_template, user: nil, type_of: "mod_comment")

        get admin_response_templates_path(filter: "mod_comment", page: 3)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("filter=mod_comment&amp;page=2", 'rel="prev"')

        get admin_response_templates_path(filter: "mod_comment")
        expect(response.body).not_to include('rel="prev"')
      end
    end

    context "when a single resource admin" do
      let(:single_resource_admin) { create(:user, :single_resource_admin, resource: ResponseTemplate) }

      it "renders with status 200" do
        sign_in single_resource_admin
        get admin_response_templates_path
        expect(response).to have_http_status :ok
      end
    end
  end

  describe "GET /admin/advanced/response_templates/new" do
    it "renders with status 200" do
      get admin_response_templates_path
      expect(response).to have_http_status :ok
    end
  end

  describe "POST /admin/advanced/response_templates" do
    it "successfully creates a response template" do
      post admin_response_templates_path, params: {
        response_template: {
          type_of: "mod_comment",
          content_type: "body_markdown",
          content: "nice job!",
          title: "something"
        }
      }
      expect(ResponseTemplate.count).to eq 1
    end

    it "shows a proper error message if the request was invalid" do
      post admin_response_templates_path, params: {
        response_template: {
          type_of: "mod_comment",
          content_type: "html",
          content: "nice job!",
          title: "something"
        }
      }
      expect(response.body).to include(I18n.t("models.response_template.comment_markdown"))
    end
  end

  describe "GET /admin/advanced/response_templates/:id/edit" do
    let(:response_template) { create(:response_template) }

    it "renders the response template's attributes with status 200", :aggregate_failures do
      get edit_admin_response_template_path(response_template.id)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(
        CGI.escapeHTML(response_template.content),
        CGI.escapeHTML(response_template.title),
        response_template.content_type,
        response_template.type_of,
      )
    end
  end

  describe "PATCH /admin/advanced/response_templates/:id" do
    it "successfully updates with a valid request" do
      response_template = create(:response_template)
      new_title = generate(:title)
      patch admin_response_template_path(response_template.id), params: {
        response_template: {
          title: new_title
        }
      }
      expect(response_template.reload.title).to eq new_title
    end

    it "renders an error if the request was invalid" do
      response_template = create(:response_template)
      patch admin_response_template_path(response_template.id), params: {
        response_template: {
          content_type: "html"
        }
      }
      expect(response.body).to include(I18n.t("models.response_template.comment_markdown"))
    end
  end

  describe "DELETE /admin/advanced/response_templates/:id" do
    it "successfully deletes the response template" do
      response_template = create(:response_template)
      delete admin_response_template_path(response_template.id)
      expect { response_template.reload }.to raise_error ActiveRecord::RecordNotFound
    end
  end
end
