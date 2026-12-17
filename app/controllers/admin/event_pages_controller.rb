module Admin
  class EventPagesController < Admin::ApplicationController
    include OwnedPageManagement
    include EmbedPageEditor

    layout "admin"

    helper_method :event_policy

    before_action :set_event
    before_action :set_page, only: %i[edit update destroy reorder]
    before_action :validate_reorder_direction, only: :reorder

    def index
      @pages = @event.ordered_pages.to_a
      @showcase_page = @pages.detect(&:event_showcase?)
      @embed_pages = @event.ordered_embed_pages.to_a
    end

    def new
      @page = if params[:kind] == "embed"
                @event.pages.build(template: Page::EMBED_HTML_TEMPLATE)
              elsif params[:kind] == "showcase"
                @event.pages.build(
                  template: "full_within_layout",
                  slug: @event.page_slug_for(Page::SHOWCASE_SLUG_SUFFIX),
                  title: I18n.t("views.events.pages.tabs.showcase"),
                )
              else
                @event.pages.build(template: "full_within_layout")
              end
      missing = page_missing_sub_permissions(@page, embed_html: @page.embed_html?)
      return render_missing_sub_permissions(missing) if missing.any?

      render_embed_editor if @page.embed_html?
    end

    def edit
      missing = page_missing_sub_permissions(@page)
      return render_missing_sub_permissions(missing) if missing.any?

      render_embed_editor if @page.embed_html?
    end

    def create
      if creating_embed_page?
        build_embed_page
      else
        build_markdown_page
      end
      saved, missing = save_event_page_with_authorization(embed_html: creating_embed_page?)
      return render_missing_sub_permissions(missing) if missing.any?
      return render_page_errors if @page.errors.any?

      if saved
        return render_saved_embed if @page.embed_html? && request.format.json?

        flash[:success] = I18n.t("views.admin.event_pages.created")
        redirect_to admin_event_pages_path(@event)
      else
        render_page_errors
      end
    end

    def update
      requesting_embed = @page.embed_html? || params.dig(:page, :template) == Page::EMBED_HTML_TEMPLATE
      if @page.embed_html?
        assign_embed_page_updates
      else
        assign_markdown_page_updates
      end
      saved, missing = save_event_page_with_authorization(embed_html: requesting_embed)
      return render_missing_sub_permissions(missing) if missing.any?
      return render_page_errors if @page.errors.any?

      if saved
        Pages::BustCacheWorker.perform_async(@page.slug, nil, nil, @event.id)
        return render_saved_embed if @page.embed_html? && request.format.json?

        flash[:success] = I18n.t("views.admin.event_pages.updated")
        redirect_to admin_event_pages_path(@event)
      else
        render_page_errors
      end
    end

    def destroy
      missing = []
      Page.transaction do
        @event.reload(lock: "FOR SHARE")
        missing = page_missing_sub_permissions(@page)
        @page.destroy! if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      flash[:success] = I18n.t("views.admin.event_pages.deleted")
      redirect_to admin_event_pages_path(@event)
    end

    def reorder
      missing = []
      reordered = false
      Page.transaction do
        @event.reload(lock: "FOR SHARE")
        missing = page_missing_sub_permissions(@page)
        reordered = reorder_page(params[:direction].to_s) if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      if reordered
        Pages::BustCacheWorker.perform_async(@page.slug, nil, nil, @event.id)
        flash[:success] = I18n.t("views.admin.event_pages.reordered")
      end

      redirect_to admin_event_pages_path(@event)
    end

    def preview
      if params.key?(:body_html)
        missing = EventPolicy.new(current_user, @event).missing_sub_permissions(:preview_embed_html)
        if missing.any?
          return render json: { error: SubPermissions.missing_message(Event, missing) }, status: :forbidden
        end
      end

      render_page_preview(source: @event.organization)
    end

    protected

    def authorization_resource
      Event
    end

    private

    def event_policy
      @event_policy ||= EventPolicy.new(current_user, @event)
    end

    def page_missing_sub_permissions(page, embed_html: false)
      EventPolicy.new(current_user, @event).missing_sub_permissions(
        :manage_page,
        page: page,
        embed_html: embed_html,
      )
    end

    def render_missing_sub_permissions(missing)
      message = SubPermissions.missing_message(Event, missing)
      if request.format.json?
        render json: { error: message }, status: :forbidden
      else
        render plain: message, status: :forbidden
      end
    end

    def embed_editor_options
      {
        owner: @event, prefix: "event", owner_name: @event.title,
        slug_prefix: @event.embed_page_slug_for(""),
        index_path: admin_event_pages_path(@event),
        new_path: new_admin_event_page_path(@event, kind: "embed"),
        edit_path: ->(page) { edit_admin_event_page_path(@event, page) },
        update_path: @page.persisted? && admin_event_page_path(@event, @page),
        preview_path: preview_admin_event_pages_path(@event)
      }
    end

    def set_event
      @event = Event.find(params[:event_id])
    end

    def set_page
      @page = @event.pages.find(params[:id])
    end

    def save_event_page_with_authorization(embed_html:)
      missing = []
      saved = false
      needs_slug_lock = @page.new_record? || @page.slug_changed?
      restricted_admin = !current_user.any_admin? &&
        !SubPermissions.unrestricted_grant?(user: current_user, resource: @event)

      if needs_slug_lock || restricted_admin
        Page.transaction do
          @event.reload(lock: "FOR SHARE")
          missing = page_missing_sub_permissions(@page, embed_html: embed_html)
          next if missing.any?
          next if @page.errors.any?

          sync_page_slug_with_committed_event if needs_slug_lock
          saved = @page.save
        end
      else
        saved = @page.errors.empty? && @page.save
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

    def creating_showcase_page?
      params[:kind] == "showcase" || normalized_slug_suffix == Page::SHOWCASE_SLUG_SUFFIX
    end

    def build_embed_page
      @page = @event.pages.build(embed_page_params)
      @page.template = Page::EMBED_HTML_TEMPLATE
      @page.position = 0
      @page.description = default_page_description if @page.description.blank?

      suffix = normalized_slug_suffix
      if suffix.blank?
        @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
        return
      end

      @page.slug = @event.embed_page_slug_for(suffix)
    end

    def build_markdown_page
      @page = @event.pages.build(markdown_page_params)
      @page.template = "full_within_layout"
      @page.description = default_page_description if @page.description.blank?

      if creating_showcase_page?
        @page.slug = @event.page_slug_for(Page::SHOWCASE_SLUG_SUFFIX)
        @page.position = 0
        @page.show_in_navigation = true
        @page.title = I18n.t("views.events.pages.tabs.showcase") if @page.title.blank?
      else
        suffix = normalized_slug_suffix
        if suffix.blank?
          @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
          return
        end

        @page.slug = @event.page_slug_for(suffix)
        @page.position = [(@event.ordered_pages.maximum(:position) || 0) + 1, 1].max
      end
    end

    def assign_embed_page_updates
      @page.assign_attributes(embed_page_params)
      @page.description = default_page_description if @page.description.blank?
      suffix = normalized_slug_suffix
      if suffix.blank?
        @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
        return
      end

      @page.slug = @event.embed_page_slug_for(suffix)
    end

    def assign_markdown_page_updates
      @page.assign_attributes(markdown_page_params)
      @page.description = default_page_description if @page.description.blank?
      if @page.event_showcase?
        @page.slug = @event.page_slug_for(Page::SHOWCASE_SLUG_SUFFIX)
        @page.position = 0
      else
        suffix = normalized_slug_suffix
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
