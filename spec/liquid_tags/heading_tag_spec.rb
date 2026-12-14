require "rails_helper"

RSpec.describe HeadingTag, type: :liquid do
  def render_tag(markup)
    Liquid::Template.parse(markup).render
  end

  it "renders a default level-2 heading" do
    html = render_tag('{% heading "Rich Embeds" %}')

    expect(html).to include('class="ltag-heading ltag-heading--spacing-default ltag-heading--border-default ltag-heading--align-left"')
    expect(html).to include('<h2 class="ltag-heading__title">Rich Embeds</h2>')
    expect(html).not_to include("ltag-heading__eyebrow")
  end

  it "supports allowlisted level, border, spacing, align, and eyebrow options" do
    html = render_tag('{% heading "Why Teams Build on Entire" level=3 eyebrow="Platform" border=none spacing=compact align=center %}')

    expect(html).to include('class="ltag-heading ltag-heading--spacing-compact ltag-heading--border-none ltag-heading--align-center"')
    expect(html).to include('<p class="ltag-heading__eyebrow">Platform</p>')
    expect(html).to include('<h3 class="ltag-heading__title">Why Teams Build on Entire</h3>')
  end

  it "HTML-escapes both heading text and eyebrow" do
    html = render_tag('{% heading "<script>alert(1)</script>" eyebrow="<b>Tag</b>" %}')

    expect(html).to include("&lt;script&gt;alert(1)&lt;/script&gt;")
    expect(html).to include("&lt;b&gt;Tag&lt;/b&gt;")
    expect(html).not_to include("<script>")
  end

  it "raises on missing heading text" do
    expect { render_tag("{% heading level=2 %}") }.to raise_error(StandardError, /Heading text is required/)
  end

  it "raises on unknown option keys" do
    expect { render_tag('{% heading "Hello" color=red %}') }.to raise_error(StandardError, /Unknown heading option 'color'/)
  end

  it "raises on invalid option values" do
    expect { render_tag('{% heading "Hello" level=6 %}') }.to raise_error(StandardError, /Invalid value '6' for heading level/)
  end
end
