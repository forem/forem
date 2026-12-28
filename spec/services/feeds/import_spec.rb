require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Feeds::Import, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:default_user, refind: true) do
    create(:user, :without_profile, profile_image: nil, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
  end
  let_it_be(:second_user, refind: true) do
    create(:user, :without_profile, profile_image: nil, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
  end
  let_it_be(:third_user, refind: true) do
    create(:user, :without_profile, profile_image: nil, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)
  end
  let_it_be(:organization, refind: true) { create(:organization) }

  let(:link) { "https://medium.com/feed/@sample_author" }
  let(:nonmedium_link) { "https://blog.example.com/feed.xml" }
  let(:nonpermanent_link) { "https://medium.com/feed/@redirected_author/" }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user
    return super(:article, *traits, with_tags: false, with_main_image: false, **options) if name == :article

    super
  end

  def create_feed_source(feed_url = link, owner: default_user)
    create(:feed_source, user: owner, feed_url: feed_url)
  end

  def seed_default_feed_sources
    [default_user, second_user, third_user].zip([link, nonmedium_link, nonpermanent_link]).each do |owner, feed_url|
      create_feed_source(feed_url, owner: owner)
    end
  end

  def build_rss_xml(items, title: "Test Feed")
    items_xml = items.map do |item|
      body_xml =
        if item.key?(:summary)
          "<description><![CDATA[#{item[:summary]}]]></description>"
        else
          "<content:encoded><![CDATA[#{item[:content]}]]></content:encoded>"
        end

      "<item><title>#{item[:title]}</title><link>#{item[:url]}</link><category>ruby</category>" \
        "<pubDate>#{item.fetch(:pub_date, 'Mon, 15 Jan 2024 10:00:00 GMT')}</pubDate>" \
        "#{body_xml}</item>"
    end.join
    "<?xml version='1.0' encoding='UTF-8'?>" \
      "<rss version='2.0' xmlns:content='http://purl.org/rss/1.0/modules/content/'>" \
      "<channel><title>#{title}</title><link>https://example.com</link>#{items_xml}</channel></rss>"
  end

  def stub_rss_feed(url, items:, title: "Test Feed")
    stub_request(:get, url).to_return(status: 200, body: build_rss_xml(items, title: title),
                                      headers: { "Content-Type" => "application/rss+xml" })
  end

  def stub_default_feeds
    medium_items = [
      { title: "Medium Post 1", url: "https://medium.com/@sample_author/post-1?source=rss", content: "<p>Post 1</p>" },
      { title: "Medium Post 2", url: "https://medium.com/@sample_author/post-2?source=rss", content: "<p>Post 2</p>" },
    ]
    blog_items = [{ title: "Blog Post 1", url: "https://blog.example.com/post-1/", content: "<p>Blog 1</p>" }]
    redirected_items = [{ title: "Redirected Post", url: "https://medium.com/@redirected_author/post-1?source=rss",
                          content: "<p>Redirected Post</p>" }]
    redirected_url = nonpermanent_link.chomp("/")

    stub_rss_feed(link, items: medium_items)
    stub_rss_feed(nonmedium_link, items: blog_items)
    stub_request(:get, nonpermanent_link).to_return(
      status: 301,
      body: "<html><body>Moved</body></html>",
      headers: { "Location" => redirected_url },
    )
    stub_rss_feed(redirected_url, items: redirected_items)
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

  describe "feeds declaring a DTD" do
    it "records a failure without parsing or importing the feed", :aggregate_failures do
      source = create_feed_source(nonmedium_link)
      xxe_xml = build_rss_xml([{ title: "XXE", url: "https://blog.example.com/xxe/", content: "&xxeprobe;" }])
        .sub("<rss", "<!DOCTYPE rss [<!ENTITY xxeprobe SYSTEM 'file:///etc/hostname'>]><rss")
      stub_request(:get, nonmedium_link).to_return(status: 200, body: xxe_xml,
                                                   headers: { "Content-Type" => "application/rss+xml" })
      allow(Feedjira).to receive(:parse).and_call_original

      described_class.call(users_scope: User.where(id: source.user_id))

      expect(Feedjira).not_to have_received(:parse)
      expect(Article.where(user_id: source.user_id)).not_to exist
      expect(Feeds::ImportLog.where(feed_source: source, status: :failed)).to exist
    end
  end

  describe ".call" do
    it "filters to users with recent article or presence activity" do
      recent_article_user = default_user
      create(:feed_source, user: recent_article_user, feed_url: link)
      recent_present_user = second_user
      recent_present_user.update_columns(last_article_at: nil, last_presence_at: 2.weeks.ago)
      create(:feed_source, user: recent_present_user, feed_url: link)
      stale_user = third_user
      stale_user.update_columns(last_article_at: 6.months.ago, last_presence_at: 6.months.ago)
      create(:feed_source, user: stale_user, feed_url: link)
      no_source_user = create(:user, last_article_at: 1.month.ago, last_presence_at: 1.month.ago)

      scoped_users = User.where(id: [recent_article_user.id, recent_present_user.id, stale_user.id, no_source_user.id])
      importer = described_class.new(users_scope: scoped_users)
      filtered = importer.__send__(:filter_feed_sources, users_scope: scoped_users, earlier_than: nil)

      expect(filtered.pluck(:user_id)).to contain_exactly(recent_article_user.id, recent_present_user.id)
    end

    it "imports articles for authorized users, subscribes authors, and queues notifications", :aggregate_failures do
      stub_default_feeds
      seed_default_feed_sources
      allow(ArticlePolicy).to receive(:scope_users_authorized_to_action).and_call_original
      nonpermanent_user = Feeds::Source.find_by(feed_url: nonpermanent_link).user

      Timecop.freeze(Time.current) do
        num_articles = nil
        expect do
          num_articles = described_class.call
        end.to change { NotificationSubscription.where(notifiable_type: "Article", config: "all_comments").count }
          .from(0).to(4)
          .and change(nonpermanent_user.articles, :count).by(1)
          .and change(Slack::WorkflowWebhookWorker.jobs, :count).by(3) # 3 users

        expect(num_articles).to eq(4)
        expect(nonpermanent_user.articles.last).to be_created_via_feed
        expect(ArticlePolicy).to have_received(:scope_users_authorized_to_action)
          .with(users_scope: User, action: :create)
        expect(nonpermanent_user.reload.feed_fetched_at.to_i).to eq(Time.current.to_i)
      end
    end

    it "does not recreate articles if they already exist" do
      stub_rss_feed(link, items: [{ title: "Unique Post", url: "https://medium.com/@sample_author/unique",
                                    content: "<p>Body</p>" }])
      source = create_feed_source(link)
      scope = User.where(id: source.user_id)

      expect { described_class.call(users_scope: scope) }.to change(Article, :count).by(1)
      expect { described_class.call(users_scope: scope) }.not_to change(Article, :count)
    end

    context "when handling errors" do
      let(:single_user_scope) { User.where(id: create_feed_source(link).user_id) }

      before do
        stub_rss_feed(link, items: [{ title: "Error Post", url: "https://medium.com/@sample_author/err",
                                      content: "<p>Body</p>" }])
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

        expect(Rails.logger).to have_received(:error).at_least(:once).with(/error_message=>"this is an error"/)
      end
    end

    context "with an explicit set of users" do
      it "accepts a subset of users", :aggregate_failures do
        stub_default_feeds
        seed_default_feed_sources
        source = Feeds::Source.find_by(feed_url: link)
        num_articles = described_class.call(
          users_scope: User.where(id: source.user_id),
        )

        expect(num_articles).to eq(2)
        expect(a_request(:get, nonmedium_link)).not_to have_been_made
      end

      it "imports no articles if given users are without feed" do
        expect(described_class.call(users_scope: User.where(id: default_user.id))).to eq(0)
      end
    end
  end

  context "when refetching" do
    before do
      stub_rss_feed(link, items: [{ title: "Refetch Post", url: "https://medium.com/@sample_author/refetch",
                                    content: "<p>Body</p>" }])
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
    it "does not self-reference links for user", :aggregate_failures do
      linked_url = "https://example.com/linked"
      post_url = "https://medium.com/@redirected_author/non-ref"
      stub_rss_feed(
        nonpermanent_link,
        items: [{
          title: "Non-Referential Post",
          url: post_url,
          content: %(<p>Read <a href="#{linked_url}">Linked Post</a></p>)
        }],
      )

      user = default_user
      existing_article = create(:article, user: user, feed_source_url: linked_url)
      create(:feed_source, user: user, feed_url: nonpermanent_link, referential_link: false)

      described_class.call(users_scope: User.where(id: user.id))

      imported_article = user.articles.find_by!(feed_source_url: post_url)
      expect(imported_article.body_markdown).to include("[Linked Post](#{linked_url})")
      expect(imported_article.body_markdown).not_to include(URL.article(existing_article))
    end
  end

  describe "feeds parsing and regressions" do
    # Detailed HTML-to-Markdown edge cases live in spec/services/feeds/assemble_article_markdown_spec.rb.
    it "imports Medium single-paragraph tweet blockquotes and replaces <picture> tags with <img>",
       :aggregate_failures do
      user = default_user
      medium_url = "https://medium.com/feed/@example_writer"
      picture_feed_url = "https://blog.example.org/feed.xml"
      img_url = "https://blog.example.org/media/sample-diagram.png"
      [medium_url, picture_feed_url].each { |url| create(:feed_source, user: user, feed_url: url) }

      stub_rss_feed(medium_url, items: [{
                      title: "Sample Medium Post", url: "https://medium.com/@example_writer/sample-medium-post",
                      content: "<blockquote class='twitter-tweet'><p>— " \
                               "<a href='https://twitter.com/example_user/status/1000000000000000001'>" \
                               "@example_user</a></p></blockquote>"
                    }])
      stub_rss_feed(picture_feed_url, items: [{
                      title: "Sample Picture Post", url: "https://blog.example.org/posts/sample-picture-post",
                      summary: "<p><picture><source type='image/webp' srcset='#{img_url}?format=webp' />" \
                               "<img alt='Sample architecture diagram' src='#{img_url}' /></picture></p>"
                    }])

      expect { described_class.call(users_scope: User.where(id: user.id)) }.to change(user.articles, :count).by(2)
      expect(user.articles.find_by!(feed_source_url: "https://medium.com/@example_writer/sample-medium-post")
        .body_markdown).to include("{% tweet 1000000000000000001 %}")

      picture_body = user.articles.find_by!(feed_source_url: "https://blog.example.org/posts/sample-picture-post")
        .body_markdown
      expect(picture_body).not_to include("<picture>")
      expect(picture_body).to include("![Sample architecture diagram](#{img_url})")
    end
  end

  context "when multiple users fetch from the same feed_url" do
    let(:rss_feed_user1) { default_user }
    let(:rss_feed_user2) { second_user }

    before do
      stub_default_feeds
    end

    it "fetches the articles in both accounts (if feed_mark_canonical = false)", :aggregate_failures do
      create(:feed_source, user: rss_feed_user1, feed_url: link, mark_canonical: false)
      create(:feed_source, user: rss_feed_user2, feed_url: link, mark_canonical: false)
      expect do
        described_class.call(users_scope: User.where(id: [rss_feed_user1.id, rss_feed_user2.id]))
      end
        .to change(rss_feed_user1.articles, :count).by(2)
        .and change(rss_feed_user2.articles, :count).by(2)

      expect(rss_feed_user1.articles.pluck(:canonical_url)).to all(be_blank)
      expect(rss_feed_user2.articles.pluck(:canonical_url)).to all(be_blank)
    end

    it "fetches the articles in both accounts (if feed_mark_canonical = true)", :aggregate_failures do
      create(:feed_source, user: rss_feed_user1, feed_url: link, mark_canonical: true)
      create(:feed_source, user: rss_feed_user2, feed_url: link, mark_canonical: true)
      expect do
        described_class.call(users_scope: User.where(id: [rss_feed_user1.id, rss_feed_user2.id]))
      end
        .to change(rss_feed_user1.articles, :count).by(2)
        .and change(rss_feed_user2.articles, :count).by(2)

      expected_urls = %w[https://medium.com/@sample_author/post-1 https://medium.com/@sample_author/post-2]
      expect(rss_feed_user1.articles.pluck(:canonical_url)).to match_array(expected_urls)
      expect(rss_feed_user2.articles.pluck(:canonical_url)).to match_array(expected_urls)
    end
  end

  describe "memory and performance safeguards" do
    it "rejects oversized XML feeds exceeding MAX_XML_SIZE while streaming and records a fetch failure" do
      user = default_user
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
      user = default_user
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
      user = default_user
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
      user = default_user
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
      user = default_user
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
      user = default_user
      org = organization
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
      org_admin = default_user
      suspended_member = second_user
      suspended_member.update_column(:email, "suspended-author@example.com")
      suspended_member.add_role(:suspended)
      org = organization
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
