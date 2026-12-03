module Api
  module V1
    class AudienceSegmentsController < ApiController
      DEFAULT_PER_PAGE = 30
      MAX_USER_IDS = 10_000
      SEGMENT_ATTRIBUTES = %i[id name type_of review_state created_at updated_at].freeze
      USER_ATTRIBUTES_FOR_SERIALIZATION = %i[
        id username name twitter_username github_username
        profile_image created_at
      ].freeze

      before_action :authenticate_with_api_key!
      before_action :require_admin
      before_action :restrict_user_ids, only: %i[add_users remove_users]

      def index
        page, per_page = pagination_params
        @segments = scope.including_user_counts.order(id: :desc).page(page).per(per_page)

        render json: @segments, only: SEGMENT_ATTRIBUTES, methods: [:user_count]
      end

      def show
        segment = scope.find(params[:id])
        methods = segment.draft? ? %i[review_token user_count] : [:user_count]
        render json: segment, only: SEGMENT_ATTRIBUTES, methods: methods
      end

      def create
        segment = AudienceSegment.manual.new
        if params.key?(:review_state)
          return error_not_found unless FeatureFlag.enabled?(:audience_segment_drafts)
          unless params[:review_state] == "draft"
            return error_unprocessable_entity(I18n.t("api.v1.audience_segments_controller.invalid_review_state"))
          end

          segment.review_state = :draft
          segment.name = params.permit(:name)[:name]
        end
        segment.save!

        render json: segment, only: SEGMENT_ATTRIBUTES, status: :created
      end

      def approve
        return error_not_found unless FeatureFlag.enabled?(:audience_segment_drafts)

        segment = scope.find(params[:id])
        AudienceSegment.transaction do
          segment.approve!(review_token: params.require(:review_token))
          payload = { "action" => "api_audience_segment_approve", "audience_segment_id" => segment.id }
          Audit::Logger.log(:admin_api, @user, payload)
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
        @segment = scope.find(params[:id])

        render json: SegmentedUsers::BulkUpsert.call(@segment, user_ids: @user_ids)
      end

      def remove_users
        @segment = scope.find(params[:id])

        render json: SegmentedUsers::BulkDelete.call(@segment, user_ids: @user_ids)
      end

      private

      def require_admin
        authorize AudienceSegment, :access?, policy_class: InternalPolicy
      end

      def restrict_user_ids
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
        AudienceSegment.manual
      end
    end
  end
end
