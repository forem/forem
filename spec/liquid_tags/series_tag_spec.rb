require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SeriesTag, type: :liquid_tag do
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:series) { create(:collection, user: author, slug: "rails-deep-dive") }
  let_it_be(:parts) do
    ["Part 1: __init__ and *args*", "Part 2", "Part 3"].each_with_index.map do |title, i|
      article = create(:article, user: author, with_collection: series, with_tags: false, with_main_image: false)
      article.update_columns(title: title, published_at: (3 - i).days.ago)
      article
    end
  end

  before { Liquid::Template.register_tag("series", described_class) }

  def render_series(input, source: nil)
    Nokogiri::HTML.fragment(Liquid::Template.parse("{% series #{input} %}", { source: source, user: nil }).render)
  end

  def part_links(doc)
    doc.css(".series-switcher__list a").map { |link| [link["href"], link.at_css(".series-switcher__title").text] }
  end

  it "lists only published parts in reading order under a link to the series", :aggregate_failures do
    create(:article, user: author, with_collection: series, published: false, title: "Secret draft")
    create(:article, user: author, with_collection: series, published: true, published_at: 2.days.from_now,
                     title: "Scheduled part")
    doc = render_series(series.id)

    expect(doc.at_css(".ltag-series nav.series-switcher")["aria-label"]).to eq("Series: rails-deep-dive")
    expect(doc.at_css(".crayons-card__header a")["href"]).to eq(series.path)
    expect(doc.at_css(".crayons-card__header a").text).to eq("rails-deep-dive (3 Part Series)")
    expect(part_links(doc)).to eq(parts.map { |part| [part.path, part.title] })
    expect(doc.css(".series-switcher__num").map(&:text)).to eq(%w[1 2 3])
    expect(doc.css("[aria-current], .series-switcher__link--active")).to be_empty
    expect(doc.text).not_to include("Secret draft", "Scheduled part")
  end

  it "accepts a series URL, a relative path, or a bare ID", :aggregate_failures do
    [series.id, "#{series.id}/", series.path, "#{series.path}/", series.path.delete_prefix("/"),
     URL.url(series.path), "#{URL.url(series.path)}?sort=newest"].each do |input|
      expect(part_links(render_series(input)).size).to eq(3), "expected #{input.inspect} to embed the series"
    end
  end

  it "rejects unknown, malformed, off-site, and unpublished series with a helpful error", :aggregate_failures do
    draft_only = create(:collection, user: author)
    create(:article, user: author, with_collection: draft_only, published: false)

    ["", "rails-deep-dive", "/#{author.username}/series/abc", "https://example.com/#{author.username}/series",
     "https://other.example#{series.path}", "/u?next=/series/#{series.id}", "/u#/series/#{series.id}",
     "#{URL.url}x/series/#{series.id}", Collection.maximum(:id) + 1, draft_only.id].each do |input|
      expect { render_series(input) }.to raise_error(StandardError, I18n.t("liquid_tags.series_tag.not_found"))
    end
  end

  it "caps long series and links to the full series page", :aggregate_failures do
    stub_const("SeriesTag::MAX_PARTS", 2)
    doc = render_series(series.path)

    expected = parts.first(2).map { |part| [part.path, part.title] } + [[series.path, "View all 3 parts"]]
    expect(part_links(doc)).to eq(expected)
    expect(doc.at_css(".crayons-card__header a").text).to eq("rails-deep-dive (3 Part Series)")
  end

  it "marks the current post, with its unsaved title, when embedded in one of the series' parts", :aggregate_failures do
    doc = render_series(series.id, source: Article.find(parts.second.id).tap { |part| part.title = "Part 2, renamed" })

    expect(doc.css(".series-switcher__link--active").pluck("href")).to eq([parts.second.path])
    expect(doc.css("[aria-current='page'] .series-switcher__title").map(&:text)).to eq(["Part 2, renamed"])
  end

  it "keeps the current post and its part number visible when it falls past the cap", :aggregate_failures do
    stub_const("SeriesTag::MAX_PARTS", 1)
    doc = render_series(series.id, source: parts.third)

    expect(part_links(doc).map(&:first)).to eq([parts.first.path, parts.third.path, series.path])
    expect(doc.css(".series-switcher__num").map(&:text)).to eq(%w[1 3 ...])
    expect(doc.css("[aria-current='page']").pluck("href")).to eq([parts.third.path])
  end

  it "accepts subforem URLs and scopes parts to the host post's subforem, like the series page", :aggregate_failures do
    home, other = create_list(:subforem, 2)
    Article.where(id: parts.map(&:id)).update_all(subforem_id: home.id)
    Article.where(id: parts.second.id).update_all(subforem_id: other.id)

    doc = render_series("https://#{home.domain.upcase}#{series.path}", source: Article.new(subforem_id: home.id))
    expect(part_links(doc).map(&:first)).to eq([parts.first.path, parts.third.path])
    RequestStore.store[:subforem_id] = home.id # a comment sent from another subforem still uses its post's subforem
    doc = render_series(series.id, source: Comment.new(commentable: Article.new(subforem_id: other.id)))
    expect(part_links(doc).map(&:first)).to eq([parts.second.path])
  end

  it "localizes the card copy in French and Portuguese", :aggregate_failures do
    stub_const("SeriesTag::MAX_PARTS", 2)
    { fr: ["Série : rails-deep-dive", "Voir les 3 parties", "rails-deep-dive (3 Part Series)"],
      pt: ["Série: rails-deep-dive", "Ver todas as 3 partes", "rails-deep-dive (Série de 3 Partes)"] }
      .each do |locale, (label, view_all, heading)|
        doc = I18n.with_locale(locale) { render_series(series.id) }
        expect(doc.at_css("nav")["aria-label"]).to eq(label)
        expect(part_links(doc).last).to eq([series.path, view_all])
        expect(doc.at_css(".crayons-card__header a").text).to eq(heading)
      end
  end

  it "renders intact through the post Markdown pipeline without adding outline headings", :aggregate_failures do
    markdown = "Catch up on the whole series:\n\n{% series #{URL.url(series.path)} %}\n\nThanks for reading!"
    html = MarkdownProcessor::Parser.new(markdown, source: parts.last, user: author).finalize
    doc = Nokogiri::HTML.fragment(html)

    expect(doc.css(".ltag-series nav.series-switcher").size).to eq(1)
    expect(part_links(doc)).to eq(parts.map { |part| [part.path, part.title] })
    expect(doc.at_css("[aria-current='page']")["href"]).to eq(parts.last.path)
    expect(doc.css("h1, h2, h3, h4, h5, h6")).to be_empty
    expect(doc.text).to include("Catch up on the whole series:", "Thanks for reading!")
  end
end
