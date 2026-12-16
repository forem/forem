# Reusable 6-tier caller-state authorization matrix for narrow SubPermissions API endpoints.
#
# Required `let` bindings in the including example group:
#   - `matrix_resource_class` [Class]  e.g. SpamReport
#   - `matrix_clause` [String]         e.g. "submit"
#   - `matrix_headers` [Hash]          base headers (Content-Type, Accept) without api-key
#   - `matrix_valid_payload` [Hash]    valid JSON request payload for an ordinary target
#   - `perform_matrix_request` [Proc]  ->(payload:, headers:) { post path, params: payload.to_json, headers: headers }
#
# Optional `let` bindings (read via helper methods so defaults NEVER shadow caller `let`s):
#   - `matrix_success_status` [Symbol] (default: :created)
#   - `matrix_replay_status` [Symbol, nil] (default: :ok; nil skips replay assertion)
#   - `matrix_replay_compare_body` [Boolean] (default: true)
#   - `matrix_denied_status` [Symbol] (default: :unauthorized)
#   - `matrix_denied_body` [Hash] (default: { "error" => "unauthorized", "status" => 401 })
#   - `matrix_audit_slug` [String, nil] (default: nil)
#   - `matrix_rate_limit_setting` [Symbol, nil] (default: nil)
#   - `matrix_second_valid_payload` [Hash, nil] (required if matrix_rate_limit_setting is set)
#   - `matrix_tier6_super_admin_payload` [Hash, nil] (defaults to matrix_valid_payload)
#   - `matrix_missing_target_payload` [Hash, nil] (enables zero-oracle TargetGuard checks)
#   - `matrix_protected_target_payloads` [Hash<Symbol, Hash>] (map of label => payload)
RSpec.shared_examples "a 6-tier sub-permission caller matrix" do
  def resolve_opt(name, default)
    respond_to?(name) ? public_send(name) : default
  end

  def create_matrix_caller(*traits)
    create(:user, :without_profile, *traits, profile_image: nil)
  end

  def headers_for_caller(caller_user)
    return matrix_headers if caller_user.nil?

    secret = create(:api_secret, user: caller_user)
    matrix_headers.merge("api-key" => secret.secret)
  end

  def expect_exact_denial
    expect(response).to have_http_status(resolve_opt(:matrix_denied_status, :unauthorized))
    expect(response.parsed_body).to eq(resolve_opt(:matrix_denied_body, { "error" => "unauthorized", "status" => 401 }))
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  def expect_denied(headers)
    perform_matrix_request.call(payload: matrix_valid_payload, headers: headers)
    expect_exact_denial
  end

  it "tiers 1-5 (unauthorized callers and allowed grant): denies tiers 1-4, then succeeds, audits, and rate-limits",
     :aggregate_failures do
    # Tier 1 (anonymous) & Tier 2 (ordinary user)
    expect_denied(headers_for_caller(nil))
    allowed_bot = create_matrix_caller
    bot_headers = headers_for_caller(allowed_bot)
    expect_denied(bot_headers)

    # Tier 3a (former-mod, warned): trusted role revoked and warned role added
    allowed_bot.add_role(:trusted)
    allowed_bot.remove_role(:trusted)
    allowed_bot.add_role(:warned)
    expect_denied(bot_headers)

    # Tier 4a (restricted single_resource_admin with allow: []) & Tier 4b (malformed config)
    allowed_bot.remove_role(:warned)
    allowed_bot.add_role(:single_resource_admin, matrix_resource_class)
    SubPermissions.update_grant(
      user: allowed_bot,
      resource_type: matrix_resource_class.name,
      sub_permissions: SubPermissions.build(allow: []),
    )
    expect_denied(bot_headers)

    role = Role.find_by!(name: SubPermissions::ROLE_NAME, resource_type: matrix_resource_class.name, resource_id: nil)
    UserRole.where(user_id: allowed_bot.id, role_id: role.id)
      .update_all(sub_permissions: { "version" => 999, "allow" => [matrix_clause] })
    expect_denied(bot_headers)

    # Tier 3b (suspended bot with valid grant) -> Tier 5 (unsuspended allowed grant)
    success_status = resolve_opt(:matrix_success_status, :created)
    replay_status = resolve_opt(:matrix_replay_status, :ok)
    audit_slug = resolve_opt(:matrix_audit_slug, nil)
    rate_limit_setting = resolve_opt(:matrix_rate_limit_setting, nil)
    second_payload = resolve_opt(:matrix_second_valid_payload, nil)

    SubPermissions.update_grant(
      user: allowed_bot,
      resource_type: matrix_resource_class.name,
      sub_permissions: SubPermissions.build(allow: [matrix_clause]),
    )
    allowed_bot.add_role(:suspended)
    expect_denied(bot_headers)

    allowed_bot.remove_role(:suspended)
    verify_target_safety_floor(allowed_bot, bot_headers, audit_slug)

    if rate_limit_setting
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Settings::RateLimit).to receive(rate_limit_setting).and_return(1)
    end

    perform_matrix_request.call(payload: matrix_valid_payload, headers: bot_headers)
    expect(response).to have_http_status(success_status)
    first_body = response.parsed_body

    if audit_slug
      expect(AuditLog.where(user_id: allowed_bot.id, slug: audit_slug).count).to eq(1)
    end

    if replay_status
      perform_matrix_request.call(payload: matrix_valid_payload, headers: bot_headers)
      expect(response).to have_http_status(replay_status)
      if resolve_opt(:matrix_replay_compare_body, true)
        expect(response.parsed_body).to eq(first_body)
      end
      if audit_slug
        expect(AuditLog.where(user_id: allowed_bot.id, slug: audit_slug).count).to eq(1)
      end
    end

    if rate_limit_setting
      expect(second_payload).to be_present
      perform_matrix_request.call(payload: second_payload, headers: bot_headers)
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  def verify_target_safety_floor(allowed_bot, bot_headers, audit_slug)
    missing_payload = resolve_opt(:matrix_missing_target_payload, nil)
    protected_payloads = resolve_opt(:matrix_protected_target_payloads, {})
    return if missing_payload.nil?

    expect(protected_payloads).not_to be_empty

    perform_matrix_request.call(payload: missing_payload, headers: bot_headers)
    missing_status = response.status
    missing_body = response.parsed_body

    protected_payloads.each do |label, payload|
      perform_matrix_request.call(payload: payload, headers: bot_headers)
      expect(response.status).to eq(missing_status), "status oracle leak for #{label}"
      expect(response.parsed_body).to eq(missing_body), "body oracle leak for #{label}"
    end

    return unless audit_slug

    expect(AuditLog.where(user_id: allowed_bot.id, slug: audit_slug).count).to eq(0)
  end

  it "tier 6 (full admin vs super admin): enforces global override boundaries", :aggregate_failures do
    success_status = resolve_opt(:matrix_success_status, :created)

    regular_admin = create_matrix_caller(:admin)
    perform_matrix_request.call(payload: matrix_valid_payload, headers: headers_for_caller(regular_admin))

    if Constants::Role::SUPER_ADMIN_ONLY_RESOURCE_TYPES.include?(matrix_resource_class.name)
      expect_exact_denial
    else
      expect(response).to have_http_status(success_status)
    end

    super_admin = create_matrix_caller(:super_admin)
    super_admin_payload = resolve_opt(:matrix_tier6_super_admin_payload, matrix_valid_payload)
    perform_matrix_request.call(payload: super_admin_payload, headers: headers_for_caller(super_admin))
    expect(response).to have_http_status(success_status)
  end
end
