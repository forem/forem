require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ActivityTrackable do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:shared_article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let(:events) { [] }

  # ActivityTrackable never inspects User profiles, CarrierWave image uploads, or
  # random default Article tags; strip those heavy factory defaults for both `create`
  # and `build_stubbed` so persisted and stubbed records share the same defaults.
  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user
    return super(:article, *traits, **lightweight_article_options(options)) if name == :article

    super
  end

  # Apply the same lightweight user/article defaults when building stubbed records in memory.
  def build_stubbed(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:user] ||= build_stubbed(:user) unless options.key?(:user_id)
      return super(:article, *traits, **lightweight_article_options(options))
    end

    super
  end

  # Reuse the shared author and skip unused default tags and main_image generation unless requested.
  def lightweight_article_options(options)
    options[:user] ||= author unless options.key?(:user_id)
    options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
    options[:with_main_image] = false unless options.key?(:with_main_image)
    options
  end

  before do
    allow(Trackable::Registry).to receive(:active_names).and_return([:any])
    allow(Trackable::DispatchWorker).to receive(:perform_async) do |_adapter, name, ids, props, _ts|
      events << { name: name, user_ids: ids, properties: props }
    end
    Settings::General.customerio_cdp_enabled = true
  end

  around { |ex| with_trackable_events { ex.run } }

  # Arrangement emits events of its own, so return only what the block emitted.
  def emitted
    events.clear
    yield
    events
  end

  def names(emitted_events)
    emitted_events.pluck(:name)
  end

  describe "the shared gate" do
    let(:article) { shared_article }

    it "emits when the master switch is on and keys events to the actor rather than the content author",
       :aggregate_failures do
      result = emitted { create(:comment, user: user, commentable: article) }

      expect(names(result)).to eq(["comment_created"])
      expect(result.first[:user_ids]).to eq([user.id])
      expect(user.id).not_to eq(article.user_id)
    end

    it "stays silent when customerio_cdp_enabled is off or the actor is a bot, spam, or suspended",
       :aggregate_failures do
      Settings::General.customerio_cdp_enabled = false
      expect(emitted { create(:comment, user: user, commentable: article) }).to be_empty

      Settings::General.customerio_cdp_enabled = true
      bot = create(:user, type_of: :community_bot)
      expect(emitted { create(:comment, user: bot, commentable: article) }).to be_empty

      user.add_role(:spam)
      expect(emitted { create(:comment, user: user, commentable: article) }).to be_empty
      user.remove_role(:spam)

      user.add_role(:suspended)
      expect(emitted { create(:comment, user: user, commentable: article) }).to be_empty
    end

    it "short-circuits before loading trackable_actor when trackable events are skipped" do
      reaction = build(:reaction, user: user, reactable: article, category: "like", skip_trackable_events: true)
      allow(reaction).to receive(:trackable_actor)

      reaction.save!

      expect(reaction).not_to have_received(:trackable_actor)
    end
  end

  describe "Article" do
    it "tracks published creation, title updates, non-trackable churn, and deletion",
       :aggregate_failures do
      article = nil
      result = emitted { article = create(:article, user: user) }
      expect(names(result)).to eq(["article_published"])

      result = emitted do
        article.update!(body_markdown: article.body_markdown.sub(article.title, "A brand new title"))
      end
      expect(names(result)).to eq(["article_updated"])

      expect(emitted { article.update!(score: 50) }).to be_empty

      result = emitted { article.destroy }
      expect(names(result)).to eq(["article_deleted"])
    end

    # published and title come from the front matter, which before_validation
    # re-parses, so assigning them directly is silently reverted.
    # The CDP was never told the draft existed, so its edits and removal are noise.
    it "stays silent for draft creation, edits, and deletion, and emits when going live or unpublishing",
       :aggregate_failures do
      article = nil
      expect(emitted { article = create(:article, user: user, published: false) }).to be_empty

      result = emitted do
        article.update!(body_markdown: article.body_markdown.sub(article.title, "Still a draft"))
      end
      expect(result).to be_empty

      result = emitted do
        article.update!(body_markdown: article.body_markdown.sub("published: false", "published: true"))
      end
      expect(names(result)).to eq(["article_published"])

      result = emitted do
        article.update!(body_markdown: article.body_markdown.sub("published: true", "published: false"))
      end
      expect(names(result)).to eq(["article_unpublished"])

      expect(emitted { article.destroy }).to be_empty
    end

    it "ships a curated payload rather than the full row" do
      article = build_stubbed(:article, user: build_stubbed(:user))

      expect(article.trackable_payload.keys).to contain_exactly(
        "id", "title", "description", "path", "type_of", "published_at", "tag_list",
        "organization_id", "subforem_id", "user_id"
      )
      expect(article.trackable_payload.keys).to all(be_a(String))
    end

    it "emits article_boosted with the boosted article when a status embeds one" do
      boosted = shared_article

      result = emitted do
        Article.create!(
          user: user, title: "Great post", type_of: "status",
          published: true, body_url: URL.article(boosted)
        )
      end

      expect(names(result)).to eq(["article_boosted"])
      expect(result.first[:properties]).to include(
        "boosted_article_id" => boosted.id,
        "boosted_article_user_id" => boosted.user_id,
      )
    end

    # A status without body_url needs a blank but non-nil body_markdown.
    it "emits article_published for a status that embeds nothing internal" do
      result = emitted do
        Article.create!(
          user: user, title: "Just a thought", type_of: "status",
          published: true, body_markdown: ""
        )
      end

      expect(names(result)).to eq(["article_published"])
    end
  end

  describe "Article challenge submissions" do
    let_it_be(:challenge, refind: true) do
      create(:event, type_of: :challenge, tag_list: "devchallenge, weekendchallenge",
                     start_time: 1.day.ago, end_time: 1.day.from_now)
    end

    def publish_tagged(tags, **attrs)
      create(:article, user: user, tags: tags, **attrs)
    end

    it "emits challenge_submitted alongside article_published for a post carrying every challenge tag" do
      result = emitted { publish_tagged("devchallenge, weekendchallenge, javascript") }

      expect(names(result)).to eq(%w[article_published challenge_submitted])
      expect(result.last[:properties]).to include(
        "challenge_id" => challenge.id,
        "challenge_slug" => challenge.event_variation_slug,
        "user_id" => user.id,
        "description" => Article.last.description,
      )
    end

    it "emits challenge_submitted when a tagged draft goes live" do
      article = publish_tagged("devchallenge, weekendchallenge", published: false)

      result = emitted do
        article.update!(body_markdown: article.body_markdown.sub("published: false", "published: true"))
      end

      expect(names(result)).to eq(%w[article_published challenge_submitted])
    end

    it "stays silent on challenge_submitted when the post carries only some of the tags" do
      result = emitted { publish_tagged("devchallenge") }

      expect(names(result)).to eq(["article_published"])
    end

    it "ignores a finished run of a recurring challenge sharing the same tags" do
      challenge.update!(start_time: 10.days.ago, end_time: 5.days.ago)

      result = emitted { publish_tagged("devchallenge, weekendchallenge") }

      expect(names(result)).to eq(["article_published"])
    end

    it "does not re-emit when a submitted post is edited" do
      article = publish_tagged("devchallenge, weekendchallenge")

      result = emitted { article.update!(body_markdown: article.body_markdown.sub(article.title, "Renamed")) }

      expect(names(result)).to eq(["article_updated"])
    end
  end

  describe "EventSignup" do
    let_it_be(:challenge, refind: true) { create(:event, type_of: :challenge) }

    it "emits challenge_signed_up with the challenge in the payload" do
      result = emitted { create(:event_signup, user: user, event: challenge) }

      expect(names(result)).to eq(["challenge_signed_up"])
      expect(result.first[:properties]).to include("challenge_id" => challenge.id, "user_id" => user.id)
    end

    it "emits challenge_unregistered when the signup is removed" do
      signup = create(:event_signup, user: user, event: challenge)

      result = emitted { signup.destroy }

      expect(names(result)).to eq(["challenge_unregistered"])
    end

    it "stays silent for non-challenge events" do
      result = emitted { create(:event_signup, user: user, event: create(:event)) }

      expect(result).to be_empty
    end
  end

  describe "Comment" do
    let(:article) { shared_article }

    # The controller soft deletes a comment with replies, hard destroys one without.
    it "tracks creation, payload, body edits, soft deletion, restoration, and destruction while ignoring score churn",
       :aggregate_failures do
      comment = nil
      result = emitted { comment = create(:comment, user: user, commentable: article) }
      expect(names(result)).to eq(["comment_created"])
      expect(comment.trackable_payload).to include(
        "commentable_type" => "Article",
        "commentable_id" => article.id,
        "commentable_user_id" => article.user_id,
        "user_id" => user.id,
      )

      result = emitted { comment.update!(body_markdown: "Rewritten entirely") }
      expect(names(result)).to eq(["comment_updated"])

      expect(emitted { comment.update!(score: 42) }).to be_empty

      result = emitted { comment.update!(deleted: true) }
      expect(names(result)).to eq(["comment_deleted"])

      expect(emitted { comment.update!(deleted: false) }).to be_empty

      result = emitted { comment.destroy }
      expect(names(result)).to eq(["comment_deleted"])
    end
  end

  describe "Reaction" do
    let_it_be(:trusted_user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
    let(:article) { shared_article }

    it "tracks public article reactions, readinglist saves, and their removals", :aggregate_failures do
      reaction = nil
      result = emitted { reaction = create(:reaction, user: user, reactable: article, category: "like") }
      expect(names(result)).to eq(["article_reacted"])

      result = emitted { reaction.destroy }
      expect(names(result)).to eq(["article_unreacted"])

      reading = nil
      result = emitted { reading = create(:reading_reaction, user: user, reactable: article) }
      expect(names(result)).to eq(["article_saved"])

      result = emitted { reading.destroy }
      expect(names(result)).to eq(["article_unsaved"])
    end

    it "emits comment_reacted and comment_unreacted when reacting to and unreacting from a comment",
       :aggregate_failures do
      comment = create(:comment, user: author, commentable: article)
      reaction = nil

      result = emitted { reaction = create(:reaction, user: user, reactable: comment, category: "like") }
      expect(names(result)).to eq(["comment_reacted"])

      result = emitted { reaction.destroy }
      expect(names(result)).to eq(["comment_unreacted"])
    end

    # vomit alone outnumbers every public reaction combined on a typical day.
    it "stays silent for privileged moderation reactions" do
      result = emitted do
        create(:vomit_reaction, user: trusted_user, reactable: article)
        create(:thumbsdown_reaction, user: trusted_user, reactable: article)
      end

      expect(result).to be_empty
    end

    # Retired categories (published: false in reactions.yml, last created in
    # 2018) are still reachable on the destroy path when an old article goes.
    it "stays silent for retired reaction categories" do
      result = emitted do
        create(:reaction, user: user, reactable: article, category: "thinking")
        create(:reaction, user: user, reactable: article, category: "hands")
      end

      expect(result).to be_empty
    end

    it "stays silent when a retired reaction is removed" do
      reaction = create(:reaction, user: user, reactable: article, category: "thinking")

      result = emitted { reaction.destroy }

      expect(result).to be_empty
    end

    it "stays silent when a privileged reaction is removed" do
      reaction = create(:vomit_reaction, user: trusted_user, reactable: article)

      result = emitted { reaction.destroy }

      expect(result).to be_empty
    end

    # Reactions are dependent: :destroy, and their events key to the reactors.
    it "emits removals for reactions cascaded by an article deletion" do
      reactor = create(:user)
      create(:reaction, user: reactor, reactable: article, category: "like")

      result = emitted { article.destroy }

      expect(names(result)).to include("article_unreacted")
      expect(result.detect { |e| e[:name] == "article_unreacted" }[:user_ids]).to eq([reactor.id])
    end

    it "carries the reacted-on record and its author in the payload" do
      reaction = build_stubbed(:reaction, user: build_stubbed(:user), reactable: article, category: "unicorn")

      expect(reaction.trackable_payload).to include(
        "category" => "unicorn",
        "reactable_type" => "Article",
        "reactable_id" => article.id,
        "reactable_user_id" => article.user_id,
        "user_id" => reaction.user_id,
      )
    end
  end

  # These paths use .delete / .delete_all / update_all, so no callbacks run and
  # nothing fires. Locked in: switching one to destroy would flood the CDP.
  describe "bulk moderation paths" do
    it "emits nothing when a user's articles and comments are bulk deleted" do
      article = create(:article, user: user)
      create(:comment, user: user, commentable: article)

      result = emitted { Users::DeleteArticles.call(user.reload) }

      expect(result).to be_empty
    end

    it "emits nothing when auto-suspend unpublishes every post" do
      create(:article, user: user)

      result = emitted { user.articles.update_all(published: false) }

      expect(result).to be_empty
    end
  end
end
