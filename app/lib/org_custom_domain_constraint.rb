class OrgCustomDomainConstraint
  PLATFORM_FIRST_SEGMENTS = %w[
    ahoy
    api
    assets
    async_info
    auth_pass
    badge_achievements
    bb
    bb_tabulations
    billboard_events
    billboards
    display_ad_events
    display_ads
    enter
    fallback_activity_recorder
    feedback_messages
    feed_events
    followed_articles
    packs
    poll_votes
    rails
    reactions
    reading_list_items
    search
    sign_out
    signout_confirm
    users
  ].to_set.freeze
  ALLOWED_REDIRECT_QUERY_PARAMS = %w[comments_sort sort page].freeze

  def self.platform_path?(first_segment, path)
    return true if PLATFORM_FIRST_SEGMENTS.include?(first_segment)
    return true if path.start_with?("/robots", "/sitemap", "/llms.")

    false
  end

  def self.custom_domain_org(request)
    path = request.path.to_s
    first_segment = path.split("/")[1]

    if platform_path?(first_segment, path) && (request.params[:i] != "i" && !request.params[:i].to_s.match?(/\A[a-f0-9]{8,12}\z/))
      return nil
    end

    request.env["forem.custom_domain_org"] ||= custom_domain_org_for_host(request.host)
  end

  def self.custom_domain_org_for_host(host)
    normalized_host = host&.downcase
    return nil if normalized_host.blank? || normalized_host == Settings::General.app_domain&.downcase
    return nil if Subforem.cached_domains.include?(normalized_host)

    cache_key = "org_custom_domain_id:#{normalized_host}"
    org_id = MemoryFirstCache.fetch(cache_key) do
      org = Organization.find_by(custom_domain: normalized_host)
      org ? org.id : "not_found"
    end

    if org_id.present? && org_id != "not_found"
      org = Organization.find_by(id: org_id)
      if org && org.custom_domain == normalized_host && FeatureFlag.enabled?(:org_custom_domain, FeatureFlag::Actor.new(org))
        org
      else
        MemoryFirstCache.delete(cache_key) if org.nil? || org.custom_domain != normalized_host
        nil
      end
    else
      nil
    end
  end

  def self.allowed_redirect_query(query)
    return if query.blank?

    parsed = Rack::Utils.parse_nested_query(query)
    filtered = parsed.slice(*ALLOWED_REDIRECT_QUERY_PARAMS).select { |_, v| v.is_a?(String) && v.present? }
    filtered.to_query.presence
  rescue Rack::Utils::ParameterTypeError, Rack::Utils::InvalidParameterError
    nil
  end

  def self.main_app_path(custom_org, path:, query: nil, page_suffix: nil)
    return if custom_org.blank?

    normalized_path = path.to_s
    main_path = if page_suffix.present?
                  "/#{custom_org.slug}/p/#{page_suffix}"
                elsif normalized_path == "/" || normalized_path.blank?
                  "/#{custom_org.slug}"
                elsif normalized_path.start_with?("/p/")
                  "/#{custom_org.slug}#{normalized_path}"
                elsif normalized_path.start_with?("/#{custom_org.slug}/")
                  normalized_path
                else
                  "/#{custom_org.slug}#{normalized_path.start_with?('/') ? normalized_path : "/#{normalized_path}"}"
                end

    query_suffix = query.present? ? "?#{query}" : ""
    "#{main_path}#{query_suffix}"
  end

  def matches?(request)
    OrgCustomDomainConstraint.custom_domain_org(request).present?
  end
end
