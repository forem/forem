require "rails_helper"

RSpec.describe "SSRF and URI-parsing property invariants" do # rubocop:disable RSpec/DescribeClass
  describe SafeHttp do
    it "blocks all loopback, RFC1918, link-local, metadata, IPv6-mapped, and non-HTTP(S) URLs" do
      rng = Random.new(555_666)
      blocked_hosts = [
        "127.0.0.1", "127.0.0.2", "127.255.255.254", "0.0.0.0",
        "10.0.0.1", "10.255.0.5", "172.16.0.1", "172.31.255.254",
        "192.168.0.1", "192.168.1.100", "169.254.169.254",
        "[::1]", "[::]", "[::ffff:127.0.0.1]", "[::ffff:169.254.169.254]",
        "[fc00::1]", "[fd12:3456::1]", "[fe80::1]"
      ]
      blocked_schemes = %w[file ftp gopher dict javascript data ldap]

      200.times do |i|
        host = blocked_hosts.sample(random: rng)
        port = rng.rand(2).zero? ? ":#{rng.rand(1..65_535)}" : ""
        path = rng.rand(2).zero? ? "/latest/meta-data/" : "/"
        url = "http://#{host}#{port}#{path}"

        expect { described_class.get(url) }.to raise_error(SafeHttp::BlockedUrlError),
                                               "SSRF bypass at #{i}: #{url}"
      end

      blocked_schemes.each do |scheme|
        url = "#{scheme}://example.com/resource"
        expect { described_class.get(url) }.to raise_error(SafeHttp::BlockedUrlError),
                                               "Disallowed scheme accepted: #{url}"
      end
    end
  end

  describe Spam::Handler do
    it "never raises URI::Error on 500 randomized malformed/binary/unicode strings" do
      rng = Random.new(777_888)
      fragments = [
        "http://", "https://[invalid", "http://exa mple.com/a b", "ftp://[::1]:badport",
        "https://dev.to/foo?bar=%ZZ", "not a url", "   ", "", "\u0000", "http://🔥.example/path",
        "https://user:pa:ss@host:99999/x", "http://a..b/c\\d"
      ]

      500.times do |i|
        href = Array.new(rng.rand(1..2)) { fragments.sample(random: rng) }.join(" ")
        html = "<a href=\"#{href}\">link</a>"
        expect { described_class.send(:extract_first_domain_from, html) }.not_to raise_error,
                                                                                 "Raised on iteration #{i}: #{html.inspect}"
      end
    end
  end
end
