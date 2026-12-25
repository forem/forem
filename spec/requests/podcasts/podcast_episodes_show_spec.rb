require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Podcast Episodes Show Spec" do
  describe "GET podcast episodes show" do
    let_it_be(:podcast) do
      RequestStore.clear!
      create(:podcast)
    end
    let_it_be(:podcast_episode, refind: true) { create(:podcast_episode, podcast: podcast, published_at: 7.hours.ago) }
    let_it_be(:user, refind: true) { create(:user, profile_image: nil) }

    it "renders the correct podcast episode hero, comment form, published_at, and metadata", :aggregate_failures do
      get "/#{podcast.slug}/#{podcast_episode.slug}"
      expect(response.body).to include podcast_episode.title

      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css(".record")).to be_present
      expect(doc.at_css("form#new_comment")).to be_present
      expect(doc.at_css("#comment_commentable_type")&.[]("value")).to eq("PodcastEpisode")
      expect(doc.at_css("#comment_commentable_id")&.[]("value")).to eq(podcast_episode.id.to_s)
      expect(doc.at_css(".published-at")).to be_present

      metadata = JSON.parse(doc.at_css(".podcast-episode-container")["data-meta"])
      expect(metadata["podcastName"]).to eq(podcast.title)
      expect(metadata["episodeName"]).to eq(podcast_episode.title)
      expect(metadata["podcastImageUrl"]).to include(podcast.image_url)
    end

    it "handles single quotes inside the episode metadata", :aggregate_failures do
      single_quote_episode = create(:podcast_episode, podcast: podcast, title: "What's up doc?!")
      get "/#{podcast.slug}/#{single_quote_episode.slug}"

      doc = Nokogiri::HTML(response.body)
      metadata = JSON.parse(doc.at_css(".podcast-episode-container")["data-meta"])
      expect(metadata["podcastName"]).to eq(podcast.title)
      expect(metadata["episodeName"]).to eq(single_quote_episode.title)
      expect(metadata["podcastImageUrl"]).to include(podcast.image_url)
    end

    it "displays unplayable status when not reachable by https and omits random notices", :aggregate_failures do
      unplayable_episode = create(:podcast_episode, podcast: podcast, https: false)
      get "/#{podcast.slug}/#{unplayable_episode.slug}"
      expect(response.body).to include(I18n.t("views.podcasts.statuses.unplayable"))
      expect(response.body).to include("Click here to download")

      notice_podcast = create(:podcast, status_notice: "Random status notice")
      notice_episode = create(:podcast_episode, podcast: notice_podcast)
      get "/#{notice_podcast.slug}/#{notice_episode.slug}"
      expect(response.body).not_to include("Random status notice")
      expect(response.body).not_to include(I18n.t("views.podcasts.statuses.unplayable"))
      expect(response.body).not_to include("Click here to download")
    end

    it "renders nested comment depth classes", :aggregate_failures do
      root_comment = create(:comment, user_id: user.id, commentable: podcast_episode)
      child_comment = create(:comment, user_id: user.id, commentable: podcast_episode, parent: root_comment)

      get "/#{podcast.slug}/#{podcast_episode.slug}"
      doc = Nokogiri::HTML(response.body)
      expect(doc.css(".comment--deep-0#comment-node-#{root_comment.id}").count).to eq(1)
      expect(doc.css(".comment--deep-1#comment-node-#{child_comment.id}").count).to eq(1)
    end

    it "does not render another podcast's episode if the wrong podcast slug is given" do
      other_podcast = create(:podcast)
      expect do
        get "/#{other_podcast.slug}/#{podcast_episode.slug}"
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    context "with comments" do
      let_it_be(:commenter) { create(:user, profile_image: nil) }
      let_it_be(:spam_comment, refind: true) do
        create(:comment, commentable: podcast_episode, user: user, score: -1000, body_markdown: "spammer-comment")
      end
      let_it_be(:episode_comment) do
        create(:comment, commentable: podcast_episode, user: commenter, body_markdown: "episode-comment")
      end
      let_it_be(:mediocre_comment) do
        create(:comment, commentable: podcast_episode, user: user, score: -50, body_markdown: "mediocre-comment")
      end
      let_it_be(:bad_comment) do
        create(:comment, commentable: podcast_episode, user: user, score: -100, body_markdown: "bad-comment")
      end

      it "displays only good standing comments for signed out", :aggregate_failures do
        get "/#{podcast.slug}/#{podcast_episode.slug}"
        expect(response.body).to include("episode-comment")
        expect(response.body).not_to include("spammer-comment")
        expect(response.body).not_to include("mediocre-comment")
        expect(response.body).not_to include("bad-comment")
      end

      it "displays comments above -400 with low-quality markers for signed in", :aggregate_failures do
        sign_in user
        get "/#{podcast.slug}/#{podcast_episode.slug}"
        expect(response.body).to include("episode-comment")
        expect(response.body).not_to include("spammer-comment")
        expect(response.body).to include("mediocre-comment")
        expect(response.body).to include("bad-comment")
        expect(response.body).to include("low quality/non-constructive") # for bad-comment
      end

      it "displays deleted message and children of a spam comment for signed in", :aggregate_failures do
        create(:comment, user: user, parent: spam_comment, commentable: podcast_episode,
                         body_markdown: "child-of-a-spam-comment")
        sign_in user
        get "/#{podcast.slug}/#{podcast_episode.slug}"
        expect(response.body).not_to include("spammer-comment")
        expect(response.body).to include("Comment deleted")
        expect(response.body).to include("child-of-a-spam-comment")
      end
    end
  end
end
