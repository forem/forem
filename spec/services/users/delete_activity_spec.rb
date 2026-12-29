require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::DeleteActivity, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:extra_users, refind: true) do
    create_list(:user, 3, :without_profile, :trusted, profile_image: nil)
  end
  let_it_be(:articles, refind: true) do
    create_list(:article, 3, user: other_user, with_tags: false, with_main_image: false)
  end
  let(:article) { articles.first }

  # Forces several batches with a handful of records
  before { stub_const("#{described_class}::BATCH_SIZE", 2) }

  it "deletes the user's notifications across batches" do
    articles.each { |notifiable| create(:notification, user: user, notifiable: notifiable) }
    kept = create(:notification, user: other_user, notifiable: article)

    described_class.call(user)

    expect(Notification.ids).to eq([kept.id])
  end

  it "deletes the user's reactions across batches" do
    articles.each { |a| create(:reaction, user: user, reactable: a, category: "like") }
    kept = create(:reaction, user: other_user, reactable: article, category: "like")

    described_class.call(user)

    expect(Reaction.ids).to eq([kept.id])
  end

  it "deletes reactions to the user across batches" do
    extra_users.each { |reactor| create(:vomit_reaction, user: reactor, reactable: user) }
    kept = create(:vomit_reaction, user: extra_users.first, reactable: other_user)

    described_class.call(user)

    expect(Reaction.ids).to eq([kept.id])
  end

  it "deletes who the user follows and their followers across batches", :aggregate_failures do
    extra_users.each do |followed|
      user.follow(followed)
      followed.follow(user)
    end
    kept = other_user.follow(extra_users.first)

    described_class.call(user)

    expect(Follow.where(follower: user)).to be_empty
    expect(Follow.followable_user(user.id)).to be_empty
    expect(Follow.ids).to eq([kept.id])
  end

  it "deletes the user's email messages across batches" do
    create_list(:ahoy_message, 3, user: user)
    kept = create(:ahoy_message, user: other_user)

    described_class.call(user)

    expect(Ahoy::Message.ids).to eq([kept.id])
  end

  it "keeps the user's billboard events but detaches them from the user" do
    billboard_event = create(:billboard_event, user: user)

    described_class.call(user)

    expect(billboard_event.reload.user_id).to be_nil
  end

  it "resets already loaded associations it deleted in batches" do
    create(:notification, user: user, notifiable: article)
    user.notifications.load

    described_class.call(user)

    expect(user.notifications).to be_empty
  end
end
