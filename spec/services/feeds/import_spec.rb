require "rails_helper"

RSpec.describe Feeds::Import, type: :service do
  let(:link) { "https://medium.com/feed/@vaidehijoshi" }
  let(:nonmedium_link) { "https://circleci.com/blog/feed.xml" }
  let(:nonpermanent_link) { "https://medium.com/feed/@macsiri/" }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  def create_feed_source(feed_url = link)
    user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
    create(:feed_source, user: user, feed_url: feed_url)
  end

  def seed_default_feed_sources
    [link, nonmedium_link, nonpermanent_link].each { |feed_url| create_feed_source(feed_url) }
  end

  def stub_rss_feed(url = link, title: "Sample Feed Post", item_url: "https://example.com/posts/1")
    xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>Sample Feed</title>" \
          "<item><title>#{title}</title><link>#{item_url}</link>" \
          "<description>&lt;p&gt;Body content&lt;/p&gt;</description>" \
          "<pubDate>#{1.hour.ago.rfc2822}</pubDate></item></channel></rss>"
    stub_request(:get, url).to_return(status: 200, body: xml, headers: { "Content-Type" => "application/xml" })
  end

  before do
    allow(Feeds::ValidateUrl).to receive(:call).and_return(true)
    # SafeHttp resolves each feed host before fetching; treat the recorded feed
    # hosts as public so these examples don't depend on live DNS.
    allow(Addrinfo).to receive(:getaddrinfo)
      .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])
  end

  describe "feed sources on non-public addresses" do
    it "records a failure without requesting the feed" do
      internal_url = "http://10.0.0.5/feed.xml"
      allow(Addrinfo).to receive(:getaddrinfo)
        .with("10.0.0.5", nil, nil, :STREAM)
        .and_call_original
      stub_request(:get, internal_url)
      source = create_feed_source(internal_url)

      described_class.call(users_scope: User.where(id: source.user_id))

      expect(a_request(:get, internal_url)).not_to have_been_made
      expect(Feeds::ImportLog.where(feed_source: source, status: :failed)).to exist
    end
  end

  describe ".call" do
    it "filters to users with recent article or presence activity" do
      recent_article_user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: recent_article_user, feed_url: link)
      recent_present_user = create(:user, last_presence_at: 2.weeks.ago)
      create(:feed_source, user: recent_present_user, feed_url: link)
      stale_user = create(:user, last_article_at: 6.months.ago, last_presence_at: 6.months.ago)
      create(:feed_source, user: stale_user, feed_url: link)
      no_source_user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)

      scoped_users = User.where(id: [recent_article_user.id, recent_present_user.id, stale_user.id, no_source_user.id])
      importer = described_class.new(users_scope: scoped_users)
      filtered = importer.__send__(:filter_feed_sources, users_scope: scoped_users, earlier_than: nil)

      expect(filtered.pluck(:user_id)).to contain_exactly(recent_article_user.id, recent_present_user.id)
    end

    # TODO: We could probably improve these tests by parsing against the items in the feed rather than hardcoding
    it "imports articles for authorized users, subscribes authors, and queues notifications",
       :aggregate_failures, vcr: { cassette_name: "feeds_import" } do
      stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 1)
      seed_default_feed_sources
      allow(ArticlePolicy).to receive(:scope_users_authorized_to_action).and_call_original
      nonpermanent_user = Feeds::Source.find_by(feed_url: nonpermanent_link).user

      Timecop.freeze(Time.current) do
        num_articles = nil
        expect do
          num_articles = described_class.call
        end.to change { NotificationSubscription.where(notifiable_type: "Article", config: "all_comments").count }
          .from(0).to(3)
          .and change(nonpermanent_user.articles, :count).by(1)
          .and change(Slack::WorkflowWebhookWorker.jobs, :count).by(3) # 3 users

        expect(num_articles).to eq(3)
        expect(ArticlePolicy).to have_received(:scope_users_authorized_to_action)
          .with(users_scope: User, action: :create)
        expect(nonpermanent_user.reload.feed_fetched_at.to_i).to eq(Time.current.to_i)
      end
    end

    it "does not recreate articles if they already exist" do
      stub_rss_feed(link)
      source = create_feed_source(link)
      scope = User.where(id: source.user_id)

      expect { described_class.call(users_scope: scope) }.to change(Article, :count).by(1)
      expect { described_class.call(users_scope: scope) }.not_to change(Article, :count)
    end

    context "when handling errors" do
      let(:single_user_scope) { User.where(id: create_feed_source(link).user_id) }

      before do
        stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 1)
        stub_rss_feed(link)
      end

      it "reports an notification subscription creation error" do
        allow(NotificationSubscription).to receive(:create!).and_raise(StandardError)
        allow(Rails.logger).to receive(:error)

        described_class.call(users_scope: single_user_scope)

        expect(Rails.logger).to have_received(:error).at_least(:once)
      end

      it "reports an article creation error" do
        allow(Article).to receive(:create!).and_raise(StandardError)
        allow(Rails.logger).to receive(:error)

        described_class.call(users_scope: single_user_scope)

        expect(Rails.logger).to have_received(:error).at_least(:once)
      end

      it "reports a fetching error" do
        allow(HTTParty).to receive(:get).and_raise(StandardError)
        allow(Rails.logger).to receive(:error)

        described_class.call(users_scope: single_user_scope)

        expect(Rails.logger).to have_received(:error).at_least(:once)
      end

      it "retries on transient network errors then succeeds" do
        call_count = 0
        response_class = Class.new do
          attr_reader :body

          def initialize(body)
            @body = body
          end
        end
        allow(HTTParty).to receive(:get).and_wrap_original do |_method, *_args, **_kwargs|
          call_count += 1
          raise Net::OpenTimeout if call_count == 1

          # Return a minimal valid RSS response on retry
          response_class.new(<<~XML)
            <?xml version="1.0"?>
            <rss version="2.0"><channel><title>Test</title></channel></rss>
          XML
        end
        allow_any_instance_of(described_class).to receive(:sleep) # rubocop:disable RSpec/AnyInstance

        described_class.call(users_scope: single_user_scope)

        expect(call_count).to be >= 2
      end

      it "gives up after max retries on persistent timeouts" do
        allow(HTTParty).to receive(:get).and_raise(Net::ReadTimeout)
        allow(Rails.logger).to receive(:error)
        allow_any_instance_of(described_class).to receive(:sleep) # rubocop:disable RSpec/AnyInstance

        described_class.call(users_scope: single_user_scope)

        expect(Rails.logger).to have_received(:error).at_least(:once)
      end

      it "reports a parsing error and logs the error message", :aggregate_failures do
        allow(Feedjira).to receive(:parse).and_raise("this is an error")
        allow(Rails.logger).to receive(:error)

        described_class.call(users_scope: single_user_scope)

        expect(Rails.logger).to have_received(:error).at_least(:once)
          .with(/ParseFeedError.*error_message=>"this is an error"/)
      end
    end

    context "with an explicit set of users" do
      it "accepts a subset of users and skips users without feeds", :aggregate_failures do
        stub_rss_feed(link)
        stub_rss_feed(nonmedium_link)
        source = create_feed_source(link)
        other_source = create_feed_source(nonmedium_link)
        no_feed_user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)

        expect(described_class.call(users_scope: User.where(id: source.user_id))).to eq(1)
        expect(Article.where(user_id: other_source.user_id)).to be_empty
        expect(a_request(:get, nonmedium_link)).not_to have_been_made
        expect(described_class.call(users_scope: User.where(id: no_feed_user.id))).to eq(0)
      end
    end
  end

  context "when refetching" do
    before do
      stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 1)
      stub_rss_feed(link)
    end

    let(:source) { create_feed_source(link) }
    let(:user) { source.user }
    let(:user_scope) { User.where(id: user.id) }

    it "does refetch same user over and over by default" do
      Timecop.freeze(Time.current) do
        user.update_columns(feed_fetched_at: Time.current)
        source.update_columns(last_fetched_at: Time.current)

        fetched_at_time = user.reload.feed_fetched_at

        # travel a few seconds in the future to simulate a new time
        3.times do |i|
          Timecop.travel((i + 5).seconds.from_now) do
            described_class.call(users_scope: user_scope)
          end
        end

        expect(user.reload.feed_fetched_at > fetched_at_time).to be(true)
      end
    end

    it "skips recently fetched users and refetches when earlier_than is now", :aggregate_failures do
      Timecop.freeze(30.minutes.ago) do
        described_class.call(users_scope: user_scope)
      end

      # we delete the articles to make sure it won't trigger the duplicate check
      Article.delete_all

      expect { described_class.call(users_scope: user_scope, earlier_than: 1.hour.ago) }.not_to change(Article, :count)
      expect do
        described_class.call(users_scope: user_scope, earlier_than: Time.current)
      end.to change(Article, :count).by(1)
    end
  end

  context "when feed_referential_link is false" do
    it "does not self-reference links for user", vcr: { cassette_name: "feeds_import_non_referential" } do
      # Article.find_by is used by find_and_replace_possible_links!
      # checking its invocation is a shortcut to testing the functionality.
      allow(Article).to receive(:find_by).and_call_original

      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: user, feed_url: nonpermanent_link, referential_link: false)

      described_class.call(users_scope: User.where(id: user.id))

      expect(Article).not_to have_received(:find_by)
    end
  end

  describe "feeds parsing and regressions" do
    before do
      stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 1)
    end

    it "parses https://medium.com/feed/@dvirsegal correctly",
       :aggregate_failures, vcr: { cassette_name: "rss_reader_dvirsegal" } do
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: user, feed_url: "https://medium.com/feed/@dvirsegal")

      expect do
        described_class.call(users_scope: User.where(id: user.id))
      end.to change(user.articles, :count).by(1)

      expect(user.articles.last.body_markdown).to include("{% tweet 1136194197814272001 %}")
    end

    it "converts/replaces <picture> tags to <img>",
       :aggregate_failures, vcr: { cassette_name: "rss_reader_swimburger" } do
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: user, feed_url: "https://swimburger.net/atom.xml")

      expect do
        described_class.call(users_scope: User.where(id: user.id))
      end.to change(user.articles, :count).by(1)

      body_markdown = user.articles.last.body_markdown

      expect(body_markdown).not_to include("<picture>")
      expected_image_markdown =
        "![Screenshot of Azure left navigation pane](https://swimburger.net/media/lxypkhak/azure-create-a-resource.png)"

      expect(body_markdown).to include(expected_image_markdown)
    end
  end

  context "when multiple users fetch from the same feed_url" do
    let(:rss_feed_user1) { create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago) }
    let(:rss_feed_user2) { create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago) }

    it "fetches articles for both accounts with feed_mark_canonical disabled and enabled", :aggregate_failures do
      source1 = create(:feed_source, user: rss_feed_user1, feed_url: link, mark_canonical: false)
      source2 = create(:feed_source, user: rss_feed_user2, feed_url: link, mark_canonical: false)
      scope = User.where(id: [rss_feed_user1.id, rss_feed_user2.id])

      stub_rss_feed(link, title: "Non-Canonical Post", item_url: "https://example.com/posts/non-canonical")
      expect { described_class.call(users_scope: scope) }
        .to change(rss_feed_user1.articles, :count).by(1)
        .and change(rss_feed_user2.articles, :count).by(1)
      expect([rss_feed_user1.articles.last.canonical_url, rss_feed_user2.articles.last.canonical_url]).to all(be_nil)

      source1.update!(mark_canonical: true)
      source2.update!(mark_canonical: true)
      canonical_url = "https://example.com/posts/canonical"
      stub_rss_feed(link, title: "Canonical Post", item_url: canonical_url)
      expect { described_class.call(users_scope: scope) }
        .to change(rss_feed_user1.articles, :count).by(1)
        .and change(rss_feed_user2.articles, :count).by(1)
      expect([rss_feed_user1.articles.last.canonical_url, rss_feed_user2.articles.last.canonical_url])
        .to all(eq(canonical_url))
    end
  end

  describe "memory and performance safeguards" do
    it "rejects oversized XML feeds exceeding MAX_XML_SIZE while streaming and records a fetch failure" do
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      source = create(:feed_source, user: user, feed_url: "https://example.com/huge-feed.xml")
      chunk = "x" * ((described_class::MAX_XML_SIZE / 2) + 10)
      chunks_read = 0

      allow(HTTParty).to receive(:get) do |_url, **_opts, &block|
        3.times do
          chunks_read += 1
          block.call(chunk)
        end
      end
      allow(Rails.logger).to receive(:error)

      expect(described_class.call(users_scope: User.where(id: user.id))).to eq(0)
      expect(chunks_read).to eq(2)

      log = Feeds::ImportLog.where(feed_source: source).last
      expect(log).to be_present
      expect(log.status).to eq("failed")
      expect(log.error_message).to include("Feed XML exceeds maximum size")
    end

    it "reparses oldest-first feeds beyond the XML cap, including binary UTF-8 streams" do
      stub_const("#{described_class}::MAX_XML_ENTRIES", 4)
      stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 3)
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      source = create(:feed_source, user: user, feed_url: "https://example.com/many-items.xml")
      base_time = Time.utc(2026, 1, 1, 12, 0, 0)
      items_xml = (1..6).map do |idx|
        pub_date = (base_time + idx.hours).rfc2822
        "<item><title>Post #{idx} Café</title><link>https://example.com/posts/#{idx}</link>" \
          "<description>Body #{idx}</description><pubDate>#{pub_date}</pubDate></item>"
      end.join("\n")
      xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Blog</title>#{items_xml}</channel></rss>".b
      fragment_class = Class.new(String) do
        def code = 200
      end
      binary_chunk = fragment_class.new(xml)

      allow(HTTParty).to receive(:get) do |_url, **_opts, &block|
        block.call(binary_chunk)
      end

      parsed_xml_arg = nil
      allow(Feedjira).to receive(:parse).and_wrap_original do |original, xml_str|
        parsed_xml_arg = xml_str
        original.call(xml_str)
      end

      imported_count = described_class.call(users_scope: User.where(id: user.id))
      expect(imported_count).to eq(described_class::MAX_ENTRIES_PER_FEED)
      expect(parsed_xml_arg.encoding).to eq(Encoding::UTF_8)
      expect(parsed_xml_arg).to include("Post 4 Café", "Post 6 Café")

      log = Feeds::ImportLog.where(feed_source: source).last
      expect(log.items_in_feed).to eq(described_class::MAX_ENTRIES_PER_FEED)
      expect(log.items_imported).to eq(described_class::MAX_ENTRIES_PER_FEED)
    end

    it "selects the newest MAX_ENTRIES_PER_FEED items when a feed is ordered oldest-first (ascending)" do
      stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 3)
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: user, feed_url: "https://example.com/ascending.xml")
      base_time = Time.utc(2026, 1, 1, 12, 0, 0)
      items_xml = (1..6).map do |idx|
        pub_date = (base_time + idx.hours).rfc2822
        "<item><title>Ascending Post #{idx}</title><link>https://example.com/asc/#{idx}</link>" \
          "<description>Body #{idx}</description><pubDate>#{pub_date}</pubDate></item>"
      end.join("\n")
      xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Asc</title>#{items_xml}</channel></rss>"
      fragment_class = Class.new(String) do
        def code = 200
      end
      allow(HTTParty).to receive(:get).and_yield(fragment_class.new(xml.b))

      imported_count = described_class.call(users_scope: User.where(id: user.id))
      expect(imported_count).to eq(described_class::MAX_ENTRIES_PER_FEED)

      imported_titles = user.articles.pluck(:title)
      expect(imported_titles).to include("Ascending Post 6", "Ascending Post 4")
      expect(imported_titles).not_to include("Ascending Post 1", "Ascending Post 3")
    end

    it "keeps the newest entries from oldest-first feeds larger than MAX_XML_ENTRIES" do
      stub_const("#{described_class}::MAX_XML_ENTRIES", 4)
      stub_const("#{described_class}::MAX_ENTRIES_PER_FEED", 3)
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: user, feed_url: "https://example.com/large-ascending.xml")
      base_time = Time.utc(2026, 1, 1, 12, 0, 0)
      items_xml = (1..8).map do |idx|
        pub_date = (base_time + idx.hours).rfc2822
        "<item><title>Large Ascending Post #{idx}</title><link>https://example.com/large-asc/#{idx}</link>" \
          "<description>Body #{idx}</description><pubDate>#{pub_date}</pubDate></item>"
      end.join("\n")
      xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Asc</title>#{items_xml}</channel></rss>"
      fragment_class = Class.new(String) do
        def code = 200
      end
      allow(HTTParty).to receive(:get).and_yield(fragment_class.new(xml.b))

      imported_count = described_class.call(users_scope: User.where(id: user.id))

      expect(imported_count).to eq(described_class::MAX_ENTRIES_PER_FEED)
      expect(user.articles.pluck(:title)).to match_array((6..8).map { |idx| "Large Ascending Post #{idx}" })
    end

    it "does not spawn Parallel worker threads when importing a single feed source" do
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      create(:feed_source, user: user, feed_url: "https://example.com/single.xml")
      xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Single</title></channel></rss>"
      response_double = Class.new do
        attr_reader :body

        def initialize(body)
          @body = body
        end
      end.new(xml)

      allow(HTTParty).to receive(:get).and_return(response_double)
      allow(Parallel).to receive(:map).and_call_original

      described_class.call(users_scope: User.where(id: user.id))
      expect(Parallel).not_to have_received(:map)
    end

    it "skips importing org-attributed articles when the source owner is no longer an active org member" do
      user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      org = create(:organization)
      membership = create(:organization_membership, user: user, organization: org, type_of_user: "admin")
      source = create(:feed_source, user: user, organization: org, feed_url: "https://example.com/revoked-org.xml")
      membership.destroy!

      xml = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Org Feed</title>
          <item><title>Revoked Org Post</title><link>https://example.com/revoked-org/1</link>
          <description>Body</description><pubDate>#{1.hour.ago.rfc2822}</pubDate></item>
        </channel></rss>
      XML
      fragment_class = Class.new(String) { def code = 200 }
      allow(HTTParty).to receive(:get).and_yield(fragment_class.new(xml.b))

      expect(described_class.call(users_scope: User.where(id: user.id))).to eq(0)
      expect(Article.where(organization_id: org.id)).to be_empty
      expect(user.articles).to be_empty

      log = Feeds::ImportLog.where(feed_source: source).last
      expect(log.status).to eq("failed")
      expect(log.error_message).to include("no longer an active member")
    end

    it "skips creating articles for a suspended resolved org author" do
      org_admin = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
      suspended_member = create(:user, :suspended, email: "suspended-author@example.com")
      org = create(:organization)
      create(:organization_membership, user: org_admin, organization: org, type_of_user: "admin")
      create(:organization_membership, user: suspended_member, organization: org, type_of_user: "member")
      source = create(:feed_source, user: org_admin, organization: org, feed_url: "https://example.com/org-suspended.xml")

      xml = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Org Feed</title>
          <item><title>Suspended Member Post</title><link>https://example.com/org-suspended/1</link>
          <author>suspended-author@example.com</author><description>Body</description>
          <pubDate>#{1.hour.ago.rfc2822}</pubDate></item>
        </channel></rss>
      XML
      fragment_class = Class.new(String) { def code = 200 }
      allow(HTTParty).to receive(:get).and_yield(fragment_class.new(xml.b))

      expect(described_class.call(users_scope: User.where(id: org_admin.id))).to eq(0)
      expect(suspended_member.articles).to be_empty
      expect(Article.where(organization_id: org.id)).to be_empty

      log = Feeds::ImportLog.where(feed_source: source).last
      expect(log.items_failed).to eq(1)
      expect(log.import_items.last.status).to eq("failed")
    end
  end
end
