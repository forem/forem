module AgentPages
  # Vendor-agnostic representation of an ad/billboard unit to insert into an Agent Page.
  AdUnit = Data.define(
    :source,
    :markdown,
    :html,
    :placement,
    :billboard_id,
    :decision_id,
    :impression_id,
    :headers,
  ) do
    def self.build(
      source:,
      markdown: nil,
      html: nil,
      placement: nil,
      billboard_id: nil,
      decision_id: nil,
      impression_id: nil,
      headers: {}
    )
      new(
        source: source.to_s,
        markdown: markdown.presence&.to_s,
        html: html.presence&.to_s,
        placement: placement.presence&.to_s,
        billboard_id: billboard_id,
        decision_id: decision_id.presence&.to_s,
        impression_id: impression_id.presence&.to_s,
        headers: headers.to_h,
      )
    end

    def deliverable?
      markdown.present? || html.present?
    end
  end
end
