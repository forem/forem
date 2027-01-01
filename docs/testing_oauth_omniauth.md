# Testing OAuth and OmniAuth flows

Forem configures OmniAuth in `config/initializers/devise.rb`. Each provider has a setup lambda (`GITHUB_OMNIAUTH_SETUP`, `GOOGLE_OAUTH2_OMNIAUTH_SETUP`, `FACEBOOK_OMNIAUTH_SETUP`, `APPLE_OMNIAUTH_SETUP`) that reads its credentials from `Settings::Authentication`.

## Unit and request specs

`spec/support/omniauth_helpers.rb` already stubs `OmniAuth.config.mock_auth`. That is the right tool for most specs, but it skips the real HTTP redirect, token exchange, and userinfo fetch.

## Testing the real handshake

To exercise the full OAuth round trip locally or in E2E/CI, you normally need to register an OAuth app with each provider and get past their bot checks. Instead, you can point OmniAuth at [Mockatoo](https://mockatoo.globalunderdog.com/docs/rails), a hosted mock OAuth server.

Hosted mock credentials:

- `client_id`: `mockatoo`
- `client_secret`: `mockatoo-secret`

Gate the override on the Rails environment so production behavior never changes:

```ruby
GITHUB_OMNIAUTH_SETUP = lambda do |env|
  strategy = env["omniauth.strategy"]
  strategy.options[:client_id] = Settings::Authentication.github_key
  strategy.options[:client_secret] = Settings::Authentication.github_secret

  if Rails.env.development? || Rails.env.test?
    strategy.options[:client_id] = "mockatoo"
    strategy.options[:client_secret] = "mockatoo-secret"
    strategy.options[:client_options].merge!(
      site: "https://app.mockatoo.globalunderdog.com/github/api/v3",
      authorize_url: "https://app.mockatoo.globalunderdog.com/github/login/oauth/authorize",
      token_url: "https://app.mockatoo.globalunderdog.com/github/login/oauth/access_token",
    )
  end
end
```

Facebook follows the same pattern inside `FACEBOOK_OMNIAUTH_SETUP`:

```ruby
if Rails.env.development? || Rails.env.test?
  strategy.options[:client_id] = "mockatoo"
  strategy.options[:client_secret] = "mockatoo-secret"
  strategy.options[:client_options].merge!(
    site: "https://app.mockatoo.globalunderdog.com/facebook/graph",
    authorize_url: "https://app.mockatoo.globalunderdog.com/facebook/dialog/oauth",
    token_url: "https://app.mockatoo.globalunderdog.com/facebook/graph/oauth/access_token",
  )
end
```

## Endpoints

| Provider | `site` | `authorize_url` | `token_url` |
| --- | --- | --- | --- |
| GitHub | `https://app.mockatoo.globalunderdog.com/github/api/v3` | `https://app.mockatoo.globalunderdog.com/github/login/oauth/authorize` | `https://app.mockatoo.globalunderdog.com/github/login/oauth/access_token` |
| Google (`google_oauth2`) | `https://app.mockatoo.globalunderdog.com/google` | `https://app.mockatoo.globalunderdog.com/google/o/oauth2/v2/auth` | `https://app.mockatoo.globalunderdog.com/google/token` |
| Facebook | `https://app.mockatoo.globalunderdog.com/facebook/graph` | `https://app.mockatoo.globalunderdog.com/facebook/dialog/oauth` | `https://app.mockatoo.globalunderdog.com/facebook/graph/oauth/access_token` |

### Google needs extra work

For Google, also set `skip_jwt: true`. `omniauth-google-oauth2` hardcodes its userinfo and tokeninfo URLs and validates the ID token issuer against `accounts.google.com`, so it can't talk to a mock server as is. The Rails example subclasses the strategy, fetches `#{options.client_options[:site]}/v1/userinfo`, and returns `{}` from `token_info`.

## More

- [Mockatoo Rails guide](https://mockatoo.globalunderdog.com/docs/rails)
- [Rails + OmniAuth example app](https://github.com/mockatoo/examples/tree/main/omniauth-rails)
