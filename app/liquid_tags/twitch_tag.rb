class TwitchTag < LiquidTagBase
  PARTIAL = "liquids/twitch".freeze
  REGISTRY_REGEXP = %r{
    \Ahttps?://(?:
      (?:(?:www|m)\.)?twitch\.tv/(?:videos/\d+|[a-zA-Z0-9_]+/clip/[a-zA-Z0-9_-]+)
      |
      # Also matches the bare clips.twitch.tv/embed path, which kind_and_id_for
      # resolves through the clip query param.
      clips\.twitch\.tv/(?:embed\?(?:[^&\#]*&(?:amp;)?)*clip=)?[a-zA-Z0-9_-]+
      |
      player\.twitch\.tv/\?(?:[^&\#]*&(?:amp;)?)*video=\d+
    )
  }x
  VALID_VIDEO_REGEXP = /\A(?<video_id>\d+)\z/
  VALID_CLIP_REGEXP = /\A(?<clip_slug>[a-zA-Z0-9_-]{1,100})\z/
  VALID_TIME_REGEXP = /\A(?=\d)(?:\d+h)?(?:\d+m)?(?:\d+s)?\z/

  def initialize(_tag_name, input, _parse_context)
    super
    @url = parsed_input(CGI.unescape_html(strip_tags(input)))
    @width = 710
    @height = 399
  end

  def render(_context)
    ApplicationController.render(
      partial: PARTIAL,
      locals: {
        url: @url,
        width: @width,
        height: @height
      },
    )
  end

  private

  # The `parsed_input` method handles two Twitch Liquid Tag use-cases:
  # `{% twitch <video_id or clip_slug> %}`
  # `{% embed <url> %}`
  #
  # The iframe src for a video is different from that for a clip.
  #
  # A bare token is a video id when it is all digits and a clip slug
  # otherwise. Anything else has to be a Twitch url, which is checked against
  # REGISTRY_REGEXP and then read with a url parser so the order of the query
  # params does not matter.

  def parsed_input(input)
    return parsed_token(input) unless input.match?(%r{\Ahttps?://}i)

    raise invalid_input_error unless input.match?(REGISTRY_REGEXP)

    uri = Addressable::URI.parse(input)
    query = uri.query_values || {}
    kind, id = kind_and_id_for(uri, query)
    raise invalid_input_error unless id

    return player_url(id, query["t"] || query["time"]) if kind == :video

    clip_url(id)
  rescue Addressable::URI::InvalidURIError
    raise invalid_input_error
  end

  def parsed_token(input)
    token = input.split("&")[0].to_s.strip # prevent param injection

    if (match = token.match(VALID_VIDEO_REGEXP))
      player_url(match[:video_id])
    elsif (match = token.match(VALID_CLIP_REGEXP))
      clip_url(match[:clip_slug])
    else
      raise invalid_input_error
    end
  end

  def kind_and_id_for(uri, query)
    segments = uri.path.to_s.split("/").reject(&:empty?)

    case uri.host.to_s.downcase
    when "player.twitch.tv"
      [:video, video_id_from(query["video"])]
    when "clips.twitch.tv"
      slug = segments.first == "embed" ? query["clip"] : segments.first
      [:clip, clip_slug_from(slug)]
    else
      return [:video, video_id_from(segments[1])] if segments.first == "videos"

      [:clip, clip_slug_from(segments[2])]
    end
  end

  def video_id_from(value)
    value if value.to_s.match?(VALID_VIDEO_REGEXP)
  end

  def clip_slug_from(value)
    value if value.to_s.match?(VALID_CLIP_REGEXP)
  end

  def invalid_input_error
    StandardError.new(I18n.t("liquid_tags.twitch_tag.invalid_twitch_id"))
  end

  def clip_url(id)
    "https://clips.twitch.tv/embed?clip=#{id}&parent=#{parent_url}&autoplay=false"
  end

  def player_url(id, time = nil)
    url = "https://player.twitch.tv/?video=#{id}&parent=#{parent_url}&autoplay=false"
    url += "&time=#{time}" if time.to_s.match?(VALID_TIME_REGEXP)
    url
  end

  def parent_url
    Settings::General.app_domain.split(":")[0]
  end
end

Liquid::Template.register_tag("twitch", TwitchTag)

UnifiedEmbed.register(TwitchTag, regexp: TwitchTag::REGISTRY_REGEXP)
