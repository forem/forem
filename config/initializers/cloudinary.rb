Cloudinary.config do |config|
  config.cloud_name = ApplicationConfig["CLOUDINARY_CLOUD_NAME"]
  config.api_key = ApplicationConfig["CLOUDINARY_API_KEY"]
  config.api_secret = ApplicationConfig["CLOUDINARY_API_SECRET"]
  # Default to false when unset so Cloudinary 2.x (where nil defaults to true) preserves v1.x scheme
  config.secure = ApplicationConfig["CLOUDINARY_SECURE"] || false
  # Disable Cloudinary 2.x SDK analytics query parameter (?_a=...) to preserve stable delivery URLs
  config.analytics = false
end
