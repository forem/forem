class SurveyCompletionService
  def self.check_and_mark_completion(user:, poll:, billboard_id: nil)
    survey = poll.survey
    return unless survey && user
    return unless survey.completed_by_user?(user)
    return if survey.completion_recorded_for_user?(user)

    source = Rails.error.handle { source_id(survey, billboard_id) } if billboard_id.present?
    SurveyCompletion.mark_completed!(user: user, survey: survey, billboard_id: source)
  end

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
    return false unless paths.include?(uri.path)
    return true if uri.host.nil? && uri.scheme.nil?

    uri.is_a?(URI::HTTP) && [URI.parse(URL.url).host, *Subforem.cached_domains].include?(uri.host)
  rescue URI::InvalidURIError
    false
  end
  private_class_method :survey_link?
end
