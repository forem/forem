require "rails_helper"

RSpec.describe ProfileStudio do
  let(:user) { create(:user, created_at: Time.utc(2025, 4, 17, 12)) }
  let(:draft) { ProfileDraft.new(user: user) }
  let(:studio) { described_class.new(draft) }

  it "can save a suggestion even when the community name exceeds the milestone limit" do
    allow(Settings::Community).to receive(:community_name).and_return("Long community name " * 6)
    draft.assign_attributes(studio.starter)
    expect(draft).to be_valid
  end

  it "uses a localized join date without falling back to English month names", :aggregate_failures do
    expect(I18n.with_locale(:en) { studio.starter[:story] }).to eq("April 17, 2025")
    expect(I18n.with_locale(:fr) { studio.starter[:story] }).to eq("17 avril 2025")
    expect(I18n.with_locale(:pt) { studio.starter[:story] }).to eq("17 de abr de 2025")
  end

  it "keeps a saved post available when editing on a different subforem", :aggregate_failures do
    origin = create(:subforem)
    other = create(:subforem)
    article = create(:published_article, user: user, subforem_id: origin.id)
    previous = RequestStore.store[:subforem_id]
    RequestStore.store[:subforem_id] = origin.id
    draft.update!(article: article)
    RequestStore.store[:subforem_id] = other.id

    expect(studio.articles.map(&:id)).to include(article.id)
    expect(studio.post_details.dig(article.id, :path)).to eq(article.url)
    expect(draft.update(intro: "New bio")).to be(true)
    expect(draft.reload.article_id).to eq(article.id)
  ensure
    RequestStore.store[:subforem_id] = previous
  end
end
