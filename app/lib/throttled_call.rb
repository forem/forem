class ThrottledCall
  KEY_TEMPLATE = "throttled_call.%<key>s".freeze

  # Executes the provided block and then blocks its execution for the provided
  # time interval
  #
  # @param key [String, Symbol] used for generating the Redis cache key
  # @param throttle_for [ActiveSupport::Duration] blocking time interval
  # @param memory_expires_in [ActiveSupport::Duration, nil] optional in-process L1 TTL via
  #   MemoryFirstCache to skip per-request Redis round-trips on high-frequency throttles
  def self.perform(key, throttle_for:, memory_expires_in: nil, &block)
    namespaced_key = format(KEY_TEMPLATE, key: key)
    if memory_expires_in&.positive? && throttle_for&.positive? && !Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
      perform_with_memory_cache(namespaced_key, throttle_for, memory_expires_in, &block)
    else
      Rails.cache.fetch(namespaced_key, expires_in: throttle_for) do
        yield if block_given?
        Time.current.to_f + throttle_for.to_f
      end
    end
    true
  end

  def self.perform_with_memory_cache(key, throttle_for, memory_expires_in)
    now = Time.current.to_f
    ttl = [memory_expires_in.to_f, throttle_for.to_f].min
    cached = MemoryFirstCache.fetch(key, memory_expires_in: ttl, redis_expires_in: throttle_for) do
      yield if block_given?
      Time.current.to_f + throttle_for.to_f
    end
    return unless cached.is_a?(Numeric) && cached <= now

    shared = Rails.cache.read(key)
    if shared.nil? || (shared.is_a?(Numeric) && shared <= now)
      yield if block_given?
      deadline = Time.current.to_f + throttle_for.to_f
      MemoryFirstCache.write(key, deadline, memory_expires_in: ttl, redis_expires_in: throttle_for)
    elsif shared.is_a?(Numeric)
      # Refresh only L1; rewriting L2 with a relative TTL would extend the shared expiry
      MemoryFirstCache.__send__(:memory_store)
        .write(MemoryFirstCache.__send__(:memory_key_for, key), shared, expires_in: [ttl, shared - now].min)
    end
  end
  private_class_method :perform_with_memory_cache
end
