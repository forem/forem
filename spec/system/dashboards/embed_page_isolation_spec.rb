require "rails_helper"

RSpec.describe "Embedded page isolation", :js do
  let(:user) { create(:user, profile_image: nil) }
  let(:native_outputs) { [] }

  before do
    FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])
    # The Capybara server uses HTTP, so use the app's local frame-ancestors policy.
    allow(Rails.env).to receive(:local?).and_return(true)
    allow(ForemNative).to receive(:embed_html_sanitize_and_wrap).and_wrap_original do |wrap, html, **options|
      wrap.call(html, **options).tap { |output| native_outputs << output }
    end
    sign_in user
  end

  after do
    FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user])
  end

  it "installs CSP before author code runs and isolates both preview and published responses across parser paths",
     :aggregate_failures do
    visit new_dashboard_embed_page_path
    expect(page).to have_css("[data-embed-preview-frame][srcdoc]")
    observe_embeds

    [
      ["native", "<p>Embed content</p>", be_a(String)],
      ["nokogiri", "<table><tr><td>Embed content</td></tr></table>", be_nil],
    ].each do |label, body_content, parser_output|
      assert_preview_isolation(label, body_content, parser_output)
      assert_published_isolation(label, body_content, parser_output)
    end
  end

  def author_script(token)
    <<~HTML
      <script>
        parent.postMessage({
          type: 'embed-isolation-test',
          token: '#{token}',
          cspBeforeScript: document.head.querySelector(
            'meta[http-equiv="Content-Security-Policy"][data-forem-wrapper-meta="1"]'
          )?.content.includes("frame-src 'none'")
        }, '*');
      </script>
    HTML
  end

  def observe_embeds
    page.execute_script(<<~JS)
      window.addEventListener('message', (event) => {
        if (event.data?.type !== 'embed-isolation-test' || !event.data?.token) return;
        const frame = document.querySelector(`[data-embed-test-token="${event.data.token}"]`);
        if (frame && event.source === frame.contentWindow) {
          document.body.dataset.embedTestResult = `${event.data.token}:${event.origin}:${event.data.cspBeforeScript}`;
        }
      });
    JS
  end

  def assert_preview_isolation(label, body_content, parser_output)
    token = "#{label}-preview"
    native_outputs.clear

    find('[data-embed-tab="edit"]').click
    find('[data-embed-input="body_html"]').set(author_script(token) + body_content)
    page.execute_script(<<~JS, token)
      document.querySelector('[data-embed-preview-frame="true"]').dataset.embedTestToken = arguments[0];
    JS
    find('[data-embed-tab="preview"]').click

    expect(page).to have_css(%(body[data-embed-test-result="#{token}:null:true"]))
    expect(native_outputs).to contain_exactly(parser_output)
  end

  def assert_published_isolation(label, body_content, parser_output)
    token = "#{label}-published"
    native_outputs.clear

    embed_page = create(:page, user: user, template: "embed_html", body_markdown: nil,
                               body_html: author_script(token) + body_content,
                               slug: "#{user.username}/embed/isolation-check-#{label}")
    # The response's HTTP CSP must enforce the sandbox even without an iframe sandbox attribute.
    page.execute_script(<<~JS, "/#{embed_page.slug}?mode=embed", token)
      const frame = document.createElement('iframe');
      frame.id = `published-embed-${arguments[1]}`;
      frame.dataset.embedTestToken = arguments[1];
      frame.src = arguments[0];
      document.body.append(frame);
    JS

    expect(page).to have_css(%(body[data-embed-test-result="#{token}:null:true"]))
    expect(native_outputs).to contain_exactly(parser_output)
  end
end
