require "rails_helper"

RSpec.describe SpamReports::Submit do
  let(:reporter) { create(:user) }
  let(:target) { create(:user) }
  let(:url) { URL.url(target.path) }

  def submit(reported_url: url, evidence_url: nil)
    described_class.call(reporter: reporter, reported_url: reported_url, reason: "Review this profile",
                         evidence_url: evidence_url)
  end

  it "puts an attributed profile report in the open queue without changing the target" do
    report = submit(evidence_url: "https://example.org/audit/42")

    expect(FeedbackMessage.open_abuse_reports).to include(report)
    expect(report).to have_attributes(reporter: reporter, reported: target, offender: target, category: "spam",
                                      message: "Review this profile\nhttps://example.org/audit/42")
    expect(target.reload).not_to be_spam_or_suspended
  end

  it "leaves a resolved report resolved on retry" do
    report = submit
    report.update!(status: "Resolved")
    expect(submit).to eq(report)
    expect(report.reload.status).to eq("Resolved")
  end

  it "rejects a foreign target even if its path matches a local profile" do
    expect { submit(reported_url: "https://example.org#{target.path}") }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "rejects an invalid or non-HTTPS evidence link", :aggregate_failures do
    expect { submit(evidence_url: "not a URL") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { submit(evidence_url: "http://example.org/audit/42") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { submit(evidence_url: "https://user:pass@example.org/audit/42") }
      .to raise_error(ActiveRecord::RecordInvalid)
  end

  it "rejects unregistered user profiles and unpublished articles", :aggregate_failures do
    unregistered = create(:user, registered: false)
    draft_article = create(:article, published: false)

    expect { submit(reported_url: URL.url(unregistered.path)) }.to raise_error(ActiveRecord::RecordInvalid)
    expect { submit(reported_url: URL.url(draft_article.path)) }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "handles an existing non-spam abuse report for the same target without crashing" do
    create(:feedback_message, reporter: reporter, feedback_type: "abuse-reports", category: "harassment",
                              reported_url: url, message: "Prior non-spam report")

    expect { submit }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "enforces the per-reporter rate limit on new reports while still returning existing reports on retry",
     :aggregate_failures do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Settings::RateLimit).to receive(:api_spam_report_creation).and_return(1)

    first_report = submit
    expect(submit).to eq(first_report)

    other_target = create(:user)
    expect { submit(reported_url: URL.url(other_target.path)) }.to raise_error(RateLimitChecker::LimitReached)
  end
end
