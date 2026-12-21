require "rails_helper"

RSpec.describe Billboards::BuildPreview do
  let(:user) { build_stubbed(:user) }

  it "builds unsaved draft previews, sets creator, and clears missing organizations", :aggregate_failures do
    preview = described_class.call(
      { organization_id: -1, type_of: "community", body_markdown: "**Draft**", minimized_body_markdown: "*Mini*" },
      user: user,
    )
    expect(preview).to be_new_record.and have_attributes(creator: user, organization_id: nil)
    expect(preview.processed_html).to include("<strong>Draft</strong>")
    expect(preview.minimized_processed_html).to include("<em>Mini</em>")
  end

  it "keeps stored body on minimized-only overrides and reprocesses on render_mode or placement_area change",
     :aggregate_failures do
    draft = create(:billboard, approved: false, published: false, organization: nil,
                               placement_area: "sidebar_left", body_markdown: "**Stored**")
    draft.update_column(:processed_html, "<p>Stored HTML</p>")

    minimized = described_class.call({ id: draft.id, minimized_body_markdown: "**New**" }, user: user)
    expect(minimized).to be_readonly.and have_attributes(processed_html: "<p>Stored HTML</p>")
    expect(minimized.minimized_processed_html).to include("<strong>New</strong>")
    expect(draft.reload.minimized_body_markdown).to be_blank

    relocated = described_class.call({ id: draft.id, placement_area: "post_comments" }, user: user)
    expect(relocated.processed_html).to include("<strong>Stored</strong>")
    expect(draft.reload.placement_area).to eq("sidebar_left")

    raw = described_class.call({ id: draft.id, render_mode: "raw" }, user: user)
    expect(raw.processed_html).to eq("**Stored**")
    expect(draft.reload.render_mode).to eq("forem_markdown")
  end

  it "rejects invalid enum attributes and invalid Liquid tags", :aggregate_failures do
    [{ type_of: "bogus" }, { render_mode: "unknown" }].each do |attrs|
      expect { described_class.call(attrs, user: user) }.to raise_error(described_class::InvalidAttributesError)
    end
    ["{% link invalid_link_that_does_not_exist %}", "{% unknown_preview_tag %}", "{% if %}"].each do |markdown|
      expect { described_class.call({ body_markdown: markdown }, user: user) }
        .to raise_error(ContentRenderer::ContentParsingError)
    end
  end
end
