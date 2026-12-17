require "openssl"

# Lazy process-wide RSA key pairs for delegated-access specs.
# Generating a 2048-bit RSA key costs ~200-500ms; reusing immutable frozen
# test keys avoids repeating prime generation across examples and spec files.
module DelegatedAccessTestKeys
  class << self
    def primary_key
      @primary_key ||= OpenSSL::PKey::RSA.generate(2048).freeze
    end

    def secondary_key
      @secondary_key ||= OpenSSL::PKey::RSA.generate(2048).freeze
    end

    def weak_key
      @weak_key ||= OpenSSL::PKey::RSA.generate(1024).freeze
    end
  end
end
