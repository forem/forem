require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "zip"

RSpec.describe Exporter::ArticleImages, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:shared_article, refind: true) do
    create(:article, user: user, with_tags: false, with_main_image: false, main_image: nil)
  end
  let(:created_articles) { [] }
  let(:png_bytes) { "\x89PNG\r\n\x1a\nPNGDATA".b }
  let(:jpg_bytes) { "\xFF\xD8\xFF\xE0JPGDATA".b }

  def resolve_host(host, ip = "203.0.113.10")
    allow(Addrinfo).to receive(:getaddrinfo)
      .with(host, nil, nil, :STREAM)
      .and_return([instance_double(Addrinfo, ip_address: ip)])
  end

  def create_article_with_html(html:, main_image: nil)
    article = if created_articles.empty?
                shared_article.tap { |art| art.update_columns(main_image: main_image, processed_html: html) }
              else
                create(:article, user: user, main_image: main_image, with_tags: false, with_main_image: false)
                  .tap { |art| art.update_column(:processed_html, html) }
              end
    created_articles << article
    article
  end

  def run_exporter(max_bytes: 500.megabytes, slug: nil)
    tempfile = Tempfile.new(["article-images-spec", ".zip"], binmode: true)
    summary = nil
    Zip::OutputStream.open(tempfile.path) do |stream|
      summary = described_class.new(user, max_bytes: max_bytes).write_to_zip(stream, slug: slug)
    end
    entries = {}
    tempfile.rewind
    Zip::InputStream.open(tempfile) do |stream|
      while (entry = stream.get_next_entry)
        entries[entry.name] = stream.read
      end
    end
    [summary, entries]
  ensure
    tempfile&.close!
  end

  before do
    allow(Addrinfo).to receive(:getaddrinfo).and_call_original
    resolve_host("img.example")
    resolve_host("cdn.example", "203.0.113.11")
    resolve_host("origin.example", "203.0.113.12")
  end

  it "downloads body <img> sources and cover images and records them in images/manifest.json", :aggregate_failures do
    article = create_article_with_html(
      main_image: "https://img.example/cover.jpg",
      html: '<p><img src="https://img.example/diagram.png" alt="Diagram"></p>',
    )

    stub_request(:get, "https://img.example/cover.jpg")
      .to_return(status: 200, body: jpg_bytes, headers: { "Content-Type" => "image/jpeg" })
    stub_request(:get, "https://img.example/diagram.png")
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })

    summary, entries = run_exporter

    expect(summary).to include(
      downloaded_count: 2,
      skipped_size_limit_count: 0,
      failed_count: 0,
      limit_reached: false,
      total_bytes: jpg_bytes.bytesize + png_bytes.bytesize,
    )
    expect(entries.keys).to contain_exactly(
      "images/0001-cover.jpg",
      "images/0002-diagram.png",
      "images/manifest.json",
    )
    expect(entries["images/0001-cover.jpg"]).to eq(jpg_bytes)
    expect(entries["images/0002-diagram.png"]).to eq(png_bytes)

    manifest = JSON.parse(entries["images/manifest.json"])
    expect(manifest["downloaded_count"]).to eq(2)
    expect(manifest["images"]).to contain_exactly(
      a_hash_including(
        "url" => "https://img.example/cover.jpg",
        "path" => "images/0001-cover.jpg",
        "status" => "downloaded",
        "bytes" => jpg_bytes.bytesize,
        "content_type" => "image/jpeg",
        "articles" => [{ "slug" => article.slug, "source" => "cover_image" }],
      ),
      a_hash_including(
        "url" => "https://img.example/diagram.png",
        "path" => "images/0002-diagram.png",
        "status" => "downloaded",
        "bytes" => png_bytes.bytesize,
        "content_type" => "image/png",
        "articles" => [{ "slug" => article.slug, "source" => "body" }],
      ),
    )
  end

  it "deduplicates repeated image URLs across cover, body, and multiple posts", :aggregate_failures do
    shared_url = "https://img.example/shared.png"
    first = create_article_with_html(main_image: shared_url, html: "<img src='#{shared_url}'>")
    second = create_article_with_html(html: "<img src='#{shared_url}'>")

    stub_request(:get, shared_url)
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })

    summary, entries = run_exporter

    expect(a_request(:get, shared_url)).to have_been_made.once
    expect(summary[:downloaded_count]).to eq(1)
    manifest = JSON.parse(entries["images/manifest.json"])
    expect(manifest["images"].first["articles"]).to contain_exactly(
      { "slug" => first.slug, "source" => "cover_image" },
      { "slug" => first.slug, "source" => "body" },
      { "slug" => second.slug, "source" => "body" },
    )
  end

  it "filters images by article slug when slug is provided" do
    first = create_article_with_html(html: '<img src="https://img.example/one.png">')
    create_article_with_html(html: '<img src="https://img.example/two.png">')

    stub_request(:get, "https://img.example/one.png")
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })
    stub_request(:get, "https://img.example/two.png")

    summary, entries = run_exporter(slug: first.slug)

    expect(summary[:downloaded_count]).to eq(1)
    expect(entries.keys).to contain_exactly("images/0001-one.png", "images/manifest.json")
    expect(a_request(:get, "https://img.example/two.png")).not_to have_been_made
  end

  it "stops fetching images once max_bytes is reached and records skipped entries", :aggregate_failures do
    create_article_with_html(
      html: <<~HTML,
        <img src="https://img.example/first.png">
        <img src="https://img.example/second.png">
        <img src="https://img.example/third.png">
      HTML
    )

    first_body = "A" * 60
    second_body = "B" * 60
    stub_request(:get, "https://img.example/first.png")
      .to_return(status: 200, body: first_body, headers: { "Content-Type" => "image/png" })
    stub_request(:get, "https://img.example/second.png")
      .to_return(status: 200, body: second_body, headers: { "Content-Type" => "image/png" })
    stub_request(:get, "https://img.example/third.png")

    summary, entries = run_exporter(max_bytes: 100)

    expect(summary).to include(
      downloaded_count: 1,
      skipped_size_limit_count: 2,
      failed_count: 0,
      limit_reached: true,
      total_bytes: 60,
    )
    expect(entries.keys).to contain_exactly("images/0001-first.png", "images/manifest.json")
    expect(a_request(:get, "https://img.example/third.png")).not_to have_been_made

    manifest = JSON.parse(entries["images/manifest.json"])
    statuses = manifest["images"].to_h { |img| [img["url"], img["status"]] }
    expect(statuses).to eq(
      "https://img.example/first.png" => "downloaded",
      "https://img.example/second.png" => "skipped_size_limit",
      "https://img.example/third.png" => "skipped_size_limit",
    )
  end

  it "aborts immediately when Content-Length exceeds remaining budget", :aggregate_failures do
    create_article_with_html(html: '<img src="https://img.example/huge.png">')

    stub_request(:get, "https://img.example/huge.png")
      .to_return(
        status: 200,
        body: "tiny",
        headers: { "Content-Type" => "image/png", "Content-Length" => "50000" },
      )

    summary, entries = run_exporter(max_bytes: 100)

    expect(summary).to include(downloaded_count: 0, skipped_size_limit_count: 1, limit_reached: true)
    expect(entries.keys).to eq(["images/manifest.json"])
  end

  it "rejects non-image content types, HTTP errors, empty responses, and blocked SSRF URLs", :aggregate_failures do
    create_article_with_html(
      html: <<~HTML,
        <img src="https://img.example/page.html">
        <img src="https://img.example/missing.png">
        <img src="https://img.example/empty.png">
        <img src="http://169.254.169.254/latest/meta-data/">
        <img src="data:image/png;base64,iVBORw0KGgo=">
      HTML
    )

    stub_request(:get, "https://img.example/page.html")
      .to_return(status: 200, body: "<html>nope</html>", headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://img.example/missing.png")
      .to_return(status: 404, body: "not found")
    stub_request(:get, "https://img.example/empty.png")
      .to_return(status: 200, body: "", headers: { "Content-Type" => "image/png" })
    stub_request(:get, "http://169.254.169.254/latest/meta-data/")

    summary, entries = run_exporter

    expect(summary).to include(downloaded_count: 0, failed_count: 4, skipped_size_limit_count: 0)
    expect(a_request(:get, "http://169.254.169.254/latest/meta-data/")).not_to have_been_made

    manifest = JSON.parse(entries["images/manifest.json"])
    reasons = manifest["images"].to_h { |img| [img["url"], img["reason"]] }
    expect(reasons).to eq(
      "https://img.example/page.html" => "non_image_content_type",
      "https://img.example/missing.png" => "http_404",
      "https://img.example/empty.png" => "empty_response",
      "http://169.254.169.254/latest/meta-data/" => "blocked_url",
    )
  end

  it "accepts application/octet-stream when the URL has a known image extension" do
    create_article_with_html(html: '<img src="https://img.example/upload.png">')

    stub_request(:get, "https://img.example/upload.png")
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "application/octet-stream" })

    summary, entries = run_exporter

    expect(summary[:downloaded_count]).to eq(1)
    expect(entries["images/0001-upload.png"]).to eq(png_bytes)
  end

  it "handles protocol-relative URLs and unwraps Cloudflare proxy URLs with fallback", :aggregate_failures do
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return("cdn.example")

    proxy_url = "https://cdn.example/cdn-cgi/image/width=800/https%3A%2F%2Forigin.example%2Fphoto.png"
    create_article_with_html(html: "<img src='//img.example/proto.png'><img src='#{proxy_url}'>")

    stub_request(:get, "https://img.example/proto.png")
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })
    stub_request(:get, "https://origin.example/photo.png").to_return(status: 404)
    stub_request(:get, proxy_url)
      .to_return(status: 200, body: jpg_bytes, headers: { "Content-Type" => "image/jpeg" })

    summary, entries = run_exporter

    expect(summary[:downloaded_count]).to eq(2)
    expect(a_request(:get, "https://origin.example/photo.png")).to have_been_made.once
    expect(a_request(:get, proxy_url)).to have_been_made.once
    manifest = JSON.parse(entries["images/manifest.json"])
    expect(manifest["images"].pluck("url")).to contain_exactly("//img.example/proto.png", proxy_url)
  end

  it "reads local /uploads/ files safely and blocks path traversal", :aggregate_failures do
    upload_dir = Rails.public_path.join("uploads", "exporter_spec_tmp")
    FileUtils.mkdir_p(upload_dir)
    file_path = upload_dir.join("local_pic.png")
    File.binwrite(file_path, png_bytes)

    create_article_with_html(
      html: '<img src="/uploads/exporter_spec_tmp/local_pic.png"><img src="/uploads/../../etc/passwd">',
    )

    summary, entries = run_exporter

    expect(summary[:downloaded_count]).to eq(1)
    expect(summary[:failed_count]).to eq(1)
    expect(entries["images/0001-local_pic.png"]).to eq(png_bytes)
  ensure
    FileUtils.rm_rf(upload_dir) if upload_dir
  end

  it "writes an empty manifest when the user has no post images" do
    create_article_with_html(html: "<p>Just text</p>")

    summary, entries = run_exporter

    expect(summary).to include(downloaded_count: 0, skipped_size_limit_count: 0, failed_count: 0, limit_reached: false)
    expect(entries.keys).to eq(["images/manifest.json"])
  end

  it "handles Net::HTTPBadResponse as a per-image failure without aborting remaining images", :aggregate_failures do
    create_article_with_html(
      html: '<img src="https://img.example/malformed.png"><img src="https://img.example/good.png">',
    )

    stub_request(:get, "https://img.example/malformed.png").to_raise(Net::HTTPBadResponse.new("wrong status line"))
    stub_request(:get, "https://img.example/good.png")
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })

    summary, entries = run_exporter

    expect(summary).to include(downloaded_count: 1, failed_count: 1)
    expect(entries["images/0001-good.png"]).to eq(png_bytes)
    manifest = JSON.parse(entries["images/manifest.json"])
    failed_entry = manifest["images"].detect { |img| img["url"] == "https://img.example/malformed.png" }
    expect(failed_entry).to include("status" => "failed", "reason" => "download_failed")
  end

  it "follows ordinary redirects but aborts oversized redirect bodies", :aggregate_failures do
    create_article_with_html(
      html: '<img src="https://img.example/normal-redirect.png"><img src="https://img.example/giant-redirect.png">',
    )

    stub_request(:get, "https://img.example/normal-redirect.png")
      .to_return(status: 302, body: "Moved", headers: { "Location" => "https://cdn.example/final.png" })
    stub_request(:get, "https://cdn.example/final.png")
      .to_return(status: 200, body: png_bytes, headers: { "Content-Type" => "image/png" })

    stub_request(:get, "https://img.example/giant-redirect.png")
      .to_return(
        status: 302,
        body: "X" * (described_class::MAX_REDIRECT_BODY_BYTES + 1),
        headers: { "Location" => "https://cdn.example/never-reached.png" },
      )
    stub_request(:get, "https://cdn.example/never-reached.png")

    summary, entries = run_exporter

    expect(summary).to include(downloaded_count: 1, failed_count: 1)
    expect(entries["images/0001-normal-redirect.png"]).to eq(png_bytes)
    expect(a_request(:get, "https://cdn.example/never-reached.png")).not_to have_been_made

    manifest = JSON.parse(entries["images/manifest.json"])
    failed_entry = manifest["images"].detect { |img| img["url"] == "https://img.example/giant-redirect.png" }
    expect(failed_entry).to include("status" => "failed", "reason" => "redirect_body_too_large")
  end
end
