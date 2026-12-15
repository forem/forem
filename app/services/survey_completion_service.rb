class SurveyCompletionService
  def self.record_response(user:, poll:, session_start:, billboard_id:)
    survey = poll.survey
    return yield unless survey

    SurveyCompletion.transaction(requires_new: true) do
      # Serialize only this respondent's writes across the different polls of one survey.
      key = Digest::SHA256.digest("survey_response:#{survey.id}:#{user.id}").unpack1("q>")
      SurveyCompletion.connection.execute("SELECT pg_advisory_xact_lock(#{key})")
      next unless survey.can_user_submit?(user)
      next unless yield

      check_and_mark_completion(user, survey, session_start, billboard_id)
    end
  end

  def self.check_and_mark_completion(user, survey, session_start, billboard_id)
    return unless survey.completed_by_user?(user, session_start: session_start)
    return if survey.completion_recorded_for_user?(user)

    if billboard_id.present?
      source = Rails.error.handle do
        SurveyCompletion.transaction(requires_new: true) { source_id(survey, billboard_id) }
      end
    end
    SurveyCompletion.mark_completed!(user: user, survey: survey, billboard_id: source)
  end

  private_class_method :check_and_mark_completion

  # The client supplies a hint, not proof of a click. Check the actual creative, not its exclusion list.
  def self.source_id(survey, id)
    return unless /\A[1-9]\d{0,18}\z/.match?(id.to_s) && id.to_i <= (2**63) - 1

    html = Billboard.approved_and_published.where(id: id).pick(:processed_html)
    return if html.blank?

    content = Nokogiri::HTML.fragment(html)
    return id if content.at_css(".ltag-survey[data-survey-id='#{survey.id}']")

    paths = [survey.slug, survey.old_slug, survey.old_old_slug].compact_blank.map { |slug| "/survey/#{slug}" }
    id if content.css("a[href]").any? { |link| survey_link?(link["href"], paths) }
  end
  private_class_method :source_id

  def self.survey_link?(href, paths)
    uri = URI.parse(href)
    uri = URI.join(URL.url, href) if uri.host && !uri.scheme
    return false unless paths.include?(uri.path&.chomp("/"))
    return true if uri.host.nil? && uri.scheme.nil?

    return false unless uri.is_a?(URI::HTTP) && uri.host

    internal_host?(uri.host)
  rescue URI::InvalidURIError
    false
  end
  private_class_method :survey_link?

  def self.internal_host?(name)
    hosts = [URI.parse(URL.url).host, *Subforem.cached_domains].compact
    return true if hosts.any? { |host| host.casecmp?(name) }

    ApplicationConfig["REDIRECT_WWW_TO_ROOT"] == "true" &&
      hosts.any? { |host| name.casecmp?("www.#{host}") }
  end
  private_class_method :internal_host?
end
