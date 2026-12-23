require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ArticleNotice do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:organization, refind: true) { create(:organization) }
  let(:notice) do
    article.article_notices.build(
      body_markdown: "This guide covers **version one**. See the [migration guide](https://example.org/migrate).",
      placement: "body",
    )
  end

  describe "validations and markdown rendering" do
    it "renders safe markdown into processed_html with outbound link hardening", :aggregate_failures do
      expect(notice).to be_valid
      expect(notice.save).to be(true)

      doc = Nokogiri::HTML5.fragment(notice.processed_html)
      expect(doc.at_css("strong")&.text).to eq("version one")
      link = doc.at_css("a")
      expect(link["href"]).to eq("https://example.org/migrate")
      expect(link["target"]).to eq("_blank")
      expect(link["rel"]).to include("noopener", "noreferrer")
    end

    it "keeps relative and anchor links without forcing target=_blank", :aggregate_failures do
      notice.body_markdown = "Read [our guidelines](/code-of-conduct) or jump to [discussion](#comments)."
      expect(notice).to be_valid

      doc = Nokogiri::HTML5.fragment(notice.processed_html)
      links = doc.css("a")
      expect(links.pluck("href")).to eq(["/code-of-conduct", "#comments"])
      expect(links.pluck("target")).to eq([nil, nil])
    end

    it "supports inline code, emphasis, strikethrough, and lists while stripping disallowed tags",
       :aggregate_failures do
      notice.body_markdown = "# Heading\nUse `v2` *now*:\n\n- ~~old~~ **new**"
      expect(notice).to be_valid

      doc = Nokogiri::HTML5.fragment(notice.processed_html)
      expect(doc.at_css("h1")).to be_nil
      expect(doc.at_css("a")).to be_nil
      expect(doc.at_css("code")&.text).to eq("v2")
      expect(doc.at_css("em")&.text).to eq("now")
      expect(doc.at_css("del")&.text).to eq("old")
      expect(doc.at_css("strong")&.text).to eq("new")
      expect(doc.at_css("ul li")).to be_present
    end

    it "normalizes CRLF line endings before enforcing the 300-character limit", :aggregate_failures do
      body_with_crlf = "#{'a' * 149}\r\n#{'b' * 149}"
      notice.body_markdown = body_with_crlf
      expect(notice).to be_valid
      expect(notice.body_markdown.length).to eq(299)

      notice.body_markdown = "x" * 301
      expect(notice).not_to be_valid
      expect(notice.errors[:body_markdown]).to be_present
    end

    it "governs the 300-character limit in validation rather than the database column" do
      column = described_class.columns_hash["body_markdown"]
      expect(column.type).to eq(:text)
      expect(column.limit).to be_nil
    end

    it "rejects markdown images, reference images, HTML images, embeds, iframes, and Liquid tags",
       :aggregate_failures do
      disallowed_inputs = [
        "See ![pic](https://example.com/pic.png)",
        "See ![pic](javascript:alert(1))",
        "See ![pic][1]\n\n[1]: https://example.com/pic.png",
        'See <img src="https://example.com/pic.png" alt="x">',
        '<iframe src="https://example.com/embed"></iframe>',
        '<svg onload="alert(1)"></svg>',
        '<video src="https://example.com/v.mp4"></video>',
        "<script>alert(1)</script>Hello",
        "Watch {% youtube dQw4w9WgXcQ %}",
        "Embed {% embed https://example.com %}",
        "Template {{ article.title }}",
      ]

      disallowed_inputs.each do |input|
        record = article.article_notices.build(body_markdown: input, placement: "body")
        expect(record).not_to be_valid, "Expected #{input.inspect} to be rejected"
        expect(record.errors[:body_markdown]).to be_present
      end
    end

    it "allows discussing image syntax inside inline code spans" do
      notice.body_markdown = "Do not use `![alt](url)` or `<img>` in notices."
      expect(notice).to be_valid
      expect(Nokogiri::HTML5.fragment(notice.processed_html).at_css("img")).to be_nil
    end

    it "rejects unsafe link schemes, protocol-relative URLs, and malformed URLs", :aggregate_failures do
      bad_links = [
        "[click](javascript:alert(1))",
        "[click](data:text/html,<script>alert(1)</script>)",
        "[click](//evil.example/phish)",
        '<a href="vbscript:msgbox(1)">click</a>',
        "[click](https://)",
      ]

      bad_links.each do |input|
        record = article.article_notices.build(body_markdown: input, placement: "body")
        expect(record).not_to be_valid, "Expected #{input.inspect} to be rejected"
        expect(record.errors[:body_markdown]).to be_present
      end
    end

    it "rejects unsupported placements and content that sanitizes to empty text", :aggregate_failures do
      notice.placement = "feed"
      expect(notice).not_to be_valid
      expect(notice.errors[:placement]).to be_present

      empty_html_notice = article.article_notices.build(body_markdown: "<div>   </div>", placement: "body")
      expect(empty_html_notice).not_to be_valid
      expect(empty_html_notice.errors[:body_markdown]).to be_present
    end
  end

  describe "multi-notice support, polymorphic ownership, and ordering" do
    it "allows multiple notices per article across site, organization, and user owners", :aggregate_failures do
      owner_user = author

      user_notice = article.article_notices.create!(
        owner: owner_user,
        body_markdown: "Author update.",
        placement: "body",
      )
      org_notice = article.article_notices.create!(
        owner: organization,
        body_markdown: "Org context.",
        placement: "body",
      )
      site_notice = article.article_notices.create!(
        owner: nil,
        body_markdown: "Site guidance.",
        placement: "body",
      )

      expect(article.reload.article_notices_count).to eq(3)
      expect(article.article_notices.display_order.to_a).to eq([site_notice, org_notice, user_notice])
      expect(site_notice.owner_kind).to eq("site")
      expect(org_notice.owner_kind).to eq("organization")
      expect(user_notice.owner_kind).to eq("user")
      expect(org_notice.attribution_name).to eq(organization.name)
      expect(user_notice.attribution_name).to eq(owner_user.name)
    end

    it "rejects inconsistent or unsupported polymorphic owners", :aggregate_failures do
      half_null = article.article_notices.build(
        body_markdown: "Valid text.", placement: "body", owner_type: "Organization", owner_id: nil,
      )
      expect(half_null).not_to be_valid
      expect(half_null.errors[:owner]).to be_present

      unsupported = article.article_notices.build(
        body_markdown: "Valid text.", placement: "body", owner_type: "Article", owner_id: article.id,
      )
      expect(unsupported).not_to be_valid
      expect(unsupported.errors[:owner_type]).to be_present

      missing = article.article_notices.build(
        body_markdown: "Valid text.", placement: "body", owner_type: "Organization", owner_id: 0,
      )
      expect(missing).not_to be_valid
      expect(missing.errors[:owner]).to be_present
    end
  end

  describe "counter cache, cache invalidation, and lifecycle cleanup" do
    it "maintains article_notices_count and enqueues EdgeCache::PurgeByKeyWorker on create, update, and destroy",
       :aggregate_failures do
      key = article.record_key
      paths = [article.path, "#{article.path}/comments"]
      allow(EdgeCache::PurgeByKeyWorker).to receive(:perform_async)

      notice.save!
      expect(article.reload.article_notices_count).to eq(1)

      notice.update!(placement: "discussion")
      expect(article.reload.article_notices_count).to eq(1)

      notice.destroy!
      expect(article.reload.article_notices_count).to eq(0)

      expect(EdgeCache::PurgeByKeyWorker).to have_received(:perform_async).with(key, paths).exactly(3).times
    end

    it "clears organization-owned notices when an article leaves that organization while keeping site notices",
       :aggregate_failures do
      article.update!(organization: organization)
      org_notice = article.article_notices.create!(owner: organization, body_markdown: "Org note.", placement: "body")
      site_notice = article.article_notices.create!(owner: nil, body_markdown: "Site note.", placement: "body")
      expect(article.reload.article_notices_count).to eq(2)

      article.update!(organization: nil)

      expect(described_class.exists?(org_notice.id)).to be(false)
      expect(described_class.exists?(site_notice.id)).to be(true)
      expect(article.reload.article_notices_count).to eq(1)
    end

    it "clears notices left by any earlier organization on transfer", :aggregate_failures do
      article.update!(organization: organization)
      stale = article.article_notices.create!(owner: create(:organization), body_markdown: "Old.", placement: "body")
      new_organization = create(:organization)
      article.update!(organization: new_organization)

      expect(described_class.exists?(stale.id)).to be(false)
      kept = article.article_notices.create!(owner: new_organization, body_markdown: "New.", placement: "body")
      article.update!(title: "#{article.title} updated")
      expect(described_class.exists?(kept.id)).to be(true)
    end

    it "marks links as user-generated for organization and user notices but not site notices", :aggregate_failures do
      body = "See [the guide](https://example.com/guide)."
      site = article.article_notices.create!(body_markdown: body, placement: "body")
      owned = article.article_notices.create!(owner: organization, body_markdown: body, placement: "body")

      expect(Nokogiri::HTML5.fragment(site.processed_html).at_css("a")["rel"].to_s.split).not_to include("ugc")
      expect(Nokogiri::HTML5.fragment(owned.processed_html).at_css("a")["rel"].split).to include("nofollow", "ugc")
    end

    it "destroys organization-owned notices and decrements counter cache when the organization is destroyed",
       :aggregate_failures do
      article.update!(organization: organization)
      article.article_notices.create!(owner: organization, body_markdown: "Org note.", placement: "body")
      expect(article.reload.article_notices_count).to eq(1)

      organization.destroy!

      expect(article.reload.article_notices_count).to eq(0)
      expect(article.article_notices).to be_empty
    end

    it "destroys user-owned notices and decrements counter cache during Users::DeleteActivity", :aggregate_failures do
      owner_user = create(:user, profile_image: nil)
      article.article_notices.create!(owner: owner_user, body_markdown: "User note.", placement: "body")
      expect(article.reload.article_notices_count).to eq(1)

      Users::DeleteActivity.call(owner_user)

      expect(article.reload.article_notices_count).to eq(0)
      expect(owner_user.article_notices).to be_empty
    end

    it "transfers user-owned notices and enqueues cache purge during Moderator::MergeUser", :aggregate_failures do
      author.add_role(:super_admin)
      keep_user = create(:user, profile_image: nil)
      delete_user = create(:user, profile_image: nil)
      user_notice = article.article_notices.create!(owner: delete_user, body_markdown: "User note.", placement: "body")
      allow(EdgeCache::PurgeByKeyWorker).to receive(:perform_in)

      Moderator::MergeUser.call(admin: author, keep_user: keep_user, delete_user_id: delete_user.id)

      expect(user_notice.reload.owner).to eq(keep_user)
      expect(article.reload.article_notices_count).to eq(1)
      expect(EdgeCache::PurgeByKeyWorker).to have_received(:perform_in).with(
        BustCacheBaseWorker::AFTER_COMMIT_DELAY,
        [article.record_key],
        [article.path, "#{article.path}/comments"],
      )
    end
  end
end
