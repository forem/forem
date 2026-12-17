require "rails_helper"

RSpec.describe SurveyCompletionService do
  self.use_transactional_tests = false

  it "serializes writes to different polls for the same respondent until the completion check finishes" do
    user = build_stubbed(:user)
    survey = build_stubbed(:survey, allow_resubmission: true)
    first = build_stubbed(:poll, survey: survey, article: nil)
    last = build_stubbed(:poll, survey: survey, article: nil)
    pid = Queue.new
    writer = nil

    allow(survey).to receive(:completed_by_user?) do
      writer = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          pid << connection.raw_connection.backend_pid
          described_class.record_response(user: user, poll: last, session_start: 1, billboard_id: 2) { false }
        end
      end

      Timeout.timeout(10) do
        backend = Integer(pid.pop)
        until SurveyCompletion.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{backend}))")
          raise "Second write entered before completion check finished" unless writer.alive?

          sleep 0.01
        end
      end
      false
    end

    described_class.record_response(user: user, poll: first, session_start: 1, billboard_id: 1) { true }
    expect(writer.value).to be_nil
  ensure
    writer&.join(10) || writer&.kill
  end
end
