require "rails_helper"

RSpec.describe "Api::V1::Admin::Notifications" do
  let(:recipient) { create(:user) }
  let(:other_recipient) { create(:user) }

  def create_notifications(user_ids: [recipient.id], title: "Your MLH application",
                           body_markdown: "You're **in**! [Details](https://mlh.io)", headers: admin_api_headers)
    post "/api/admin/notifications", params: { user_ids: user_ids, title: title, body_markdown: body_markdown },
                                     headers: headers, as: :json
  end

  before { Audit::Subscribe.listen :admin_api }
  after { Audit::Subscribe.forget :admin_api }

  describe "POST /api/admin/notifications" do
    it "creates an ExternalNotification and a notification about it for each user" do
      expect do
        create_notifications(user_ids: [recipient.id, other_recipient.id, 999_999_999])
      end.to change(ExternalNotification, :count).by(1).and change(Notification, :count).by(2)

      expect(response).to have_http_status(:created)
      external_notification = ExternalNotification.last
      notifications = external_notification.notifications.index_by(&:user_id)
      expect(response.parsed_body).to eq(
        "id" => external_notification.id,
        "results" => [
          { "user_id" => recipient.id, "id" => notifications[recipient.id].id, "status" => "created" },
          { "user_id" => other_recipient.id, "id" => notifications[other_recipient.id].id, "status" => "created" },
          { "user_id" => 999_999_999, "id" => nil, "status" => "not_found" },
        ],
      )
      expect(external_notification.json_data).to eq(
        "title" => "Your MLH application", "body_markdown" => "You're **in**! [Details](https://mlh.io)",
      )
      expect(notifications[recipient.id]).to have_attributes(notifiable: external_notification, action: nil,
                                                             read: false)
      expect(notifications[recipient.id].json_data).to eq(
        "notification" => {
          "title" => "Your MLH application",
          "processed_html" => "<p>You're <strong>in</strong>! <a href=\"https://mlh.io\">Details</a></p>\n"
        },
      )
      expect(notifications[recipient.id].notified_at).to be_within(1.minute).of(Time.current)
    end

    it "writes one audit log entry" do
      create_notifications(user_ids: [recipient.id, other_recipient.id, 999_999_999])

      expect(AuditLog.last).to have_attributes(slug: "create_notifications")
      expect(AuditLog.last.data).to include("external_notification_id" => ExternalNotification.last.id,
                                            "created_count" => 2, "not_found_count" => 1)
    end

    it "lets a user hold several notifications, one per request" do
      2.times { create_notifications }

      expect(Notification.where(user: recipient, notifiable_type: "ExternalNotification").count).to eq(2)
    end

    it "deduplicates user ids" do
      create_notifications(user_ids: [recipient.id, recipient.id.to_s])

      expect(response.parsed_body["results"].size).to eq(1)
      expect(Notification.where(user: recipient).count).to eq(1)
    end

    it "sanitizes the rendered markdown" do
      create_notifications(body_markdown: %(Hi <script>alert(1)</script> [x](javascript:alert(1)) ) +
                                          %(<a href="https://mlh.io" onclick="steal()">MLH</a>))

      html = Notification.find_by(user: recipient).json_data.dig("notification", "processed_html")
      expect(html).not_to include("<script", "javascript:", "onclick")
      expect(html).to include('<a href="https://mlh.io">MLH</a>')
    end

    it "keeps the ExternalNotification when no user exists" do
      expect { create_notifications(user_ids: [999_999_999]) }.to change(ExternalNotification, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["results"]).to eq([{ "user_id" => 999_999_999, "id" => nil,
                                                       "status" => "not_found" }])
    end

    it "accepts 1,000 user ids" do
      create_notifications(user_ids: (1..1_000).to_a)

      expect(response).to have_http_status(:created)
    end

    it "rejects more than 1,000 user ids" do
      create_notifications(user_ids: (1..1_001).to_a)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to include("error_code" => "invalid_user_ids", "status" => 422)
    end

    [nil, [], "1", [0], ["abc"]].each do |user_ids|
      it "rejects user_ids #{user_ids.inspect}" do
        create_notifications(user_ids: user_ids)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error_code"]).to eq("invalid_user_ids")
      end
    end

    [nil, "", "   ", "x" * 251, ["Hi"]].each do |title|
      it "rejects title #{title.inspect.truncate(20)}" do
        expect { create_notifications(title: title) }.not_to change(ExternalNotification, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to include("error_code" => "validation_failed")
        expect(response.parsed_body["errors"]).to have_key("title")
      end
    end

    it "accepts a 250-character title" do
      create_notifications(title: "x" * 250)

      expect(response).to have_http_status(:created)
    end

    [nil, "", "   ", "x" * 1_001].each do |body_markdown|
      it "rejects body_markdown #{body_markdown.inspect.truncate(20)}" do
        expect { create_notifications(body_markdown: body_markdown) }.not_to change(Notification, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to include("error_code" => "validation_failed")
        expect(response.parsed_body["errors"]).to have_key("body_markdown")
      end
    end

    it "accepts a 1,000-character body_markdown" do
      create_notifications(body_markdown: "x" * 1_000)

      expect(response).to have_http_status(:created)
    end

    it "rejects a request without an API key" do
      create_notifications(headers: { "Accept" => "application/vnd.forem.api-v1+json" })

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a non-admin API key" do
      expect { create_notifications(headers: non_admin_api_headers) }.not_to change(Notification, :count)

      expect(response).to have_http_status(:unauthorized)
    end

    it "is not routed for V0 callers" do
      expect { create_notifications(headers: admin_api_headers.except("Accept")) }
        .to raise_error(ActionController::RoutingError)
    end
  end

  describe "DELETE /api/admin/notifications/:id" do
    it "deletes the ExternalNotification and every notification about it" do
      create_notifications(user_ids: [recipient.id, other_recipient.id])
      external_notification = ExternalNotification.last
      unrelated = create(:notification, user: recipient, notifiable: create(:article), action: "Published")

      expect do
        delete "/api/admin/notifications/#{external_notification.id}", headers: admin_api_headers
      end.to change(Notification, :count).by(-2).and change(ExternalNotification, :count).by(-1)

      expect(response).to have_http_status(:no_content)
      expect(Notification.exists?(unrelated.id)).to be(true)
      expect(AuditLog.last).to have_attributes(slug: "delete_notifications")
      expect(AuditLog.last.data).to include("external_notification_id" => external_notification.id,
                                            "deleted_count" => 2)
    end

    it "returns 404 for an unknown id" do
      delete "/api/admin/notifications/999999999", headers: admin_api_headers

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to include("error_code" => "not_found", "status" => 404)
    end

    it "rejects a non-admin API key" do
      create_notifications
      external_notification = ExternalNotification.last

      expect do
        delete "/api/admin/notifications/#{external_notification.id}", headers: non_admin_api_headers
      end.not_to change(Notification, :count)

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
