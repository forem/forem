require "rails_helper"

class TestService
  def call(*); end
end

RSpec.describe ThrottledCall, throttled_call: true do
  let(:service) { TestService.new }

  before do
    allow(service).to receive(:call)
  end

  it "calls the block if the call is not currently throttled" do
    described_class.perform(:test, throttle_for: 1.minute) { service.call }

    expect(service).to have_received(:call)
  end

  it "does not call the block if the call is currently throttled" do
    described_class.perform(:test, throttle_for: 1.minute) { service.call }
    described_class.perform(:test, throttle_for: 1.minute) { service.call }

    expect(service).to have_received(:call).once
  end

  context "when memory_expires_in is provided" do
    before { MemoryFirstCache.clear }
    after { MemoryFirstCache.clear }

    it "serves repeated throttled checks from L1 memory without hitting Rails.cache again", :aggregate_failures do
      described_class.perform(:l1_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
      allow(Rails.cache).to receive(:read)
      allow(Rails.cache).to receive(:fetch)

      described_class.perform(:l1_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
      expect(service).to have_received(:call).once
      expect(Rails.cache).not_to have_received(:read)
      expect(Rails.cache).not_to have_received(:fetch)
    end

    it "does not let an L1 hit outlive the shared marker's original expiry", :aggregate_failures do
      described_class.perform(:expiry_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
      MemoryFirstCache.clear

      Timecop.travel((4.minutes + 59.seconds).from_now) do
        described_class.perform(:expiry_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
        expect(service).to have_received(:call).once
      end

      Timecop.travel((5.minutes + 1.second).from_now) do
        described_class.perform(:expiry_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
        expect(service).to have_received(:call).twice
      end
    end

    it "adopts another process's active shared deadline without rewriting it", :aggregate_failures do
      described_class.perform(:adopt, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
      MemoryFirstCache.clear
      Timecop.travel(270.seconds.from_now) do
        described_class.perform(:adopt, throttle_for: 5.minutes, memory_expires_in: 1.minute)
      end
      Timecop.travel(310.seconds.from_now) do
        Rails.cache.write("throttled_call.adopt", Time.current.to_f + 300, expires_in: 5.minutes)
        allow(Rails.cache).to receive(:write).and_call_original
        described_class.perform(:adopt, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
        expect(service).to have_received(:call).once
        expect(Rails.cache).not_to have_received(:write)
      end
    end

    it "falls back to Rails.cache when Rails.cache is a NullStore" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::NullStore.new)
      described_class.perform(:null_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
      described_class.perform(:null_test, throttle_for: 5.minutes, memory_expires_in: 1.minute) { service.call }
      expect(service).to have_received(:call).twice
    end

    it "falls back to Rails.cache when memory_expires_in is non-positive", :aggregate_failures do
      allow(MemoryFirstCache).to receive(:fetch)
      described_class.perform(:zero_l1_test, throttle_for: 0.minutes, memory_expires_in: 0.minutes) { service.call }

      expect(MemoryFirstCache).not_to have_received(:fetch)
      expect(service).to have_received(:call).once
    end
  end
end
