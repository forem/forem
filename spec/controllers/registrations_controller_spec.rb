require "rails_helper"

RSpec.describe RegistrationsController do
  describe "#safe_redirect_uri_param" do
    let(:controller) { described_class.new }

    def safe_redirect_uri(value)
      allow(controller).to receive(:params).and_return(ActionController::Parameters.new(redirect_uri: value))
      controller.__send__(:safe_redirect_uri_param)
    end

    it "accepts safe relative paths and rejects external, malformed, or auth values", :aggregate_failures do
      %w[/org/example-article?comments_sort=top /enterprises/hackathon-guide /mlh/hackathon-guide].each do |uri|
        expect(safe_redirect_uri(uri)).to eq(uri)
      end
      ["https://evil.example.com/phish", "//evil.example.com/phish", "/\\evil.example.com",
       "/enter", "/enter/subpath", "/ENTER", "/signout_confirm", "/users/sign_in",
       "/users/password", "/magic_links", "/[invalid", "", ["/org/article"]].each do |uri|
        expect(safe_redirect_uri(uri)).to be_nil
      end
    end
  end
end
