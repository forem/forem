require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe FeedbackMessage do
  before_all { RequestStore.clear! }

  let_it_be(:reporter) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:abuse_report, refind: true) { create(:feedback_message, :abuse_report, reporter: reporter) }

  describe "validations" do
    describe "builtin validations" do
      subject(:feedback_message) { build(:feedback_message) }

      it { is_expected.to belong_to(:offender).class_name("User").inverse_of(:offender_feedback_messages).optional }
      it { is_expected.to belong_to(:reporter).class_name("User").inverse_of(:reporter_feedback_messages).optional }
      it { is_expected.to belong_to(:affected).class_name("User").inverse_of(:affected_feedback_messages).optional }

      it { is_expected.to have_one(:email_message).dependent(:nullify).optional }
      it { is_expected.to have_many(:notes).inverse_of(:noteable).dependent(:destroy) }

      it { is_expected.to validate_presence_of(:feedback_type) }
      it { is_expected.to validate_presence_of(:message) }
      it { is_expected.to validate_length_of(:reported_url).is_at_most(250) }
      it { is_expected.to validate_length_of(:message).is_at_most(2500) }

      it do
        expect(feedback_message).to validate_inclusion_of(:category)
          .in_array(described_class::CATEGORIES)
      end

      it do
        expect(feedback_message).to validate_inclusion_of(:status)
          .in_array(described_class::STATUSES)
      end
    end

    describe "validations for an abuse report" do
      subject(:feedback_message) { abuse_report }

      it { is_expected.to validate_presence_of(:reported_url) }

      it do
        expect(feedback_message).to validate_uniqueness_of(:reporter_id)
          .scoped_to(described_class::REPORTER_UNIQUENESS_SCOPE)
          .with_message(described_class.reporter_uniqueness_msg)
      end

      it { is_expected.to validate_length_of(:reported_url).is_at_most(250) }
      it { is_expected.to validate_presence_of(:category) }

      it "does not check for uniqueness if the new abuse report does not have a reporter id" do
        new_abuse_report = build(:feedback_message, :abuse_report)
        new_abuse_report.reported_url = abuse_report.reported_url

        expect(new_abuse_report).to be_valid
      end

      it "rejects unsafe URI schemes in reported_url" do
        unsafe_report = build(:feedback_message, :abuse_report, reported_url: "javascript:alert(1)")
        expect(unsafe_report).not_to be_valid
        expect(unsafe_report.errors[:reported_url]).to be_present
      end

      it "allows status-only updates on legacy records with a malformed reported_url" do
        abuse_report.update_column(:reported_url, "mailto:legacy@example.com")

        expect(abuse_report.update(status: "Invalid")).to be(true)
        expect(abuse_report.reload.status).to eq("Invalid")
      end

      it "still rejects changing reported_url to an unsafe URI scheme on update" do
        expect(abuse_report.update(reported_url: "javascript:alert(1)")).to be(false)
        expect(abuse_report.errors[:reported_url]).to be_present
      end
    end

    describe "validations for a bug report" do
      subject(:feedback_message) { build(:feedback_message, :bug_report, reporter: reporter) }

      it { is_expected.not_to validate_presence_of(:reported_url) }

      it "does not enforce reporter uniqueness on non-abuse feedback messages" do
        create(:feedback_message, :bug_report, reported_url: "/some/path", reporter: reporter)
        duplicate = build(:feedback_message, :bug_report, reported_url: "/some/path", reporter: reporter)
        expect(duplicate).to be_valid
      end
    end
  end

  describe ".all_user_reports" do
    let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }

    it "returns reported feedback messages" do
      report = create(:feedback_message, reporter: user)

      expect(described_class.all_user_reports(user).first.id).to eq(report.id)
    end

    it "returns affected feedback messages" do
      report = create(:feedback_message, affected: user)

      expect(described_class.all_user_reports(user).first.id).to eq(report.id)
    end

    it "returns offender feedback messages" do
      report = create(:feedback_message, offender: user)

      expect(described_class.all_user_reports(user).first.id).to eq(report.id)
    end
  end

  describe "#determine_reported_from_url" do
    let_it_be(:billboard) { create(:billboard) }
    let_it_be(:article) { create(:article, user: reporter, with_tags: false, with_main_image: false) }
    let_it_be(:comment) { create(:comment, user: reporter, commentable: article) }

    context "when the URL matches a Billboard" do
      let(:feedback_message) do
        build(:feedback_message, :abuse_report, reported_url: "/admin/customization/billboards/#{billboard.id}")
      end

      it "sets the reported object to the corresponding Billboard" do
        feedback_message.determine_reported_from_url
        expect(feedback_message.reported).to eq(billboard)
      end
    end

    context "when the URL matches an Article" do
      let(:feedback_message) { build(:feedback_message, :abuse_report, reported_url: article.path) }

      it "sets the reported object to the corresponding Article" do
        feedback_message.determine_reported_from_url
        expect(feedback_message.reported).to eq(article)
      end
    end

    context "when the URL matches a Comment" do
      let(:feedback_message) { build(:feedback_message, :abuse_report, reported_url: comment.path) }

      it "sets the reported object to the corresponding Comment" do
        feedback_message.determine_reported_from_url
        expect(feedback_message.reported).to eq(comment)
      end
    end

    context "when the URL matches a User" do
      let(:feedback_message) { build(:feedback_message, :abuse_report, reported_url: "/#{reporter.username}") }

      it "sets the reported object to the corresponding User" do
        feedback_message.determine_reported_from_url
        expect(feedback_message.reported).to eq(reporter)
      end
    end

    context "when the URL does not match any entity" do
      let(:feedback_message) { build(:feedback_message, :abuse_report, reported_url: "/nonexistent/path") }

      it "does not set the reported object" do
        feedback_message.determine_reported_from_url
        expect(feedback_message.reported).to be_nil
      end
    end
  end

  describe "#assign_offender_from_reported" do
    let(:reported_user) { build_stubbed(:user, :without_profile, profile_image: nil) }
    let(:article_author) { build_stubbed(:user, :without_profile, profile_image: nil) }
    let(:article) { build_stubbed(:article, user: article_author, with_tags: false, with_main_image: false) }
    let(:comment_author) { build_stubbed(:user, :without_profile, profile_image: nil) }
    let(:comment) { build_stubbed(:comment, user: comment_author, commentable: article) }
    let(:billboard) { build_stubbed(:billboard) }

    it "assigns the offender when the reported entity is a user" do
      feedback_message = build(:feedback_message, :abuse_report, reported: reported_user, offender: nil)

      feedback_message.assign_offender_from_reported

      expect(feedback_message.offender).to eq(reported_user)
    end

    it "assigns the offender to the article author" do
      feedback_message = build(:feedback_message, :abuse_report, reported: article, offender: nil)

      feedback_message.assign_offender_from_reported

      expect(feedback_message.offender).to eq(article.user)
    end

    it "assigns the offender to the comment author" do
      feedback_message = build(:feedback_message, :abuse_report, reported: comment, offender: nil)

      feedback_message.assign_offender_from_reported

      expect(feedback_message.offender).to eq(comment.user)
    end

    it "does not assign an offender for unsupported reported entities" do
      feedback_message = build(:feedback_message, :abuse_report, reported: billboard, offender: nil)

      feedback_message.assign_offender_from_reported

      expect(feedback_message.offender).to be_nil
    end

    it "does not overwrite an existing offender" do
      original_offender = build_stubbed(:user, :without_profile, profile_image: nil)
      feedback_message = build(:feedback_message, :abuse_report, reported: reported_user, offender: original_offender)

      feedback_message.assign_offender_from_reported

      expect(feedback_message.offender).to eq(original_offender)
    end
  end

  describe "#reported_url=" do
    it "normalizes an ASCII-8BIT string with valid UTF-8 bytes to UTF-8" do
      feedback_message = described_class.new(reported_url: "https://dev.to/caf\xC3\xA9".b)

      expect(feedback_message.reported_url).to eq("https://dev.to/café")
      expect(feedback_message.reported_url.encoding).to eq(Encoding::UTF_8)
      expect(feedback_message.reported_url).to be_valid_encoding
    end

    it "scrubs invalid byte sequences from an ASCII-8BIT string and normalizes to UTF-8" do
      feedback_message = described_class.new(reported_url: "1 \xC0\xA7\xC0\xA2%2527%2522".b)

      expect(feedback_message.reported_url).to eq("1 %2527%2522")
      expect(feedback_message.reported_url.encoding).to eq(Encoding::UTF_8)
      expect(feedback_message.reported_url).to be_valid_encoding
    end
  end
end
