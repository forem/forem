require "rails_helper"

RSpec.describe Feeds::AssembleArticleMarkdown, type: :service do
  let(:user) do
    build_stubbed(:user, profile_image: nil).tap do |u|
      u.setting = build_stubbed(:users_setting, user: u, feed_mark_canonical: true)
    end
  end
  let(:feed_source_url) { "https://feed.source/url" }
  let(:feed) { instance_double(Feedjira::Parser::RSS, url: "https://feed.source/") }
  let(:title) { "A title" }
  let(:content) { "Some content that came in with the item, should be the body" }

  let(:item) do
    instance_double(
      Feedjira::Parser::RSSEntry,
      title: title,
      categories: %w[tag1 tag2 tag3 tag4 tag5],
      published: "2020-12-20",
      content: content,
      url: "https://feed.source",
    )
  end

  let(:feeds_assemble_article_markdown) { described_class.new(item, user, feed, feed_source_url) }

  it "creates markdown head matter" do
    body = feeds_assemble_article_markdown.call

    expect(body).to include("title: A title")
    expect(body).to include("date: 2020-12-20")
  end

  it "includes the content from the feed" do
    body = feeds_assemble_article_markdown.call

    expect(body).to include(content)
  end

  context "when item has a long title" do
    let(:title) { "Words " * 25 }

    it "limits the title to 128 characters by truncation" do
      body = feeds_assemble_article_markdown.call

      title_line = body.lines.detect { |line| line.starts_with?("title:") }
      shortened_title = title_line.split(":").second.strip
      # we expect 21 "Words" plus an ellipsis, total of 128 characters
      expected_title = "Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words Words..." # rubocop:disable Layout/LineLength

      expect(shortened_title.size).to eq(128)
      expect(shortened_title).to eq(expected_title)
    end
  end

  context "when content is HTML" do
    let(:content) { "<p>First paragraph.</p><p>Second paragraph.</p><h2>A heading</h2><p>More text.</p>" }

    it "converts HTML to markdown" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("First paragraph.")
      expect(body).to include("## A heading")
    end
  end

  context "when content is markdown (no HTML block tags)" do
    let(:content) do
      "### A Heading\n\nSome paragraph text here.\n\n* bullet one\n* bullet two\n\nAnother paragraph."
    end

    it "preserves the markdown formatting as-is" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("### A Heading")
      expect(body).to include("* bullet one\n* bullet two")
      expect(body).to include("Another paragraph.")
    end
  end

  context "when content is plain text with no formatting" do
    let(:content) { "Just some plain text content from a feed." }

    it "includes the plain text directly" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("Just some plain text content from a feed.")
    end
  end

  context "when content is markdown with inline HTML (img tags)" do
    let(:content) do
      "### Title\n\nSome text with an image:\n\n<img src=\"https://example.com/img.png\">\n\nMore text."
    end

    it "preserves the markdown and inline HTML" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("### Title")
      expect(body).to include("<img src=\"https://example.com/img.png\">")
    end
  end

  context "when markdown content has relative image URLs" do
    let(:content) do
      "### Post\n\n<img src=\"/content/blog/image.png\">\n\nMore text."
    end

    it "resolves relative img src to absolute URLs" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("<img src=\"https://feed.source/content/blog/image.png\">")
      expect(body).not_to include("src=\"/content")
    end
  end

  context "when markdown content has relative markdown image syntax" do
    let(:content) do
      "### Post\n\n![screenshot](/images/screenshot.png)\n\nMore text."
    end

    it "resolves relative markdown images to absolute URLs" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("![screenshot](https://feed.source/images/screenshot.png)")
    end
  end

  context "when content is markdown with some inline HTML block tags" do
    let(:content) do
      <<~MARKDOWN
        ### A Heading

        Some paragraph text here.

        Another paragraph with more text.

        <p style="text-align: center"><a href="https://example.com">link</a></p>

        ![](/images/photo.png)

        More markdown text after the HTML.
      MARKDOWN
    end

    it "treats as markdown and preserves formatting" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("### A Heading")
      expect(body).to include("Some paragraph text here.")
      expect(body).to include("More markdown text after the HTML.")
    end

    it "resolves relative image URLs" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("![](https://feed.source/images/photo.png)")
    end
  end

  context "when content is nil" do
    let(:item) do
      instance_double(
        Feedjira::Parser::RSSEntry,
        title: title,
        categories: %w[tag1 tag2],
        published: "2020-12-20",
        content: nil,
        summary: nil,
        url: "https://feed.source",
      )
    end

    it "handles nil content gracefully" do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("title: A title")
    end
  end

  context "when parsing Medium posts with gist iframes" do
    let(:feed_source_url) { "https://medium.com/@author/my-post" }
    let(:item_url) { "https://medium.com/@author/my-post" }
    let(:item) do
      instance_double(
        Feedjira::Parser::RSSEntry,
        title: title,
        categories: %w[tag1 tag2 tag3 tag4 tag5],
        published: "2020-12-20",
        content: content,
        url: item_url,
      )
    end
    let(:content) do
      <<~HTML
        <p>Before iframe</p>
        <iframe src="https://medium.com/media/123/href">
          <a href="https://medium.com/media/123/href">https://medium.com/media/123/href</a>
        </iframe>
        <p>After iframe</p>
      HTML
    end

    context "when remote_fetches is false" do
      let(:feeds_assemble_article_markdown) do
        described_class.new(item, user, feed, feed_source_url, remote_fetches: false)
      end

      it "does not make outbound network requests to resolve gist iframes" do
        allow(SafeHttp).to receive(:head)

        body = feeds_assemble_article_markdown.call
        expect(body).not_to include("{% gist")
        expect(SafeHttp).not_to have_received(:head)
      end
    end

    context "when iframe link host does not match medium.com (SSRF attempt)" do
      let(:content) do
        <<~HTML
          <p>Before iframe</p>
          <iframe src="http://169.254.169.254/medium.com/media/123/href">
            <a href="http://169.254.169.254/medium.com/media/123/href">http://169.254.169.254/medium.com/media/123/href</a>
          </iframe>
          <p>After iframe</p>
        HTML
      end

      it "refuses to make HTTP requests to unauthorized hosts" do
        allow(SafeHttp).to receive(:head)

        feeds_assemble_article_markdown.call
        expect(SafeHttp).not_to have_received(:head)
      end
    end

    context "when a medium.com iframe link redirects to an internal address (redirect SSRF)" do
      it "blocks the redirect target without issuing a request to it" do
        internal_url = "http://169.254.169.254/latest/meta-data/"
        allow(Addrinfo).to receive(:getaddrinfo).and_call_original
        allow(Addrinfo).to receive(:getaddrinfo)
          .with("medium.com", nil, nil, :STREAM)
          .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])
        stub_request(:head, "https://medium.com/media/123/href")
          .to_return(status: 302, headers: { "Location" => internal_url })
        stub_request(:head, internal_url).to_return(status: 200)

        body = feeds_assemble_article_markdown.call

        expect(body).not_to include("{% gist")
        expect(a_request(:head, "https://medium.com/media/123/href")).to have_been_made.once
        expect(a_request(:head, internal_url)).not_to have_been_made
      end
    end

    context "when a medium.com iframe link redirects to a GitHub gist" do
      it "converts the iframe into a gist liquid tag" do
        gist_url = "https://gist.github.com/author/abcdef"
        allow(Addrinfo).to receive(:getaddrinfo).and_call_original
        allow(Addrinfo).to receive(:getaddrinfo)
          .with("medium.com", nil, nil, :STREAM)
          .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])
        allow(Addrinfo).to receive(:getaddrinfo)
          .with("gist.github.com", nil, nil, :STREAM)
          .and_return([instance_double(Addrinfo, ip_address: "203.0.113.11")])
        stub_request(:head, "https://medium.com/media/123/href")
          .to_return(status: 302, headers: { "Location" => gist_url })
        stub_request(:head, gist_url).to_return(status: 200)

        body = feeds_assemble_article_markdown.call

        expect(body).to include("{% gist #{gist_url} %}")
        expect(a_request(:head, "https://medium.com/media/123/href")).to have_been_made.once
        expect(a_request(:head, gist_url)).to have_been_made.once
      end
    end

    context "when feed host is not medium.com" do
      let(:feed_source_url) { "https://evil-medium.com/posts/1" }
      let(:item_url) { "https://evil-medium.com/posts/1" }

      it "does not process gist iframes for non-medium domains" do
        allow(SafeHttp).to receive(:head)

        feeds_assemble_article_markdown.call
        expect(SafeHttp).not_to have_received(:head)
      end
    end
  end

  context "when referential_link is enabled and HTML contains multiple links" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }
    let(:feed_source) { build(:feed_source, user: user, referential_link: true, mark_canonical: true) }
    let(:feeds_assemble_article_markdown) do
      described_class.new(item, user, feed, feed_source_url, feed_source: feed_source)
    end
    let!(:existing_article) do
      create(:article, user: user, feed_source_url: "https://external.example.com/post-1")
    end
    let(:content) do
      <<~HTML
        <p>Read <a href="https://external.example.com/post-1">Post 1</a> and <a href="https://external.example.com/post-2">Post 2</a>.</p>
      HTML
    end

    it "replaces matching feed_source_url links with internal article URLs in a single batched query" do
      second_article = create(
        :article,
        user: user,
        published: false,
        feed_source_url: "https://external.example.com/post-1",
      )
      allow(Article).to receive(:find_by)

      body = feeds_assemble_article_markdown.call
      expect(body).to include(URL.article(existing_article))
      expect(body).not_to include(URL.article(second_article))
      expect(body).to include("https://external.example.com/post-2")
      expect(Article).not_to have_received(:find_by)
    end
  end

  context "when parsing Medium posts with {{ liquid }} variables" do
    let(:item) do
      instance_double(
        Feedjira::Parser::RSSEntry,
        title: title,
        categories: %w[tag1 tag2],
        published: "2020-12-20",
        content: "<p>Use {{ variable_name }} and &#123;&#123; encoded_var }} in your template</p>" \
                 "<pre><code>{{ untouched }}</code></pre>",
        url: "https://medium.com/@author/my-post",
      )
    end

    it "wraps {{ ... }} outside pre/code tags in backticks, including numeric character entities" do
      body = feeds_assemble_article_markdown.call
      expect(body).to include("`{{ variable_name }}`")
      expect(body).to include("`{{ encoded_var }}`")
    end
  end

  context "when HTML contains <picture> tags" do
    let(:img_url) { "https://blog.example.com/media/sample-diagram.png" }
    let(:content) do
      "<p>Before</p><picture><source type='image/webp' srcset='#{img_url}?format=webp' />" \
        "<img alt='Sample architecture diagram' src='#{img_url}' /></picture>"
    end

    it "replaces <picture> with its inner <img> and tolerates <picture> without <img>", :aggregate_failures do
      body = feeds_assemble_article_markdown.call
      expect(body).not_to include("<picture>")
      expect(body).to include("![Sample architecture diagram](#{img_url})")

      no_img_item = instance_double(
        Feedjira::Parser::RSSEntry,
        title: title, categories: %w[tag1], published: "2020-12-20", url: "https://feed.source",
        content: "<p>Text</p><picture><source type='image/webp' srcset='https://example.com/only.webp' /></picture>"
      )
      expect(described_class.new(no_img_item, user, feed, feed_source_url).call).to include("Text")
    end
  end

  context "when parsing Medium posts with embedded tweets and YouTube iframes" do
    let(:feed_source_url) { "https://medium.com/@author/sample-post" }
    let(:item) do
      instance_double(
        Feedjira::Parser::RSSEntry,
        title: title, categories: %w[tag1], published: "2020-12-20", url: feed_source_url,
        content: "<blockquote class='twitter-tweet'><p>— " \
                 "<a href='https://twitter.com/example_user/status/1000000000000000001'>@example_user</a>" \
                 "</p></blockquote>" \
                 "<blockquote class='twitter-tweet'><p>Body</p><p>" \
                 "<a href='https://twitter.com/sample_author/status/1000000000000000002'>@sample_author</a>" \
                 "</p></blockquote>" \
                 "<blockquote>Plain quote without paragraph</blockquote>" \
                 "<iframe src='https://medium.com/media/abc?url=https%3A%2F%2Fwww.youtube.com%2Fembed%2FdemoVideo01'>" \
                 "</iframe>"
      )
    end

    it "converts single- and multi-paragraph tweet blockquotes and YouTube iframes into Liquid tags",
       :aggregate_failures do
      body = feeds_assemble_article_markdown.call

      expect(body).to include("{% tweet 1000000000000000001 %}")
      expect(body).to include("{% tweet 1000000000000000002 %}")
      expect(body).to include("> Plain quote without paragraph")
      expect(body).to include("{% youtube demoVideo01 %}")
    end
  end
end
