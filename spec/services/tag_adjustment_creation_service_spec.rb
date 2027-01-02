require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe TagAdjustmentCreationService, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:tag) { create(:tag) }
  let_it_be(:user) do
    create(:user, :without_profile, profile_image: nil).tap { |u| u.add_role(:tag_moderator, tag) }
  end
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, tags: tag.name, with_main_image: false) }
  let_it_be(:mascot_account) { create(:user, :without_profile, profile_image: nil) }

  before do
    allow(User).to receive(:mascot_account).and_return(mascot_account)
  end

  def create_service(type)
    described_class.new(
      user,
      adjustment_type: type,
      status: "committed",
      tag_name: tag.name,
      article_id: article.id,
    )
  end

  describe "creates tag adjustment" do
    it "with adjustment_type removal" do
      tag_adjustment = create_service("removal").tag_adjustment
      tag_adjustment.save
      expect(tag_adjustment).to be_valid
      expect(tag_adjustment.tag_id).to eq(tag.id)
      expect(tag_adjustment.status).to eq("committed")
    end

    it "with adjustment_type addition" do
      tag_adjustment = create_service("addition").tag_adjustment
      tag_adjustment.save
      expect(tag_adjustment).to be_valid
      expect(tag_adjustment.tag_id).to eq(tag.id)
      expect(tag_adjustment.status).to eq("committed")
    end
  end

  describe "creates notification" do
    it "with adjustment_type removal" do
      service = create_service("removal")
      tag_adjustment = service.tag_adjustment
      tag_adjustment.save

      sidekiq_perform_enqueued_jobs do
        service.update_tags_and_notify
      end

      tag_adjustment.reload
      last_tag_adjustment = tag_adjustment.notifications.last

      expect(last_tag_adjustment.user_id).to eq(article.user_id)
      expect(last_tag_adjustment.json_data["adjustment_type"]).to eq(tag_adjustment.adjustment_type)
    end

    it "with adjustment_type addition" do
      service = create_service("addition")
      tag_adjustment = service.tag_adjustment
      tag_adjustment.save

      sidekiq_perform_enqueued_jobs do
        service.update_tags_and_notify
      end

      tag_adjustment.reload
      last_tag_adjustment = tag_adjustment.notifications.last

      expect(last_tag_adjustment.user_id).to eq(article.user_id)
      expect(last_tag_adjustment.json_data["adjustment_type"]).to eq(tag_adjustment.adjustment_type)
    end
  end
end
