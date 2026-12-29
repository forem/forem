require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
# require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
require "sprockets/railtie"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

# Better Stack's Rails integration has to load before the app boots; only load it when configured
# (see config/initializers/betterstack.rb).
require "logtail-rails" if Rails.env.production? && ENV["BETTERSTACK_SOURCE_TOKEN"].present?
# Same for the Better Stack errors pilot (see config/initializers/sentry.rb).
if Rails.env.production? && ENV["BETTER_STACK_ERRORS_DSN"].present?
  require "sentry-rails"
  require "sentry-sidekiq"
end

if defined?(Anyway)
  Anyway.loaders.delete(:secrets)
end

if Rails.env.test? || Rails.env.development?
  if defined?(Dotenv::Rails)
    Dotenv::Rails.load
  elsif defined?(Dotenv::Railtie)
    Dotenv::Railtie.load
  end
end

# Honeybadger's Railtie has to load before the app boots; only load it when configured
# (see config/initializers/honeybadger.rb).
require "honeybadger" if ENV["HONEYBADGER_API_KEY"].present?

module PracticalDeveloper
  class Application < Rails::Application
    # Specify the default Rails settings version we're targetting
    # See: https://guides.rubyonrails.org/configuring.html#results-of-config-load-defaults
    config.load_defaults 8.0
    config.x.robots_content_signals = config_for(:robots_content_signals).deep_stringify_keys

    # Set AhoyEmail secret token early to prevent it from accessing deprecated Rails.application.secrets
    config.before_initialize do
      AhoyEmail.secret_token = config.secret_key_base if defined?(AhoyEmail)
    end

    # Keep using SHA1 for the key generator hash digest class to prevent invalidation
    # of existing user sessions and signed/encrypted cookies.
    config.active_support.key_generator_hash_digest_class = OpenSSL::Digest::SHA1

    # Enable modern cache format version 7.1
    config.active_support.cache_format_version = 7.1

    # Enable modern message serializer with temporary Marshal fallback support for legacy unsubscribe links.
    # TODO: Revert to :json after legacy links (valid for 31 days) have expired.
    config.active_support.message_serializer = :json_allow_marshal

    # Enable JSON message serializer for metadata to avoid legacy Marshal format dependency.
    config.active_support.use_message_serializer_for_metadata = true


    # Enable validating only parent-related columns for presence when the parent is mandatory.
    config.active_record.belongs_to_required_validates_foreign_key = true

    # Raise ActionController::ActionNotFound when a callback references a missing action.
    config.action_controller.raise_on_missing_callback_actions = true

    ### FRAMEWORK DEFAULT OVERRIDES
    # Override new framework defaults to keep existing behavior.
    #
    # NOTE: For booleans the new default is the opposite of what we're setting here. For other
    # options, the new default is mentioned in a comment. Once we're ready to enable a new default
    # setting we can remove the line here.

    ## Rails 5.0
    # There is no easy way to use per-form tokens and view caching at the same time.
    # Therefore we disable "per_form_csrf_tokens" for the time being.
    config.action_controller.per_form_csrf_tokens = false

    ## Rails 6.1
    # Make `form_with` generate non-remote forms by default. We want this to be true as it was the default in 5.2
    config.action_view.form_with_generates_remote_forms = true

    # Disable partial writes to avoid issues with strong_migrations
    config.active_record.partial_inserts = false

    ## Rails 7.0
    config.action_dispatch.cookies_serializer = :json

    # Enable parameter wrapping for JSON.
    # Previously this was set in an initializer. It's fine to keep using that initializer if you've customized it.
    # To disable parameter wrapping entirely, set this config to `false`.
    config.action_controller.wrap_parameters_by_default = false
    ### END FRAMEWORK DEFAULT OVERIDES
    config.active_record.use_yaml_unsafe_load = true

    # Disable auto adding of default load paths to $LOAD_PATH
    # Setting this to false saves Ruby from checking these directories when
    # resolving require calls with relative paths, and saves Bootsnap work and
    # RAM, since it does not need to build an index for them.
    # see https://github.com/rails/rails/blob/6-0-stable/railties/CHANGELOG.md#rails-600rc2-july-22-2019
    config.add_autoload_paths_to_load_path = false

    # Settings in config/environments/* take precedence over those specified here.
    # Application configuration can go into files in config/initializers
    # -- all .rb files in that directory are automatically loaded after loading
    # the framework and any gems in your application.
    config.autoload_paths += Dir["#{config.root}/lib"]
    config.eager_load_paths += Dir["#{config.root}/lib"]

    config.middleware.use Rack::Deflater unless Rails.env.development?

    config.i18n.load_path += Dir[Rails.root.join("config/locales/**/*.yml")]

    config.i18n.fallbacks = [:en]

    # Authorization / Authentication exception handling.
    config.action_dispatch.rescue_responses["Pundit::NotAuthorizedError"] = :not_found
    config.action_dispatch.rescue_responses["ApplicationPolicy::NotAuthorizedError"] = :not_found

    # @note [@jeremyf] I have included this to preserve behavior verified in our test suite.  My
    #       plan, however, is to change how we handle authentication and authorization.  In the case
    #       of authorization when we don't have a user (e.g. a non-authenticated request), I would
    #       like to respond with an offer for the user to provide authentication.  However, as of
    #       <2022-02-15 Tue> this is not the case.
    config.action_dispatch.rescue_responses["ApplicationPolicy::UserRequiredError"] = :not_found

    # After-initialize checker to add routes to reserved words
    config.after_initialize do
      # Add routes to reserved words without bypassing routes.eager_load!
      Rails.application.reload_routes! if Rails.application.routes.routes.empty?
      Rails.application.routes.eager_load! if Rails.application.config.eager_load
      top_routes = []
      Rails.application.routes.routes.each do |route|
        route = route.path.spec.to_s
        next if route.starts_with?("/:")

        route = route.split("/")[1]
        route = route.split("(")[0] if route&.include?("(")
        top_routes << route
      end
      ReservedWords.all = [ReservedWords::BASE_WORDS + top_routes].flatten.compact.uniq
    end
  end
end
