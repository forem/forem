class GDPRDeleteRequest < ApplicationRecord
  COUNT_CACHE_KEY_PREFIX = "admin/gdpr_delete_requests/count".freeze
  COUNT_CACHE_GENERATION_KEY = "admin/gdpr_delete_requests/count/generation".freeze
  COUNT_CACHE_EXPIRY = 5.minutes
  COUNT_CACHE_RACE_CONDITION_TTL = 10.seconds
  COUNT_CACHE_BUST_ATTEMPTS = 3

  validates :email, :user_id, presence: true

  after_commit :bust_count_cache, on: %i[create destroy]

  def self.table_name_prefix
    "users_"
  end

  def self.cached_count
    Rails.cache.fetch(
      count_cache_key,
      expires_in: COUNT_CACHE_EXPIRY,
      race_condition_ttl: COUNT_CACHE_RACE_CONDITION_TTL,
    ) { uncached { count } }
  end

  def self.count_cache_key
    generation = Rails.cache.fetch(COUNT_CACHE_GENERATION_KEY) { SecureRandom.hex(8) }
    "#{COUNT_CACHE_KEY_PREFIX}/#{generation}"
  end
  private_class_method :count_cache_key

  private

  # Cache stores with failsafes (e.g. RedisCacheStore) return false instead of
  # raising on write errors, so retry the rotation and fall back to deleting the
  # generation key, which forces the next read onto a fresh generation.
  def bust_count_cache
    COUNT_CACHE_BUST_ATTEMPTS.times do
      return if Rails.cache.write(COUNT_CACHE_GENERATION_KEY, SecureRandom.hex(8))
    end
    Rails.cache.delete(COUNT_CACHE_GENERATION_KEY)
  end
end
