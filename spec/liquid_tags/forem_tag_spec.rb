require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ForemTag do
  subject(:forem_tag) { described_class }

  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:comment) { create(:comment, commentable: article, user: user, body_markdown: "TheComment") }
  let_it_be(:organization) { create(:organization) }
  let_it_be(:podcast, refind: true) { create(:podcast) }
  let_it_be(:podcast_episode) { create(:podcast_episode, podcast: podcast) }
  let_it_be(:tag) { create(:tag) }
  let(:parse_context) { { source: article, user: user } }

  it "returns StandardError for Forem link that lacks a LiquidTag" do
    invalid_link = "#{URL.url}/terms-of-service"

    expect do
      described_class.new("embed", invalid_link, parse_context)
    end.to raise_error(StandardError)
  end

  describe "determine_klass" do
    it "returns CommentTag if link contains /comment/ (connotes comment url)" do
      comment_url = URL.url + comment.path

      expect(described_class.determine_klass(comment_url)).to eq(CommentTag)
    end

    it "returns LinkTag if link is general Forem link" do
      link_url = URL.url + article.path

      expect(described_class.determine_klass(link_url)).to eq(LinkTag)
    end

    it "returns OrganizationTag if organization profile link" do
      org_url = "#{URL.url}/#{organization.slug}"

      expect(described_class.determine_klass(org_url)).to eq(OrganizationTag)
    end

    it "returns PodcastTag if podcast episode link" do
      episode_url = "#{URL.url}/#{podcast.slug}/#{podcast_episode.slug}"

      expect(described_class.determine_klass(episode_url)).to eq(PodcastTag)
    end

    it "returns LinkTag rather than PodcastTag for an unpublished podcast" do
      podcast.update_columns(published: false)
      episode_url = "#{URL.url}/#{podcast.slug}/#{podcast_episode.slug}"

      expect(described_class.determine_klass(episode_url)).to eq(LinkTag)
    end

    it "returns TagTag if link starts with URL.url/t/" do
      tag_url = "#{URL.url}/t/#{tag.name}"

      expect(described_class.determine_klass(tag_url)).to eq(TagTag)
    end

    it "returns UserTag if a user profile link" do
      user_url = "#{URL.url}/#{user.username}"

      expect(described_class.determine_klass(user_url)).to eq(UserTag)
    end
  end
end
