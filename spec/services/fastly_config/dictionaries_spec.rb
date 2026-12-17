require "rails_helper"

RSpec.describe FastlyConfig::Dictionaries, type: :service do
  let(:fastly) { instance_double(Fastly) }
  let(:active_version) { instance_double(Fastly::Version, number: 1) }
  let(:new_version) { instance_double(Fastly::Version, number: 2) }
  let(:dictionary) { instance_double(Fastly::Dictionary, name: "forem_agent_routing") }

  before do
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return("svc-1")
  end

  it "creates missing managed dictionaries on the new version" do
    allow(fastly).to receive(:get_dictionary)
      .with("svc-1", 1, "forem_agent_routing")
      .and_raise(Fastly::Error.new('{"msg":"Record not found"}'))
    allow(fastly).to receive(:create).and_return(dictionary)

    handler = described_class.new(fastly, active_version)
    expect(handler.update_needed?).to be(true)

    handler.update(new_version)
    expect(fastly).to have_received(:create).with(
      Fastly::Dictionary,
      service_id: "svc-1",
      version: 2,
      name: "forem_agent_routing",
    )
  end

  it "does not update when all managed dictionaries already exist" do
    allow(fastly).to receive(:get_dictionary).with("svc-1", 1, "forem_agent_routing").and_return(dictionary)

    handler = described_class.new(fastly, active_version)
    expect(handler.update_needed?).to be(false)
  end
end
