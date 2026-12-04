require "rails_helper"

RSpec.describe "Embedded page isolation", :js do
  let(:user) { create(:user) }
  let(:author_script) do
    <<~HTML
      <script>
        parent.postMessage({
          type: 'embed-isolation-test',
          cspBeforeScript: document.head.querySelector(
            'meta[http-equiv="Content-Security-Policy"][data-forem-wrapper-meta="1"]'
          )?.content.includes("frame-src 'none'")
        }, '*');
      </script>
    HTML
  end
  let(:body_html) { author_script + body_content }

  before do
    FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])
    # The Capybara server uses HTTP, so use the app's local frame-ancestors policy.
    allow(Rails.env).to receive(:local?).and_return(true)
    sign_in user
  end

  after do
    FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user])
  end

  shared_examples "an isolated embed" do
    let(:native_outputs) { [] }

    before do
      allow(ForemNative).to receive(:embed_html_sanitize_and_wrap).and_wrap_original do |wrap, html, **options|
        wrap.call(html, **options).tap { |output| native_outputs << output }
      end
    end

    it "installs CSP before author code runs in the editor preview", :aggregate_failures do
      visit new_dashboard_embed_page_path
      find('[data-embed-input="body_html"]').set(body_html)
      observe_embed('[data-embed-preview-frame="true"]')
      find('[data-embed-tab="preview"]').click

      expect(page).to have_css('body[data-embed-test-result="null:true"]')
      expect(native_outputs).to contain_exactly(parser_output)
    end

    it "installs CSP before author code runs and isolates the published response", :aggregate_failures do
      embed_page = create(:page, user: user, template: "embed_html", body_markdown: nil,
                                 body_html: body_html, slug: "#{user.username}/embed/isolation-check")
      visit new_dashboard_embed_page_path
      observe_embed("#published-embed")
      # The response's HTTP CSP must enforce the sandbox even without an iframe sandbox attribute.
      page.execute_script(<<~JS, "/#{embed_page.slug}?mode=embed")
        const frame = document.createElement('iframe');
        frame.id = 'published-embed';
        frame.src = arguments[0];
        document.body.append(frame);
      JS

      expect(page).to have_css('body[data-embed-test-result="null:true"]')
      expect(native_outputs).to contain_exactly(parser_output)
    end
  end

  context "with native HTML" do
    let(:body_content) { "<p>Embed content</p>" }
    let(:parser_output) { be_a(String) }

    it_behaves_like "an isolated embed"
  end

  context "with HTML requiring Nokogiri" do
    let(:body_content) { "<table><tr><td>Embed content</td></tr></table>" }
    let(:parser_output) { be_nil }

    it_behaves_like "an isolated embed"
  end

  def observe_embed(selector)
    page.execute_script(<<~JS, selector)
      const selector = arguments[0];
      window.addEventListener('message', (event) => {
        const frame = document.querySelector(selector);
        if (frame && event.source === frame.contentWindow && event.data?.type === 'embed-isolation-test') {
          document.body.dataset.embedTestResult = `${event.origin}:${event.data.cspBeforeScript}`;
        }
      });
    JS
  end
end
