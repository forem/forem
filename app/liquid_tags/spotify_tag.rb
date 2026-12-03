class SpotifyTag < LiquidTagBase
  PARTIAL = "liquids/spotify".freeze
  # Spotify share links can carry a locale segment (/intl-de/, /intl-pt-br/),
  # embed codes use /embed/, and older playlist links use /user/<name>/.
  # rubocop:disable Layout/LineLength
  REGISTRY_REGEXP = %r{https?://(?:open\.spotify\.com/)(?:intl-[a-z]{2,3}(?:-[a-z]{2,4})?/)?(?:embed/)?(?:user/[\w.-]+/)?(?<type>track|artist|playlist|album|episode|show)/(?<id>\w{,22})(?:/(?<video>video))?(?:\?si=[\w-]+)?}
  # rubocop:enable Layout/LineLength
  URI_REGEXP = /\A(?:spotify):(?<type>track|artist|playlist|album|episode|show):(?<id>\w{22})\Z/
  # legacy support: spotify:user:<username>:playlist:<id>
  URI_PLAYLIST_REGEXP = /\A(?:spotify):(?:user):(?<username>[a-zA-Z0-9]+):(?<type>playlist):(?<id>\w{22})\Z/
  REGEXP_OPTIONS = [REGISTRY_REGEXP, URI_REGEXP, URI_PLAYLIST_REGEXP].freeze
  TYPE_HEIGHT = {
    track: 80,
    user: 380,
    artist: 380,
    album: 380,
    playlist: 380,
    episode: 232,
    show: 232
  }.freeze
  VIDEO_HEIGHT = 351
  START_TIME_REGEXP = /[?&;]t=(?<seconds>\d+)/

  def initialize(_tag_name, input, _parse_context)
    super
    stripped_input = strip_tags(input)
    @type, @id, video = parse_input(stripped_input)
    @video = video.present? && @type == "episode"
    @start_time = stripped_input[START_TIME_REGEXP, :seconds] if @type == "episode"
    @height = @video ? VIDEO_HEIGHT : TYPE_HEIGHT[@type.to_sym]
  end

  def render(_context)
    ApplicationController.render(
      partial: PARTIAL,
      locals: {
        type: @type,
        id: @id,
        height: @height,
        video: @video,
        start_time: @start_time
      },
    )
  end

  private

  def parse_input(input)
    match = pattern_match_for(input, REGEXP_OPTIONS)
    raise StandardError, I18n.t("liquid_tags.spotify_tag.invalid_spotify_uri") unless match

    [match[:type], match[:id], (match[:video] if match_has_named_capture_group?(match, "video"))]
  end
end

Liquid::Template.register_tag("spotify", SpotifyTag)

UnifiedEmbed.register(SpotifyTag, regexp: SpotifyTag::REGISTRY_REGEXP)
