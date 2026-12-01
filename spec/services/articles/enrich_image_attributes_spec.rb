require "rails_helper"

RSpec.describe Articles::EnrichImageAttributes, type: :service do
  let(:article) { create(:article) }

  def assert_unchanged(article)
    previous_html = article.processed_html
    described_class.call(article)
    expect(article.reload.processed_html).to eq(previous_html)
  end

  def assert_has_data_animated_attribute(article, count = 1)
    described_class.call(article)

    parsed_html = Nokogiri::HTML.fragment(article.processed_html)
    expect(parsed_html.css("img[data-animated]").count).to eq(count)
  end

  def assert_has_data_width_height_attributes(article, count = 1)
    described_class.call(article)

    parsed_html = Nokogiri::HTML.fragment(article.processed_html)
    images_with_width_and_height_set = parsed_html.css("img").select do |img|
      img[:width].present? && img[:height].present?
    end
    expect(images_with_width_and_height_set.count).to eq(count)
  end

  context "when the body has no images" do
    it "does not alter the processed HTML" do
      assert_unchanged(article)
    end

    it "skips Nokogiri HTML fragment parsing when the body has no images" do
      target_article = article
      allow(Nokogiri::HTML).to receive(:fragment).and_call_original
      described_class.call(target_article)
      expect(Nokogiri::HTML).not_to have_received(:fragment)
    end
  end

  context "when the body has only an image without a src and no main image" do
    it "still stores the default main image height" do
      allow(Settings::UserExperience).to receive_messages(cover_image_fit: "crop", cover_image_height: 420)
      article.update_columns(processed_html: '<p><img alt="missing"></p>', main_image: nil, main_image_height: 0)

      described_class.call(article)

      expect(article.reload.main_image_height).to eq(420)
    end
  end

  context "when the body has a main image" do
    it "sets a hardcoded image height for YouTube images" do
      article.update!(main_image: "https://i.ytimg.com/vi/some_video_id/maxresdefault.jpg")
      described_class.call(article)
      expect(article.reload.main_image_height).to eq(500)
    end

    it "sets image height when settings are limit" do
      allow(Settings::UserExperience).to receive(:cover_image_fit).and_return("limit")
      allow(SafeFastImage).to receive(:size).and_return([100, 50])
      body_markdown = file_fixture("article_published_cover_image.txt").read
      article.update(body_markdown: body_markdown)
      described_class.call(article)
      expect(article.reload.main_image_height).to be 500
    end

    it "defaults to image height when settings are crop" do
      allow(Settings::UserExperience).to receive_messages(cover_image_fit: "crop", cover_image_height: 680)
      allow(SafeFastImage).to receive(:size).and_return([100, 50])
      body_markdown = file_fixture("article_published_cover_image.txt").read
      article.update(body_markdown: body_markdown)
      described_class.call(article)
      expect(article.reload.main_image_height).to be 680
    end

    it "falls back to 300 when SafeFastImage times out and cover_image_fit is set to limit" do
      allow(Settings::UserExperience).to receive_messages(cover_image_fit: "limit", cover_image_height: 2_000)
      allow(SafeFastImage).to receive(:size).and_return(nil)
      body_markdown = file_fixture("article_published_cover_image.txt").read
      article.update(body_markdown: body_markdown)
      described_class.call(article)
      expect(article.reload.main_image_height).to be 300
    end
  end

  context "when the body renders a liquid tag with images" do
    it "does not alter the processed HTML using CommentTag" do
      comment = create(:comment)
      article.update(body_markdown: "{% comment #{comment.id_code} %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using Github::GitHubIssueTag",
       vcr: { cassette_name: "github_client_issue" } do
      article.update(body_markdown: "{% github https://github.com/thepracticaldev/dev.to/issues/7434 %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using Github::GithubReadmeTag",
       vcr: { cassette_name: "github_client_repository" } do
      article.update(body_markdown: "{% github https://github.com/rust-lang/rust %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using MediumTag", vcr: { cassette_name: "medium" } do
      url = "https://medium.com/@edisonywh/my-ruby-journey-hooking-things-up-91d757e1c59c"
      article.update(body_markdown: "{% medium #{url} %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using LinkTag" do
      article.update(body_markdown: "{% link #{article.path} %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using OrganizationTag" do
      organization = create(:organization)
      article.update(body_markdown: "{% organization #{organization.slug} %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using PodcastTag" do
      podcast_episode = create(:podcast_episode)
      article.update(body_markdown: "{% podcast #{podcast_episode.path} %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using RedditTag", vcr: { cassette_name: "reddit_liquid_tag" } do
      allow(Addrinfo).to receive(:getaddrinfo).and_call_original
      allow(Addrinfo).to receive(:getaddrinfo)
        .with("www.reddit.com", nil, nil, :STREAM)
        .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])

      url = "https://www.reddit.com/r/IAmA/comments/afvl2w/im_scott_from_scotts_cheap_flights_my_profession"
      article.update(body_markdown: "{% reddit #{url} %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using StackexchangeTag",
       vcr: { cassette_name: "stackexchange_tag_stackoverflow" } do
      article.update(body_markdown: "{% stackoverflow 57496168 %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using TweetTag",
       vcr: { cassette_name: "twitter_client_status_extended" } do
      article.update(body_markdown: "{% twitter 1018911886862057472 %}")

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using UserSubscriptionTag" do
      article = create(:article, :with_user_subscription_tag_role_user, with_user_subscription_tag: true)

      assert_unchanged(article)
    end

    it "does not alter the processed HTML using UserTag" do
      article.update(body_markdown: "{% user #{article.user.username} %}")

      assert_unchanged(article)
    end
  end

  context "when the body contains uploaded images" do
    let(:uploader) { ArticleImageUploader.new }
    let(:static_image) do
      Rack::Test::UploadedFile.new(
        Rails.root.join("spec/support/fixtures/images/image1.jpeg"),
        "image/jpeg",
      )
    end
    let(:animated_image) do
      Rack::Test::UploadedFile.new(
        Rails.root.join("spec/support/fixtures/images/image.gif"),
        "image/gif",
      )
    end

    it "does not set data-animated to true with a static image" do
      uploader.store!(static_image)

      article.update(body_markdown: "![image](#{uploader.url})")

      assert_has_data_animated_attribute(article, 0)
    end

    it "sets data-animated to true with an animated image" do
      uploader.store!(animated_image)

      article.update(body_markdown: "![image](#{uploader.url})")

      assert_has_data_animated_attribute(article)
    end

    it "works with multiple animated images" do
      urls = Array.new(2) do
        uploader.store!(animated_image)
        uploader.url
      end

      article.update(body_markdown: "![image](#{urls.first}) ![image](#{urls.second})")

      assert_has_data_animated_attribute(article, urls.count)
    end

    it "works with static images mixed with animated images" do
      urls = []

      uploader.store!(static_image)
      urls << uploader.url

      uploader.store!(animated_image)
      urls << uploader.url

      article.update(body_markdown: "![image](#{urls.first}) ![image](#{urls.second})")

      assert_has_data_animated_attribute(article, 1)
    end
  end

  context "when uploaded images are stored remotely with fog" do
    let(:image_key) { "uploads/articles/fog_image.gif" }
    let(:image_url) { "https://test-bucket.s3.amazonaws.com/#{image_key}" }
    let(:image_bytes) { Rails.root.join("spec/support/fixtures/images/image.gif").binread }

    around do |example|
      original_storage = ArticleImageUploader.storage
      original_fog_credentials = ArticleImageUploader.fog_credentials
      original_fog_directory = ArticleImageUploader.fog_directory

      Fog.mock!
      Fog::Mock.reset
      credentials = {
        provider: "AWS",
        aws_access_key_id: "test-key",
        aws_secret_access_key: "test-secret",
        region: "us-east-1"
      }
      Fog::Storage.new(credentials).directories.create(key: "test-bucket")
      Fog::Storage.new(credentials).put_object("test-bucket", image_key, image_bytes)

      ArticleImageUploader.storage = :fog
      ArticleImageUploader.fog_credentials = credentials
      ArticleImageUploader.fog_directory = "test-bucket"

      example.run
    ensure
      ArticleImageUploader.storage = original_storage
      ArticleImageUploader.fog_credentials = original_fog_credentials
      ArticleImageUploader.fog_directory = original_fog_directory
      Fog.unmock!
    end

    it "reads the image attributes from the stored file's url" do
      allow(Addrinfo).to receive(:getaddrinfo).and_call_original
      allow(Addrinfo).to receive(:getaddrinfo)
        .with(URI.parse(image_url).hostname, nil, nil, :STREAM)
        .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])
      stub_request(:get, image_url).to_return(status: 200, body: image_bytes)
      article.update_column(:processed_html, "<p><img src=\"/#{image_key}\"></p>")

      assert_has_data_animated_attribute(article)
      assert_has_data_width_height_attributes(article)
    end
  end

  context "when the body contains remote images" do
    let(:static_image_url) { "https://dummyimage.com/600.jpg" }
    let(:animated_image_url) { "https://i.giphy.com/media/kHTMgZ3PeK6wJsqy2s/source.gif" }

    before do
      allow(Addrinfo).to receive(:getaddrinfo).and_call_original
      %w[dummyimage.com i.giphy.com via.placeholder.com].each do |host|
        allow(Addrinfo).to receive(:getaddrinfo)
          .with(host, nil, nil, :STREAM)
          .and_return([instance_double(Addrinfo, ip_address: "203.0.113.10")])
      end
    end

    it "does not set data-animated to true with a static image" do
      article.update(body_markdown: "![image](#{static_image_url})")

      assert_has_data_animated_attribute(article, 0)
    end

    it "sets data-animated to true with an animated image", vcr: { cassette_name: "download_animated_image" } do
      article.update(body_markdown: "![image](#{animated_image_url})")

      assert_has_data_animated_attribute(article)
    end

    it "sets width and height to true with an animated image", vcr: { cassette_name: "download_animated_image" } do
      article.update(body_markdown: "![image](#{animated_image_url})")

      assert_has_data_width_height_attributes(article)
    end

    it "sets data-animated with multiple animated images", vcr: { cassette_name: "download_animated_images_twice" } do
      article.update(body_markdown: "![image](#{animated_image_url}) ![image](#{animated_image_url})")

      assert_has_data_animated_attribute(article, 2)
    end

    it "sets data-animated with static images mixed with animated images",
       vcr: { cassette_name: "download_animated_image" } do
      article.update(body_markdown: "![image](#{static_image_url}) ![image](#{animated_image_url})")

      assert_has_data_animated_attribute(article, 1)
    end

    it "sets width and height with multiple animated images",
       vcr: { cassette_name: "download_animated_images_twice" } do
      article.update(body_markdown: "![image](#{animated_image_url}) ![image](#{animated_image_url})")

      assert_has_data_width_height_attributes(article, 2)
    end

    it "sets width and height with static images mixed with animated images",
       vcr: { cassette_name: "download_mixed_images" } do
      article.update(body_markdown: "![image](https://via.placeholder.com/350x150) ![image](#{animated_image_url})")

      assert_has_data_width_height_attributes(article, 2)
      expect(article.processed_html).to include('width="350"')
      expect(article.processed_html).to include('height="150"')
    end

    it "strips markdown image title suffixes and skips regional S3 bucket URLs when storing images" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("AWS_BUCKET_NAME").and_return("dev-to-uploads")
      allow(ArticleImageUploader).to receive(:resolve_public_ip).and_call_original
      allow(ArticleImageUploader).to receive(:resolve_public_ip).with("example.com").and_return("192.0.2.10")
      allow(ArticleImageUploader).to receive(:resolve_public_ip)
        .with("dev-to-uploads.s3.us-east-2.amazonaws.com").and_return("192.0.2.11")

      stored_file = instance_double(CarrierWave::SanitizedFile, exists?: false)
      uploader = instance_double(
        ArticleImageUploader,
        upload_from_url: "https://dev-to-uploads.s3.amazonaws.com/out.png",
        retrieve_from_store!: nil,
        file: stored_file,
      )
      allow(ArticleImageUploader).to receive(:new).and_return(uploader)
      allow(SafeFastImage).to receive(:new).and_return(instance_double(SafeFastImage, size: [100, 100], type: :png))

      article.update(
        body_markdown: <<~MD,
          ![arch](https://example.com/diagram.png "Architecture Overview")
          ![already](https://dev-to-uploads.s3.us-east-2.amazonaws.com/uploads/articles/existing.png)
          ![private](http://127.0.0.1/secret.png)
          ![metadata](http://169.254.169.254/latest/meta-data/iam)
          ![relative](./local-diagram.png)
        MD
      )

      described_class.call(article)

      expect(MediaStore.pluck(:original_url)).to eq(["https://example.com/diagram.png"])
    end

    it "binds Net::HTTP#ipaddr to the validated public IP and blocks redirects to private hosts" do
      uploader = ArticleImageUploader.new
      allow(ArticleImageUploader).to receive(:resolve_public_ip).and_call_original
      allow(ArticleImageUploader).to receive(:resolve_public_ip).with("cdn.example.com").and_return("192.0.2.10")

      redirect_response = Net::HTTPFound.new("1.1", "302", "Found")
      redirect_response["location"] = "http://169.254.169.254/latest/meta-data/"
      http_double = instance_double(
        Net::HTTP,
        :use_ssl= => nil,
        :open_timeout= => nil,
        :read_timeout= => nil,
        :ipaddr= => nil,
      )
      allow(Net::HTTP).to receive(:new).with("cdn.example.com", 443).and_return(http_double)
      allow(http_double).to receive(:start).and_return(redirect_response)

      expect(uploader.upload_from_url("https://cdn.example.com/image.png")).to be_nil
      expect(http_double).to have_received(:ipaddr=).with("192.0.2.10")
    end

    it "skips malformed img src attributes without raising URI::InvalidURIError" do
      article.update_column(:processed_html, '<p><img src="http://example.com/bad uri with spaces.png"></p>')

      expect { described_class.call(article) }.not_to raise_error
    end

    it "blocks SSRF to private and metadata URLs in processed_html, main_image, and redirects" do
      metadata_url = "http://169.254.169.254/latest/meta-data/"
      redirect_url = "https://dummyimage.com/redirect.png"
      allow(Settings::UserExperience).to receive(:cover_image_fit).and_return("limit")
      stub_request(:get, metadata_url).to_return(status: 200, body: "secret")
      stub_request(:get, redirect_url).to_return(status: 302, headers: { "Location" => metadata_url })

      article.update_columns(
        processed_html: %(<p><img src="#{metadata_url}"><img src="#{redirect_url}"></p>),
        main_image: metadata_url,
      )

      described_class.call(article)

      expect(a_request(:get, metadata_url)).not_to have_been_made
    end

    it "enriches canonical HTML images without Nokogiri parsing and skips liquid tag images" do
      html = [
        '<div class="ltag__user"><img src="https://dummyimage.com/avatar.png"></div>',
        '<p><img src="https://dummyimage.com/600.jpg" alt="static"></p>',
        '<p><img src="https://i.giphy.com/media/kHTMgZ3PeK6wJsqy2s/source.gif" alt="gif"></p>',
      ].join("\n")
      article.update_column(:processed_html, html)

      allow(SafeFastImage).to receive(:new).with("https://dummyimage.com/600.jpg", any_args)
        .and_return(instance_double(SafeFastImage, size: [600, 400], type: :jpeg))
      allow(SafeFastImage).to receive(:new).with("https://i.giphy.com/media/kHTMgZ3PeK6wJsqy2s/source.gif", any_args)
        .and_return(instance_double(SafeFastImage, size: [320, 240], type: :gif))
      allow(Nokogiri::HTML).to receive(:fragment).and_call_original

      described_class.call(article)

      expect(Nokogiri::HTML).not_to have_received(:fragment)
      expect(article.reload.processed_html).to eq(
        [
          '<div class="ltag__user"><img src="https://dummyimage.com/avatar.png"></div>',
          '<p><img src="https://dummyimage.com/600.jpg" alt="static" width="600" height="400"></p>',
          %(<p><img src="#{animated_image_url}" alt="gif" width="320" height="240" data-animated="true"></p>),
        ].join("\n"),
      )
    end

    it "transparently falls back to Nokogiri on non-canonical HTML" do
      article.update_column(:processed_html, '<p><IMG src="https://dummyimage.com/600.jpg">')
      allow(SafeFastImage).to receive(:new).with("https://dummyimage.com/600.jpg", any_args)
        .and_return(instance_double(SafeFastImage, size: [600, 400], type: :jpeg))

      described_class.call(article)

      expect(article.reload.processed_html).to include('width="600"', 'height="400"')
    end

    it "matches the legacy Nokogiri path byte-for-byte on ContentRenderer output", :aggregate_failures do
      markdown = <<~MD
        Intro paragraph with **formatting** & entities.

        ![static](https://dummyimage.com/600.jpg)

        {% user #{article.user.username} %}

        ![animated](#{animated_image_url})
      MD
      rendered_html = ContentRenderer.new(markdown, source: article, user: article.user).process.processed_html
      article_native = create(:article)
      article_legacy = create(:article)
      [article_native, article_legacy].each do |record|
        record.update_columns(processed_html: rendered_html, main_image: nil)
      end

      allow(SafeFastImage).to receive(:new).with("https://dummyimage.com/600.jpg", any_args)
        .and_return(instance_double(SafeFastImage, size: [600, 400], type: :jpeg))
      allow(SafeFastImage).to receive(:new).with(animated_image_url, any_args)
        .and_return(instance_double(SafeFastImage, size: [320, 240], type: :gif))

      described_class.call(article_native)

      allow(ForemNative).to receive(:extract_enrichable_image_srcs).and_return(nil)
      described_class.call(article_legacy)

      expect(article_native.reload.processed_html).to eq(article_legacy.reload.processed_html)
    end

    it "falls back to legacy_apply_enrichments when native HTML rewriting returns nil", :aggregate_failures do
      html = %(<p><img src="https://dummyimage.com/600.jpg" alt="static"></p>)
      article.update_columns(processed_html: html, main_image: nil)
      allow(SafeFastImage).to receive(:new).with("https://dummyimage.com/600.jpg", any_args)
        .and_return(instance_double(SafeFastImage, size: [600, 400], type: :jpeg))
      allow(ForemNative).to receive(:enrich_html_image_attributes).and_return(nil)

      described_class.call(article)

      expect(article.reload.processed_html).to eq(
        %(<p><img src="https://dummyimage.com/600.jpg" alt="static" width="600" height="400"></p>),
      )
    end

    it "preloads existing MediaStore rows in a single batch query for multiple external images", :aggregate_failures do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("AWS_BUCKET_NAME").and_return("dev-to-uploads")
      allow(ArticleImageUploader).to receive(:resolve_public_ip).and_call_original
      allow(ArticleImageUploader).to receive(:resolve_public_ip).with("example.com").and_return("192.0.2.10")

      existing_url = "https://example.com/existing.png"
      new_url = "https://example.com/new.png"
      create(:media_store, original_url: existing_url, output_url: "https://dev-to-uploads.s3.amazonaws.com/old.png",
                           created_at: 2.hours.ago)

      stored_file = instance_double(CarrierWave::SanitizedFile, exists?: false)
      uploader = instance_double(
        ArticleImageUploader,
        upload_from_url: "https://dev-to-uploads.s3.amazonaws.com/new.png",
        retrieve_from_store!: nil,
        file: stored_file,
      )
      allow(ArticleImageUploader).to receive(:new).and_return(uploader)
      allow(SafeFastImage).to receive(:new).and_return(instance_double(SafeFastImage, size: [100, 100], type: :png))

      article.update!(body_markdown: "![a](#{existing_url})\n![b](#{new_url})")

      media_store_selects = []
      callback = lambda do |*, payload|
        media_store_selects << payload[:sql] if payload[:sql].include?('FROM "media_stores"')
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.call(article)
      end

      expect(MediaStore.where(original_url: [existing_url, new_url]).count).to eq(2)
      expect(media_store_selects.any? { |sql| sql.include?("IN (") }).to be(true)
    end
  end
end
