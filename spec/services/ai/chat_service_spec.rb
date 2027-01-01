require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Ai::ChatService, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:viewed_article, refind: true) do
    create(:article, user: other_author, title: "Viewed Article", description: "Something I read",
                     with_tags: false, with_main_image: false)
  end
  let_it_be(:saved_article, refind: true) do
    create(:article, user: other_author, title: "Saved Article", description: "Something I saved",
                     with_tags: false, with_main_image: false)
  end

  let(:ai_client) { instance_double(Ai::Base) }
  let(:service) { described_class.new(user) }

  before do
    allow(Ai::Base).to receive(:new).and_return(ai_client)
  end

  describe "#generate_response" do
    it "calls the AI client with a prompt including user context" do
      create(:article, user: user, title: "My Article", description: "Something I wrote",
                       published: true, with_tags: false, with_main_image: false)

      user.page_views.create!(article: viewed_article)
      create(:reaction, user: user, reactable: saved_article, category: "readinglist")

      allow(ai_client).to receive(:call).and_return("Hello human")

      result = service.generate_response("Hi there")

      expect(result[:response]).to eq("Hello human")
      expect(ai_client).to have_received(:call).with(/My Article/)
      expect(ai_client).to have_received(:call).with(/Viewed Article/)
      expect(ai_client).to have_received(:call).with(/Saved Article/)
      expect(ai_client).to have_received(:call).with(/Hi there/)
    end

    it "excludes unpublished articles from viewed and reading list context" do
      viewed_article.update_columns(title: "Viewed Draft", description: "Draft viewed")
      user.page_views.create!(article: viewed_article)
      viewed_article.update_columns(published: false)

      saved_article.update_columns(title: "Saved Draft", description: "Draft saved")
      create(:reading_reaction, user: user, reactable: saved_article)
      saved_article.update_columns(published: false)

      allow(ai_client).to receive(:call).and_return("Hello human")

      service.generate_response("Hi there")

      expect(ai_client).to have_received(:call) do |prompt_text|
        expect(prompt_text).not_to include("Viewed Draft")
        expect(prompt_text).not_to include("Saved Draft")
      end
    end

    it "maintains history" do
      allow(ai_client).to receive(:call).and_return("Response 1", "Response 2")

      service.generate_response("Message 1")
      result = service.generate_response("Message 2")

      expect(result[:history].length).to eq(4) # 2 pairs of user/assistant
      expect(result[:history].last[:text]).to eq("Response 2")
    end
  end
end
