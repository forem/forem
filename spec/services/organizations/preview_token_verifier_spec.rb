require "rails_helper"

RSpec.describe Organizations::PreviewTokenVerifier do
  let(:options) { { secret: "key", expected_org_slug: "acme", now: 100 } }
  let(:token) { described_class.mint(secret: "key", org_slug: "acme", gh_login: "git", admin_handle: "dev", iat: 100) }

  it "pins a two-week token to one org" do
    expect(described_class.verify(token, **options)).to include("org_slug" => "acme", "exp" => 1_209_700)
    expect { described_class.verify(token, **options.merge(expected_org_slug: "other")) }
      .to raise_error(described_class::WrongOrganization)
  end

  it "rejects expiry and signature changes" do
    expect { described_class.verify(token, **options.merge(now: 1_209_700)) }
      .to raise_error(described_class::InvalidToken)
    expect { described_class.verify(token, **options.merge(secret: "other")) }
      .to raise_error(described_class::InvalidToken)
  end

  it "authenticates the exact webhook bytes" do
    signature = described_class.sign_webhook_body("{}", secret: "hook")
    expect(described_class.verify_webhook_signature("{}", signature: signature, secret: "hook")).to be(true)
    expect(described_class.verify_webhook_signature("{}\n", signature: signature, secret: "hook")).to be(false)
  end
end
