require "net/http"
require "time"

class OrganizationPreviewActionsController < ApplicationController
  ACTIONS = %w[claim_approved edits_requested opted_out].freeze
  Verifier = Organizations::PreviewTokenVerifier

  def create
    response.headers["Cache-Control"] = "private, no-store"
    return head :not_found unless FeatureFlag.enabled?(:oss_claim_preview_bar)

    slug = request.path_parameters.fetch(:slug)
    return head :not_found unless Verifier.allowed_org?(slug)

    token = params[:preview_token]
    claims = Verifier.verify(token, secret: ENV.fetch("OSS_PREVIEW_TOKEN_SECRET", nil), expected_org_slug: slug)
    action = params[:action_type]
    notes = params.fetch(:notes, "")
    unless ACTIONS.include?(action) && notes.is_a?(String) && notes.length <= 4000 &&
        (action != "edits_requested" || notes.present?)
      return render json: { error: "Invalid action or notes" }, status: :unprocessable_entity
    end

    event_id = SecureRandom.uuid
    body = JSON.generate(
      event_id: event_id, action: action, org_slug: slug, preview_token: token,
      actor: { dev_username: claims.fetch("admin_handle"), github_login: claims.fetch("gh_login") },
      notes: notes.strip, occurred_at: Time.now.utc.iso8601
    )
    result = deliver_to_crm(body)
    unless result.is_a?(Net::HTTPSuccess)
      code = result&.code.to_i
      status = [400, 401, 403, 404, 409, 422, 429].include?(code) ? code : 502
      return render json: { error: "CRM did not confirm this action", event_id: event_id }, status: status
    end

    render json: { ok: true, event_id: event_id, action: action, org_slug: slug }
  rescue Verifier::WrongOrganization
    render json: { error: "Wrong organization" }, status: :forbidden
  rescue Verifier::InvalidToken
    render json: { error: "Invalid or expired preview" }, status: :unauthorized
  end

  private

  def deliver_to_crm(body)
    uri = URI.parse(ENV.fetch("OSS_CRM_WEBHOOK_URL"))
    return unless uri.is_a?(URI::HTTPS) && uri.host.present?

    http_request = Net::HTTP::Post.new(uri)
    http_request["Content-Type"] = "application/json"
    http_request["X-Showcase-Signature"] = Verifier.sign_webhook_body(body, secret: ENV.fetch("OSS_CRM_WEBHOOK_SECRET"))
    http_request.body = body
    Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5, write_timeout: 5) do |http|
      http.request(http_request)
    end
  rescue KeyError, ArgumentError, URI::InvalidURIError, Timeout::Error, IOError, SocketError,
         SystemCallError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse
    nil
  end
end
