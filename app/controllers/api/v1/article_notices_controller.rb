module Api
  module V1
    class ArticleNoticesController < ApiController
      before_action :set_cache_control_headers, only: %i[index show]
      before_action :authenticate_with_api_key!, only: %i[create update destroy]
      before_action :prevent_caching, only: %i[create update destroy]
      before_action :require_site_admin!, only: %i[create update destroy]
      before_action :validate_notice_payload!, only: %i[create update]
      after_action :verify_authorized, only: %i[create update destroy]

      rescue_from ActiveModel::RangeError, with: :error_not_found

      def index
        @article = find_public_article!
        filter = params[:filter].presence
        if filter && ArticleNotice::ALLOWED_PLACEMENTS.exclude?(filter)
          return error_unprocessable_entity(
            "Invalid filter. Allowed values: #{ArticleNotice::ALLOWED_PLACEMENTS.join(', ')}",
          )
        end

        set_surrogate_key_header(@article.record_key)
        notices = if @article.article_notices_count.positive?
                    scope = @article.article_notices.display_order.includes(:owner)
                    scope = scope.for_placement(filter) if filter
                    scope.to_a
                  else
                    []
                  end

        site_name = Settings::Community.community_name
        render json: notices.map { |notice| serialize_notice(notice, site_name: site_name) }, status: :ok
      end

      def show
        @article = find_public_article!
        raise ActiveRecord::RecordNotFound unless @article.article_notices_count.positive?

        @notice = @article.article_notices.includes(:owner).find(params[:id])
        set_surrogate_key_header(@article.record_key)
        render json: serialize_notice(@notice), status: :ok
      end

      def create
        result = with_locked_article do
          unless article_eligible?(@article)
            skip_authorization
            next [:ineligible, nil]
          end

          @notice = @article.article_notices.build(owner: nil)
          authorize @notice, :create?
          @notice.assign_attributes(permitted_notice_params)
          @notice.owner = nil

          if @notice.save
            log_audit("api_create_site_notice", @notice.id)
            [:created, @notice]
          else
            [:invalid, @notice]
          end
        end

        render_write_result(
          result,
          ineligible_message: "Site notices can only be added to published, non-scheduled articles",
        )
      end

      def update
        result = with_locked_article do
          @notice = @article.article_notices.find(params[:id])
          authorize @notice, :update? unless @notice.site_owned?

          unless article_eligible?(@article)
            skip_authorization
            next [:ineligible, nil]
          end

          authorize @notice, :update?
          if @notice.update(permitted_notice_params)
            log_audit("api_update_site_notice", @notice.id) if @notice.saved_changes?
            [:ok, @notice]
          else
            [:invalid, @notice]
          end
        end

        render_write_result(
          result,
          ineligible_message: "Site notices can only be updated on published, non-scheduled articles",
        )
      end

      def destroy
        with_locked_article do
          @notice = @article.article_notices.find(params[:id])
          authorize @notice, :destroy?
          notice_id = @notice.id
          @notice.destroy!
          log_audit("api_remove_site_notice", notice_id)
        end

        head :no_content
      end

      private

      def find_public_article!
        article = Article.published.from_subforem
          .select(:id, :published, :published_at, :article_notices_count)
          .find_by(id: params[:article_id])
        raise ActiveRecord::RecordNotFound unless article&.published_at? && !article.scheduled?

        article
      end

      def with_locked_article
        Article.transaction do
          @article = Article.lock.find(params[:article_id])
          yield
        end
      end

      def article_eligible?(article)
        article.published? && article.published_at? && !article.scheduled?
      end

      def require_site_admin!
        return if @user&.any_admin? && !@user.spam_or_suspended?

        error_unauthorized
      end

      def prevent_caching
        response.headers["Cache-Control"] = "no-store"
        response.headers["Surrogate-Control"] = "no-store"
      end

      def notice_source_params
        if params.key?(:article_notice)
          params[:article_notice]
        else
          params
        end
      end

      def validate_notice_payload!
        if params.key?(:article_notice) && !params[:article_notice].is_a?(ActionController::Parameters)
          return error_unprocessable_entity("article_notice must be an object")
        end

        source = notice_source_params
        if unsupported_owner_requested?(source) || unsupported_owner_requested?(params)
          return error_unprocessable_entity("Only site-owned notices can be managed via this endpoint")
        end

        %i[body_markdown placement].each do |field|
          next unless source.key?(field)

          value = source[field]
          unless value.nil? || value.is_a?(String)
            return error_unprocessable_entity("#{field} must be a string")
          end
        end

        return unless action_name == "update" && !source.key?(:body_markdown) && !source.key?(:placement)

        error_unprocessable_entity("At least one of body_markdown or placement must be provided")
      end

      def unsupported_owner_requested?(source)
        return true if source.key?(:owner_id) && source[:owner_id].present?
        return false unless source.key?(:owner_type)

        owner_type = source[:owner_type]
        owner_type.present? && owner_type.to_s != "site"
      end

      def permitted_notice_params
        notice_source_params.permit(:body_markdown, :placement)
      end

      def render_write_result(result, ineligible_message:)
        status, notice = result
        case status
        when :created
          render json: serialize_notice(notice), status: :created
        when :ok
          render json: serialize_notice(notice), status: :ok
        when :ineligible
          error_unprocessable_entity(ineligible_message)
        when :invalid
          render json: {
            error: notice.errors.full_messages.to_sentence,
            errors: notice.errors.to_hash(true),
            status: 422
          }, status: :unprocessable_entity
        end
      end

      def serialize_notice(notice, site_name: Settings::Community.community_name)
        {
          type_of: "article_notice",
          id: notice.id,
          article_id: notice.article_id,
          owner_type: notice.owner_kind,
          owner_id: notice.owner_id,
          owner_name: notice.attribution_name(default_site_name: site_name),
          placement: notice.placement,
          body_markdown: notice.body_markdown,
          processed_html: notice.processed_html,
          created_at: notice.created_at.utc.iso8601,
          updated_at: notice.updated_at.utc.iso8601
        }
      end

      def log_audit(action, notice_id)
        Audit::Logger.log(
          :admin_api,
          @user,
          { "action" => action, "article_id" => @article.id, "article_notice_id" => notice_id },
        )
      end
    end
  end
end
