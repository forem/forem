# Be sure to restart your server when you modify this file.

# Configure sensitive parameters which will be filtered from the log file.
Rails.application.config.filter_parameters += %i[
  password passw secret token jwt _key crypt salt certificate otp ssn continuation
  cf-turnstile-response h-captcha-response semantic_embedding
]
Rails.application.config.filter_parameters += [/\Auser_ids\z/, /\Auser_identifiers\z/]
