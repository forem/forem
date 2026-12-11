module Billboards
  class BuildPreview
    class InvalidAttributesError < StandardError; end

    def self.call(attributes, user:)
      id = attributes[:id]
      billboard = id.present? ? Billboard.readonly.find(id) : Billboard.new
      begin
        billboard.assign_attributes(attributes.except(:id))
      rescue ArgumentError => e
        raise InvalidAttributesError, e.message
      end
      billboard.creator ||= user
      billboard.organization_id = nil if billboard.organization_id? && !billboard.organization

      reprocess = billboard.new_record? || billboard.render_mode_changed? || billboard.placement_area_changed?
      if reprocess || attributes.key?(:body_markdown)
        billboard.processed_html = billboard.render_preview_html(billboard.body_markdown)
      end
      billboard.processed_html = billboard.processed_html.to_s
      if reprocess || attributes.key?(:minimized_body_markdown)
        billboard.minimized_processed_html = billboard.render_preview_html(billboard.minimized_body_markdown)
      end
      billboard
    end
  end
end
