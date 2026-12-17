module Authentication
  module Providers
    # Apple authentication provider, uses omniauth-apple as backend
    class Apple < Provider
      OFFICIAL_NAME = "Apple".freeze
      SETTINGS_URL = "https://appleid.apple.com/account/manage".freeze
      TRUSTED_CALLBACK_ORIGIN = "https://appleid.apple.com".freeze
      CALLBACK_PATH = "/users/auth/apple/callback".freeze

      def self.official_name
        OFFICIAL_NAME
      end

      def self.settings_url
        SETTINGS_URL
      end

      def self.sign_in_path(**kwargs)
        ::Authentication::Paths.sign_in_path(
          provider_name,
          **kwargs,
        )
      end

      def user_email
        return if email_unverified?

        super
      end

      def new_user_data
        # Apple sends `first_name` and `last_name` as separate fields
        # If both are omitted (e.g. subsequent logins or Hide My Email), we fall back to user_nickname to prevent Name Can't Be Blank exceptions
        name = I18n.t("services.authentication.providers.apple.name", first: info.first_name, last: info.last_name).strip
        name = name.presence || user_nickname

        {
          email: user_email,
          apple_username: user_nickname,
          username: Users::UsernameGenerator.call(username_candidates, skip_banished: true),
          name: name,
          profile_image: Images::ProfileImageGenerator.call
        }
      end

      def existing_user_data
        # Apple by default will send nil `first_name` and `last_name` after
        # the first login. To cover the case where a user disconnects their
        # Apple authorization, signs in again and then changes their name,
        # we update the username only if the name is not nil
        apple_username = info.first_name&.downcase
        return {} unless apple_username

        { apple_username: apple_username }
      end

      # For Apple we override this method because the `info` payload doesn't
      # include `nickname`. On top of not having a username, Apple allows users
      # to 'choose' the first_name & last_name sent our way so they are
      # definitely not assured to be unique. We still need `user_nickname` to
      # always be the same on each login so we use the email hash as suffix to
      # avoid collisions with other registrations with the same first_name
      def user_nickname
        identifier_hash = Digest::SHA512.hexdigest((user_email.presence || auth_payload.uid).to_s)

        if info.first_name.present? || info.last_name.present?
          # We sometimes get `info.first_name` and `info.last_name`
          name_prefix = [
            info.first_name&.downcase,
            info.last_name&.downcase,
          ].join("_")[0...16]

          [name_prefix, identifier_hash].join("_")[0...25]
        else
          # This covers an edge case where the Apple Id has already given
          # permissions to the forem auth and we don't have anything else
          # to work with other than the email or uid
          ["user", identifier_hash].join("_")[0...15]
        end
      end

      protected

      def username_candidates
        name_stem = [info.first_name, info.last_name].compact_blank.join("_")
        [name_stem, name_stem.delete("_")].reject(&:blank?).uniq
      end

      def cleanup_payload(auth_payload)
        auth_payload
      end

      private

      def email_unverified?
        verified = [
          info[:email_verified],
          raw_info&.dig(:id_info, :email_verified),
          raw_info&.dig(:email_verified),
        ].compact.first

        [false, "false"].include?(verified)
      end
    end
  end
end
