# The purpose of this module is provide a common place for logic
# around Markdown processing.
#
# The submodules AllowedTags and AllowedAttributes answer the
# question: What HTML tags and attributes are allowed for what
# contexts?
#
# In performing some analysis, I found that we had at least 5 places
# in our code base that specified AllowedTags and AllowedAttributes.
#
# There should be parity between the name of constants in both
# AllowedTags and AllowedAttributes.  That is to say if one of those
# modules has FEED then the other should have FEED as well.
module MarkdownProcessor
  # A container module for the allowed tags in various rendering
  # contexts.
  module AllowedTags
    FEED = %w[a b blockquote br center cite code col colgroup dd del div dl dt em h1 h2
              h3 h4 h5 h6 i iframe img li ol p pre q small span strong sup table tbody td
              tfoot th thead time tr u ul].freeze

    # In FEED but not PODCAST_SHOW: [iframe]
    # In PODCAST_SHOW but not FEED: []
    PODCAST_SHOW = %w[
      a b blockquote br center cite code col colgroup dd del div dl dt em
      h1 h2 h3 h4 h5 h6 i img li ol p pre q small span strong sup table
      tbody td tfoot th thead time tr u ul
    ].freeze

    # In FEED but not BILLBOARD: [i iframe]
    # In BILLBOARD but not FEED: [abbr add figcaption hr kbd mark rp rt ruby source sub video]
    # In BILLBOARD but not RENDERED_MARKDOWN_SCRUBBER: [div]
    BILLBOARD = %w[a abbr add b blockquote br center cite code col colgroup dd del div dl dt
                   em figcaption h1 h2 h3 h4 h5 h6 hr img kbd li mark ol p pre q rp rt
                   ruby small source span strong sub sup table tbody td tfoot th thead
                   time tr u ul video].freeze

    # In FEED but not RENDERED_MARKDOWN_SCRUBBER: [div i iframe]
    # In RENDERED_MARKDOWN_SCRUBBER but not FEED: [abbr add figcaption hr kbd mark rp rt ruby source sub video]
    RENDERED_MARKDOWN_SCRUBBER = %w[a abbr add b blockquote br center cite code col
                                    colgroup dd del dl dt em figcaption h1 h2 h3 h4 h5
                                    h6 hr img kbd li mark ol p pre q rp rt ruby small
                                    source span strong sub sup svg circle clipPath defs
                                    ellipse feBlend feColorMatrix feComposite feFlood
                                    feOffset filter g line linearGradient path polygon
                                    polyline rect stop title use table tbody td
                                    tfoot th thead time tr u ul video].freeze

    MARKDOWN_PROCESSOR_DEFAULT = %w[a abbr aside b blockquote br code em h1 h2 h3 h4 h5
                                    h6 hr i img kbd li ol p pre small span strong sub
                                    sup u ul].freeze

    # AI chat output can be steered by prompt-injected content, so it must not
    # contain tags that make the browser fetch a URL without a click.
    AI_CHAT = (MARKDOWN_PROCESSOR_DEFAULT - %w[img]).freeze

    MARKDOWN_PROCESSOR_LIMITED = %w[b br code em i p strong u].freeze

    MARKDOWN_PROCESSOR_INLINE_LIMITED = %w[b code em i strong u].freeze

    MARKDOWN_PROCESSOR_LISTINGS = %w[a abbr aside b blockquote br code em h4 h5 h6 hr i
                                     kbd li ol p pre small span strong sub sup u ul].freeze

    SIDEBAR = %w[b br em i p strike strong u].freeze

    BADGE_ACHIEVEMENT_CONTEXT_MESSAGE = %w[a b code em i strong u].freeze

    EMAIL_COMMENT = %w[strong em a p span].freeze

    EMAIL_SURVEY = %w[a b blockquote br code del em i li ol p span strike strong u ul].freeze

    ARTICLE_NOTICE = %w[a b br code del em i li ol p strong u ul].freeze
  end

  # A container module for the allowed attributes in various rendering
  # contexts.
  module AllowedAttributes
    FEED = %w[allow alt class colspan credentialless data-conversation data-lang em height
              href id ref referrerpolicy rel rowspan sandbox size span src start strong
              title value width].freeze

    PODCAST_SHOW = %w[alt class colspan data-conversation data-lang em height href id ref
                      rel rowspan size span src start strong title value width].freeze

    BILLBOARD = %w[alt class height href src width].freeze

    RENDERED_MARKDOWN_SCRUBBER = %w[alt autoplay colspan controls cx cy d data-alert
                                    data-alert-label data-conversation
                                    data-lang data-gif-video data-no-instant data-url fill
                                    height href id loop muted name playsinline points preload
                                    poster r ref rel rowspan rx ry span src start stroke
                                    stroke-linecap stroke-linejoin stroke-width title type
                                    value viewBox width x1 x2 xmlns y1 y2].freeze

    MARKDOWN_PROCESSOR = %w[alt href src].freeze

    AI_CHAT = %w[href].freeze

    BADGE_ACHIEVEMENT_CONTEXT_MESSAGE = %w[href name].freeze

    EMAIL_COMMENT = %w[href].freeze

    EMAIL_SURVEY = %w[href rel target].freeze

    ARTICLE_NOTICE = %w[href].freeze
  end
end
