module Api
  module V1
    class EmbedPagesController < ApiController
      before_action :prevent_caching
      before_action :authenticate!
      before_action :require_embed_pages_access!
      before_action :validate_payload!, only: %i[create update preview]
      before_action :set_page, only: %i[show update destroy]

      rescue_from ActiveModel::RangeError, with: :error_not_found

      INDEX_COLUMNS = %i[
        id title slug description template body_html user_id created_at updated_at
      ].freeze

      def index
        pages = @user.ordered_embed_pages.select(*INDEX_COLUMNS).to_a
        render json: pages.map { |page| serialize_embed_page(page) }, status: :ok
      end

      def show
        render json: serialize_embed_page(@page), status: :ok
      end

      def create
        @user.rate_limiter.consume!(:embed_page_creation)
        build_embed_page
        return render_validation_errors if @page.errors.any?

        if @page.save
          render json: serialize_embed_page(@page), status: :created
        else
          render_validation_errors
        end
      end

      def update
        @user.rate_limiter.consume!(:embed_page_update)
        saved = @page.with_lock do
          assign_embed_page_updates
          @page.errors.empty? && @page.save
        end

        if saved
          render json: serialize_embed_page(@page), status: :ok
        else
          render_validation_errors
        end
      end

      def destroy
        @page.destroy!
        head :no_content
      end

      def preview
        @user.rate_limiter.consume!(:embed_page_preview)
        return error_unprocessable_entity("body_html is required") if raw_embed_params[:body_html].nil?

        result = Pages::EmbedHtmlWrapper.preview_result(raw_embed_params[:body_html])
        if result[:status] == :ok
          render json: result[:json], status: :ok
        else
          error_unprocessable_entity(result[:json][:error])
        end
      end

      private

      def prevent_caching
        unset_cache_control_headers
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Surrogate-Control"] = "no-store"
      end

      def require_embed_pages_access!
        return error_not_found unless @user.embed_pages_enabled?
        return error_unauthorized unless @user.can_manage_embed_pages?

        true
      end

      def set_page
        raw_id = params[:id].to_s
        raise ActiveRecord::RecordNotFound unless raw_id.match?(/\A[1-9]\d*\z/)

        @page = @user.pages.embed_html.find(raw_id)
      end

      def request_body_params
        @request_body_params ||= ActionController::Parameters.new(request.request_parameters)
      end

      def selected_wrapper_key
        if request_body_params.key?(:embed_page)
          :embed_page
        elsif request_body_params.key?(:page)
          :page
        end
      end

      def raw_embed_params
        wrapper_key = selected_wrapper_key
        wrapper_key ? request_body_params[wrapper_key] : request_body_params
      end

      def validate_payload!
        error = payload_type_error
        error_unprocessable_entity(error) if error
      end

      def payload_type_error
        wrapper_key = selected_wrapper_key
        if wrapper_key && !request_body_params[wrapper_key].is_a?(ActionController::Parameters)
          return "#{wrapper_key} must be an object"
        end

        source = raw_embed_params
        invalid_string_field = %i[title description body_html template].detect do |field|
          source.key?(field) && !source[field].nil? && !source[field].is_a?(String)
        end
        return "#{invalid_string_field} must be a string" if invalid_string_field

        invalid_slug_field = %i[slug slug_suffix].detect do |field|
          source.key?(field) && !source[field].nil? && !source[field].is_a?(String) && !source[field].is_a?(Integer)
        end
        "#{invalid_slug_field} must be a string" if invalid_slug_field
      end

      def permitted_embed_params
        raw_embed_params.permit(:title, :body_html, :description)
      end

      def build_embed_page
        @page = @user.pages.build(permitted_embed_params)
        @page.template = raw_embed_params[:template].presence || Page::EMBED_HTML_TEMPLATE
        @page.position = 0
        @page.description = default_page_description if @page.description.blank?

        suffix = extract_user_slug_suffix
        if suffix.blank?
          @page.errors.add(:slug, I18n.t("models.page.slug_blank"))
          return
        end

        @page.slug = "#{@user.username}/embed/#{suffix}"
      end

      def assign_embed_page_updates
        @page.assign_attributes(permitted_embed_params)
        @page.template = raw_embed_params[:template] if raw_embed_params[:template].present?
        @page.description = default_page_description if @page.description.blank?
        return unless raw_embed_params.key?(:slug_suffix) || raw_embed_params.key?(:slug)

        suffix = extract_user_slug_suffix
        if suffix.blank?
          @page.errors.add(:slug, I18n.t("models.page.slug_blank"))
          return
        end

        @page.slug = "#{@user.username}/embed/#{suffix}"
      end

      def extract_user_slug_suffix
        raw_value = raw_embed_params[:slug_suffix].presence || raw_embed_params[:slug]
        return "" unless raw_value.is_a?(String) || raw_value.is_a?(Integer)

        raw_slug = raw_value.to_s.strip.sub(%r{\A/+}, "")
        user_prefix = "#{@user.username}/embed/"
        if raw_slug.include?("/")
          return "" unless raw_slug.downcase.start_with?(user_prefix.downcase)

          raw_slug = raw_slug[user_prefix.length..]
          return "" if raw_slug.include?("/")
        end

        normalize_slug_suffix(raw_slug)
      end

      def normalize_slug_suffix(raw_value)
        raw_value
          .to_s
          .strip
          .downcase
          .gsub(/[^a-z0-9\-]/, "-")
          .squeeze("-")
          .gsub(/\A-+|-+\z/, "")
      end

      def default_page_description
        @user.profile&.summary.presence || @user.name
      end

      def render_validation_errors
        messages = @page.errors.full_messages
        response.headers["X-Error-Text"] = messages.join(", ")
        render json: {
          error: messages.join(", "),
          errors: messages,
          status: 422
        }, status: :unprocessable_entity
      end

      def serialize_embed_page(page)
        suffix = page.slug.to_s.split("/").last
        embed_url = URL.url("/#{page.slug}")
        {
          id: page.id,
          title: page.title,
          slug: page.slug,
          slug_suffix: suffix,
          description: page.description,
          template: page.template,
          body_html: page.body_html,
          user_id: page.user_id,
          embed_url: embed_url,
          liquid_tag: "{% embed #{embed_url} %}",
          created_at: page.created_at&.utc&.iso8601,
          updated_at: page.updated_at&.utc&.iso8601
        }
      end
    end
  end
end
