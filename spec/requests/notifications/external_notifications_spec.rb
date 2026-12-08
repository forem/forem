require "rails_helper"

RSpec.describe "External notifications on /notifications" do
  let(:user) { create(:user) }

  def send_notification(title: "Your MLH application", body_markdown: "You're in! [See details](https://mlh.io)")
    Notifications::ExternalNotifications::Send.call(user_ids: [user.id], title: title, body_markdown: body_markdown)
  end

  before { sign_in user }

  it "renders the title and the processed markdown" do
    send_notification

    get "/notifications"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Your MLH application")
    expect(response.body).to include('<a href="https://mlh.io">See details</a>')
  end

  it "escapes the title" do
    send_notification(title: "<b>Bold</b>")

    get "/notifications"

    expect(response.body).to include("&lt;b&gt;Bold&lt;/b&gt;")
  end

  it "is left out of the posts and comments filters" do
    send_notification

    get "/notifications/posts"
    expect(response.body).not_to include("Your MLH application")

    get "/notifications/comments"
    expect(response.body).not_to include("Your MLH application")
  end

  it "counts toward the unread count" do
    send_notification

    get "/notifications/counts"

    expect(response.body).to eq("1")
  end

  it "is marked read with the rest" do
    send_notification

    post "/notifications/reads"

    expect(user.notifications.unread.count).to eq(0)
  end
end
