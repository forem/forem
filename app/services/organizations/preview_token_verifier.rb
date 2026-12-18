require "base64"
require "json"
require "openssl"
require "securerandom"

module Organizations
  module PreviewTokenVerifier
    class InvalidToken < StandardError; end
    class WrongOrganization < InvalidToken; end
    class OrganizationNotAllowed < InvalidToken; end

    DEFAULT_TTL = 14 * 86_400
    IDENTIFIERS = %w[org_slug gh_login admin_handle jti].freeze

    module_function

    def allowed_org?(slug, allowlist: ENV.fetch("OSS_PREVIEW_ALLOWED_ORGS", nil))
      return false unless slug.is_a?(String) && !slug.strip.empty?
      return false unless allowlist.is_a?(String) && !allowlist.strip.empty?

      allowed = allowlist.split(",").map { |s| s.strip.downcase }.reject(&:empty?)
      allowed.include?(slug.strip.downcase)
    end

    def mint(secret:, org_slug:, gh_login:, admin_handle:, iat: Time.now.to_i,
             exp: iat + DEFAULT_TTL, jti: SecureRandom.hex(16), wave_id: nil)
      claims = { "v" => 1, "org_slug" => org_slug, "gh_login" => gh_login,
                 "admin_handle" => admin_handle, "iat" => iat, "exp" => exp, "jti" => jti }
      claims["wave_id"] = wave_id unless wave_id.nil?
      validate!(claims, iat)
      payload = canonical_payload(claims)
      "#{payload}.#{encode(mac(secret, payload))}"
    end

    def verify(token, secret:, expected_org_slug:, now: Time.now.to_i)
      raise InvalidToken unless token.is_a?(String) && token.ascii_only?
      raise InvalidToken unless token.match?(/\A[\w-]+\.[\w-]{43}\z/)

      payload, signature = token.split(".")
      raise InvalidToken unless equal_bytes?(encode(mac(secret, payload)), signature)

      raw = Base64.urlsafe_decode64(payload)
      claims = JSON.parse(raw)
      validate!(claims, now)
      raise InvalidToken unless payload == canonical_payload(claims)
      raise WrongOrganization unless claims["org_slug"] == expected_org_slug

      claims
    rescue JSON::JSONError, ArgumentError
      raise InvalidToken
    end

    def sign_webhook_body(raw_body, secret:)
      "sha256=#{mac(secret, raw_body).unpack1('H*')}"
    end

    def verify_webhook_signature(raw_body, signature:, secret:)
      equal_bytes?(sign_webhook_body(raw_body, secret: secret), signature)
    rescue ArgumentError
      false
    end

    def validate!(claims, now)
      raise InvalidToken unless claims.is_a?(Hash) && claims["v"].eql?(1)

      keys = claims.key?("wave_id") ? IDENTIFIERS + ["wave_id"] : IDENTIFIERS
      keys.each do |key|
        raise InvalidToken unless claims[key].is_a?(String) && !claims[key].strip.empty?
      end
      raise InvalidToken unless claims["jti"].match?(/\A(?:[a-f0-9]+|[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\z/i)

      iat, exp = claims.values_at("iat", "exp")
      raise InvalidToken unless iat.is_a?(Integer) && exp.is_a?(Integer) && iat < exp && now < exp
    end

    def canonical_payload(claims)
      encode(JSON.generate(claims.sort.to_h, ascii_only: true).gsub("\u007f") { '\u007f' })
    end

    def encode(bytes)
      Base64.urlsafe_encode64(bytes, padding: false)
    end

    def mac(secret, bytes)
      raise ArgumentError unless secret.is_a?(String) && !secret.strip.empty?

      OpenSSL::HMAC.digest("SHA256", secret, bytes)
    end

    def equal_bytes?(expected, supplied)
      supplied.is_a?(String) && expected.bytesize == supplied.bytesize &&
        OpenSSL.fixed_length_secure_compare(expected, supplied)
    end

    private_class_method :canonical_payload, :validate!, :encode, :mac, :equal_bytes?
  end
end
