require "rails_helper"

RSpec.describe Organizations::SuggestProminent, type: :service do
  subject(:suggester) { described_class.new(current_user) }

  let(:current_user) { create(:user, :without_profile, profile_image: nil) }
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:tag) { create(:tag) }
  let(:other_tag) { create(:tag) }

  def organization_with_posts(tag:, score:, count: 1)
    organization = create(:organization)
    create_list(:article, count, user: author, organization: organization,
                                 tags: tag.name, score: score, with_main_image: false)
    organization
  end

  it "suggests each organization with posts under a followed tag only once" do
    current_user.follow(tag)
    matching_org = organization_with_posts(tag: tag, score: 25, count: 3)
    organization_with_posts(tag: other_tag, score: 15)
    2.times { organization_with_posts(tag: other_tag, score: 1) }

    expect(suggester.suggest).to contain_exactly(matching_org)
  end

  it "requires a matching post to score above twice the configured minimum" do
    allow(Settings::UserExperience).to receive(:index_minimum_score).and_return(7)
    current_user.follow(tag)
    organization_with_posts(tag: tag, score: 14)
    above_threshold = organization_with_posts(tag: tag, score: 15)

    expect(suggester.suggest).to contain_exactly(above_threshold)
  end

  it "suggests no organizations when the user follows no tags" do
    organization_with_posts(tag: tag, score: 25, count: 3)
    organization_with_posts(tag: other_tag, score: 15)

    expect(suggester.suggest).to be_empty
  end
end
