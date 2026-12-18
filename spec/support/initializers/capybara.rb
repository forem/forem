require "capybara/rails"
require "capybara/rspec"

Capybara.server_host = ENV.fetch("CAPYBARA_SERVER_HOST", "0.0.0.0")
Capybara.app_host = "http://#{ENV.fetch('APP_HOST', `hostname`.strip&.downcase || '0.0.0.0')}"
Capybara.default_max_wait_time = 10
Capybara.save_path = ENV.fetch("CAPYBARA_ARTIFACTS", "./tmp/capybara")

RSpec.configure do |config|
  config.before(:each, type: :system) do
    driven_by :rack_test
  end

  config.before(:each, :js, type: :system) do
    driven_by :better_cuprite
  end
end

def wait_for_javascript
  # Check the page and comment initializers together in one browser round trip per attempt.
  page.document.synchronize do
    finished = page.evaluate_script(<<~JS)
      typeof initializeBaseApp !== "undefined" &&
        typeof window.Forem !== "undefined" &&
        typeof window.Forem.initializeEnhancedCommentTextArea === "function" &&
        Boolean(document.body && document.body.getAttribute("data-page-initialized") === "true") &&
        (!document.getElementById("comments-container") ||
          document.getElementById("comments-container").dataset.commentsInitialized === "true")
    JS

    raise Capybara::ExpectationNotMet, "Page or comment JavaScript did not initialize" unless finished
  end
end
