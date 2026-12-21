class FlareTag
  FLARE_TAG_IDS_HASH = Tag.where(name: Constants::Tags::FLARE_TAG_NAMES).pluck(:name, :id).to_h.freeze
  TAG_ATTRIBUTES = %i[name bg_color_hex text_color_hex].freeze
  TAGS_CACHE_KEY_PREFIX = "flare_tags_by_id/v1".freeze
  TAGS_MEMORY_TTL = 5.minutes
  TAGS_REDIS_TTL = 1.hour
  private_constant :TAGS_CACHE_KEY_PREFIX, :TAGS_MEMORY_TTL, :TAGS_REDIS_TTL

  # Resolves the flare tag of every article with a single tags query instead of
  # one per article. Returns { article_id => tag }, omitting articles without one.
  def self.tags_by_article_id(articles, except_tag = nil)
    flare_map = FLARE_TAG_IDS_HASH
    return {} if flare_map.empty?

    tag_ids = nil
    allowed_names = flare_tag_names_for(flare_map)
    except_str = except_tag.is_a?(String) || except_tag.nil? ? except_tag : except_tag.to_s

    articles.each do |article|
      resolved_id = resolve_article_tag_id(article, except_str, flare_map, allowed_names)
      next unless resolved_id

      tag_ids ||= {}
      tag_ids[article.id] = resolved_id
    end
    return {} unless tag_ids

    tags = tags_by_id
    tag_ids.each_with_object({}) do |(article_id, resolved_id), result|
      tag = tags[resolved_id]
      result[article_id] = tag if tag
    end
  end

  # Every flare tag, cached across requests in MemoryFirstCache (bounded 13-tag global set)
  # and memoized per request in RequestStore so story lists share zero-SQL L1 hits.
  def self.tags_by_id
    ids = FLARE_TAG_IDS_HASH.values
    return {} if ids.empty?

    RequestStore.fetch([:flare_tags_by_id, ids]) do
      cached_tag_rows(ids).each_with_object({}) do |(id, name, bg, text), tags|
        tags[id] = Tag.instantiate("id" => id, "name" => name, "bg_color_hex" => bg, "text_color_hex" => text)
      end
    end
  end

  def self.bust_tags_cache
    ids = FLARE_TAG_IDS_HASH.values
    RequestStore.store.delete([:flare_tags_by_id, ids])
    MemoryFirstCache.delete("#{TAGS_CACHE_KEY_PREFIX}:#{ids.uniq.sort.join(',')}") if ids.any?
  end

  def self.cached_tag_rows(ids)
    loader = -> { Tag.uncached { Tag.where(id: ids).pluck(:id, *TAG_ATTRIBUTES) } }
    return loader.call if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    key = "#{TAGS_CACHE_KEY_PREFIX}:#{ids.uniq.sort.join(',')}"
    MemoryFirstCache.fetch(key, memory_expires_in: TAGS_MEMORY_TTL, redis_expires_in: TAGS_REDIS_TTL, &loader)
  end
  private_class_method :cached_tag_rows

  def self.flare_tag_names_for(flare_map)
    if flare_map.equal?(@cached_flare_map)
      @cached_flare_tag_names
    else
      @cached_flare_map = flare_map
      @cached_flare_tag_names = flare_map.keys.freeze
    end
  end
  private_class_method :flare_tag_names_for

  def self.resolve_tag_id_for(article, except_tag = nil)
    flare_map = FLARE_TAG_IDS_HASH
    return if flare_map.empty?

    except_str = except_tag.is_a?(String) || except_tag.nil? ? except_tag : except_tag.to_s
    resolve_article_tag_id(article, except_str, flare_map, flare_tag_names_for(flare_map))
  end

  def self.resolve_article_tag_id(article, except_tag, flare_map, allowed_names)
    return legacy_tag_id_for(article, except_tag, flare_map) unless article.respond_to?(:cached_tag_list)

    raw_tags = article.cached_tag_list
    return if raw_tags.blank?
    return legacy_tag_id_for(article, except_tag, flare_map) unless raw_tags.is_a?(String)

    matched_name = ForemNative.match_first_flare_tag(raw_tags, allowed_names)
    return if matched_name == false
    return legacy_tag_id_for(article, except_tag, flare_map) if matched_name.nil?

    flare_map[matched_name] if matched_name != except_tag
  end
  private_class_method :resolve_article_tag_id

  def self.legacy_tag_id_for(article, except_tag, flare_map)
    target = article.respond_to?(:cached_tag_list_array) ? article : article.decorate
    tag_name, tag_id = flare_map.slice(*target.cached_tag_list_array).first
    tag_id if tag_name && tag_name != except_tag
  end
  private_class_method :legacy_tag_id_for

  def initialize(article, except_tag = nil)
    @article = if article.respond_to?(:cached_tag_list) || article.respond_to?(:cached_tag_list_array)
                 article
               else
                 article.decorate
               end
    @except_tag = except_tag
  end

  def tag
    @tag ||= if tag_id
               self.class.tags_by_id[tag_id]
             end
  end

  def tag_hash
    tag&.slice(*TAG_ATTRIBUTES)
  end

  def tag_id
    self.class.resolve_tag_id_for(article, except_tag)
  end

  private

  attr_reader :article, :except_tag
end
