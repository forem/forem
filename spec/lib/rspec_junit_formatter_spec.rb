require "spec_helper"
require "nokogiri"
require "rspec_junit_formatter"
require "stringio"

RSpec.describe RspecJunitFormatter do
  it "keeps both failure details and writes valid XML when captured output contains invalid UTF-8" do |example|
    error = nil
    expect do
      aggregate_failures do
        RSpec::Expectations.fail_with("first <failure>")
        RSpec::Expectations.fail_with("second & last")
      end
    end.to raise_error(RSpec::Expectations::MultipleExpectationsNotMetError) { |raised| error = raised }
    result = RSpec::Core::Example::ExecutionResult.new
    result.status = :failed
    result.exception = error
    sample = instance_double(RSpec::Core::Example,
                             example_group: example.example_group,
                             full_description: "sample",
                             metadata: example.metadata.merge(stdout: "output\xFF"),
                             execution_result: result)

    # Send synthetic results to a separate reporter using the formatter name from bin/knapsack_pro_rspec.
    output = StringIO.new
    config = RSpec::Core::Configuration.new
    config.add_formatter("RspecJunitFormatter", output)
    config.reporter.report(1) do |reporter|
      reporter.example_started(sample)
      reporter.example_failed(sample)
    end

    report = Nokogiri::XML(output.string, &:strict)
    expect(report.root["failures"]).to eq("1")
    expect(report.at_xpath("//failure").text).to include("first <failure>", "second & last")
    expect(report.at_xpath("//system-out").text).to eq("output\uFFFD")
  end
end
