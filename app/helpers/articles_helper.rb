module ArticlesHelper
  MOBILE_INLINE_AUTHOR_NAME_MAX_LENGTH = 18

  def stack_mobile_article_actions?(user, organization)
    organization.present? || user&.name.to_s.length > MOBILE_INLINE_AUTHOR_NAME_MAX_LENGTH
  end

  def should_show_latest_spam_suppression?(stories)
    return false if user_signed_in?
    return false unless stories.size > 1

    params[:timeframe] == Timeframe::LATEST_TIMEFRAME
  end

  def sort_options
    [
      [I18n.t("helpers.articles_helper.recently_created"), "creation-desc"],
      [I18n.t("helpers.articles_helper.recently_published"), "published-desc"],
      [I18n.t("helpers.articles_helper.most_views"), "views-desc"],
      [I18n.t("helpers.articles_helper.most_reactions"), "reactions-desc"],
      [I18n.t("helpers.articles_helper.most_comments"), "comments-desc"],
    ]
  end

  def has_vid?(article)
    return false if article.processed_html.blank?

    article.processed_html.include?("youtube.com/embed/") ||
      article.processed_html.include?("player.vimeo.com") ||
      article.processed_html.include?("clips.twitch.tv/embed") ||
      comments_include_youtube?(article)
  end

  def image_tag_or_inline_svg_tag(service_name, width: nil, height: nil)
    name = "#{service_name}.svg"

    if internal_navigation?
      image_tag(name, class: "icon-img", alt: "#{service_name} logo", width: width, height: height)
    else
      inline_svg_tag(
        name,
        class: "icon-img",
        aria: true,
        title: I18n.t("helpers.articles_helper.logo", service_name: service_name),
        width: width,
        height: height,
      )
    end
  end

  def should_show_updated_on?(article)
    article.edited_at.present? &&
      article.published &&
      !article.published_from_feed &&
      article.published_at.present? &&
      article.edited_at > article.published_at
  end

  def should_show_crossposted_on?(article)
    article.canonical_url ||
      (article.crossposted_at &&
      article.published_from_feed &&
      article.published &&
      article.published_at &&
      article.feed_source_url.present?)
  end

  def crossposted_originally_published_at(article)
    return article.originally_published_at if article.originally_published_at.present?
    return unless article.crossposted_at.present? && article.published_at.present?
    return if article.scheduled? || article.published_at >= article.crossposted_at

    article.published_at
  end

  def get_host_without_www(url)
    host = ForemNative.host_without_www(url) || legacy_host_without_www(url)
    host == "medium.com" ? "Medium" : host
  end

  # Handles the URLs ForemNative declines (non-ASCII text, userinfo, IP literals, ...).
  def legacy_host_without_www(url)
    url = url.strip
    url = "http://#{url}" if Addressable::URI.parse(url).scheme.nil?
    Addressable::URI.parse(url).host.downcase.delete_prefix("www.")
  end
  private :legacy_host_without_www

  def utc_iso_timestamp(timestamp)
    timestamp&.utc&.iso8601
  end

  def active_threads(...)
    Articles::ActiveThreadsQuery.call(...)
  end

  def comment_cue_message(count)
    count = count.to_i
    bucket = if count.zero?
               :zero
             elsif count <= 10
               :few
             else
               :many
             end
    t("views.articles.comment_cue.#{bucket}")
  end

  # Sanitizing an article body for RSS uses a single-pass ForemNative Rust kernel that
  # strips `.highlight__panel` subtrees and applies FeedMarkdownScrubber without Nokogiri
  # or Loofah DOM parses, falling back to `sanitize(article.plain_html, ...)` for
  # out-of-domain HTML. Non-empty bodies are cached per distinct body via fetch_multi
  # while empty bodies return "" directly.
  def feed_item_descriptions(articles, **sanitize_options)
    return {} if articles.blank?

    keys_by_article_id, articles_by_key, result = partition_feed_description_keys(articles)
    return result if articles_by_key.empty?

    use_native = standard_feed_sanitizer?(sanitize_options)
    descriptions = Rails.cache.fetch_multi(*articles_by_key.keys, expires_in: 6.hours) do |key|
      article = articles_by_key[key]
      (use_native && ForemNative.sanitize_feed_html(article.processed_html.to_s)) ||
        sanitize(article.plain_html, **sanitize_options).to_str
    end

    keys_by_article_id.each do |article_id, key|
      result[article_id] = descriptions[key]
    end
    result
  end

  # Builds the /api/v0/articles index payload directly as Hashes so Jbuilder avoids
  # hundreds of ActionView partial lookups and DSL allocations per page.
  def api_articles_index_payload(articles)
    return [] if articles.blank?

    flare_tags = FlareTag.tags_by_article_id(articles)
    articles.map { |article| api_article_index_entry(article, flare_tags[article.id]) }
  end

  private

  def api_article_index_entry(article, flare_tag)
    article_url = article.url
    reactions = article.public_reactions_count
    canonical = article.canonical_url.present? ? article.canonical_url.to_s.strip : article_url

    entry = {
      "type_of" => "article", "id" => article.id, "title" => article.title,
      "description" => article.description, "readable_publish_date" => article.readable_publish_date,
      "slug" => article.slug, "path" => article.path, "url" => article_url,
      "comments_count" => article.comments_count, "public_reactions_count" => reactions,
      "collection_id" => article.collection_id, "published_timestamp" => article.published_timestamp,
      "language" => article.language, "subforem_id" => article.subforem_id,
      "ai_disclosure_level" => article.ai_disclosure_level,
      "ai_disclosure_label" => article.ai_disclosure_label,
      "positive_reactions_count" => reactions,
      "cover_image" => article.main_image.present? ? cloud_cover_url(article.main_image) : nil,
      "social_image" => article_social_image_url(article), "canonical_url" => canonical,
      "created_at" => utc_iso_timestamp(article.created_at),
      "edited_at" => utc_iso_timestamp(article.edited_at),
      "crossposted_at" => utc_iso_timestamp(article.crossposted_at),
      "published_at" => utc_iso_timestamp(article.published_at),
      "last_comment_at" => utc_iso_timestamp(article.last_comment_at),
      "reading_time_minutes" => article.reading_time,
      "tag_list" => article.cached_tag_list_array, "tags" => article.cached_tag_list,
      "user" => api_article_user_hash(article.user)
    }
    if (org = article.organization)
      entry["organization"] = {
        "name" => org.name, "username" => org.username, "slug" => org.slug,
        "profile_image" => org.profile_image_url_for(length: 640),
        "profile_image_90" => org.profile_image_url_for(length: 90)
      }
    end
    if flare_tag
      entry["flare_tag"] = {
        "name" => flare_tag.name, "bg_color_hex" => flare_tag.bg_color_hex,
        "text_color_hex" => flare_tag.text_color_hex
      }
    end
    entry
  end

  def api_article_user_hash(user)
    {
      "name" => user.name, "username" => user.username,
      "twitter_username" => user.twitter_username, "github_username" => user.github_username,
      "user_id" => user.id, "website_url" => user.processed_website_url,
      "profile_image" => user.profile_image_url_for(length: 640),
      "profile_image_90" => user.profile_image_url_for(length: 90)
    }
  end

  def comments_include_youtube?(article)
    # Comment trees already loaded for this render hold every comment the page shows, so check them in memory
    loaded_trees = article.loaded_comment_trees
    return loaded_trees.any? { |tree| comment_tree_includes_youtube?(tree) } if loaded_trees.any?
    return false if article.displayed_comments_count.to_i.zero? && article.comments_count.to_i.zero?

    article.comments_blob.include?("youtube")
  end

  def comment_tree_includes_youtube?(tree)
    tree.any? do |comment, sub_comments|
      comment_has_youtube_markdown?(comment) ||
        (sub_comments.present? && comment_tree_includes_youtube?(sub_comments))
    end
  end

  def comment_has_youtube_markdown?(comment)
    if comment.has_attribute?(:body_markdown)
      comment.body_markdown.to_s.include?("youtube")
    elsif comment.has_attribute?(:has_youtube_markdown)
      ActiveModel::Type::Boolean.new.cast(comment[:has_youtube_markdown]) == true
    else
      false
    end
  end

  def standard_feed_sanitizer?(sanitize_options)
    scrubber = sanitize_options[:scrubber]
    scrubber.instance_of?(FeedMarkdownScrubber) &&
      scrubber.tags == MarkdownProcessor::AllowedTags::FEED &&
      scrubber.attributes == MarkdownProcessor::AllowedAttributes::FEED &&
      (sanitize_options.keys - %i[tags attributes scrubber]).empty?
  end

  def partition_feed_description_keys(articles)
    keys_by_article_id = {}
    articles_by_key = {}
    result = {}

    articles.each do |article|
      html = article.processed_html.to_s
      if html.empty?
        result[article.id] = ""
        next
      end

      key = "rss_feed_description/v1/#{Digest::MD5.hexdigest(html)}"
      keys_by_article_id[article.id] = key
      articles_by_key[key] ||= article
    end

    [keys_by_article_id, articles_by_key, result]
  end
end
