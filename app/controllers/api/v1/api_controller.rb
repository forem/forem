module Api
  module V1
    class ApiController < ApplicationController
      # Custom MIME Type - /config/initializers/mime_types.rb
      respond_to :api_v1

      self.api_action = true

      skip_before_action :verify_authenticity_token, unless: :cookie_authenticated_request?

      rescue_from ActionController::ParameterMissing do |exc|
        error_unprocessable_entity(exc.message)
      end

      rescue_from ActiveRecord::RecordInvalid do |exc|
        error_unprocessable_entity(exc.message)
      end

      rescue_from ActiveRecord::RecordNotFound, with: :error_not_found

      rescue_from Pundit::NotAuthorizedError, with: :error_unauthorized
      rescue_from DelegatedAccess::Errors::InvalidToken, with: :error_unauthorized
      # Only a trust-endpoint failure with no usable cached JWKS reaches this handler.
      # Invalid tokens, including an unknown key with a fresh cache, remain unauthorized.
      rescue_from DelegatedAccess::Errors::Unavailable, with: :error_delegated_access_unavailable

      protected

      def error_unprocessable_entity(message)
        render json: { error: message, status: 422 }, status: :unprocessable_entity
      end

      def error_unauthorized
        response.headers["Cache-Control"] = "no-store"
        response.headers["Surrogate-Control"] = "no-store"
        render json: { error: "unauthorized", status: 401 }, status: :unauthorized
      end

      def error_not_found
        render json: { error: "not found", status: 404 }, status: :not_found
      end

      def error_delegated_access_unavailable
        render json: { error: "delegated access unavailable", status: 503 }, status: :service_unavailable
      end

      # @note This method is used in ApplicationController within the
      #       `verify_private_forem` method (read more in annotations there).
      #       It uses `authenticate_with_api_key_or_current_user!` under the
      #       hood to ensure the request is authenticated (on private forems in
      #       this case). We recommend API::V1 controllers rely on the methods
      #       below to check for either API key or API key + current_user.
      #       They're more verbose but they convey the auth method clearly.
      def authenticate!
        authenticate_with_api_key_or_current_user!
      end

      # Bearer tokens are only interpreted when delegated access is enabled.
      # Otherwise the Authorization header is ignored exactly as it was before
      # this feature existed, so clients that send one alongside an api-key or
      # session keep working on instances that never turn this on.
      def authenticate_with_delegated_access
        config = Rails.application.config.x.delegated_access
        return unless config.enabled

        token = delegated_bearer_token
        return unless token

        claims = config.verifier.verify(token)

        identity = Identity.includes(:user).where(
          provider: config.identity_provider,
          uid: claims.subject,
          user_id: claims.owner_id,
        ).sole
        user = identity.user
        if user&.spam_or_suspended? || !user&.registered?
          raise DelegatedAccess::Errors::InvalidToken
        end

        @delegated_access = true
        @user = @authenticated_user = user
      rescue ActiveRecord::RecordNotFound, ActiveRecord::SoleRecordExceeded
        raise DelegatedAccess::Errors::InvalidToken
      end

      def delegated_bearer_token
        authorization = request.authorization
        return unless authorization&.match?(/\bBearer\b/i)

        scheme, token = authorization.split(" ", 2)
        unless scheme.casecmp?("Bearer") && token.present? && token.exclude?(",")
          raise DelegatedAccess::Errors::InvalidToken
        end

        token
      end

      # @note This method is performing both authentication and authorization.  The user suspended
      #       should be something added to the corresponding pundit policy.
      def authenticate_with_api_key!
        @user ||= authenticate_with_api_key
        return error_unauthorized unless @user
        return error_unauthorized if @user.spam_or_suspended?

        true
      end

      # @note This method is performing both authentication and authorization.  The user suspended
      #       should be something added to the corresponding pundit policy.
      def authenticate_with_api_key_or_current_user!
        @user ||= authenticate_with_api_key_or_current_user
        return error_unauthorized unless @user
        return error_unauthorized if @user.spam_or_suspended?

        true
      end

      # Checks if the user is authenticated, sets @user to nil otherwise
      #
      # @return [User, NilClass]
      #
      # @see #pundit_user
      # @see #authenticate_with_api_key_or_current_user
      #
      # @note We could memoize the `@user ||=` but Rubocop wants to rename that to
      #       `authenticate_with_api_key_or_current_user` which would be bad as descendant classes
      #       have chosen to reference the `@user` instance variable.  Intsead [@jeremyf] is
      #       favoring leaving this method as is to reduce impact, and having `#pundit_user` do the
      #       memoization.
      #
      def authenticate_with_api_key_or_current_user
        @user = authenticate_with_api_key || current_user
      end

      def authenticated_user
        return @authenticated_user if defined?(@authenticated_user)

        user = authenticate_with_api_key || current_user
        @authenticated_user = user&.spam_or_suspended? ? nil : user
      end
      helper_method :authenticated_user

      def authorize_super_admin
        error_unauthorized unless @user.super_admin?
      end

      private

      # @note By default pundit_user is an alias of "#current_user".  However, as "#current_user"
      #       only tells part of the story, we need to roll our own.  That means checking if we have
      #       `@user` (which is set in #authenticate_with_api_key) but if that's not
      #       present, call the method.
      #
      # @return [User, NilClass]
      #
      # @note [@jeremyf] is choosing to reference the instance variable (e.g. `@user`) and if that's
      #       nil to call the `authenticate_with_api_key`.  This way I'm not
      #       altering the implementation details of the `authenticate_with_api_key`
      #       function by introducing memoization.
      #
      # @see #authenticate_with_api_key
      def pundit_user
        # What's going on here?
        @pundit_user ||= @user
      end

      def authenticate_with_api_key
        delegated_user = authenticate_with_delegated_access
        return delegated_user if delegated_user

        api_key = request.headers["api-key"]
        return unless valid_api_key?(api_key)

        api_secret = ApiSecret.includes(:user).find_by(secret: api_key)
        return unless api_secret

        # guard against timing attacks
        # see <https://www.slideshare.net/NickMalcolm/timing-attacks-and-ruby-on-rails>
        secure_secret = ActiveSupport::SecurityUtils.secure_compare(api_secret.secret, api_key)
        api_secret.user if secure_secret
      end

      def valid_api_key?(api_key)
        api_key.is_a?(String) && !api_key.empty? && api_key.ascii_only? && api_key.b.exclude?("\x00")
      end

      def cookie_authenticated_request?
        return false if request.get? || request.head?

        session_authenticated_user?
      end

      def session_authenticated_user?
        return request.env["warden"].authenticate(scope: :user).present? if request.env["warden"]

        current_user.present?
      end
    end
  end
end
