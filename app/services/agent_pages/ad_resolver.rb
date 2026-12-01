module AgentPages
  # Orchestrates vendor-agnostic ad/billboard resolution for Agent Pages based on
  # `Settings::General.agent_pages_ad_mode`. Always skips ad calls for authorized
  # classification fetchers (`context.fetcher?`) and fails open to `nil`.
  class AdResolver
    def self.call(document:, context:, test_billboard_id: nil, test_placement_area: nil, admin_viewer: false)
      new(
        document: document,
        context: context,
        test_billboard_id: test_billboard_id,
        test_placement_area: test_placement_area,
        admin_viewer: admin_viewer,
      ).call
    end

    def initialize(document:, context:, test_billboard_id: nil, test_placement_area: nil, admin_viewer: false)
      @document = document
      @context = context
      @test_billboard_id = test_billboard_id.presence
      @test_placement_area = test_placement_area.presence
      @admin_viewer = admin_viewer
    end

    def call
      return if @context.fetcher?

      # Explicit billboard preview (`?agent_view=1&bb_test_id=123`) always resolves
      # via Forem's native BillboardProvider regardless of the live ad_mode.
      return resolve_billboard if @test_billboard_id.present? && @context.preview?

      resolve_by_ad_mode
    end

    private

    def resolve_by_ad_mode
      case Config.ad_mode
      when "none"
        nil
      when "billboards_first"
        resolve_billboards_first
      when "external_first"
        resolve_external_first
      when "external_only"
        resolve_external
      else
        resolve_billboard
      end
    end

    def resolve_billboards_first
      unit = resolve_billboard
      unit&.deliverable? ? unit : resolve_external
    end

    def resolve_external_first
      external_unit = resolve_external
      return external_unit if external_unit&.deliverable?

      fallback = resolve_billboard
      fallback&.deliverable? ? merge_decision_headers(fallback, external_unit) : external_unit
    end

    def resolve_billboard
      AdProviders::BillboardProvider.call(
        document: @document,
        context: @context,
        test_billboard_id: @test_billboard_id,
        test_placement_area: @test_placement_area,
        admin_viewer: @admin_viewer,
      )
    end

    def resolve_external
      AdProviders::HttpDecisionProvider.call(document: @document, context: @context)
    end

    def merge_decision_headers(billboard_unit, external_unit)
      return billboard_unit if external_unit&.decision_id.blank?

      AdUnit.build(
        source: billboard_unit.source,
        markdown: billboard_unit.markdown,
        html: billboard_unit.html,
        placement: billboard_unit.placement,
        billboard_id: billboard_unit.billboard_id,
        decision_id: external_unit.decision_id,
        headers: external_unit.headers.merge(billboard_unit.headers),
      )
    end
  end
end
