module AgentPages
  module AdProviders
    # Native Forem Billboard provider for Agent Pages (`agent_post` and `agent_page`
    # placement areas). Supports full Forem targeting (tags, articles, pages,
    # geolocation, campaigns, caps, pacing, delivery rates) and server-side
    # impression recording on live non-preview agent and public Markdown GET requests.
    class BillboardProvider
      THROTTLE_MINUTES = BillboardEventsController::THROTTLE_TIME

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
        return if ApplicationConfig["DISABLE_BILLBOARDS"] == "yes" && !preview_test_billboard_requested?

        billboard = select_billboard
        return unless billboard

        markdown = render_agent_markdown(billboard)
        html = render_agent_html(billboard, markdown)
        return if markdown.blank? && html.blank?

        record_impression(billboard) if @context.count_impressions?

        AdUnit.build(
          source: "billboard",
          markdown: markdown,
          html: html,
          placement: "after_paragraph:#{Config.insert_after_paragraph}",
          billboard_id: billboard.id,
          headers: {
            "X-Forem-Agent-Ad-Source" => "billboard",
            "X-Forem-Agent-Billboard-Id" => billboard.id.to_s
          },
        )
      rescue StandardError => e
        Rails.logger.warn("[AgentPages::AdProviders::BillboardProvider] Failed open: #{e.class}: #{e.message}")
        nil
      end

      private

      def select_billboard
        area = @document.billboard_placement_area

        if preview_test_billboard_requested? && (@test_placement_area.blank? || @test_placement_area == area)
          return find_test_billboard(@test_billboard_id)
        end

        page_scope = Billboard.where(page_id: @document.page_record&.id)

        if @document.article_placement?
          decorated = @document.article.is_a?(ArticleDecorator) ? @document.article : @document.article.decorate
          Billboard.for_display(
            area: area,
            user_signed_in: false,
            article: decorated,
            location: @context.geolocation,
            cookies_allowed: false,
            user_agent: nil,
          )
        elsif @document.tags.any?
          page_scope.for_display(
            area: area,
            user_signed_in: false,
            user_tags: @document.tags,
            page_id: @document.page_record&.id,
            location: @context.geolocation,
            cookies_allowed: false,
            user_agent: nil,
          )
        else
          # Scope untagged agent_page billboards on tagless pages (e.g. home, profile, generic pages)
          # so tag-targeted and page-specific agent_page creatives only appear on matching pages.
          page_scope.where(cached_tag_list: ["", nil]).for_display(
            area: area,
            user_signed_in: false,
            page_id: @document.page_record&.id,
            location: @context.geolocation,
            cookies_allowed: false,
            user_agent: nil,
          )
        end
      end

      def preview_test_billboard_requested?
        @context.preview? && @test_billboard_id.present?
      end

      def find_test_billboard(raw_id)
        return unless raw_id.to_s.match?(/\A[1-9]\d*\z/)

        scope = @admin_viewer ? Billboard : Billboard.approved_and_published
        scope.find_by(id: raw_id.to_i)
      end

      def render_agent_markdown(billboard)
        raw_md = if billboard.forem_markdown?
                   billboard.markdown_with_bb_param(billboard.body_markdown).strip
                 else
                   HtmlConverter.from_html(billboard.processed_html_final)
                 end
        return "" if raw_md.blank?

        ensure_disclosure_prefix(billboard, raw_md)
      end

      def render_agent_html(billboard, _fallback_markdown)
        return unless billboard.raw? && billboard.processed_html_final.present?

        label = ERB::Util.html_escape(billboard.agent_disclosure_label)
        "<p><strong>#{label}:</strong></p>\n#{billboard.processed_html_final}"
      end

      def ensure_disclosure_prefix(billboard, markdown)
        label = billboard.agent_disclosure_label
        keywords = "sponsored|advertisement|promoted|featured|disclosure|#{Regexp.escape(label)}"
        return markdown if markdown.match?(/\A\s*(?:\*{0,2})(?:#{keywords})\b/i)

        "**#{label}:**\n\n#{markdown}"
      end

      def record_impression(billboard)
        context_type = if @document.article_placement?
                         BillboardEvent::CONTEXT_TYPE_ARTICLE
                       else
                         BillboardEvent::CONTEXT_TYPE_HOME
                       end

        BillboardEvent.create_with_async_commit(
          {
            billboard_id: billboard.id,
            category: BillboardEvent::CATEGORY_IMPRESSION,
            context_type: context_type,
            article_id: @document.article&.id,
            geolocation: @context.geolocation,
            user_agent: @context.request.user_agent
          },
        )

        return if ApplicationConfig["DISABLE_BILLBOARD_DATA_UPDATE"] == "yes"

        throttle_minutes = (ApplicationConfig["BILLBOARD_EVENT_THROTTLE_TIME"] || THROTTLE_MINUTES).to_i
        throttle_key = "billboards_data_update-#{billboard.id}"
        ThrottledCall.perform(throttle_key, throttle_for: throttle_minutes.minutes) do
          Billboards::DataUpdateWorker.perform_async(billboard.id)
        end
      rescue StandardError => e
        Rails.logger.warn(
          "[AgentPages::AdProviders::BillboardProvider] Impression tracking failed: #{e.class}: #{e.message}",
        )
      end
    end
  end
end
