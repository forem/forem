class AgentSession < ApplicationRecord
  TOOL_NAMES = %w[antigravity_cli claude_code codex gemini_cli github_copilot opencode pi].freeze
  MAX_CURATED_DATA_SIZE = 10.megabytes
  RAW_FILE_RETENTION_DAYS = 90

  belongs_to :user, counter_cache: true

  validates :title, presence: true, length: { maximum: 200 }
  validates :tool_name, presence: true, inclusion: { in: TOOL_NAMES }
  validates :slug, uniqueness: true, format: { with: /\A[0-9a-z\-_]+\z/ }, allow_nil: true

  validate :data_has_messages
  validate :data_not_too_large
  validate :s3_key_format_and_ownership

  before_validation :strip_null_bytes
  before_validation :generate_slug
  before_validation :assign_message_indices
  after_destroy :delete_s3_object

  scope :published, -> { where(published: true) }

  # Postgres jsonb rejects \u0000 ("cannot be converted to text"), and raw
  # tool output (e.g. `find -print0`, binary file reads) can contain it.
  def self.strip_null_bytes(value)
    case value
    when String then value.include?("\u0000") ? value.delete("\u0000") : value
    when Hash then strip_null_bytes_hash(value)
    when Array then strip_null_bytes_array(value)
    else value
    end
  end

  def self.strip_null_bytes_hash(hash)
    result = nil
    idx = 0
    hash.each do |key, val|
      new_key = strip_null_bytes(key)
      new_val = strip_null_bytes(val)
      if result
        result[new_key] = new_val
      elsif !new_key.equal?(key) || !new_val.equal?(val)
        result = copy_hash_prefix(hash, idx)
        result[new_key] = new_val
      end
      idx += 1
    end
    result || hash
  end
  private_class_method :strip_null_bytes_hash

  def self.copy_hash_prefix(hash, count)
    result = {}
    i = 0
    hash.each do |key, val|
      break if i == count

      result[key] = val
      i += 1
    end
    result
  end
  private_class_method :copy_hash_prefix

  def self.strip_null_bytes_array(array)
    result = nil
    i = 0
    len = array.length
    while i < len
      el = array[i]
      new_el = strip_null_bytes(el)
      if result
        result << new_el
      elsif !new_el.equal?(el)
        result = array[0, i]
        result << new_el
      end
      i += 1
    end
    result || array
  end
  private_class_method :strip_null_bytes_array

  def messages
    curated_data.fetch("messages", [])
  end

  def curated_messages
    ci = curated_data.dig("metadata", "curated_indices")
    return messages unless ci.is_a?(Array) && ci.any?

    curated_set = ci.to_set(&:to_i)
    messages.select { |m| curated_set.include?(m["index"].to_i) }
  end

  def curated_messages_in_range(range)
    messages.select { |m| range.cover?(m["index"].to_i) }
  end

  def find_slice(name)
    slices.detect { |s| s["name"].to_s.downcase == name.to_s.downcase }
  end

  def messages_for_slice(name)
    slice = find_slice(name)
    return [] unless slice

    indices = (slice["indices"] || []).to_set(&:to_i)
    messages.select { |m| indices.include?(m["index"].to_i) }
  end

  def metadata
    curated_data.fetch("metadata", {})
  end

  def total_messages
    curated_data.dig("metadata", "total_messages") || messages.size
  end

  def redactions
    session_metadata&.dig("redactions") || []
  end

  def total_redactions
    redactions.sum { |r| r["count"].to_i }
  end

  def curated_count
    curated_messages.size
  end

  def to_param
    slug || id.to_s
  end

  def s3_session?
    s3_key.present?
  end

  def raw_file_available?
    s3_key.present? && created_at > RAW_FILE_RETENTION_DAYS.days.ago
  end

  private

  def strip_null_bytes
    strip_attribute_null_bytes(:title, :title=)
    strip_attribute_null_bytes(:curated_data, :curated_data=)
    strip_attribute_null_bytes(:session_metadata, :session_metadata=)
    strip_attribute_null_bytes(:slices, :slices=)
  end

  def strip_attribute_null_bytes(getter, setter)
    current = public_send(getter)
    cleaned = self.class.strip_null_bytes(current)
    public_send(setter, cleaned) unless cleaned.equal?(current)
  end

  def generate_slug
    return if slug.present?
    return if title.blank?

    truncated = title.length > 100 ? title[0..100].split[0...-1].join(" ") : title
    base = Sterile.sluggerize(truncated)
    self.slug = "#{base}-#{SecureRandom.alphanumeric(6).downcase}"
  end

  # Curation, slices, and embeds address messages by "index". The browser
  # parsers set it, but sessions submitted pre-normalized via the API
  # (e.g. Antigravity CLI through MCP) often omit it.
  def assign_message_indices
    msgs = curated_data.is_a?(Hash) ? curated_data["messages"] : nil
    return unless msgs.is_a?(Array)

    msgs.each_with_index { |msg, i| msg["index"] ||= i if msg.is_a?(Hash) }
  end

  def data_has_messages
    return if curated_data.blank? || curated_data == {}

    messages_data = curated_data["messages"]
    return if messages_data.is_a?(Array)

    errors.add(:curated_data, "must contain a messages array")

    # Sessions with just s3_key and no curated_data yet (draft state) are valid
  end

  def data_not_too_large
    return if curated_data.blank? || curated_data == {}

    return unless curated_data.to_json.bytesize > MAX_CURATED_DATA_SIZE

    errors.add(:curated_data, "is too large (max #{MAX_CURATED_DATA_SIZE / 1.megabyte}MB)")
  end

  def delete_s3_object
    return unless s3_key.present? && AgentSessions::S3Storage.enabled?

    AgentSessions::S3Storage.delete(s3_key)
  end

  def s3_key_format_and_ownership
    return if s3_key.blank?

    return if AgentSessions::S3Storage.valid_key_for_user?(s3_key, user_id)

    errors.add(:s3_key, "is invalid or does not belong to this user")
  end
end
