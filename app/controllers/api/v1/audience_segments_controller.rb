module Api
  module V1
    class AudienceSegmentsController < ApiController
      DEFAULT_PER_PAGE = 30
      MAX_USER_IDS = 10_000
      BIGINT_RANGE = (-(2**63)...(2**63))
      SEGMENT_ATTRIBUTES = %i[id name type_of review_state created_at updated_at].freeze
      DRAFT_ATTRIBUTES = %i[id name type_of review_state created_at].freeze
      USER_ATTRIBUTES_FOR_SERIALIZATION = %i[
        id username name twitter_username github_username
        profile_image created_at
      ].freeze

      before_action :authenticate_with_api_key!
      before_action :require_access
      before_action :require_full_access, except: %i[index show create add_users remove_users]
      before_action :restrict_user_ids, only: %i[add_users remove_users]

      def index
        page, per_page = pagination_params
        segments = scope.order(id: :desc).page(page).per(per_page)
        return render_draft_metadata(segments) unless segment_access.full_access?

        render json: segments.including_user_counts, only: SEGMENT_ATTRIBUTES, methods: [:user_count]
      end

      def show
        segment = scope.find(params[:id])
        return render_draft_metadata(segment) unless segment_access.full_access?

        methods = segment.draft? ? %i[review_token user_count] : [:user_count]
        render json: segment, only: SEGMENT_ATTRIBUTES, methods: methods
      end

      def create
        return render_forbidden unless segment_access.create?

        segment = AudienceSegment.manual.new
        restricted = !segment_access.full_access?
        if restricted || params.key?(:review_state)
          return error_not_found unless FeatureFlag.enabled?(:audience_segment_drafts)
          if params.key?(:review_state) && params[:review_state] != "draft"
            return error_unprocessable_entity(I18n.t("api.v1.audience_segments_controller.invalid_review_state"))
          end

          segment.review_state = :draft
          segment.name = params.permit(:name)[:name]
          segment.draft_author = @user if restricted
        end
        segment.save!
        if restricted
          log_write(segment)
          return render_draft_metadata(segment, status: :created)
        end

        render json: segment, only: SEGMENT_ATTRIBUTES, status: :created
      end

      def approve
        return error_not_found unless FeatureFlag.enabled?(:audience_segment_drafts)

        segment = scope.find(params[:id])
        AudienceSegment.transaction do
          segment.approve!(review_token: params.require(:review_token))
          log_write(segment)
        end
        render json: segment, only: SEGMENT_ATTRIBUTES
      end

      def destroy
        @segment = scope.find(params[:id])

        @segment.with_edit_lock do
          if Billboard.exists?(audience_segment_id: @segment.id)
            return render json: { error: "Segments cannot be deleted while in use by any billboards" },
                          status: :conflict
          end

          @segment.segmented_users.in_batches.delete_all if @segment.legacy?
          result = @segment.destroy
          if !result && @segment.draft?
            return render json: { error: @segment.errors.full_messages.to_sentence }, status: :conflict
          end

          render json: @segment, only: SEGMENT_ATTRIBUTES, status: (result ? :ok : :conflict)
        end
      end

      def users
        @segment = scope.find(params[:id])

        page, per_page = pagination_params
        roster = @segment.users.preload(:profile)
        roster = @segment.legacy? ? roster.joins(:profile) : roster.order(:id)
        @users = roster.select(USER_ATTRIBUTES_FOR_SERIALIZATION).page(page).per(per_page)
      end

      def add_users
        update_membership(SegmentedUsers::BulkUpsert, registered_only: !segment_access.full_access?)
      end

      def remove_users
        update_membership(SegmentedUsers::BulkDelete)
      end

      private

      def require_access
        authorize AudienceSegment, :access?
      end

      def segment_access
        policy(AudienceSegment)
      end

      def require_full_access
        render_forbidden unless segment_access.full_access?
      end

      def render_forbidden
        response.headers["Cache-Control"] = "no-store"
        response.headers["Surrogate-Control"] = "no-store"
        render json: { error: "forbidden", status: 403 }, status: :forbidden
      end

      def update_membership(service, **options)
        segment = scope.find(params[:id])
        return render json: service.call(segment, user_ids: @user_ids, **options) if segment_access.full_access?

        segment.with_lock do
          raise ActiveRecord::RecordNotFound unless segment_access.edit_draft?(segment)

          service.call(segment, user_ids: @user_ids, **options)
          log_write(segment)
        end
        head :no_content
      end

      def log_write(segment)
        payload = { "action" => "api_audience_segment_#{action_name}", "audience_segment_id" => segment.id }
        Audit::Logger.log(:admin_api, @user, payload)
      end

      def render_draft_metadata(segments, status: :ok)
        render json: segments, only: DRAFT_ATTRIBUTES, methods: [:user_count], status: status
      end

      def restrict_user_ids
        unless segment_access.full_access?
          @user_ids = params[:user_ids]
          if @user_ids.is_a?(Array) && @user_ids.size.between?(1, MAX_USER_IDS) &&
              @user_ids.all? { |id| id.is_a?(Integer) && BIGINT_RANGE.cover?(id) }
            return
          end

          return error_unprocessable_entity(I18n.t("api.v1.audience_segments_controller.invalid_user_ids"))
        end

        @user_ids = params.permit(user_ids: []).require(:user_ids)
        return unless @user_ids.size > MAX_USER_IDS

        render json: { error: "Too many user IDs provided" }, status: :unprocessable_entity
      end

      def pagination_params
        per_page_param = params[:per_page] || DEFAULT_PER_PAGE
        max_per_page = ApplicationConfig["API_PER_PAGE_MAX"] || 1000
        per_page = [per_page_param, max_per_page].map(&:to_i).min

        [params[:page].to_i, per_page]
      end

      def scope
        segment_access.visible_segments.manual
      end
    end
  end
end
