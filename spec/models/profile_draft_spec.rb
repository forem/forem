require "rails_helper"

RSpec.describe ProfileDraft do
  let(:user) { create(:user) }

  it "deletes the private draft with the user, independent of the editor flag" do
    draft = described_class.create!(user: user, story: "My first weekend project")

    expect { user.destroy! }.to change { described_class.exists?(draft.id) }.from(true).to(false)
  end

  it "preserves personal writing when the featured post is deleted" do
    article = create(:published_article, user: user)
    draft = described_class.create!(user: user, article: article, milestone: "First demo", story: "A tiny robot")

    article.destroy!

    expect(draft.reload).to have_attributes(article_id: nil, milestone: "First demo", story: "A tiny robot")
  end
end
