module SpamReports
  class Submit
    def self.call(reporter:, reported_url:, reason:, evidence_url: nil)
      report = FeedbackMessage.new(reporter: reporter, category: "spam", feedback_type: "abuse-reports")
      target = target_for(reported_url)
      report.errors.add(:reported_url, :invalid) unless target
      report.errors.add(:message, :invalid) unless reason.is_a?(String) && reason.present?
      unless evidence_url.nil? || valid_evidence_url?(evidence_url)
        report.errors.add(:evidence_url, I18n.t("errors.messages.invalid"))
      end
      raise ActiveRecord::RecordInvalid, report unless report.errors.empty?

      report.assign_attributes(reported: target, reported_url: URL.url(target.path),
                               message: [reason, evidence_url].compact.join("\n"))
      reporter.with_lock do
        existing = reporter.reporter_feedback_messages.find_by(reported_url: report.reported_url,
                                                               feedback_type: report.feedback_type)
        if existing
          next existing if existing.category == "spam"

          report.errors.add(:reported_url, FeedbackMessage.reporter_uniqueness_msg)
          raise ActiveRecord::RecordInvalid, report
        end

        reporter.rate_limiter.consume!(:api_spam_report_creation)
        report.tap(&:save!)
      end
    end

    def self.target_for(url)
      return unless url.is_a?(String) && url.start_with?(URL.url("/"))

      path = url.delete_prefix(URL.url)
      case path
      when %r{\A/([\w-]+)\z}
        User.registered.find_by(username: Regexp.last_match(1))
      when %r{\A/[\w-]+/[\w-]+\z}
        Article.published.find_by(path: path)
      end
    end
    private_class_method :target_for

    def self.valid_evidence_url?(url)
      return false unless url.is_a?(String)

      uri = URI.parse(url)
      uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil?
    rescue URI::InvalidURIError
      false
    end
    private_class_method :valid_evidence_url?
  end
end
