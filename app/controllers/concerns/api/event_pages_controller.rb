module Api
  module EventPagesController
    extend ActiveSupport::Concern

    included do
      include OwnedPageManagement

      before_action :authenticate!, except: %i[index show]
      before_action :evaluate_authentication, only: %i[index show]
      before_action :set_event
      before_action :set_page, only: %i[show update destroy reorder]
    end

    def index
      include_drafts = admin_event_access?
      unless @event.published? || include_drafts
        return render json: { error: "Event not found" }, status: :not_found
      end

      kind = params[:kind].to_s
      if kind == "embed"
        return error_unauthorized unless include_drafts

        prevent_caching
        pages = @event.ordered_embed_pages.to_a
      elsif kind == "all" && include_drafts
        prevent_caching
        pages = @event.ordered_pages.to_a + @event.ordered_embed_pages.to_a
      else
        prevent_caching if include_drafts
        pages = @event.ordered_pages.to_a
      end

      render json: pages.map { |page| Events::ApiSerializer.serialize_page(page) }
    end

    def show
      include_drafts = admin_event_access?
      unless @event.published? || include_drafts
        return render json: { error: "Event not found" }, status: :not_found
      end
      if @page.embed_html? && !include_drafts
        return render json: { error: "Event page not found" }, status: :not_found
      end

      prevent_caching if include_drafts
      render json: Events::ApiSerializer.serialize_page(@page)
    end

    def create
      authorize Event
      is_embed = api_creating_embed_page?
      is_embed ? build_api_embed_page : build_api_markdown_page

      saved, missing = save_api_event_page(embed_html: is_embed)
      return render_missing_sub_permissions(missing) if missing.any?
      return render json: { error: @page.errors.full_messages }, status: :unprocessable_entity unless saved

      log_page_audit("api_event_page_create", @page.id, template: @page.template)
      render json: Events::ApiSerializer.serialize_page(@page), status: :created
    end

    def update
      authorize Event
      requesting_embed = @page.embed_html? || raw_page_params[:template] == Page::EMBED_HTML_TEMPLATE
      @page.embed_html? ? assign_api_embed_updates : assign_api_markdown_updates

      saved, missing = save_api_event_page(embed_html: requesting_embed)
      return render_missing_sub_permissions(missing) if missing.any?
      return render json: { error: @page.errors.full_messages }, status: :unprocessable_entity unless saved

      Pages::BustCacheWorker.perform_async(@page.slug, nil, nil, @event.id)
      log_page_audit("api_event_page_update", @page.id, template: @page.template)
      render json: Events::ApiSerializer.serialize_page(@page)
    end

    def destroy
      authorize Event
      page_id = @page.id
      missing = []
      Page.transaction do
        @event.reload(lock: "FOR SHARE")
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:manage_page, page: @page)
        @page.destroy! if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      log_page_audit("api_event_page_destroy", page_id)
      head :no_content
    end

    def reorder
      authorize Event
      direction = params[:direction].to_s
      unless %w[up down].include?(direction)
        return render json: { error: ["Direction must be 'up' or 'down'"] }, status: :unprocessable_entity
      end

      missing = []
      reordered = false
      unreorderable = false
      Page.transaction do
        @event.reload(lock: "FOR SHARE")
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:manage_page, page: @page)
        next if missing.any?

        if @page.event_showcase? || @page.embed_html?
          unreorderable = true
          next
        end
        reordered = reorder_page(direction)
      end

      return render_missing_sub_permissions(missing) if missing.any?
      if unreorderable
        return render json: { error: ["Showcase and embed pages cannot be reordered"] }, status: :unprocessable_entity
      end

      if reordered
        Pages::BustCacheWorker.perform_async(@page.slug, nil, nil, @event.id)
        log_page_audit("api_event_page_reorder", @page.id, direction: direction)
      end

      render json: @event.ordered_pages.map { |page| Events::ApiSerializer.serialize_page(page) }
    end

    def preview
      authorize Event
      prevent_caching
      source_params = raw_page_params

      if source_params.key?(:body_html)
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:preview_embed_html)
        return render_missing_sub_permissions(missing) if missing.any?

        result = Pages::EmbedHtmlWrapper.preview_result(source_params[:body_html])
        render json: result[:json], status: result[:status]
        return
      end

      renderer = ContentRenderer.new(source_params[:body_markdown].to_s, source: @event.organization, user: @user)
      result = renderer.process
      render json: { processed_html: result.processed_html }
    rescue ContentRenderer::ContentParsingError => e
      render json: { error: ErrorMessages::Clean.call(e.message) }, status: :unprocessable_entity
    end

    private

    def admin_event_access?
      @user&.administrative_access_to?(resource: Event) || false
    end

    def prevent_caching
      unset_cache_control_headers if respond_to?(:unset_cache_control_headers, true)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Surrogate-Control"] = "no-store"
    end

    def render_missing_sub_permissions(missing)
      prevent_caching
      render json: { error: SubPermissions.missing_message(Event, missing), status: 403 }, status: :forbidden
    end

    def log_page_audit(action, page_id, extra = {})
      Audit::Logger.log(
        :admin_api,
        @user,
        { "action" => action, "event_id" => @event.id, "page_id" => page_id }.merge(extra.stringify_keys),
      )
    end

    def evaluate_authentication
      return unless request.headers["api-key"].present? || delegated_bearer_present?

      authenticate!
    end

    def delegated_bearer_present?
      Rails.application.config.x.delegated_access.enabled &&
        request.authorization&.match?(/\bBearer\b/i)
    end

    def set_event
      @event = Event.find(params[:event_id])
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Event not found" }, status: :not_found
    end

    def set_page
      @page = @event.pages.find(params[:id])
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Event page not found" }, status: :not_found
    end

    def raw_page_params
      params[:page].is_a?(ActionController::Parameters) ? params.require(:page) : params
    end

    def api_creating_embed_page?
      params[:kind] == "embed" || raw_page_params[:template] == Page::EMBED_HTML_TEMPLATE
    end

    def api_creating_showcase_page?
      params[:kind] == "showcase" || api_normalized_slug_suffix == Page::SHOWCASE_SLUG_SUFFIX
    end

    def api_normalized_slug_suffix
      raw_value = raw_page_params[:slug_suffix].presence || extract_suffix_from_slug(raw_page_params[:slug])
      raw_value
        .to_s
        .strip
        .downcase
        .gsub(/[^a-z0-9\-]/, "-")
        .squeeze("-")
        .gsub(/\A-+|-+\z/, "")
    end

    def extract_suffix_from_slug(raw_slug)
      return "" if raw_slug.blank?

      str = raw_slug.to_s.strip.sub(%r{\A/+}, "")
      prefixes = [@event.embed_page_slug_for(""), @event.page_slug_for("")]
      prefixes.each do |prefix|
        next unless str.downcase.start_with?(prefix.downcase)

        remainder = str[prefix.length..]
        return remainder.include?("/") ? "" : remainder
      end
      str.include?("/") ? "" : str
    end

    def api_markdown_page_params
      raw_page_params.permit(:title, :body_markdown, :description, :show_in_navigation, :position)
    end

    def api_embed_page_params
      raw_page_params.permit(:title, :body_html, :description)
    end

    def build_api_embed_page
      @page = @event.pages.build(api_embed_page_params)
      @page.template = Page::EMBED_HTML_TEMPLATE
      @page.position = 0
      @page.description = default_page_description if @page.description.blank?

      suffix = api_normalized_slug_suffix
      if suffix.blank?
        @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
        return
      end

      @page.slug = @event.embed_page_slug_for(suffix)
    end

    def build_api_markdown_page
      @page = @event.pages.build(api_markdown_page_params.except(:position))
      @page.template = "full_within_layout"
      @page.description = default_page_description if @page.description.blank?

      if api_creating_showcase_page?
        @page.slug = @event.page_slug_for(Page::SHOWCASE_SLUG_SUFFIX)
        @page.position = 0
        @page.show_in_navigation = true
        @page.title = I18n.t("views.events.pages.tabs.showcase") if @page.title.blank?
      else
        suffix = api_normalized_slug_suffix
        if suffix.blank?
          @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
          return
        end

        @page.slug = @event.page_slug_for(suffix)
        @page.position = if raw_page_params[:position].present?
                           [raw_page_params[:position].to_i, 1].max
                         else
                           [(@event.ordered_pages.maximum(:position) || 0) + 1, 1].max
                         end
      end
    end

    def assign_api_embed_updates
      @page.assign_attributes(api_embed_page_params)
      @page.template = raw_page_params[:template] if raw_page_params[:template].present?
      @page.description = default_page_description if @page.description.blank?
      return unless raw_page_params.key?(:slug_suffix) || raw_page_params.key?(:slug)

      suffix = api_normalized_slug_suffix
      if suffix.blank?
        @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
        return
      end

      @page.slug = @event.embed_page_slug_for(suffix)
    end

    def assign_api_markdown_updates
      @page.assign_attributes(api_markdown_page_params.except(:position))
      @page.template = raw_page_params[:template] if raw_page_params[:template] == Page::EMBED_HTML_TEMPLATE
      @page.description = default_page_description if @page.description.blank?

      if @page.event_showcase?
        @page.slug = @event.page_slug_for(Page::SHOWCASE_SLUG_SUFFIX)
        @page.position = 0
        return
      end

      if raw_page_params.key?(:slug_suffix) || raw_page_params.key?(:slug)
        suffix = api_normalized_slug_suffix
        if suffix.blank?
          @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
          return
        end

        @page.slug = @event.page_slug_for(suffix)
        if suffix == Page::SHOWCASE_SLUG_SUFFIX
          @page.position = 0
          @page.show_in_navigation = true
        end
      end
      return unless raw_page_params[:position].present? && !@page.event_showcase?

      @page.position = [raw_page_params[:position].to_i, 1].max
    end

    def save_api_event_page(embed_html:)
      missing = []
      saved = false
      needs_slug_sync = @page.new_record? || @page.slug_changed?
      Page.transaction do
        @event.reload(lock: "FOR SHARE")
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(
          :manage_page, page: @page, embed_html: embed_html
        )
        next if missing.any? || @page.errors.any?

        sync_page_slug_with_committed_event if needs_slug_sync
        saved = @page.save
      end
      [saved, missing]
    end

    def sync_page_slug_with_committed_event
      return if @page.slug.blank?

      suffix = @page.slug.split("/").last
      return if suffix.blank?

      @page.slug = if @page.embed_html?
                     @event.embed_page_slug_for(suffix)
                   else
                     @event.page_slug_for(suffix)
                   end
      @page.association(:event).target = @event
    end

    def default_page_description
      @event.description.presence || @event.title
    end

    def showcase_page?(page)
      page.event_showcase?
    end

    def ordered_custom_pages
      scope = @event.ordered_pages
      showcase = @event.main_page
      scope = scope.where.not(id: showcase.id) if showcase
      scope.lock.to_a
    end
  end
end
