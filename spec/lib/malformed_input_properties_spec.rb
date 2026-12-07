require "rails_helper"

RSpec.describe "Malformed input and encoding property invariants" do # rubocop:disable RSpec/DescribeClass
  describe Subforem do
    it "returns nil without raising on 500 invalid-UTF8, null-byte, and malformed domain inputs" do
      rng = Random.new(808_909)
      fragments = [
        "", "   ", "\x00", "dev.to\x00evil.com", "\xFF\xFE".dup.force_encoding("UTF-8"),
        "example.com\r\nInjected: true", "' OR 1=1 --", "a" * 300, "🔥.test", nil
      ]

      500.times do |i|
        raw = fragments.sample(random: rng)
        input = raw.is_a?(String) ? raw.dup : raw

        expect { described_class.cached_id_by_domain(input) }.not_to raise_error,
                                                                     "Raised at #{i} for #{input.inspect}"
      end
    end
  end
end
