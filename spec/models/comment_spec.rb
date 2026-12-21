require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Comment do
  # Group setup runs before the per-example subforem reset. Re-fetch both
  # records after rollback so roles, counters and timestamps stay local.
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user)
  end
  let_it_be(:article, refind: true) { create(:article, user: user) }
  let(:comment) { create(:comment, user: user, commentable: article) }

  # Comment model specs do not exercise user profiles/avatars or article tags/main images;
  # omit them by default here unless a test explicitly passes those traits or options.
  def create(name, *traits, **options)
    if name == :user
      return super(:user, :without_profile, *traits, { profile_image: nil }.merge(options))
    end

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    elsif %i[comment article_comment].include?(name)
      options[:user] = user unless options.key?(:user) || options.key?(:user_id)
      options[:commentable] = article unless options.key?(:commentable) || options.key?(:commentable_id)
    end
    super
  end

  include_examples "#sync_reactions_count", :article_comment

  describe "ai_disclosure_level" do
    it "defines expected enum values" do
      expect(described_class.ai_disclosure_levels).to eq(
        "not_disclosed" => 0,
        "no_ai" => 1,
        "some_ai" => 3,
        "fully_autonomous" => 5,
      )
    end

    it "defaults to not_disclosed" do
      new_comment = described_class.new
      expect(new_comment.ai_disclosure_level).to eq("not_disclosed")
      expect(new_comment.ai_disclosed?).to be false
    end

    it "correctly identifies when AI usage is disclosed" do
      some_ai_comment = described_class.new(ai_disclosure_level: :some_ai)
      autonomous_comment = described_class.new(ai_disclosure_level: :fully_autonomous)

      expect(some_ai_comment.ai_disclosed?).to be true
      expect(autonomous_comment.ai_disclosed?).to be true
    end

    it "returns the proper human-readable label" do
      not_disclosed_comment = described_class.new(ai_disclosure_level: :not_disclosed)
      no_ai_comment = described_class.new(ai_disclosure_level: :no_ai)
      some_ai_comment = described_class.new(ai_disclosure_level: :some_ai)
      autonomous_comment = described_class.new(ai_disclosure_level: :fully_autonomous)

      expect(not_disclosed_comment.ai_disclosure_label).to eq("Not Disclosed")
      expect(no_ai_comment.ai_disclosure_label).to eq("No AI")
      expect(some_ai_comment.ai_disclosure_label).to eq("AI-assisted")
      expect(autonomous_comment.ai_disclosure_label).to eq("Fully Autonomous")
    end

    it "translates similar AI disclosure terms instead of raising ArgumentError" do
      new_comment = described_class.new

      new_comment.ai_disclosure_level = "ai_generated"
      expect(new_comment.ai_disclosure_level).to eq("fully_autonomous")

      new_comment.ai_disclosure_level = "ai_assisted"
      expect(new_comment.ai_disclosure_level).to eq("some_ai")

      new_comment.ai_disclosure_level = "human"
      expect(new_comment.ai_disclosure_level).to eq("no_ai")
    end
  end

  describe "validations" do
    describe "builtin validations" do
      subject { described_class.new }

      it { is_expected.to belong_to(:user) }
      # it { is_expected.to belong_to(:commentable).optional }
      it { is_expected.to belong_to(:favorited_by_user).class_name("User").optional }
      it { is_expected.to have_many(:reactions).dependent(:destroy) }
      it { is_expected.to have_many(:mentions).dependent(:delete_all) }
      it { is_expected.to have_many(:notifications).dependent(:delete_all) }
      it { is_expected.to have_many(:notification_subscriptions).dependent(:destroy) }

      it { is_expected.to validate_presence_of(:body_markdown) }
      it { is_expected.to validate_length_of(:body_markdown).is_at_least(1).is_at_most(25_000) }
      it { is_expected.to validate_presence_of(:positive_reactions_count) }
      it { is_expected.to validate_presence_of(:public_reactions_count) }
      it { is_expected.to validate_presence_of(:reactions_count) }

      # Regression test for Issue #22803: Prevent negative reaction counts
      it { is_expected.to validate_numericality_of(:public_reactions_count).is_greater_than_or_equal_to(0) }
    end

    it "rejects duplicate markdown only for the same author, ancestry and commentable", :aggregate_failures do
      attributes = { user: user, commentable: article, body_markdown: comment.body_markdown }
      duplicate = build(:comment, **attributes)

      expect(duplicate).not_to be_valid
      expect(duplicate.errors).to be_of_kind(:body_markdown, :taken)
      expect(build(:comment, **attributes, user: create(:user))).to be_valid
      expect(build(:comment, **attributes, parent: comment)).to be_valid
      expect(build(:comment, **attributes, commentable: create(:article, user: user))).to be_valid

      episode = build_stubbed(:podcast_episode, id: article.id)
      expect(build(:comment, **attributes, commentable: episode)).to be_valid
    end

    # rubocop:disable RSpec/NamedSubject
    describe "commentable" do
      subject { build_stubbed(:comment, user: build_stubbed(:user), commentable: build_stubbed(:published_article)) }

      it "is invalid if commentable is an unpublished article" do
        subject.commentable = build_stubbed(:article, published: false)

        expect(subject).not_to be_valid
        expect(subject.errors.full_messages).to include "Commentable is not a published article"
      end

      it "is invalid if commentable is an article and the discussion is locked" do
        locked_article = build_stubbed(:published_article, discussion_lock: build_stubbed(:discussion_lock))
        locked_comment = build(:comment, user: build_stubbed(:user), commentable: locked_article)

        expect(locked_comment).not_to be_valid
        expect(locked_comment.errors[:commentable_id]).to include(I18n.t("models.comment.locked"))
      end

      it "allows replies to active parents, rejects new replies to deleted parents, and keeps existing replies valid",
         :aggregate_failures do
        parent_comment = create(:comment, commentable: article)
        reply = build(:comment, user: user, commentable: article, parent: parent_comment)
        expect(reply).to be_valid

        existing_reply = create(:comment, commentable: article, parent: parent_comment)
        parent_comment.update!(deleted: true)

        new_reply = build(:comment, user: user, commentable: article, parent: parent_comment)
        expect(new_reply).not_to be_valid
        expect(new_reply.errors.full_messages).to include(I18n.t("models.comment.parent_deleted"))
        expect(existing_reply.reload).to be_valid
      end

      it "is valid without a commentable" do
        subject.commentable = nil

        expect(subject).to be_valid
      end

      it "checks for commentable_id presence only if commentable_type is present" do
        subject.commentable = nil
        subject.commentable_type = "Article"

        expect(subject).not_to be_valid
      end
    end

    describe "#body_has_content" do
      subject do
        stubbed_user = build_stubbed(:user)
        stubbed_article = build_stubbed(:published_article, user: stubbed_user)
        build_stubbed(:comment, user: stubbed_user, commentable: stubbed_article)
      end

      it "is invalid when body_markdown contains only bold formatting (****)" do
        subject.body_markdown = "****"
        expect(subject).not_to be_valid
        expect(subject.errors[:body_markdown]).to include(I18n.t("models.comment.cannot_be_empty"))
      end

      it "is invalid when body_markdown contains only bold with spaces (** **)" do
        subject.body_markdown = "** **"
        expect(subject).not_to be_valid
        expect(subject.errors[:body_markdown]).to include(I18n.t("models.comment.cannot_be_empty"))
      end

      it "is invalid when body_markdown contains only horizontal rule (---)" do
        subject.body_markdown = "---"
        expect(subject).not_to be_valid
        expect(subject.errors[:body_markdown]).to include(I18n.t("models.comment.cannot_be_empty"))
      end

      it "is valid when body_markdown contains text with bold formatting" do
        subject.body_markdown = "**This is a valid comment**"
        expect(subject).to be_valid
      end

      it "is valid when body_markdown contains text with italic formatting" do
        subject.body_markdown = "_This is italic_"
        expect(subject).to be_valid
      end

      it "is valid when body_markdown contains text with mixed formatting" do
        subject.body_markdown = "**Bold text** and _italic text_"
        expect(subject).to be_valid
      end

      it "is valid when body_markdown contains only plain text" do
        subject.body_markdown = "This is a plain text comment"
        expect(subject).to be_valid
      end

      it "is valid when body_markdown contains only an image" do
        subject.body_markdown = "![image](https://example.com/image.png)"
        expect(subject).to be_valid
      end

      it "validates standard comment HTML without calling ActionController::Base.helpers.strip_tags" do
        allow(ActionController::Base.helpers).to receive(:strip_tags).and_call_original
        subject.body_markdown = "This is a standard comment"

        expect(subject).to be_valid
        expect(ActionController::Base.helpers).not_to have_received(:strip_tags)
      end
    end

    describe "commentable_type" do
      subject { build_stubbed(:comment, user: stubbed_user, commentable: stubbed_article) }

      let(:stubbed_user) { build_stubbed(:user) }
      let(:stubbed_article) { build_stubbed(:published_article, user: stubbed_user) }

      it "checks for commentable_type inclusion only if commentable_id is present" do
        subject.commentable = nil
        subject.commentable_id = stubbed_article.id

        expect(subject).not_to be_valid
        expect(subject.errors.messages[:commentable_type].first).to match(/not included in the list/)
      end

      it "is valid with Article commentable type" do
        subject.commentable_type = "Article"

        expect(subject).to be_valid
      end

      it "is valid with PodcastEpisode commentable type" do
        subject.commentable_type = "PodcastEpisode"

        expect(subject).to be_valid
      end

      it "is not valid with Podcast commentable type" do
        subject.commentable_type = "Podcast"

        expect(subject).not_to be_valid
      end
    end

    describe "#user_mentions_in_markdown" do
      subject { build(:comment, user: user, commentable: build_stubbed(:published_article, user: user)) }

      before do
        stub_const("Comment::MAX_USER_MENTION_LIVE_AT", 1.day.ago) # Set live_at date to a time in the past
      end

      def insert_mentioned_usernames(count)
        now = Time.current
        suffix = SecureRandom.hex(4)
        rows = Array.new(count) do |i|
          username = "mentioned_#{suffix}_#{i}"
          { name: "Mentioned #{i}", username: username, email: "#{username}@example.com",
            registered: true, created_at: now, updated_at: now }
        end
        User.insert_all!(rows)
        rows.pluck(:username)
      end

      it "is valid with any number of mentions if created before MAX_USER_MENTION_LIVE_AT date" do
        # Explicitly set created_at date to a time before MAX_USER_MENTION_LIVE_AT
        subject.created_at = 3.days.ago
        subject.commentable_type = "Article"

        subject.body_markdown = "hi @#{user.username}! " * (Settings::RateLimit.mention_creation + 1)
        expect(subject).to be_valid
      end

      it "is valid with seven or fewer mentions if created after MAX_USER_MENTION_LIVE_AT date" do
        subject.commentable_type = "Article"

        subject.body_markdown = "hi @#{user.username}! " * Settings::RateLimit.mention_creation
        expect(subject).to be_valid
      end

      it "is invalid with more than seven mentions if created after MAX_USER_MENTION_LIVE_AT date" do
        subject.commentable_type = "Article"

        subject.body_markdown = "hi @#{user.username}! " * (Settings::RateLimit.mention_creation + 1)
        expect(subject).not_to be_valid
        expect(subject.errors[:base])
          .to include("You cannot mention more than #{Settings::RateLimit.mention_creation} users in a comment!")
      end

      it "restricts untrusted users to mention_antispam_creation and allows trusted users up to mention_creation",
         :aggregate_failures do
        usernames = insert_mentioned_usernames(5)
        subject.body_markdown = usernames.first(3).map { |name| "@#{name}" }.join(" ")
        expect(subject).not_to be_valid
        limit = Settings::RateLimit.mention_antispam_creation
        expect(subject.errors[:base]).to include("You cannot mention more than #{limit} users in a comment!")

        user.add_role(:trusted)
        subject.body_markdown = usernames.map { |name| "@#{name}" }.join(" ")
        expect(subject).to be_valid
      end

      it "blocks comments that exceed the user's hourly mention rate limit across multiple comments" do
        usernames = insert_mentioned_usernames(5)
        create(:comment, user: user, commentable: article, body_markdown: "@#{usernames[0]} @#{usernames[1]}")
        create(:comment, user: user, commentable: article, body_markdown: "@#{usernames[2]} @#{usernames[3]}")

        subject.body_markdown = "Hello @#{usernames[4]}"

        expect(subject).not_to be_valid
        expect(subject.errors[:base]).to include(I18n.t("models.comment.mention_rate_limit_reached"))
      end

      it "skips the Nokogiri parse when no mention markup is present" do
        candidate = described_class.new(
          processed_html: "<p>No mentions here, just <code>don&#39;t</code> and <a href=\"/x\">a link</a>.</p>",
        )
        allow(Nokogiri).to receive(:HTML).and_call_original

        expect(candidate.__send__(:mentioned_user_link_count)).to eq(0)
        expect(Nokogiri).not_to have_received(:HTML)
      end

      it "still counts mention links spelled with numeric character references" do
        candidate = described_class.new(processed_html: '<a class="mentioned&#45;user" href="/x">@x</a>')

        expect(candidate.__send__(:mentioned_user_link_count)).to eq(1)
      end

      it "counts standard mention links in ForemNative without invoking Nokogiri" do
        candidate = described_class.new(
          processed_html: '<p>Hi <a class="mentioned-user" href="/a">@a</a> and ' \
                          '<a class="mentioned-user" href="/b">@b</a>!</p>',
        )
        allow(Nokogiri).to receive(:HTML).and_call_original

        expect(candidate.__send__(:mentioned_user_link_count)).to eq(2)
        expect(Nokogiri).not_to have_received(:HTML)
      end

      it "matches legacy Nokogiri mention-limit decisions at the threshold for rendered Markdown and embeds",
         :aggregate_failures do
        limit = Settings::RateLimit.mention_creation
        embed = "{% link #{URL.url(article.path)} %}"

        [limit, limit + 1].each do |count|
          mentions = "hi @#{user.username}! " * count
          markdown = "#{mentions}\n\n#{embed}"

          allow(ForemNative).to receive(:count_mentioned_user_links).and_call_original
          native_comment = build(:comment, user: user, commentable: article, body_markdown: markdown)
          native_valid = native_comment.valid?

          allow(ForemNative).to receive(:count_mentioned_user_links).and_return(nil)
          legacy_comment = build(:comment, user: user, commentable: article, body_markdown: markdown)
          legacy_valid = legacy_comment.valid?

          expect(native_valid).to eq(legacy_valid)
          expect(native_valid).to eq(count <= limit)
          expect(native_comment.errors[:base]).to eq(legacy_comment.errors[:base])
        end
      end
    end
    # rubocop:enable RSpec/NamedSubject

    describe "#search_id" do
      it "returns comment_ID" do
        expect(described_class.new(id: 42).search_id).to eq("comment_42")
      end
    end

    describe "#processed_html" do
      let(:stubbed_user) { build_stubbed(:user) }
      let(:stubbed_article) { build_stubbed(:published_article, user: stubbed_user) }
      let(:comment) { build(:comment, user: stubbed_user, commentable: stubbed_article) }

      it "converts body_markdown to proper processed_html" do
        comment.body_markdown = "# hello\n\nhy hey hey"
        comment.validate!
        expect(comment.processed_html.include?("<h1>")).to be(true)
      end

      it "adds rel=nofollow to links" do
        comment.body_markdown = "this is a comment with a link: http://dev.to"
        comment.validate!
        expect(comment.processed_html.include?('rel="nofollow')).to be(true)
      end

      it "adds a mention url if user is mentioned like @mention" do
        comment.body_markdown = "Hello @#{user.username}, you are cool."
        comment.validate!
        expect(comment.processed_html.include?("/#{user.username}")).to be(true)
        expect(comment.processed_html.include?("href")).to be(true)
        expect(comment.processed_html.include?("Hello <a")).to be(true)
      end

      it "not double wrap an already-linked mention" do
        comment.body_markdown = "Hello <a href='/#{user.username}'>@#{user.username}</a>, you are cool."
        comment.validate!
        expect(comment.processed_html.scan("href").count).to eq(1)
      end

      it "does not wrap email mention with username" do
        comment.body_markdown = "Hello hello@#{user.username}.com, you are cool."
        comment.validate!
        expect(comment.processed_html.include?("/#{user.username}")).to be(false)
      end

      it "only mentions users who are actual users" do
        comment.body_markdown = "Hello @hooper, you are cool."
        comment.validate!
        expect(comment.processed_html.include?("/hooper")).to be(false)
      end

      it "mentions people if it is the first word" do
        comment.body_markdown = "@#{user.username}, you are cool."
        comment.validate!
        expect(comment.processed_html.include?("/#{user.username}")).to be(true)
      end

      it "does case incentive mention recognition" do
        comment.body_markdown = "Hello @#{user.username.titleize}, you are cool."
        comment.validate!
        expect(comment.processed_html.include?("/#{user.username}")).to be(true)
        expect(comment.processed_html.include?("href")).to be(true)
        expect(comment.processed_html.include?("Hello <a")).to be(true)
      end

      it "shortens long urls without removing formatting", :aggregate_failures do
        long_url = "https://longurl.com/#{'x' * 100}?#{'y' * 100}"
        comment.body_markdown = "Hello #{long_url}"
        comment.validate!
        expect(comment.processed_html.include?("...")).to be(true)
        expect(comment.processed_html.size < 450).to be(true)

        comment.body_markdown = "Hello this is [**#{long_url}**](#{long_url})"
        comment.validate!
        expect(comment.processed_html.include?("...</strong>")).to be(true)

        long_text = "Does not strip out text without urls #{'x' * 200}#{'y' * 200}"
        comment.body_markdown = "[**#{long_text}**](#{long_url})"
        comment.validate!
        expect(comment.processed_html.include?("...")).to be(false)

        image_url = "https://i.picsum.photos/id/126/500/500.jpg?hmac=jNnQC44a_UR01TNuazfKROio0T_HaZVg0ikfR0d_xWY"
        comment.body_markdown = "Hello ![Alt-text](#{image_url})"
        comment.validate!
        expect(comment.processed_html.include?("<img src=\"#{image_url}\"")).to be(true)
      end

      it "shortens urls for article link previews" do
        comment.body_markdown = "{% link #{URL.url(article.path)} %}"
        expect { comment.validate! }.not_to raise_error
      end

      it "matches legacy Nokogiri URL shortening and preserves link attributes across rendered Markdown and embeds",
         :aggregate_failures do
        long_url = "https://www.example.com/#{'a' * 50}?ref=test"
        image_url = "https://example.com/preview.png"
        plain_markdown = <<~MD
          Check #{long_url} and [**#{long_url}**](#{long_url})

          [![Alt](#{image_url})](https://example.com/target)

          Hi @#{user.username}
        MD
        embed_markdown = "#{plain_markdown}\n{% link #{URL.url(article.path)} %}\n"

        # In-domain rendered Markdown exercises the native fast path directly.
        native_results = []
        allow(ForemNative).to receive(:shorten_comment_urls).and_wrap_original do |method, *args|
          method.call(*args).tap { |res| native_results << res }
        end
        native_plain = build(:comment, user: user, commentable: article, body_markdown: plain_markdown)
        native_plain.validate!
        expect(native_results).not_to be_empty
        expect(native_results).to all(be_a(String))

        allow(ForemNative).to receive(:shorten_comment_urls).and_return(nil)
        legacy_plain = build(:comment, user: user, commentable: article, body_markdown: plain_markdown)
        legacy_plain.validate!
        expect(native_plain.processed_html).to eq(legacy_plain.processed_html)

        # Rendered Markdown with a {% link %} embed matches legacy output identically
        # (ignoring per-render random SVG icon title IDs).
        allow(ForemNative).to receive(:shorten_comment_urls).and_call_original
        native_comment = build(:comment, user: user, commentable: article, body_markdown: embed_markdown)
        native_comment.validate!

        allow(ForemNative).to receive(:shorten_comment_urls).and_return(nil)
        legacy_comment = build(:comment, user: user, commentable: article, body_markdown: embed_markdown)
        legacy_comment.validate!

        normalize_svg_ids = lambda do |html|
          html.gsub(/(?:aria-labelledby|id)="[a-z0-9]{20,}"/, 'id="SVG_ID"')
        end
        expect(normalize_svg_ids.call(native_comment.processed_html))
          .to eq(normalize_svg_ids.call(legacy_comment.processed_html))
        native_anchors = Nokogiri::HTML.fragment(native_comment.processed_html).css("a")
        legacy_anchors = Nokogiri::HTML.fragment(legacy_comment.processed_html).css("a")
        expect(native_anchors).not_to be_empty
        expect(native_anchors.map { |a| [a["href"], a.attributes.transform_values(&:value)] })
          .to eq(legacy_anchors.map { |a| [a["href"], a.attributes.transform_values(&:value)] })
      end

      it "adds timestamp url if commentable has video and timestamp", :aggregate_failures do
        stubbed_article.video = "https://example.com"

        comment.body_markdown = "I like the part at 4:30"
        comment.validate!
        expect(comment.processed_html.include?(">4:30</a>")).to be(true)

        comment.body_markdown = "I like the part at 4:30 and 5:50"
        comment.validate!
        expect(comment.processed_html.include?(">5:50</a>")).to be(true)

        comment.body_markdown = "I like the part at 5:30 and :55"
        comment.validate!
        expect(comment.processed_html.include?(">:55</a>")).to be(true)

        comment.body_markdown = "I like the part at 52:30"
        comment.validate!
        expect(comment.processed_html.include?(">52:30</a>")).to be(true)

        comment.body_markdown = "I like the part at 1:52:30 and 1:20"
        comment.validate!
        expect(comment.processed_html.include?(">1:52:30</a>")).to be(true)
        expect(comment.processed_html.include?(">1:20</a>")).to be(true)
      end

      it "does not add timestamp if commentable does not have video" do
        stubbed_article.video = nil

        comment.body_markdown = "I like the part at 1:52:30 and 1:20"
        comment.validate!
        expect(comment.processed_html.include?(">1:52:30</a>")).to be(false)
      end

      it "does not add DOCTYPE and html body to processed html" do
        comment.body_markdown = "Hello https://longurl.com/#{'x' * 100}?#{'y' * 100}"
        comment.validate!
        expect(comment.processed_html).not_to include("<!DOCTYPE")
        expect(comment.processed_html).not_to include("<html><body>")
      end
    end
  end

  describe "#id_code_generated" do
    it "gets proper generated ID code" do
      expect(described_class.new(id: 1000).id_code_generated).to eq("1cc")
    end
  end

  describe ".favorited" do
    let(:leader) { create(:user, :community_leader_level_1) }

    it "returns only comments that have been favorited" do
      favorited = create(:comment, commentable: article, favorited_by_user: leader, favorited_at: Time.current)
      create(:comment, commentable: article)

      expect(described_class.favorited).to include(favorited)
      expect(described_class.favorited.count).to eq(1)
    end
  end

  describe "#favorited?" do
    it "returns true when favorited_by_user_id is present" do
      comment = described_class.new(favorited_by_user_id: 1)
      expect(comment.favorited?).to be true
    end

    it "returns false when favorited_by_user_id is nil" do
      comment = described_class.new(favorited_by_user_id: nil)
      expect(comment.favorited?).to be false
    end
  end

  describe "#async_score_calc" do
    it "calls calculate_score" do
      target_comment = described_class.new(id: 123)
      allow(Comments::CalculateScoreWorker).to receive(:perform_async)
      target_comment.async_score_calc
      expect(Comments::CalculateScoreWorker).to have_received(:perform_async).with(123)
    end
  end

  describe "#readable_publish_date" do
    let(:comment) { described_class.new(created_at: Time.current) }

    it "does not show year in readable time if not current year" do
      expect(comment.readable_publish_date).to eq(comment.created_at.strftime("%b %-e"))
    end

    it "shows year in readable time if not current year" do
      comment.created_at = 1.year.ago
      last_year = 1.year.ago.year % 100
      expect(comment.readable_publish_date.include?("'#{last_year}")).to be(true)
    end
  end

  describe "#path" do
    it "returns the properly formed path" do
      stubbed_comment = described_class.new(id: 1000, user: build_stubbed(:user))
      expect(stubbed_comment.path)
        .to eq("/#{stubbed_comment.user.username}/comment/#{stubbed_comment.id_code_generated}")
    end
  end

  describe "#parent_or_root_article and #parent_user" do
    it "returns the commentable and its user when no parent exists, or the parent and its user when present",
       :aggregate_failures do
      expect(comment.parent_or_root_article).to eq(article)
      expect(comment.parent_user).to eq(user)

      child_comment_user = build_stubbed(:user)
      child_comment = build(:comment, parent: comment, user: child_comment_user, commentable: article)
      expect(child_comment.parent_or_root_article).to eq(comment)
      expect(child_comment.parent_user).not_to eq(child_comment_user)
      expect(child_comment.parent_user).to eq(comment.user)
    end
  end

  describe "#title" do
    let(:comment) do
      build_stubbed(:comment, user: build_stubbed(:user), commentable: nil,
                              processed_html: "<p>#{'a' * 100}</p>")
    end

    it "is no more than 80 characters" do
      expect(comment.title.length).to be <= 80
    end

    it "is allows title of greater length if passed" do
      expect(comment.title(5).length).to eq(5)
    end

    it "gets content from body_markdown" do
      comment.body_markdown = "Migas fingerstache pbr&b tofu."
      comment.validate!
      expect(comment.title).to eq("Migas fingerstache pbr&b tofu.")
    end

    it "is converted to deleted if the comment is deleted" do
      comment.deleted = true
      expect(comment.title).to eq("[deleted]")
    end

    it "is converted to image text if the comment is image" do
      comment.body_markdown = "![image](https://myimage.com/image.png)"
      comment.validate!
      expect(comment.title).to eq("[image]")
    end

    it "does not contain the wrong encoding" do
      comment.body_markdown = "It's the best post ever. It's so great."

      comment.validate!
      expect(comment.title).not_to include("&#39;")
    end

    # NOTE: example string taken from https://github.com/threedaymonk/htmlentities
    # as this is the gem we're removing.
    it "correctly decodes HTML entities" do
      comment.body_markdown = "&eacute;lan"
      comment.validate!
      expect(comment.title).to eq("élan")
    end

    context "with HTML the native kernel handles or declines" do
      let(:titles_html) do
        [
          "<p>Tom &amp; Jerry &lt;3 \"quotes\" 'apostrophes' &copy; 🚀</p>",
          "<p>#{'x' * 72}&amp;yyyyyyyy</p>",
          "<p>#{'x' * 76}&amp;yy</p>", # truncation cuts the reference: falls back to Ruby
          "<p>a&#13;b</p>", # carriage return: falls back to Ruby
          "<p>\u2003</p>", # blank text without images: falls back to Ruby
        ]
      end

      it "matches the legacy pipeline" do
        titles_html.each do |html|
          comment.processed_html = html
          expect(comment.title).to eq(comment.__send__(:legacy_title, 80)), html
        end
      end
    end

    it "falls back to the legacy pipeline when the native kernel declines" do
      comment.processed_html = "<p><img src=\"https://example.com/a.png\"></p>"
      allow(ForemNative).to receive(:comment_title).and_call_original
      expect(comment.title).to eq("[image]")
      expect(ForemNative).to have_received(:comment_title).with(comment.processed_html, 80)
    end
  end

  describe "#custom_css" do
    let(:comment) { described_class.new(id: 1000, body_markdown: "plain text") }

    it "returns nothing when no liquid tag was used" do
      expect(comment.custom_css).to be_blank
    end

    it "returns proper liquid tag classes if used" do
      text = "{% devcomment #{comment.id_code_generated} %}"
      comment.body_markdown = text
      expect(comment.custom_css).to be_present
    end
  end

  context "when callbacks are triggered after create" do
    let(:comment) { build(:comment, user: user, commentable: article) }

    it "sets id_code, enqueues score and cache workers, and touches user timestamps", :aggregate_failures do
      user.update_columns(updated_at: 1.month.ago, last_comment_at: 1.month.ago)

      expect do
        comment.save!
      end.to change(Comments::CalculateScoreWorker.jobs, :size).by(1)
        .and change(Comments::BustCacheWorker.jobs, :size).by(1)
        .and change(user, :updated_at)
        .and change(user, :last_comment_at)

      expect(comment.reload.id_code).to eq(comment.id.to_s(26))
    end

    it "enqueues an email notification only when the replying commenter has badges", :aggregate_failures do
      comment.save!

      badgeless_user = create(:user, badge_achievements_count: 0)
      badgeless_reply = build(:comment, parent: comment, user: badgeless_user, commentable: article)
      expect { badgeless_reply.save! }.not_to change(Comments::SendEmailNotificationWorker.jobs, :size)

      badged_user = create(:user, badge_achievements_count: 1)
      badged_reply = build(:comment, parent: comment, user: badged_user, commentable: article)
      expect { badged_reply.save! }.to change(Comments::SendEmailNotificationWorker.jobs, :size).by(1)
    end

    describe "onboarding checklist" do
      before { allow(Settings::General).to receive(:display_sidebar_onboarding_checklist).and_return(true) }

      let(:checklist_user) { create(:user) }
      let(:admin) { create(:user, :admin) }
      let!(:welcome_article) { create(:article, user: admin, tags: "welcome") }

      it "completes comment_in_welcome only when user comments on the welcome article", :aggregate_failures do
        create(:comment, user: checklist_user, commentable: article)
        expect(checklist_user.onboarding_checklist.reload.items["comment_in_welcome"]).to be_nil

        create(:comment, user: checklist_user, commentable: welcome_article)
        expect(checklist_user.onboarding_checklist.reload.items["comment_in_welcome"]).to be_present
      end
    end

    describe "slack messages" do
      it "queues a slack message only when a warned user leaves a comment", :aggregate_failures do
        sidekiq_assert_no_enqueued_jobs(only: Slack::Messengers::Worker) do
          create(:comment, commentable: article, user: user)
        end

        user.add_role(:warned)

        sidekiq_assert_enqueued_jobs(1, only: Slack::Messengers::Worker) do
          create(:comment, user: user, commentable: article)
        end
      end
    end
  end

  describe "spam" do
    it "delegates spam handling to HandleSpamWorker" do
      allow(Comments::HandleSpamWorker).to receive(:perform_async)
      comment.save
      expect(Comments::HandleSpamWorker).to have_received(:perform_async).with(comment.id).twice
    end

    it "marks score as negative 3 if new user and comment includes htttp" do
      comment = build(:comment, user: user, commentable: article)
      comment.body_markdown = "http://example.com this has a link"
      comment.save!
      expect(comment.score).to eq(-3)
    end

    it "does not mark as negative 3 if not new user" do
      user.update_column(:registered_at, 5.days.ago)
      comment = build(:comment, user: user, commentable: article)
      comment.body_markdown = "http://example.com this has a link"
      comment.save
      expect(comment.score).to eq(0)
    end

    it "marks score as negative 5 if spam trigger is called" do
      # Settings::RateLimit.trigger_spam_for?(text: [title, body_markdown].join("\n"))
      allow(Settings::RateLimit).to receive(:trigger_spam_for?).and_return(true)
      comment = create(:comment, user: user, commentable: article)
      expect(comment.score).to eq(-5)
    end

    it "produces the same spam score via native title extraction and the legacy fallback" do
      allow(Settings::RateLimit).to receive(:spam_trigger_terms).and_return(["buy & win"])
      native = create(:comment, user: user, commentable: article, body_markdown: "buy &amp; win")
      allow(ForemNative).to receive(:comment_title).and_return(nil)
      # A separate article keeps identical markdown from tripping the scoped uniqueness validation.
      legacy = create(:comment, user: user, commentable: create(:article, user: user), body_markdown: "buy &amp; win")
      expect([native.score, legacy.score]).to eq([-5, -5])
    end
  end

  describe "#privileged_reaction_counts" do
    it "returns an empty hash without privileged reactions and counts vomit, thumbsup, and thumbsdown",
       :aggregate_failures do
      expect(comment.privileged_reaction_counts).to be_empty

      trusted_user = create(:user, :trusted)
      %w[vomit thumbsup thumbsdown].each do |category|
        create(:reaction, reactable: comment, category: category, user: trusted_user)
      end

      counts = described_class.find(comment.id).privileged_reaction_counts
      expect(counts["vomit"]).to eq(1)
      expect(counts["thumbsup"]).to eq(1)
      expect(counts["thumbsdown"]).to eq(1)
    end
  end

  context "when callbacks are triggered before save" do
    context "when the post is present" do
      it "generates character count before saving" do
        comment.save
        expect(comment.markdown_character_count).to eq(comment.body_markdown.size)
      end
    end

    context "when the commentable is not present" do
      let(:stubbed_user) { build_stubbed(:user) }

      it "raises a validation error with message 'item has been deleted'", :aggregate_failures do
        comment = build(:comment, user: stubbed_user, commentable: nil, commentable_type: nil)
        comment.validate
        expect(comment).not_to be_valid
        expect(comment.errors_as_sentence).to match("item has been deleted")
      end

      it "raises a validation error with commentable_type, if commentable_type is present", :aggregate_failures do
        comment = build(:comment, user: stubbed_user, commentable: nil, commentable_type: "Article")
        comment.validate
        expect(comment).not_to be_valid
        expect(comment.errors_as_sentence).to match("Article has been deleted")
      end
    end
  end

  context "when callbacks are triggered after save" do
    it "updates user last comment date" do
      comment = build(:comment, commentable: article, user: user)
      expect { comment.save }.to change(user, :last_comment_at)
    end
  end

  context "when callbacks are triggered after update" do
    it "deletes notifications and updates descendant notifications with [deleted] when deleted",
       :aggregate_failures do
      child_comment = create(:comment, parent: comment, commentable: article, user: user)
      create(:notification, notifiable: comment, user: user)
      create(:notification, notifiable: child_comment, user: user)

      sidekiq_perform_enqueued_jobs(only: Notifications::UpdateWorker) do
        comment.update!(deleted: true)
      end

      expect(comment.notifications).to be_empty
      notification = child_comment.notifications.first
      expect(notification.json_data["comment"]["ancestors"][0]["title"]).to eq("[deleted]")
    end

    it "deletes the comment's notifications when hidden_by_commentable_user is set to true" do
      create(:notification, notifiable: comment, user: user)
      comment.update!(hidden_by_commentable_user: true)
      expect(comment.notifications).to be_empty
    end
  end

  context "when callbacks are triggered after destroy" do
    it "updates user's last_comment_at" do
      comment
      user.update_column(:last_comment_at, 1.month.ago)
      expect { comment.destroy }.to change(user, :last_comment_at)
    end

    it "busts the comment cache" do
      comment
      sidekiq_assert_enqueued_with(job: Comments::BustCacheWorker, args: [comment.id]) do
        comment.destroy
      end
    end
  end

  describe "#root_exists?" do
    let(:root_comment) { create(:comment) }
    let(:comment) { create(:comment, ancestry: root_comment.id) }

    it "returns true if root is present" do
      expect(comment.root_exists?).to be(true)
    end

    it "returns false if root has been deleted" do
      root_comment.destroy
      expect(comment.reload.root_exists?).to be(false)
    end
  end

  describe "#by_staff_account?" do
    let(:regular_user) { build_stubbed(:user) }
    let(:staff_account) { build_stubbed(:user) }
    let(:comment) { described_class.new(user: regular_user) }
    let(:staff_comment) { described_class.new(user: staff_account) }

    before do
      allow(User).to receive(:staff_account).and_return(staff_account)
    end

    it "returns true if comment is by the staff account" do
      expect(staff_comment.by_staff_account?).to be(true)
    end

    it "returns false if comment is not by the staff account" do
      expect(comment.by_staff_account?).to be(false)
    end
  end

  context "when indexing with Algolia", :algolia do
    it "indexes on create" do
      allow(AlgoliaSearch::SearchIndexWorker).to receive(:perform_async)
      create(:comment)
      expect(AlgoliaSearch::SearchIndexWorker).to have_received(:perform_async).with("Comment", kind_of(Integer),
                                                                                     false).once
    end
  end

  describe "#processed_html_final" do
    let(:comment) { described_class.new }
    let(:prior_domain) { "https://old.cdn.com" }
    let(:new_domain) { "https://new.cdn.com" }

    before do
      allow(ApplicationConfig).to receive(:[]).and_call_original # allow all real calls by default
      allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(prior_domain)
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(new_domain)
    end

    context "when the prior domain and new domain are both present" do
      it "replaces instances of the prior domain with the new domain" do
        comment.processed_html =
          "Here is an image <img src='#{prior_domain}/image1.jpg'> and another <img src='#{prior_domain}/image2.jpg'>."
        expect(comment.processed_html_final).to eq(
          "Here is an image <img src='#{new_domain}/image1.jpg'> and another <img src='#{new_domain}/image2.jpg'>.",
        )
      end

      it "does not modify text if the prior domain is not present in the processed_html" do
        comment.processed_html = "Content with no images or domains."
        expect(comment.processed_html_final).to eq("Content with no images or domains.")
      end

      it "returns the stored processed_html without copying it when the prior domain is absent" do
        comment.processed_html = "Content with no images or domains."
        expect(comment.processed_html_final).to equal(comment.processed_html)
      end

      it "falls back to String#gsub when the new domain contains a backslash" do
        backslash_domain = "https://new.cdn.com/\\0"
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(backslash_domain)
        html = "<img src='#{prior_domain}/image1.jpg'>"
        comment.processed_html = html
        expect(comment.processed_html_final).to eq(html.gsub(prior_domain, backslash_domain))
      end
    end

    context "when the application configuration for the domains is blank" do
      before do
        allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return(nil)
        allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return(nil)
      end

      it "returns the original processed_html unchanged" do
        comment.processed_html = "Content with the old domain #{prior_domain}."
        expect(comment.processed_html_final).to eq("Content with the old domain #{prior_domain}.")
      end
    end
  end

  describe "#enqueue_article_activity_update callback" do
    it "enqueues a destroy event when a counted (score > 0) comment is destroyed" do
      comment.update_columns(score: 5)
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      comment.destroy
      expect(Articles::UpdateArticleActivityWorker)
        .to have_received(:perform_async).with(article.id, "comment", "destroy", hash_including("iso"))
    end

    it "does not enqueue when destroying a comment whose score is not positive" do
      comment.update_columns(score: 0)
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      comment.destroy
      expect(Articles::UpdateArticleActivityWorker).not_to have_received(:perform_async)
    end

    it "does not enqueue from create/update commits (score path handles those)" do
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      c = create(:comment, user: user, commentable: article)
      c.update!(body_markdown: "edited body content here")
      expect(Articles::UpdateArticleActivityWorker).not_to have_received(:perform_async)
    end
  end

  describe "update user interest embedding" do
    it "enqueues the worker when a comment is created on an article" do
      allow(UpdateUserInterestEmbeddingWorker).to receive(:perform_async)
      create(:comment, commentable: article, user: user)
      expect(UpdateUserInterestEmbeddingWorker).to have_received(:perform_async).with(user.id, article.id, 0.3)
    end

    it "does not enqueue the worker if commentable is not an article" do
      podcast = create(:podcast_episode)
      allow(UpdateUserInterestEmbeddingWorker).to receive(:perform_async)
      create(:comment, commentable: podcast, user: user)
      expect(UpdateUserInterestEmbeddingWorker).not_to have_received(:perform_async)
    end
  end

  describe "dependent article embed scheduling" do
    before { allow(Articles::UpdateDependentEmbedsWorker).to receive(:schedule_for_engagement) }

    it "schedules engagement updates on create and soft-delete, ignoring body edits" do
      created_comment = create(:comment, commentable: article, user: user, body_markdown: "Initial comment")
      created_comment.update!(body_markdown: "Edited comment body")
      created_comment.update!(deleted: true)

      expect(Articles::UpdateDependentEmbedsWorker)
        .to have_received(:schedule_for_engagement).with(article.id).twice
    end

    it "schedules engagement updates on comment destroy" do
      created_comment = create(:comment, commentable: article, user: user, body_markdown: "Doomed comment")
      created_comment.destroy!

      expect(Articles::UpdateDependentEmbedsWorker)
        .to have_received(:schedule_for_engagement).with(article.id).twice
    end
  end

  describe "synchronous displayed_comments_count updates" do
    it "recalculates article displayed_comments_count on create, soft-delete, and destroy", :aggregate_failures do
      fresh_article = create(:article, user: user)
      fresh_article.update_column(:displayed_comments_count, 0)

      first_comment = create(:comment, commentable: fresh_article, user: user, body_markdown: "First comment")
      expect(fresh_article.reload.displayed_comments_count).to eq(1)

      reply = create(:comment, commentable: fresh_article, user: user, parent: first_comment, body_markdown: "Reply")
      expect(fresh_article.reload.displayed_comments_count).to eq(2)

      # Soft-deleting a parent with children keeps it displayed as [deleted]
      first_comment.update!(deleted: true)
      expect(fresh_article.reload.displayed_comments_count).to eq(2)

      # Hard-destroying the childless reply leaves a childless soft-deleted parent, so both disappear
      reply.destroy!
      expect(fresh_article.reload.displayed_comments_count).to eq(0)
    end

    it "does not prematurely increment displayed_comments_count for spam authors" do
      fresh_article = create(:article, user: user)
      fresh_article.update_column(:displayed_comments_count, 0)
      spammer = create(:user)
      spammer.add_role(:spam)

      create(:comment, commentable: fresh_article, user: spammer, body_markdown: "Spam comment")

      expect(fresh_article.reload.displayed_comments_count).to eq(0)
    end

    it "does not recalculate displayed_comments_count on body edits or touch_by_reaction", :aggregate_failures do
      fresh_article = create(:article, user: user)
      created_comment = create(:comment, commentable: fresh_article, user: user, body_markdown: "Original text")

      allow(Comments::Count).to receive(:call).and_call_original
      created_comment.update!(body_markdown: "Updated text")
      created_comment.touch_by_reaction

      expect(Comments::Count).not_to have_received(:call)
    end

    it "uses cached_role_names fast path without querying user.spam? for non-spam authors" do
      fresh_article = create(:article, user: user)
      user.cached_role_names
      allow(user).to receive(:spam?).and_call_original

      create(:comment, commentable: fresh_article, user: user, body_markdown: "Normal comment")

      expect(user).not_to have_received(:spam?)
      expect(fresh_article.reload.displayed_comments_count).to eq(1)
    end

    it "purges the article only after the comment save commits and avoids duplicate purges on replies or touch",
       :aggregate_failures do
      fresh_article = create(:article, user: user)
      fresh_article.update_column(:displayed_comments_count, 0)
      baseline_transactions = described_class.connection.open_transactions
      purge_events = []

      allow(EdgeCache::PurgeByKey).to receive(:call) do |key, **|
        if key == fresh_article.record_key
          purge_events << {
            open_transactions: described_class.connection.open_transactions,
            displayed_comments_count: fresh_article.reload.displayed_comments_count
          }
        end
      end

      described_class.transaction(requires_new: true) do
        create(:comment, commentable: fresh_article, user: user, body_markdown: "Rolled back comment")
        raise ActiveRecord::Rollback
      end
      expect(purge_events).to be_empty
      expect(fresh_article.reload.displayed_comments_count).to eq(0)

      created_comment = create(:comment, commentable: fresh_article, user: user, body_markdown: "Committed comment")
      expect(purge_events).to eq([{ open_transactions: baseline_transactions, displayed_comments_count: 1 }])

      # Creating a reply touches the root comment via expire_root_fragment; article must still purge only once
      purge_events.clear
      create(:comment, commentable: fresh_article, user: user, parent: created_comment, body_markdown: "Reply")
      expect(purge_events).to eq([{ open_transactions: baseline_transactions, displayed_comments_count: 2 }])

      # Plain touch must not trigger an article purge
      purge_events.clear
      created_comment.touch
      expect(purge_events).to be_empty

      purge_events.clear
      created_comment.touch_by_reaction
      expect(purge_events).to eq([{ open_transactions: baseline_transactions, displayed_comments_count: 2 }])
    end

    it "purges the article after hard destroy commits only when displayed_comments_count changes",
       :aggregate_failures do
      fresh_article = create(:article, user: user)
      created_comment = create(:comment, commentable: fresh_article, user: user, body_markdown: "Visible comment")
      hidden_comment = create(:comment, commentable: fresh_article, user: user, body_markdown: "Hidden comment")
      hidden_comment.update_column(:score, described_class::HIDE_THRESHOLD - 1)
      Comments::Count.call(fresh_article, recalculate: true)
      expect(fresh_article.reload.displayed_comments_count).to eq(1)

      bust_worker = instance_double(Comments::BustCacheWorker, perform: nil)
      allow(Comments::BustCacheWorker).to receive(:new).and_return(bust_worker)

      baseline_transactions = described_class.connection.open_transactions
      purge_events = []
      allow(EdgeCache::PurgeByKey).to receive(:call) do |key, **|
        if key == fresh_article.record_key
          purge_events << {
            open_transactions: described_class.connection.open_transactions,
            displayed_comments_count: fresh_article.reload.displayed_comments_count
          }
        end
      end

      described_class.transaction(requires_new: true) do
        created_comment.destroy!
        raise ActiveRecord::Rollback
      end
      expect(purge_events).to be_empty
      expect(fresh_article.reload.displayed_comments_count).to eq(1)

      hidden_comment.destroy!
      expect(purge_events).to be_empty
      expect(fresh_article.reload.displayed_comments_count).to eq(1)

      described_class.find(created_comment.id).destroy!
      expect(purge_events).to eq([{ open_transactions: baseline_transactions, displayed_comments_count: 0 }])
    end
  end

  describe "database indexes" do
    it "has a partial covering index on user_id and commentable_id for profile comment lookups" do
      index = described_class.connection.indexes(:comments)
        .detect { |i| i.name == "index_comments_on_user_id_and_commentable_id_for_profile" }
      expect(index).to be_present
      expect(index.columns).to eq(%w[user_id commentable_id])
      expect(index.where).to include("deleted = false", "'Article'", "-75")
    end
  end
end
