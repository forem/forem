require "rails_helper"

RSpec.describe "Billboard Shadow DOM base styles", :js do
  def visit_billboards(**billboards)
    body = billboards.map do |id, html|
      Billboards::ShadowDomWrapper.call(html, billboard_id: id, template: "authorship_box")
    end.join
    visit "data:text/html;charset=utf-8,#{ERB::Util.url_encode("<!doctype html><html><body>#{body}</body></html>")}"
  end

  def shadow_style(billboard_id, selector, property)
    evaluate_script(<<~JS)
      (() => {
        const host = document.querySelector('[data-billboard-id="#{billboard_id}"]');
        const target = #{selector == ':host' ? 'host' : "host.shadowRoot.querySelector(#{selector.to_json})"};
        return getComputedStyle(target).getPropertyValue(#{property.to_json});
      })()
    JS
  end

  it "lets author CSS override defaults within each billboard while preserving host isolation", :aggregate_failures do
    markup = '<p>Copy</p><a class="cta" href="/x">Go</a>'
    unlayered_css = "<style>.cta { color: rgb(255, 0, 0); text-decoration: none; } p { margin: 0; }</style>"
    layered_css = "<style>@layer promo { p { margin: 0; } }</style>"
    host_css = <<~HTML
      <style>
        :host { display: inline !important; min-width: 900px !important; max-width: none !important; }
        @layer promo { :host { contain: none !important; } }
        @layer forem-billboard-base { :host { isolation: auto !important; } }
      </style>
    HTML

    visit_billboards(
      control: markup,
      unlayered: unlayered_css + markup,
      layered: layered_css + markup,
      host_overrides: host_css + markup,
    )

    expect(shadow_style(:control, "p", "margin-bottom")).to eq("16px")
    expect(shadow_style(:control, ".cta", "text-decoration-line")).to eq("underline")
    expect(shadow_style(:control, ".cta", "color")).not_to eq("rgb(255, 0, 0)")

    expect(shadow_style(:unlayered, ".cta", "color")).to eq("rgb(255, 0, 0)")
    expect(shadow_style(:unlayered, ".cta", "text-decoration-line")).to eq("none")
    expect(shadow_style(:unlayered, "p", "margin-bottom")).to eq("0px")

    expect(shadow_style(:layered, "p", "margin-bottom")).to eq("0px")

    expect(shadow_style(:host_overrides, ":host", "display")).to eq("block")
    expect(shadow_style(:host_overrides, ":host", "min-width")).to eq("0px")
    expect(shadow_style(:host_overrides, ":host", "max-width")).to eq("100%")
    expect(shadow_style(:host_overrides, ":host", "contain")).to eq("layout style")
    expect(shadow_style(:host_overrides, ":host", "isolation")).to eq("isolate")
  end
end
