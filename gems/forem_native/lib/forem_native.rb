require_relative "forem_native/version"
require_relative "forem_native/builder"

# `ForemNative` provides in-process Rust acceleration (via `magnus` + `rb-sys`)
# for CPU-bound and allocation-heavy operations in Forem.
#
# In production, CI, and local development, it loads either the platform-compiled
# shared library (`forem_native/forem_native.{so,bundle}` from `Containerfile` /
# `rake forem_native:compile`) or the committed precompiled platform binary
# (`forem_native/{arm64-darwin,x86_64-darwin,x86_64-linux,aarch64-linux}/forem_native.{so,bundle}`),
# and automatically compiles via `cargo` on first load if neither is staged yet.
module ForemNative
  LATEST_NATIVE_SYMBOL = :serialize_homepage_articles_v2_json

  # Lightweight wrapper for JSON already serialized by a ForemNative streaming kernel
  # so helpers like `ApplicationHelper#structured_data_json` can emit it verbatim without
  # re-encoding, while plain String inputs continue to be JSON-quoted as strings.
  class PreEncodedJson
    attr_reader :json

    def initialize(json)
      @json = json
    end

    def to_s
      @json
    end
    alias to_str to_s
  end
  PROFILE_AVATAR_PALETTE_KEYS = %i[bg halo sparkle shadow body shirt trim accent cheek].freeze
  PROFILE_AVATAR_STYLE_KEYS = %i[
    backdrop outfit arm head topper eyes accessory cheeks mouth
  ].freeze
  @native_loaded = false

  class << self
    def load_native!
      return true if @native_loaded && defined?(Native) && Native.respond_to?(LATEST_NATIVE_SYMBOL)

      # 1. If a local `cargo build --release` has already produced an up-to-date artifact in
      #    `target/release` (and no fresh staged/precompiled binary is present yet), stage it.
      if ENV["FOREM_NATIVE_SKIP_BUILD"] != "1" &&
          !Builder.fresh_binary_exists?(LATEST_NATIVE_SYMBOL) &&
          Builder.binary_exports_symbol?(Builder.cargo_artifact_path, LATEST_NATIVE_SYMBOL)
        Builder.install_built_artifact!
      end

      # 2. Try loading an already-staged local/Containerfile build or precompiled platform binary
      #    that exports `LATEST_NATIVE_SYMBOL` (checked before `require` so a stale binary is
      #    never cached in `$LOADED_FEATURES` / `dlopen` prior to auto-compilation).
      if require_candidate_binary(require_symbol: LATEST_NATIVE_SYMBOL)
        @native_loaded = true
        return true
      end

      # 3. If no up-to-date binary is present on disk yet and `cargo` is available, compile the
      #    Rust workspace automatically and load the freshly staged build.
      if Builder.compile! && require_fresh_staged_binary(require_symbol: LATEST_NATIVE_SYMBOL)
        @native_loaded = true
        return true
      end

      raise LoadError,
            "Failed to load up-to-date ForemNative Rust extension (requiring #{LATEST_NATIVE_SYMBOL}) " \
            "for #{RUBY_PLATFORM}. Run `bundle exec rake forem_native:compile` or ensure `cargo` is installed."
    end

    # Returns true when the compiled Rust `magnus` extension is loaded and active.
    def available?
      @native_loaded && defined?(Native) ? true : false
    end
    alias native_available? available?
    alias native_loaded? available?

    # Counts word tokens matching `content.to_s.split(/\W+/).count`.
    def split_word_count(content)
      Native.split_word_count(content.to_s)
    end

    # Calculates article reading time in minutes matching
    # `(content.to_s.split(/\W+/).count / 275.0).ceil`.
    def calculate_reading_time(content)
      Native.calculate_reading_time(content.to_s)
    end

    # Scales a strict `#rrggbb` hex color, matching `Color::CompareHex#brightness`.
    # Returns nil for anything outside that domain (malformed hexes, negative or
    # non-finite channels) so `Color::CompareHex#brightness` can handle those
    # edge cases via its private `legacy_brightness` method.
    def color_brightness(hex, amount = 1, only_values: false)
      return unless hex.is_a?(String) && hex.encoding.ascii_compatible?

      native_amount = native_float(amount)
      return unless native_amount

      Native.color_brightness(hex, native_amount, only_values ? true : false)
    end

    # Finds the first seven-character brightness variant for `Color::CompareHex#accent`.
    # Returns nil outside the strict hex and finite numeric domain so the helper can use
    # its private `legacy_accent` implementation for Ruby's edge-case semantics.
    def color_accent(hex, amount = 1)
      return unless hex.is_a?(String) && hex.encoding.ascii_compatible?

      native_amount = native_float(amount)
      return unless native_amount

      Native.color_accent(hex, native_amount)
    end

    # Formats a strict `#rrggbb` hex color as `rgba(r, g, b, a)`, matching
    # `Color::CompareHex#opacity`. Returns nil for malformed hexes and for alphas
    # that would need `%.2f` rounding (anything beyond two decimals, non-finite,
    # Rational, ...) so `Color::CompareHex#opacity` can use its private `legacy_opacity`.
    def color_opacity(hex, alpha = 0.0)
      return unless hex.is_a?(String) && hex.encoding.ascii_compatible?

      native_alpha = native_float(alpha)
      return unless native_alpha

      Native.color_opacity(hex, native_alpha)
    end

    # Rewrites `[text](url)` links as `<a>` tags on 16+ space / 4+ tab indented list lines,
    # matching `MarkdownProcessor::Parser#convert_deeply_nested_links_to_html`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so the
    # parser's private `legacy_convert_deeply_nested_links_to_html` keeps Ruby's semantics.
    def convert_deeply_nested_links_to_html(content)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8

      Native.convert_deeply_nested_links_to_html(content)
    end

    # Wraps fenced code blocks and inline code spans in `{% raw %}` tags (neutralizing any
    # raw tags inside them), matching `MarkdownProcessor::Parser#escape_liquid_tags_in_codeblock`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so the
    # parser's private `legacy_escape_liquid_tags_in_codeblock` keeps Ruby's semantics.
    def escape_liquid_tags_in_codeblock(content)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8

      Native.escape_liquid_tags_in_codeblock(content)
    end

    # Replaces `\|` with `&#124;` outside fenced code blocks and inline code spans, matching
    # `MarkdownProcessor::Parser#convert_escaped_pipes_outside_codeblocks`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so the
    # parser's private `legacy_convert_escaped_pipes_outside_codeblocks` keeps Ruby's semantics.
    def convert_escaped_pipes_outside_codeblocks(content)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8

      Native.convert_escaped_pipes_outside_codeblocks(content)
    end

    # Turns bare `<code>` / `</code>` lines into triple backticks unless the content also has a
    # `<pre>` tag, matching `MarkdownProcessor::Parser#convert_code_tags_to_triple_backticks`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so the
    # parser's private `legacy_convert_code_tags_to_triple_backticks` keeps Ruby's semantics.
    def convert_code_tags_to_triple_backticks(content)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8

      Native.convert_code_tags_to_triple_backticks(content)
    end

    # Whether the markdown has a `src="data` / `src="&` or `data:text/html,` XSS attempt outside
    # code blocks, matching the check in `MarkdownProcessor::Parser#catch_xss_attempts`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so the
    # parser's private `legacy_xss_attempt?` keeps Ruby's semantics.
    def markdown_xss_attempt(markdown)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.markdown_xss_attempt(markdown)
    end

    # Replaces the editor's default `![Image Description]` alt text with `![ ]`, matching the
    # cleanup in `MarkdownProcessor::Parser#initialize`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so the
    # parser's private `legacy_strip_default_image_alt_text` keeps Ruby's semantics.
    def strip_default_image_alt_text(content)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8

      Native.strip_default_image_alt_text(content)
    end

    # Wraps unquoted `<section>: value` front matter lines in double quotes (escaping inner
    # quotes), matching `MarkdownProcessor::Fixer::Base.add_quotes_to_section`.
    # Returns nil for anything but plain UTF-8 Strings (and for invalid UTF-8 or a section
    # that is not a plain word) so `Fixer::Base` can use its private `legacy_add_quotes_to_section`.
    def fixer_add_quotes_to_section(markdown, section)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8
      return unless section.instance_of?(String)

      Native.fixer_add_quotes_to_section(markdown, section)
    end

    # Normalizes CRLF line endings to LF, matching `MarkdownProcessor::Fixer::Base.convert_new_lines`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so Fixer can
    # preserve Ruby's encoding and String-subclass behavior.
    def fixer_convert_new_lines(markdown)
      return unless Native.respond_to?(:fixer_convert_new_lines)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_convert_new_lines(markdown)
    end

    # Joins `#tag` lists on `tags:` lines into comma-separated values, matching
    # `MarkdownProcessor::Fixer::Base.split_tags`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so
    # `Fixer::Base` can use its private `legacy_split_tags`.
    def fixer_split_tags(markdown)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_split_tags(markdown)
    end

    # Lowercases `published:` keys at line starts inside front matter blocks, matching
    # `MarkdownProcessor::Fixer::Base.lowercase_published`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so
    # `Fixer::Base` can use its private `legacy_lowercase_published`.
    def fixer_lowercase_published(markdown)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_lowercase_published(markdown)
    end

    # Escapes `@_username_` underscores outside fenced code blocks, matching
    # `MarkdownProcessor::Fixer::Base.underscores_in_usernames`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so
    # `Fixer::Base` can use its private `legacy_underscores_in_usernames`.
    def fixer_underscores_in_usernames(markdown)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_underscores_in_usernames(markdown)
    end

    # Runs the complete 6-step `MarkdownProcessor::Fixer::FixAll` pipeline in a single Rust pass.
    def fixer_fix_all(markdown)
      return unless Native.respond_to?(:fixer_fix_all)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_fix_all(markdown)
    end

    # Runs the 3-step `MarkdownProcessor::Fixer::FixForPreview` pipeline in a single Rust pass.
    def fixer_fix_for_preview(markdown)
      return unless Native.respond_to?(:fixer_fix_for_preview)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_fix_for_preview(markdown)
    end

    # Runs the `MarkdownProcessor::Fixer::FixForComment` pipeline in a single Rust pass.
    def fixer_fix_for_comment(markdown)
      return unless Native.respond_to?(:fixer_fix_for_comment)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.fixer_fix_for_comment(markdown)
    end

    # Fuses the five pre-Redcarpet steps in `MarkdownProcessor::Parser#finalize` into a single call.
    # Returns `:xss_attempt`, the preprocessed String, or nil for out-of-domain inputs.
    def preprocess_markdown_for_finalize(content)
      return unless Native.respond_to?(:preprocess_markdown_for_finalize)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8

      Native.preprocess_markdown_for_finalize(content)
    end

    # Checks whether `markdown` contains any unlabeled fenced code blocks.
    def contains_unlabeled_code_blocks(markdown)
      return false if markdown.nil?
      return unless Native.respond_to?(:contains_unlabeled_code_blocks)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.contains_unlabeled_code_blocks(markdown)
    end

    # Extracts the inner code strings of all unlabeled fenced code blocks in `markdown`.
    def extract_unlabeled_code_blocks(markdown)
      return unless Native.respond_to?(:extract_unlabeled_code_blocks)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8

      Native.extract_unlabeled_code_blocks(markdown)
    end

    # Applies `languages` in order to each unlabeled fenced code block in `markdown`.
    def apply_code_block_languages(markdown, languages)
      return unless Native.respond_to?(:apply_code_block_languages)
      return unless markdown.instance_of?(String) && markdown.encoding == Encoding::UTF_8
      return unless languages.is_a?(Array)

      Native.apply_code_block_languages(markdown, languages)
    end

    # Builds the `https://{domain}/{directory}/image/{options*}/{src}` Cloudflare Images URL,
    # matching the `Addressable::Template` expansion in `Images::Optimizer.cloudflare`.
    # Returns nil for values other than nil, Integers, and valid UTF-8 Strings (and for text
    # at or above U+0300, which Addressable NFC-normalizes) so `Images::Optimizer` can use its
    # private `legacy_cloudflare`.
    def cloudflare_image_url(domain, directory, width, height, fit, img_src, src)
      Native.cloudflare_image_url(domain, directory, width, height, fit, img_src, src)
    end

    # Normalizes `http`/`https` URLs and `/`-rooted paths, matching
    # `Addressable::URI.parse(url).normalize.to_s`.
    # Returns nil for anything but a plain UTF-8 (or US-ASCII) String, and for URLs whose
    # normalization needs Addressable (other schemes, non-ASCII text, userinfo, dot segments,
    # whitespace, ...) so callers can fall back to Addressable.
    def normalize_url(url)
      return unless url.instance_of?(String)

      Native.normalize_url(url)
    end

    # Resolves `reference` against a bare `http(s)://host[:port]` base and normalizes it,
    # matching `Addressable::URI.parse(base).join(reference).normalize.to_s`.
    # Returns nil for non-String (or String subclass) arguments, bases with a path, references
    # with a scheme, an authority, or dot segments, and everything `normalize_url` declines,
    # so `URL.url` can fall back to Addressable.
    def join_url(base, reference)
      return unless base.instance_of?(String) && reference.instance_of?(String)

      Native.join_url(base, reference)
    end

    # Renders a status post title as HTML (paragraphs, `<br>`s, and shortened underlined URLs),
    # matching `Article#title_finalized`, or `Article#truncate_title_for_feed` (first six lines
    # plus a "read more" marker) when `truncate_for_feed` is true.
    # Returns nil for anything but a plain String (and for invalid UTF-8) so `Article` can use
    # its private `legacy_title_finalized` / `legacy_truncate_title_for_feed`.
    def quickie_title_html(title, truncate_for_feed: false)
      return unless title.instance_of?(String)

      Native.quickie_title_html(title, truncate_for_feed ? true : false)
    end

    # Collapses runs of ASCII whitespace (`\s+`, including newlines) to single spaces and strips
    # leading/trailing ASCII whitespace/NULs, matching `Article#title_for_metadata`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so `Article` can
    # fall back to `legacy_title_for_metadata`.
    def title_for_metadata(title)
      return unless Native.respond_to?(:title_for_metadata)
      return unless title.instance_of?(String) && title.encoding == Encoding::UTF_8

      Native.title_for_metadata(title)
    end

    # Returns the lowercased host of a (possibly scheme-less) URL without a leading `www.`,
    # matching `Addressable::URI.parse(url).host.downcase.delete_prefix("www.")` after
    # `ArticlesHelper#get_host_without_www` strips the URL and adds a missing `http://`.
    # Returns nil for non-Strings, non-ASCII URLs, userinfo, IP literals, non-digit ports, and
    # URLs without a host so the helper can fall back to Addressable.
    def host_without_www(url)
      return unless url.instance_of?(String)

      Native.host_without_www(url)
    end

    # Whether `content` with every `[[:space:]]` character replaced by a space includes `title`
    # without its `…` characters, matching the check in
    # `Feeds::CheckItemMediumReply#content_is_not_the_title?`.
    # Returns nil for anything but plain UTF-8 Strings (and for invalid UTF-8) so the service
    # can use its private `legacy_content_is_not_the_title?`.
    def content_includes_title(content, title)
      return unless content.instance_of?(String) && content.encoding == Encoding::UTF_8
      return unless title.instance_of?(String) && title.encoding == Encoding::UTF_8

      Native.content_includes_title(content, title)
    end

    # Returns the domain `Middlewares::SetSubforem` looks up for a request host (or its
    # `passed_domain` param): the host itself, without an all-digit `:port`.
    # Returns nil for non-Strings and anything but a bare `[A-Za-z0-9.-]` hostname (full URLs,
    # paths, userinfo, non-ASCII) so the middleware can fall back to `URI.parse`.
    def subforem_request_domain(raw)
      return unless raw.instance_of?(String)

      Native.subforem_request_domain(raw)
    end

    # Whether `host` matches `/^([^.]+)\.#{sld}\.#{tld}$/`, the subdomain check
    # `Middlewares::SetSubforem` builds from `PublicSuffix.parse(host)` on every request.
    # Returns nil for non-Strings and for hosts or labels outside `[A-Za-z0-9.-]` so the
    # middleware can build the `Regexp`.
    def subforem_subdomain_host(host, sld, tld)
      return unless host.instance_of?(String) && sld.instance_of?(String) && tld.instance_of?(String)

      Native.subforem_subdomain_host(host, sld, tld)
    end

    # Returns the registrable root domain (`PublicSuffix.parse(host, default_rule: nil).domain`),
    # `false` when `PublicSuffix.parse(host, default_rule: nil)` raises `PublicSuffix::DomainInvalid`
    # (including `nil`), or `nil` for non-Strings, non-ASCII hosts, NUL bytes, embedded newlines,
    # and consecutive dots (`..`) so the caller can fall back to `PublicSuffix.parse`.
    def public_suffix_domain(host)
      return false if host.nil?
      return unless host.instance_of?(String)

      Native.public_suffix_domain(host)
    end

    # Checks whether `host` is a single-label subdomain of its Public Suffix List registrable
    # domain (`PublicSuffix.parse(host, default_rule: nil)` + `/^([^.]+)\.#{sld}\.#{tld}$/`) in
    # `Middlewares::SetSubforem`: returns `true` or `false` for valid domains, `:invalid` when
    # `PublicSuffix.parse(host, default_rule: nil)` raises `PublicSuffix::DomainInvalid`
    # (including `nil`), or `nil` for non-Strings and hosts outside `[A-Za-z0-9.-]` so the
    # middleware can fall back to `PublicSuffix.parse`.
    def public_suffix_subdomain_host(host)
      return :invalid if host.nil?
      return unless host.instance_of?(String)

      Native.public_suffix_subdomain_host(host)
    end

    # Whether the original host `Middlewares::RestoreOriginalHost` reads from the Fastly or
    # X-Forwarded headers on every request is a valid hostname (or `localhost`), ignoring any
    # `:port`. Returns nil for non-Strings, non-ASCII hosts, and hosts starting with `:` so the
    # middleware can use its private `legacy_valid_host?`.
    def original_host_valid(host)
      return unless host.instance_of?(String)

      Native.original_host_valid(host)
    end

    # Renders an icon's HTML-serialized SVG (`svg`) with the `aria: true`, `class:`, `width:`,
    # `height:`, and optional `aria_hidden:` and `title:` transformations of `inline_svg_tag`,
    # matching its Nokogiri pipeline. `title_id` is the `InlineSvg::IdGenerator` id for the title.
    # Returns nil for non-String values, icons that already have a `<title>` or `<desc>`, and
    # values holding `"` or control characters so `CrayonsHelper` can use `inline_svg_tag`.
    def inline_svg_icon(svg, class_name, width, height, aria_hidden: nil, title: nil, title_id: nil)
      strings = [svg, class_name, width, height]
      strings.push(aria_hidden) unless aria_hidden.nil?
      strings.push(title, title_id) unless title.nil? && title_id.nil?
      return unless strings.all?(String)

      Native.inline_svg_icon(svg, class_name, width, height, aria_hidden, title, title_id)
    end

    # `haystack.gsub(needle, replacement)` for literal Strings, used by
    # `ProcessedHtmlFinalizable#processed_html_final`. Returns `haystack` itself (no copy) when
    # `needle` does not occur, a new String when it does, and nil outside the fast-path domain
    # (non-String arguments or String subclasses such as `ActiveSupport::SafeBuffer`, a non-UTF-8 or
    # invalid `haystack`, an empty `needle`, or a backslash in `replacement`, which `gsub`
    # interprets as a back-reference) so callers can fall back to `String#gsub`.
    def gsub_literal(haystack, needle, replacement)
      return unless Native.respond_to?(:gsub_literal)
      return unless haystack.instance_of?(String) && needle.instance_of?(String) && replacement.instance_of?(String)

      Native.gsub_literal(haystack, needle, replacement)
    end

    # Strips HTML tags, comments, and doctypes while decoding character references and re-escaping
    # `&`, `<`, `>`, and U+00A0 (`&nbsp;`), matching `ActionView::Base.full_sanitizer.sanitize`.
    # Returns nil for non-Strings (including nil), invalid or non-UTF-8 strings, and HTML5 parser
    # edge cases (foster-parented table text, uncommon named entities, ...) so callers can fall
    # back to `ActionView::Base.full_sanitizer.sanitize`.
    def full_sanitize(html)
      return unless html.instance_of?(String)

      Native.full_sanitize(html)
    end

    # Strips every tag like `sanitize(html, tags: [])` (`Rails::HTML5::SafeListSanitizer` with an
    # empty allow-list): identical to `full_sanitize` except that `<svg>` subtrees are pruned
    # together with their text. Returns nil for non-Strings, invalid or non-UTF-8 strings, and the
    # same HTML5 parser edge cases as `full_sanitize`.
    def sanitize_strip_all_tags(html)
      return unless Native.respond_to?(:sanitize_strip_all_tags)
      return unless html.instance_of?(String)

      Native.sanitize_strip_all_tags(html)
    end

    # Computes `truncate(sanitize(html, tags: []), length: length)` in a single pass, retaining
    # only `length + 1` serialized characters instead of building a Loofah DOM and a full-length
    # sanitized copy of the document. Like ActionView, a truncated preview is HTML-escaped again
    # (`&amp;` becomes `&amp;amp;`). Returns a plain String (the caller marks it `html_safe`), or
    # nil for non-Strings, lengths outside 3..100_000, and the HTML5 edge cases `full_sanitize`
    # declines, so callers can fall back to the ActionView helpers.
    def sanitized_text_preview(html, length)
      return unless Native.respond_to?(:sanitized_text_preview)
      return unless html.instance_of?(String) && length.instance_of?(Integer)
      return unless length.between?(3, 100_000)

      Native.sanitized_text_preview(html, length)
    end

    # Computes `Comment#title`'s visible text (`strip_tags(processed_html).strip`, truncated to
    # `length` characters with `"..."`, with HTML character references decoded) in a single pass,
    # without Loofah's HTML5 DOM or the follow-up `Nokogiri::HTML.fragment(...).text` parse.
    # Returns nil for non-Strings, lengths outside 3..100_000, blank text (where the image-only
    # label may apply), truncations that cut through a character reference, characters libxml2
    # drops or rewrites (C0 controls other than tab and newline, U+FEFF, U+FFFE, U+FFFF), and the
    # HTML5 edge cases `full_sanitize` declines, so `Comment` can fall back to `legacy_title`.
    def comment_title(html, length)
      return unless Native.respond_to?(:comment_title)
      return unless html.instance_of?(String) && length.instance_of?(Integer)
      return unless length.between?(3, 100_000)

      Native.comment_title(html, length)
    end

    # Strips `<[^>]*>` tags, unescapes basic and numeric HTML entities, strips ASCII whitespace,
    # lowercases, removes `HeadingAnchors::SLUG_DISALLOWED` characters, and turns spaces into
    # hyphens, matching `AgentSessionRenderers::HeadingAnchors.slugify`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8, surrogate numeric
    # entities, or code points outside the verified Unicode domain) so `HeadingAnchors.slugify`
    # can fall back to its private `legacy_slugify`.
    def slugify_heading_anchor(heading_html)
      return unless Native.respond_to?(:slugify_heading_anchor)
      return unless heading_html.instance_of?(String) && heading_html.encoding == Encoding::UTF_8

      Native.slugify_heading_anchor(heading_html)
    end

    # Strips a leading `http://`, `https://`, `ftp://`, or `/` prefix, removes `?` query strings
    # up to the end of the line, and chomps a trailing `/`, matching
    # `ApplicationHelper#beautified_url`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so
    # `ApplicationHelper#beautified_url` can fall back to `legacy_beautified_url`.
    def beautified_url(url)
      return unless Native.respond_to?(:beautified_url)
      return unless url.instance_of?(String) && url.encoding == Encoding::UTF_8

      Native.beautified_url(url)
    end

    # Replaces `:([\w+-]+):` shortcodes with their `Emoji.find_by_alias($1)&.raw` Unicode sequences,
    # matching `Html::Parser#parse_emojis`.
    # Returns nil for anything but a plain UTF-8 String (and for invalid UTF-8) so `Html::Parser`
    # can fall back to `legacy_parse_emojis`.
    def parse_emojis(html)
      return unless Native.respond_to?(:parse_emojis)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.parse_emojis(html)
    end

    # Replaces `:([\w+-]+):` shortcodes outside `<code>...</code>` elements on canonical
    # `Nokogiri::HTML.fragment(html).to_html` fragments, matching
    # `Html::Parser#escape_colon_emojis_in_codeblock`.
    # Returns nil for anything but a plain UTF-8 String, invalid UTF-8, or HTML fragments that
    # need Nokogiri's HTML4 tree builder or serializer normalization so `Html::Parser` can fall
    # back to `legacy_escape_colon_emojis_in_codeblock`.
    def escape_colon_emojis_in_codeblock(html)
      return unless Native.respond_to?(:escape_colon_emojis_in_codeblock)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.escape_colon_emojis_in_codeblock(html)
    end

    # Looks up a single `:alias:` shortcode name (without surrounding colons) in the embedded
    # `gemoji` table, returning the raw UTF-8 emoji string or nil if unknown.
    def emoji_by_alias(alias_name)
      return unless Native.respond_to?(:emoji_by_alias)
      return unless alias_name.is_a?(String) && alias_name.encoding.ascii_compatible?

      str = alias_name.instance_of?(String) ? alias_name : alias_name.to_s
      str = str.encode(Encoding::UTF_8) if str.encoding == Encoding::US_ASCII
      return unless str.encoding == Encoding::UTF_8

      Native.emoji_by_alias(str)
    end

    # Strips all Unicode `RGI_Emoji` sequences from `text`, replacing `text.gsub(EmojiRegex::RGIEmoji, "")`
    # from the removed `emoji_regex` gem.
    def strip_rgi_emoji(text)
      return unless Native.respond_to?(:strip_rgi_emoji)
      return unless text.is_a?(String)

      str = text.instance_of?(String) ? text : text.to_s
      str = str.encode(Encoding::UTF_8) if str.encoding == Encoding::US_ASCII
      return unless str.encoding == Encoding::UTF_8

      Native.strip_rgi_emoji(str)
    end

    # Computes the W3C WCAG 2.0 contrast ratio between two 3- or 6-digit hex color strings
    # (without `#`), replacing `WCAGColorContrast.ratio(rgb1, rgb2)` from the removed
    # `wcag_color_contrast` gem. Returns nil if either color is not a valid 3- or 6-digit hex string.
    def wcag_contrast_ratio(rgb1, rgb2)
      return unless Native.respond_to?(:wcag_contrast_ratio)
      return unless rgb1.is_a?(String) && rgb1.encoding.ascii_compatible?
      return unless rgb2.is_a?(String) && rgb2.encoding.ascii_compatible?

      Native.wcag_contrast_ratio(rgb1.to_s, rgb2.to_s)
    end

    # Counts distinct calendar days among `entries` (`[[article_id, timestamp, ...], ...]`)
    # whose timestamp is `>= cutoff_time`, matching `FeedConfig.active_user?`.
    # `cutoff_time` may be a `Time`/`TimeWithZone` or integer `cutoff_sec` (with `cutoff_nanos`).
    # Returns nil for non-Array inputs or unrecognized timestamp formats so callers can
    # fall back to `legacy_active_user_days`.
    def activity_distinct_days_since(entries, cutoff_time, cutoff_nanos = 0)
      return unless Native.respond_to?(:activity_distinct_days_since)
      return unless entries.is_a?(Array)

      if cutoff_time.is_a?(Integer)
        Native.activity_distinct_days_since(entries, cutoff_time, cutoff_nanos.to_i)
      elsif cutoff_time.respond_to?(:tv_sec)
        nanos = cutoff_time.respond_to?(:tv_nsec) ? cutoff_time.tv_nsec : 0
        Native.activity_distinct_days_since(entries, cutoff_time.tv_sec, nanos)
      end
    end

    # Counts how many `[article_id, timestamp, ...]` entries in `entries` occurred strictly
    # after `cutoff_time` (`> cutoff_time`).
    def activity_pageviews_since(entries, cutoff_time, cutoff_nanos = 0)
      return unless Native.respond_to?(:activity_pageviews_since)
      return unless entries.is_a?(Array)

      if cutoff_time.is_a?(Integer)
        Native.activity_pageviews_since(entries, cutoff_time, cutoff_nanos.to_i)
      elsif cutoff_time.respond_to?(:tv_sec)
        nanos = cutoff_time.respond_to?(:tv_nsec) ? cutoff_time.tv_nsec : 0
        Native.activity_pageviews_since(entries, cutoff_time.tv_sec, nanos)
      end
    end

    # Computes the recency-weighted top-article shuffle count in `[5..20]` from the most
    # recent pageview timestamp, `now_time`, and `shuffle_weight`, matching
    # `Articles::Feeds::Custom#calculate_dynamic_shuffle_count`.
    def dynamic_shuffle_count(most_recent_timestamp, now_time, shuffle_weight)
      return unless Native.respond_to?(:dynamic_shuffle_count)
      return unless now_time.respond_to?(:tv_sec)

      weight = native_float(shuffle_weight)
      return unless weight

      now_nanos = now_time.respond_to?(:tv_nsec) ? now_time.tv_nsec : 0
      Native.dynamic_shuffle_count(most_recent_timestamp, now_time.tv_sec, now_nanos, weight)
    end

    # Reorders `items` using the index-offset weighted shuffle algorithm in
    # `Articles::Feeds::Custom#weighted_shuffle`. Accepts an optional `randoms:` array
    # of floats in `[0.0, 1.0)` for deterministic testing.
    def weighted_shuffle(items, shuffle_weight, randoms: nil)
      return unless Native.respond_to?(:weighted_shuffle)
      return unless items.is_a?(Array)
      return unless randoms.nil? || randoms.is_a?(Array)

      weight = native_float(shuffle_weight)
      return unless weight

      Native.weighted_shuffle(items, weight, randoms)
    end

    # Formats a non-negative duration in seconds as `"MM:SS"` or `"H:MM:SS"`, matching
    # `Article#video_duration_in_minutes`. Returns nil for negative values.
    def format_video_duration(seconds)
      return unless Native.respond_to?(:format_video_duration)

      secs = seconds.to_i
      return if secs.negative? || secs >= 2**62

      Native.format_video_duration(secs)
    end

    # Formats an Array of IDs (filtering out `blank?` entries) as a comma-separated SQL integer
    # list string, or `empty_fallback` (default `"-1"`) when empty.
    def sql_int_list(ids, empty_fallback = "-1")
      return unless Native.respond_to?(:sql_int_list)
      return unless ids.is_a?(Array) && empty_fallback.is_a?(String)

      Native.sql_int_list(ids, empty_fallback)
    end

    # Formats an Array of Strings as a quoted Postgres array literal (`ARRAY['a','b']::text[]`).
    def sql_string_array_literal(items, pg_type = "text")
      return unless Native.respond_to?(:sql_string_array_literal)
      return unless items.is_a?(Array) && pg_type.is_a?(String)

      Native.sql_string_array_literal(items, pg_type)
    end

    # Formats an Array of numeric values as a bracketed `pgvector` literal (`"[0.1,0.2,...]"`).
    def sql_vector_literal(values)
      return unless Native.respond_to?(:sql_vector_literal)
      return unless values.is_a?(Array)

      Native.sql_vector_literal(values)
    end

    # Collapses consecutive whitespace runs into a single space and strips leading/trailing
    # whitespace in a single pass, matching Rails `String#squish`.
    def sql_squish(sql)
      return unless Native.respond_to?(:sql_squish)
      return unless sql.instance_of?(String) && sql.encoding.ascii_compatible?

      Native.sql_squish(sql)
    end

    # Compiles the complete `FeedConfig#score_sql` expression in a single pass from the
    # 28 weight floats and 24-element context array. Returns nil if any input is outside
    # the fast-path domain so `FeedConfig#score_sql` can fall back to `legacy_score_sql`.
    def feed_config_score_sql(weights, context)
      return unless Native.respond_to?(:feed_config_score_sql)
      return unless weights.is_a?(Array) && context.is_a?(Array)

      Native.feed_config_score_sql(weights, context)
    end

    # Scores an article's `cached_tag_list` against followed tag names and point values.
    def score_followed_tags(cached_tag_list, followed_tag_names, followed_tag_points,
                            followed_tag_weight = 1.0, not_followed_tag_score = 0.0)
      return unless Native.respond_to?(:score_followed_tags)
      return unless (cached_tag_list.nil? || cached_tag_list.instance_of?(String)) &&
        followed_tag_names.is_a?(Array) && followed_tag_points.is_a?(Array)

      weight = native_float(followed_tag_weight)
      miss_score = native_float(not_followed_tag_score)
      return unless weight && miss_score

      Native.score_followed_tags(cached_tag_list || "", followed_tag_names, followed_tag_points, weight, miss_score)
    end

    # Computes the experience-level distance penalty (`-((article_rating - user_rating).abs / 2.0) * weight`).
    def score_experience_level(article_rating, user_rating, xp_level_weight = 1.0)
      return unless Native.respond_to?(:score_experience_level)

      weight = native_float(xp_level_weight)
      return unless (article_rating.is_a?(Integer) || article_rating.is_a?(Float)) &&
        (user_rating.is_a?(Integer) || user_rating.is_a?(Float)) && weight

      Native.score_experience_level(article_rating, user_rating, weight)
    end

    # Scores an article's AI disclosure level against a user's `feed_ai_preference`.
    def score_ai_disclosure(ai_preference, ai_disclosure_level,
                            some_ai_penalty = -10.0, fully_autonomous_penalty = -25.0)
      return unless Native.respond_to?(:score_ai_disclosure)
      return unless (ai_preference.nil? || ai_preference.instance_of?(String)) &&
        (ai_disclosure_level.nil? || ai_disclosure_level.instance_of?(String))

      some_pen = native_float(some_ai_penalty)
      auto_pen = native_float(fully_autonomous_penalty)
      Native.score_ai_disclosure(ai_preference, ai_disclosure_level, some_pen, auto_pen) if some_pen && auto_pen
    end

    # Computes the 6-component composite score for `LargeForemExperimental#score_single_article`.
    def score_article_for_user(user_context, *article_args)
      return unless Native.respond_to?(:score_article_for_user) && user_context.is_a?(Array)

      args = article_args.size == 1 && article_args.first.is_a?(Array) ? article_args.first : article_args
      return unless args.size == 7

      Native.score_article_for_user(user_context, args[0], args[1], args[2], args[3], args[4], args[5], args[6])
    end

    # Ranks and sorts `articles` for `Articles::Feeds::Basic#default_home_feed` in a single pass.
    def rank_articles_for_basic_feed(articles, user_context, article_tuples)
      return unless Native.respond_to?(:rank_articles_for_basic_feed)
      return unless articles.is_a?(Array) && user_context.is_a?(Array) && article_tuples.is_a?(Array)

      Native.rank_articles_for_basic_feed(articles, user_context, article_tuples)
    end

    # Filters `(article_id, time_tracked_in_seconds)` pairs where `seconds > min_seconds_exclusive`.
    def filter_tracked_article_ids(entries, min_seconds_exclusive = 29)
      return unless Native.respond_to?(:filter_tracked_article_ids) && entries.is_a?(Array)

      threshold = native_float(min_seconds_exclusive)
      Native.filter_tracked_article_ids(entries, threshold) if threshold
    end

    # Aggregates `recent_tags`, `recent_labels`, `recent_organizations`, `recent_users`, and `recent_subforems`.
    def aggregate_recent_activity_metadata(tag_lists, label_lists, org_ids, user_ids, subforem_ids, max_labels = 5)
      return unless Native.respond_to?(:aggregate_recent_activity_metadata)
      return unless [tag_lists, label_lists, org_ids, user_ids, subforem_ids].all?(Array) &&
        max_labels.is_a?(Integer) && max_labels >= 0

      Native.aggregate_recent_activity_metadata(tag_lists, label_lists, org_ids, user_ids, subforem_ids, max_labels)
    end

    # Scores and orders subforem IDs for `UserDecorator#ordered_subforems`.
    def order_subforem_ids(recent_ids, followed_ids, discoverable_ids)
      return unless Native.respond_to?(:order_subforem_ids)
      return unless recent_ids.is_a?(Array) && followed_ids.is_a?(Array) && discoverable_ids.is_a?(Array)

      Native.order_subforem_ids(recent_ids, followed_ids, discoverable_ids)
    end

    # Builds the 366-day activity heatmap payload Hash in a single pass for `UserActivityHeatmapService#build_payload`.
    def build_activity_heatmap_payload(start_date_iso, end_date_iso, articles_by_day, comments_by_day, reactions_by_day)
      return unless Native.respond_to?(:build_activity_heatmap_payload)
      return unless start_date_iso.instance_of?(String) && end_date_iso.instance_of?(String) &&
        [articles_by_day, comments_by_day, reactions_by_day].all?(Hash)

      Native.build_activity_heatmap_payload(
        start_date_iso, end_date_iso, articles_by_day, comments_by_day, reactions_by_day
      )
    end

    # Rewrites `href="#slug"` intra-document fragment links in `html` using `ids_by_slug`,
    # matching `AgentSessionRenderers::HeadingAnchors#link_fragments`.
    def link_heading_anchor_fragments(html, ids_by_slug)
      return unless Native.respond_to?(:link_heading_anchor_fragments)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8 && ids_by_slug.is_a?(Hash)

      Native.link_heading_anchor_fragments(html, ids_by_slug)
    end

    # Scrubs `text` across all 51 `AgentSessionParsers::SensitiveDataScrubber::PATTERNS`,
    # returning the scrubbed String (or nil for out-of-domain inputs).
    def scrub_sensitive_text(text, tool_output: false)
      return unless Native.respond_to?(:scrub_sensitive_text)
      return unless text.instance_of?(String) && text.encoding == Encoding::UTF_8

      Native.scrub_sensitive_text(text, tool_output ? true : false)
    end

    # Scrubs `text` across all 51 `AgentSessionParsers::SensitiveDataScrubber::PATTERNS`,
    # returning `[scrubbed_text, [[pattern_name, count], ...]]` (or nil for out-of-domain inputs).
    def scrub_sensitive_text_with_counts(text, tool_output: false)
      return unless Native.respond_to?(:scrub_sensitive_text_with_counts)
      return unless text.instance_of?(String) && text.encoding == Encoding::UTF_8

      Native.scrub_sensitive_text_with_counts(text, tool_output ? true : false)
    end

    # Scrubs all message content blocks in `messages` in a single FFI pass for
    # `AgentSessionParsers::SensitiveDataScrubber#scrub`, returning `[[pattern_name, count], ...]`
    # sorted descending by `count` with Ruby `sort_by` tie-breaking.
    def scrub_agent_session_messages(messages)
      return unless Native.respond_to?(:scrub_agent_session_messages) && messages.is_a?(Array)

      Native.scrub_agent_session_messages(messages)&.sort_by { |_, count| -count }
    end

    # Counts per-message redactions in first-seen order, or returns nil for Ruby coercion.
    def aggregate_transcript_redactions(messages)
      return unless Native.respond_to?(:aggregate_transcript_redactions) && messages.instance_of?(Array)

      Native.aggregate_transcript_redactions(messages)
    end

    # Adds `"js-code-highlight"` to every `div.highlight` element on canonical HTML fragments,
    # matching `Html::Parser#add_control_class_to_codeblock`.
    def add_control_class_to_codeblock(html)
      return unless Native.respond_to?(:add_control_class_to_codeblock)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.add_control_class_to_codeblock(html)
    end

    # Appends `<div class="highlight__panel js-actions-panel"></div>` to every `div.highlight`
    # element on canonical HTML fragments, matching `Html::Parser#add_control_panel_to_codeblock`.
    def add_control_panel_to_codeblock(html)
      return unless Native.respond_to?(:add_control_panel_to_codeblock)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.add_control_panel_to_codeblock(html)
    end

    # Wraps every `<table>` in `<div class="table-wrapper-paragraph">...</div>` on canonical
    # HTML fragments, matching `Html::Parser#wrap_all_tables`.
    def wrap_all_tables(html)
      return unless Native.respond_to?(:wrap_all_tables)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.wrap_all_tables(html)
    end

    # Removes `<p>...</p>` elements whose children are all blank on canonical HTML fragments,
    # matching `Html::Parser#remove_empty_paragraphs`.
    def remove_empty_paragraphs(html)
      return unless Native.respond_to?(:remove_empty_paragraphs)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.remove_empty_paragraphs(html)
    end

    # Wraps `p img` elements in `<a href="..." class="article-body-image-wrapper">...</a>` on
    # canonical HTML fragments, matching `Html::Parser#wrap_all_images_in_links`.
    def wrap_all_images_in_links(html)
      return unless Native.respond_to?(:wrap_all_images_in_links)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.wrap_all_images_in_links(html)
    end

    # Unescapes `{----% raw %----}` and `{----% endraw %----}` markers (including markers split
    # across syntax-highlighted `<span>` elements inside `//body/div/pre/code`), matching
    # `Html::Parser#unescape_raw_tag_in_codeblocks`.
    def unescape_raw_tag_in_codeblocks(html)
      return unless Native.respond_to?(:unescape_raw_tag_in_codeblocks)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.unescape_raw_tag_in_codeblocks(html)
    end

    # Extracts unique lowercased candidate `@username` strings outside `<code>` and `<a>`
    # elements for `Html::Parser#wrap_mentions_with_links`.
    def extract_mention_usernames(html)
      return unless Native.respond_to?(:extract_mention_usernames)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.extract_mention_usernames(html)
    end

    # Replaces `@username` mentions matching `existing_usernames` with `.mentioned-user` links
    # outside `<code>` and `<a>` elements, matching `Html::Parser#wrap_mentions_with_links`.
    def wrap_mentions_with_links(html, existing_usernames, base_url)
      return unless Native.respond_to?(:wrap_mentions_with_links)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8
      return unless existing_usernames.is_a?(Array) && base_url.is_a?(String)

      Native.wrap_mentions_with_links(html, existing_usernames, base_url.to_s)
    end

    # Extracts lowercased `@`-stripped usernames from `.mentioned-user` links outside Liquid tags,
    # matching `Mentions::CreateAll#extract_usernames_from_mentions_in_text`.
    def extract_mentioned_usernames(html)
      return [] if html.nil?
      return unless Native.respond_to?(:extract_mentioned_usernames)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.extract_mentioned_usernames(html)
    end

    # Extracts decoded `src` strings (or `nil` when an `<img>` lacks `src`) for every `<img>`
    # outside Liquid tag containers on canonical HTML fragments, matching
    # `Articles::EnrichImageAttributes.extract_enrichable_images`.
    def extract_enrichable_image_srcs(html)
      return [] if html.nil?
      return unless Native.respond_to?(:extract_enrichable_image_srcs)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.extract_enrichable_image_srcs(html)
    end

    # Applies `[width, height, animated]` tuples to enrichable `<img>` elements (outside Liquid
    # tag containers) in a single streaming pass over canonical HTML fragments, matching
    # `Articles::EnrichImageAttributes`.
    def enrich_html_image_attributes(html, enrichments)
      return unless Native.respond_to?(:enrich_html_image_attributes)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8
      return unless enrichments.is_a?(Array)

      Native.enrich_html_image_attributes(html, enrichments)
    end

    # Scrubs unsafe `href`/`src` URIs and adds `target="_blank"` + `rel="noopener noreferrer"`
    # to outbound `a[href^="http"]` links outside `app_domain` on canonical HTML fragments,
    # matching `MarkdownProcessor::Parser#add_target_blank_to_outbound_links`.
    def add_target_blank_to_outbound_links(html, app_domain)
      return unless Native.respond_to?(:add_target_blank_to_outbound_links)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8
      return unless app_domain.is_a?(String)

      Native.add_target_blank_to_outbound_links(html, app_domain.to_s)
    end

    # Removes `<br>` elements directly nested inside `<ul>`, `<ol>`, or `<li>` on canonical
    # HTML fragments.
    def remove_nested_linebreak_in_list_fragment(html)
      return unless Native.respond_to?(:remove_nested_linebreak_in_list_fragment)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.remove_nested_linebreak_in_list_fragment(html)
    end

    # Enforces GIF-like attributes on `<video>` elements on canonical HTML fragments, matching
    # `Html::Parser#enforce_gif_like_videos`.
    def enforce_gif_like_videos(html)
      return unless Native.respond_to?(:enforce_gif_like_videos)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.enforce_gif_like_videos(html)
    end

    # Inserts `action_html` into `div.highlight__panel` elements on canonical HTML fragments,
    # matching `Html::Parser#add_fullscreen_button_to_panel`.
    def add_fullscreen_button_to_panel(html, action_html)
      return unless Native.respond_to?(:add_fullscreen_button_to_panel)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8
      return unless action_html.instance_of?(String) && action_html.encoding == Encoding::UTF_8

      Native.add_fullscreen_button_to_panel(html, action_html)
    end

    # Rewrites `<img>` `src` attributes (Cloudflare Images / Giphy / passthrough) and sets
    # `loading="lazy"` on canonical HTML4 fragments, matching `Html::Parser#prefix_all_images`
    # when `synchronous_detail_detection` is `false`.
    def prefix_all_images(html, width: 880, app_host: nil, asset_host: nil, cloudflare_domain: nil,
                          cloudflare_directory: "cdn-cgi")
      return unless Native.respond_to?(:prefix_all_images)
      return unless valid_utf8_string?(html) && cloudflare_directory.is_a?(String)
      return unless width.nil? || width.is_a?(Integer) || width.is_a?(String)
      return unless [app_host, asset_host, cloudflare_domain].all? { |v| v.nil? || v.is_a?(String) }

      Native.prefix_all_images(
        html,
        width.to_s,
        app_host,
        asset_host,
        cloudflare_domain,
        cloudflare_directory.to_s,
      )
    end

    # Transforms GitHub-style Markdown alerts (`<blockquote><p>[!NOTE]...</p></blockquote>`)
    # on canonical HTML4 fragments, matching `Html::Parser#transform_markdown_alerts`.
    # `alert_labels` must be a 5-element Array of localized labels in `ALERT_TYPES` order:
    # `[note, tip, important, warning, caution]`.
    def transform_markdown_alerts(html, alert_labels)
      return unless Native.respond_to?(:transform_markdown_alerts)
      return unless valid_utf8_string?(html)
      return unless alert_labels.is_a?(Array) && alert_labels.size == 5

      Native.transform_markdown_alerts(html, alert_labels)
    end

    # Wraps `<figcaption>` elements (not already inside `<figure>`) together with their
    # immediately preceding sibling element in `<figure>...</figure>`, matching
    # `Html::Parser#wrap_all_figures_with_tags` on canonical HTML4 inputs.
    def wrap_all_figures_with_tags(html)
      return unless Native.respond_to?(:wrap_all_figures_with_tags)
      return unless valid_utf8_string?(html)

      Native.wrap_all_figures_with_tags(html)
    end

    # Single-FFI HTML post-processing pipeline combining outbound link tagging, list `<br>`
    # cleanup, image prefixing, image link wrapping, `<video>` normalization, fused codeblock
    # enhancements, table wrapping, Markdown alert transformation, empty `<p>` pruning,
    # colon-emoji replacement, raw-tag unescaping, `<figcaption>` wrapping, `@mention` linking,
    # and optional `Nokogiri::HTML` `body.inner_html` newline normalization.
    def postprocess_rendered_html(html, app_domain:, fullscreen_action_html: "", existing_usernames: [],
                                  base_url: "", run_target_blank: true, normalize_document: true,
                                  prefix_images_config: nil, alert_labels: nil)
      return unless valid_utf8_string?(html) && existing_usernames.is_a?(Array)
      return unless [app_domain, fullscreen_action_html, base_url].all?(String)

      if prefix_images_config || alert_labels
        return postprocess_rendered_html_full(
          html, app_domain, fullscreen_action_html, existing_usernames, base_url,
          run_target_blank, normalize_document, prefix_images_config, alert_labels
        )
      end

      return unless Native.respond_to?(:postprocess_rendered_html)

      Native.postprocess_rendered_html(
        html, app_domain.to_s, fullscreen_action_html.to_s, existing_usernames,
        base_url.to_s, run_target_blank ? true : false, normalize_document ? true : false
      )
    end

    # Renders the day links of the `calendar/_calendar_widget` month grid in one pass, matching
    # `CalendarHelper#legacy_calendar_grid_days_html`. Days are `Date#jd` Integers. Returns `nil`
    # for grids, paths, or `type_of` values outside the plain-ASCII, 1583-9999 fast path.
    def calendar_grid_days_html(grid_start_jd, grid_end_jd, display_month, event_day_jds, selected,
                                range_start_jd, range_end_jd, today_jd, base_path, type_of)
      return unless Native.respond_to?(:calendar_grid_days_html)
      return unless [grid_start_jd, grid_end_jd, display_month, range_start_jd, range_end_jd, today_jd].all?(Integer)
      return unless event_day_jds.instance_of?(Array) && base_path.instance_of?(String)
      return unless type_of.nil? || type_of.instance_of?(String)

      Native.calendar_grid_days_html(grid_start_jd, grid_end_jd, display_month, event_day_jds, selected ? true : false,
                                     range_start_jd, range_end_jd, today_jd, base_path, type_of)
    end

    # Quotes a String as JSON exactly like ActiveSupport's `string.to_json`, including its
    # HTML-safe escapes. Returns `nil` for String subclasses and non-UTF-8 or invalid strings.
    def json_quote(string, escape_html_entities: true)
      return unless Native.respond_to?(:json_quote)
      return unless string.instance_of?(String)

      Native.json_quote(string, escape_html_entities ? true : false)
    end

    # Exact ActiveSupport JSON byte length without allocating the serialized document.
    # Unsupported values (including non-string object keys) defer to the caller.
    def json_encoded_size(value, escape_html_entities: true)
      return unless Native.respond_to?(:json_encoded_size)

      Native.json_encoded_size(value, escape_html_entities ? true : false)
    end

    # Single-pass validator and streaming JSON byte-size checker for
    # `AgentSessionParsers::NormalizedDataValidator`.
    # Returns an Array of error strings (`[]` when valid), `:needs_legacy_size` when
    # structure and messages are valid but byte counting encountered an out-of-domain
    # value, or `nil` when full validation should defer to Ruby.
    def validate_agent_session_data(data, max_messages:, max_json_size:, escape_html_entities: true, check_size: true)
      return unless Native.respond_to?(:validate_agent_session_data)
      return unless max_messages.is_a?(Integer) && max_messages >= 0
      return unless max_json_size.is_a?(Integer) && max_json_size >= 0

      Native.validate_agent_session_data(
        data,
        max_messages,
        max_json_size,
        escape_html_entities ? true : false,
        check_size ? true : false,
      )
    end

    # Encodes plain data in one pass, byte-for-byte equal to `value.to_json` with ActiveSupport's
    # default `JSONGemEncoder`. The fast path covers Hash, Array, String, Symbol, Integer (64-bit),
    # true, false, and nil, with String or Symbol keys. Returns `nil` for anything else (Floats,
    # Times, subclasses such as SafeBuffer, other key types, non-UTF-8 strings, or nesting deeper
    # than 100) so callers can fall back to `value.to_json`.
    def encode_json(value, escape_html_entities: true)
      return unless Native.respond_to?(:encode_json)

      Native.encode_json(value, escape_html_entities ? true : false)
    end

    # Truncates an RSS (`<item>...</item>`) or Atom (`<entry>...</entry>`) XML feed string
    # to at most `max_items` items, preserving all non-item XML structure.
    # Returns the input String itself with zero allocations when the feed already contains
    # `<= max_items` items, or `nil` for non-Strings / invalid UTF-8.
    def truncate_feed_xml_items(xml, max_items)
      return unless Native.respond_to?(:truncate_feed_xml_items)
      return unless xml.instance_of?(String) && max_items.is_a?(Integer) && max_items.positive?

      Native.truncate_feed_xml_items(xml, max_items)
    end

    # Checks whether feed item `content` is predominantly HTML rather than Markdown/plain text,
    # matching `Feeds::AssembleArticleMarkdown#html_content?`.
    def feed_html_content(content)
      return unless Native.respond_to?(:feed_html_content)
      return unless content.instance_of?(String)

      Native.feed_html_content(content)
    end

    # Fuses the post-`ReverseMarkdown` normalizations in `Feeds::AssembleArticleMarkdown`:
    # strips `"```\n\n```"`, replaces `"&nbsp;"` and `"\u00A0"` with `" "`, and unescapes
    # `\_` inside `{% youtube ... %}` Liquid tags.
    def postprocess_feed_markdown(content)
      return unless Native.respond_to?(:postprocess_feed_markdown)
      return unless content.instance_of?(String)

      Native.postprocess_feed_markdown(content)
    end

    # Resolves relative URLs in inline `<img ... src="...">` tags and Markdown `![alt](path)`
    # image syntax in a single pass, matching `Feeds::AssembleArticleMarkdown#resolve_relative_image_urls`.
    def resolve_feed_markdown_images(content, base_url, feed_source_url)
      return unless Native.respond_to?(:resolve_feed_markdown_images)
      return unless content.instance_of?(String) && base_url.instance_of?(String) &&
        feed_source_url.instance_of?(String)

      Native.resolve_feed_markdown_images(content, base_url, feed_source_url)
    end

    # Formats up to 4 RSS/Atom category tags by stripping spaces and non-alphanumeric characters
    # and truncating each to 20 characters, matching `Feeds::AssembleArticleMarkdown#get_tags`.
    def format_feed_tags(categories)
      return unless Native.respond_to?(:format_feed_tags)
      return unless categories.is_a?(Array)

      Native.format_feed_tags(categories)
    end

    # Extracts `[email, name]` from an RSS/Atom author string in a single pass, matching
    # `Feeds::ResolveAuthor`.
    def extract_feed_author(author_string)
      return unless Native.respond_to?(:extract_feed_author)
      return unless author_string.instance_of?(String)

      Native.extract_feed_author(author_string)
    end

    # Scrubs Ruby file/line paths (`/path/to/file.rb:123` -> `"[path]"`) and truncates to 500
    # characters, matching `Feeds::Import#sanitize_error`.
    def sanitize_feed_error(message)
      return unless Native.respond_to?(:sanitize_feed_error)
      return unless message.instance_of?(String)

      Native.sanitize_feed_error(message)
    end

    # Verifies a Rails `encoded_masked_token` against the session's `encoded_real_token` in
    # constant time, matching `ActionController::RequestForgeryProtection#valid_authenticity_token?`.
    # Returns `true` or `false`, or `nil` if `encoded_real_token` is outside the 32-byte token domain.
    def verify_authenticity_token(encoded_masked_token, encoded_real_token, action_path = nil, request_method = nil)
      return unless Native.respond_to?(:verify_authenticity_token)
      return unless encoded_masked_token.instance_of?(String) && encoded_real_token.instance_of?(String)
      return unless (action_path.nil? || action_path.instance_of?(String)) &&
        (request_method.nil? || request_method.instance_of?(String))

      Native.verify_authenticity_token(encoded_masked_token, encoded_real_token, action_path, request_method)
    end

    # Verifies an HS256 JWT token against `secret` and `now_sec` in constant time, returning
    # the decoded payload Hash for standard flat payloads, `false` when malformed/invalid/expired,
    # or `nil` when the caller should fall back to `JWT.decode`.
    def verify_hs256_jwt(token, secret, now_sec = Time.now.to_i)
      return unless Native.respond_to?(:verify_hs256_jwt)
      return unless token.instance_of?(String) && secret.instance_of?(String) && now_sec.is_a?(Integer)

      Native.verify_hs256_jwt(token, secret, now_sec)
    end

    # Builds the single-statement `SET LOCAL synchronous_commit TO OFF; UPDATE "display_ad_events" ...`
    # SQL query for `BillboardEvent.add_impression_seconds`. Returns `:invalid` when `id` casts to nil,
    # the SQL String when valid, or `nil` for out-of-domain inputs.
    def billboard_event_update_sql(id, user_id, seconds, now_time, cutoff_time)
      return unless Native.respond_to?(:billboard_event_update_sql)
      return unless (user_id.nil? || user_id.is_a?(Integer)) && seconds.is_a?(Integer) &&
        now_time.respond_to?(:tv_sec) && cutoff_time.respond_to?(:tv_sec)

      now_utc = now_time.utc? ? now_time : now_time.getutc
      cutoff_utc = cutoff_time.utc? ? cutoff_time : cutoff_time.getutc
      Native.billboard_event_update_sql(
        id, user_id, seconds, now_utc.tv_sec, now_utc.usec, cutoff_utc.tv_sec, cutoff_utc.usec
      )
    end

    # Validates and builds the single-statement `SET LOCAL synchronous_commit TO OFF; INSERT INTO ...`
    # SQL query for `BillboardEvent.create_with_async_commit`. Returns the SQL String, `:invalid` when
    # validation fails, or `nil` when the caller should fall back to `legacy_create_with_async_commit`.
    def billboard_event_insert_sql(args)
      return unless Native.respond_to?(:billboard_event_insert_sql) && args.is_a?(Array)

      Native.billboard_event_insert_sql(args)
    end

    # Checks whether `origin` matches any whitespace-trimmed non-empty entry in `raw_origins`,
    # matching `raw_origins.to_s.split(",").map(&:strip).reject(&:empty?).include?(origin)`.
    def origin_in_comma_list(origin, raw_origins)
      return false if origin.nil? || raw_origins.nil?
      return unless Native.respond_to?(:origin_in_comma_list)
      return unless origin.instance_of?(String) && raw_origins.instance_of?(String)

      Native.origin_in_comma_list(origin, raw_origins)
    end

    # Checks whether `value` matches `Feeds::RecordConfigVisit::UUID_PATTERN`
    # (`/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i`).
    def valid_uuid(value)
      return false unless value.is_a?(String)
      return unless Native.respond_to?(:valid_uuid) && value.instance_of?(String)

      Native.valid_uuid(value)
    end

    # Computes `Digest::SHA256.digest("feed_events:#{user_id}").unpack1("q>")` for
    # `FeedEvents::BulkUpsert#call` on the stack with zero heap allocations.
    def feed_events_advisory_lock_key(user_id)
      return unless Native.respond_to?(:feed_events_advisory_lock_key)
      return unless user_id.is_a?(Integer) && user_id >= -2**63 && user_id < 2**63

      Native.feed_events_advisory_lock_key(user_id)
    end

    # Evaluates `ValidRequest#valid_request_origin?` without allocating `URI::HTTP` objects or
    # running `String#gsub` on the heap. Returns `true`, `false`, `:null_origin`, or `nil` when
    # the caller should fall back to `URI.parse`.
    def valid_request_origin(referer, origin, base_url, request_host, request_port)
      return unless Native.respond_to?(:valid_request_origin)

      Native.valid_request_origin(referer, origin, base_url, request_host, request_port)
    end

    # Extracts `[domain, path]` from a `PageView#referrer` string matching
    # `parsed_url = Addressable::URI.parse(referrer); [parsed_url.domain, parsed_url.path]`.
    def extract_referrer_domain_and_path(referrer)
      return unless Native.respond_to?(:extract_referrer_domain_and_path)
      return unless referrer.instance_of?(String)

      Native.extract_referrer_domain_and_path(referrer)
    end

    # Classifies `(method, path)` for `Middlewares::MetalTelemetryFastPath`, returning
    # `[:billboard_update, id]`, `[:billboard_create, nil]`, `[:page_view_update, id]`,
    # `[:page_view_create, nil]`, `[:ga_event_create, nil]`, `[:feed_events_create, nil]`,
    # `[:feed_config_visits_create, nil]`, or `nil`.
    def match_metal_telemetry_route(method, path)
      return unless Native.respond_to?(:match_metal_telemetry_route)
      return unless method.instance_of?(String) && path.instance_of?(String)

      Native.match_metal_telemetry_route(method, path)
    end

    # Parses a `POST /fallback_activity_recorder` JSON payload into the 11-key stringified Hash
    # expected by `Ga::TrackEventWorker`, returning `:invalid` on malformed JSON or `nil` when
    # the caller should fall back to `JSON.parse`.
    def extract_ga_event_params(json_body, app_url, user_id = nil)
      return unless Native.respond_to?(:extract_ga_event_params)
      return unless json_body.instance_of?(String) && (user_id.nil? || user_id.is_a?(Integer)) &&
        (app_url.nil? || app_url.instance_of?(String))

      Native.extract_ga_event_params(json_body, app_url, user_id)
    end

    # Validates and normalizes an Array of `FeedEvent` attribute Hashes in a single native pass
    # without instantiating `FeedEvent` ActiveRecord models, matching `FeedEvents::BulkUpsert#valid_events`.
    def validate_and_normalize_feed_events(events)
      return unless Native.respond_to?(:validate_and_normalize_feed_events) && events.is_a?(Array)

      Native.validate_and_normalize_feed_events(events)
    end

    # Builds the deduplicated PostgreSQL tuple `IN (...)` predicate for `FeedEvents::BulkUpsert`
    # timebox lookups without `Array#join` or `sanitize_sql_array` allocations.
    def feed_events_timebox_lookup_sql(events)
      return unless Native.respond_to?(:feed_events_timebox_lookup_sql) && events.is_a?(Array)

      Native.feed_events_timebox_lookup_sql(events)
    end

    # Deduplicates candidate `FeedEvent` Hashes against existing timebox tuples and earlier
    # batch entries in a single Rust pass, eliminating nested Ruby `Hash`/`Array` allocations.
    def deduplicate_feed_events(events, existing_tuples)
      return unless Native.respond_to?(:deduplicate_feed_events) &&
        events.is_a?(Array) && existing_tuples.is_a?(Array)

      Native.deduplicate_feed_events(events, existing_tuples)
    end

    # Computes `FeedEvent.article_freshness_multiplier` from UTC epoch float timestamps and
    # `lookback_days` setting in pure Rust.
    def article_freshness_multiplier(published_at_epoch, event_time_epoch, lookback_days)
      return unless Native.respond_to?(:article_freshness_multiplier) && lookback_days.is_a?(Integer)
      return unless (published_at_epoch.nil? || published_at_epoch.is_a?(Numeric)) &&
        (event_time_epoch.nil? || event_time_epoch.is_a?(Numeric))

      Native.article_freshness_multiplier(
        published_at_epoch&.to_f,
        event_time_epoch&.to_f,
        lookback_days,
      )
    end

    # Aggregates `[impressions_total, score, impression_users]` (or `[0, 0.0]` when no
    # impressions) for `FeedEvent.calculate_feed_config_counters` in a single Rust pass.
    def aggregate_feed_config_counters(rows, lookback_days)
      return unless Native.respond_to?(:aggregate_feed_config_counters) &&
        rows.is_a?(Array) && lookback_days.is_a?(Integer)

      Native.aggregate_feed_config_counters(rows, lookback_days)
    end

    # Encodes an integer ID in base 26 matching `Integer#to_s(26)` (e.g. `Comment#id_code_generated`).
    def encode_base26_id(id)
      return unless Native.respond_to?(:encode_base26_id)
      return unless valid_i64_integer?(id)

      Native.encode_base26_id(id)
    end

    # Formats UTC epoch seconds as `YYYY-MM-DDTHH:MM:SSZ` matching `Time.at(sec).utc.iso8601`.
    # Returns `nil` for timestamps outside years `0000..=9999`.
    def format_utc_iso8601(epoch_secs)
      return unless Native.respond_to?(:format_utc_iso8601)
      return unless valid_i64_integer?(epoch_secs)

      Native.format_utc_iso8601(epoch_secs)
    end

    # Builds the nested API comment tree from flat comment & deduplicated user buffers, applies
    # `max_depth` pruning and optional root pagination, and streams the Jbuilder-equivalent JSON
    # payload plus included comment IDs `[json_string, included_ids]` in a single Rust pass.
    def serialize_api_comments_json(
      comments_flat,
      users_flat,
      labels,
      max_depth:,
      single_root: false,
      root_offset: 0,
      root_limit: nil,
      escape_html_entities: true
    )
      return unless Native.respond_to?(:serialize_api_comments_json)
      return unless comments_flat.is_a?(Array) && users_flat.is_a?(Array) && labels.is_a?(Array)
      return unless valid_i64_integer?(max_depth) && valid_i64_integer?(root_offset)
      return unless root_limit.nil? || valid_i64_integer?(root_limit)

      Native.serialize_api_comments_json(
        comments_flat,
        users_flat,
        labels,
        max_depth,
        single_root ? true : false,
        root_offset,
        root_limit,
        escape_html_entities ? true : false,
      )
    end

    # Parses a `POST /bb_tabulations` JSON payload and builds the `BillboardEvent` `INSERT` SQL
    # in a single native call without `ActiveSupport::JSON.decode` or `ActionController::Parameters`.
    def billboard_event_create_from_json_sql(json_body, user_id, geolocation, header_user_agent, is_embed, now_time)
      return unless Native.respond_to?(:billboard_event_create_from_json_sql)
      return unless json_body.instance_of?(String) && (user_id.nil? || user_id.is_a?(Integer)) &&
        now_time.respond_to?(:tv_sec)

      now_utc = now_time.utc? ? now_time : now_time.getutc
      Native.billboard_event_create_from_json_sql(
        json_body, user_id, geolocation, header_user_agent, is_embed ? true : false, now_utc.tv_sec, now_utc.usec
      )
    end

    # Extracts deduplicated `[tag_name, url, options]` tuples from Markdown outside fenced and
    # single-line inline code spans, matching `LiquidEmbedExtractor.extract`.
    def extract_liquid_embed_tags(content)
      return unless content.instance_of?(String)

      Native.extract_liquid_embed_tags(content)
    end

    # Extracts deduplicated `http(s)://` URLs from Markdown outside fenced code blocks, inline
    # code spans, and single-line Liquid tags with trailing punctuation stripped, matching
    # `WebpageExtractor.extract`.
    def extract_markdown_webpage_urls(content)
      return unless content.instance_of?(String)

      Native.extract_markdown_webpage_urls(content)
    end

    # Extracts deduplicated Markdown (`!\[.*?\]\((.*?)\)`) and HTML (`<img.*?src=["'](.*?)["']`)
    # image URLs excluding `excluded_substring`, matching
    # `Articles::EnrichImageAttributes.store_image_if_appropriate`.
    def extract_markdown_and_html_image_urls(markdown, excluded_substring = "")
      return unless markdown.instance_of?(String) && excluded_substring.instance_of?(String)

      Native.extract_markdown_and_html_image_urls(markdown, excluded_substring)
    end

    # Cleans a comma-delimited tag list string in a single pass, matching
    # `ActsAsTaggableOn::TagParser#clean`.
    def clean_tag_list(input)
      return unless input.instance_of?(String)

      Native.clean_tag_list(input)
    end

    # Literal transcript substitutions, with no entity decoding or DOM normalization.
    # Non-UTF-8 strings and subclasses retain their Ruby encoding/gsub semantics.
    def wrap_untagged_codeblocks(html)
      return unless Native.respond_to?(:wrap_untagged_codeblocks)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.wrap_untagged_codeblocks(html)
    end

    # Replaces literal `[REDACTED]` markers with `<span class="agent-session-redacted">[REDACTED]</span>`.
    def style_redaction_markers(html)
      return unless Native.respond_to?(:style_redaction_markers)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.style_redaction_markers(html)
    end

    # Fuses code wrapping and marker styling after Rouge in one native call.
    def postprocess_transcript_html(html, redact: true)
      return unless Native.respond_to?(:postprocess_transcript_html)
      return unless html.instance_of?(String) && html.encoding == Encoding::UTF_8

      Native.postprocess_transcript_html(html, redact)
    end

    # Scans `cached_tag_list` (`", "`-delimited) in-place and returns the first tag matching
    # `allowed_tags` (or `Constants::Tags::FLARE_TAG_NAMES` when `allowed_tags` is nil),
    # `false` when no flare tag matches on valid input, or `nil` for out-of-domain inputs.
    def match_first_flare_tag(cached_tag_list, allowed_tags = nil)
      return unless Native.respond_to?(:match_first_flare_tag)
      return unless cached_tag_list.nil? || cached_tag_list.instance_of?(String)
      return unless allowed_tags.nil? || allowed_tags.is_a?(Array)

      Native.match_first_flare_tag(cached_tag_list, allowed_tags)
    end

    # Groups `[[article_id, cached_tag_list], ...]` pairs by their first matching flare tag
    # in a single native pass (`{ flare_tag => [article_ids] }`), matching
    # `Homepage::FetchTagFlares.articles_tag_flares`. Returns `nil` for out-of-domain inputs.
    def match_articles_flare_tags(pairs, allowed_tags = nil)
      return unless Native.respond_to?(:match_articles_flare_tags)
      return unless pairs.is_a?(Array) && (allowed_tags.nil? || allowed_tags.is_a?(Array))

      Native.match_articles_flare_tags(pairs, allowed_tags)
    end

    # Builds a single `(CASE <select_fragment>\nWHEN <v> THEN <f>...\nELSE <fallback> END)`
    # SQL expression, matching `Articles::Feeds::VariantQuery#build_score_element_from`.
    def build_relevancy_lever_sql(select_fragment, cases, fallback)
      return unless Native.respond_to?(:build_relevancy_lever_sql)
      return unless select_fragment.instance_of?(String) && cases.is_a?(Array)
      return unless fallback.is_a?(Integer) || fallback.is_a?(Float)

      Native.build_relevancy_lever_sql(select_fragment, cases, fallback)
    end

    # Compiles the joined `relevance_score_components_as_sql` expression for
    # `Articles::Feeds::VariantQuery` in a single pre-allocated Rust buffer.
    def build_variant_relevancy_score_sql(levers, has_user, minimize_ai)
      return unless Native.respond_to?(:build_variant_relevancy_score_sql)
      return unless levers.is_a?(Array)

      Native.build_variant_relevancy_score_sql(levers, has_user ? true : false, minimize_ai ? true : false)
    end

    # Encodes an HS256 JWT with payload `{"user_id":<user_id>,"exp":<exp>}` signed with `secret`,
    # matching `JWT.encode({ user_id: user_id, exp: exp }, secret)` byte-for-byte.
    def encode_hs256_jwt(user_id, exp, secret)
      return unless Native.respond_to?(:encode_hs256_jwt)
      return unless user_id.is_a?(Integer) && exp.is_a?(Integer) && secret.instance_of?(String)

      Native.encode_hs256_jwt(user_id, exp, secret)
    end

    # Masks a 32-byte base64-encoded real CSRF token with a 32-byte `one_time_pad` using Rails 8's
    # global CSRF token HMAC (`!real_csrf_token`), matching `form_authenticity_token`.
    def mask_authenticity_token(encoded_real_token, one_time_pad)
      return unless Native.respond_to?(:mask_authenticity_token)
      return unless encoded_real_token.instance_of?(String) && one_time_pad.instance_of?(String)

      Native.mask_authenticity_token(encoded_real_token, one_time_pad)
    end

    # Parses an `Origin`, `Referer`, or `passed_domain` header/param value for `AuthPassController`
    # into `[origin_host, normalized_csp_origin]`, or `nil` for non-standard inputs.
    def parse_auth_pass_origin(raw_origin)
      return unless Native.respond_to?(:parse_auth_pass_origin)
      return unless raw_origin.instance_of?(String) && !raw_origin.empty?

      Native.parse_auth_pass_origin(raw_origin)
    end

    # Builds the JSON response body for `AsyncInfoController#base_data` in a single allocation.
    def build_base_data_json(broadcast:, param:, token:, user: nil, client_geolocation: nil,
                             default_email_optin_allowed: false, creator: false)
      return unless Native.respond_to?(:build_base_data_json)
      return unless param.instance_of?(String) && token.instance_of?(String)

      Native.build_base_data_json(
        broadcast,
        param,
        token,
        user,
        client_geolocation,
        default_email_optin_allowed ? true : false,
        creator ? true : false,
      )
    end

    # Resolves the JSON response body for `FollowsController#bulk_show` in a single pass.
    def resolve_bulk_follow_json(viewer_id, is_user_type, ids, forward_flags, reverse_flags)
      return unless Native.respond_to?(:resolve_bulk_follow_json)
      return unless viewer_id.is_a?(Integer) && ids.is_a?(Array) &&
        forward_flags.is_a?(Array) && reverse_flags.is_a?(Array)

      Native.resolve_bulk_follow_json(viewer_id, is_user_type ? true : false, ids, forward_flags, reverse_flags)
    end

    # Classifies a `User-Agent` header into `:mobile_in_app`, `:mobile_web`, `:desktop`, or `:unknown`
    # in a single pass, matching `Billboards::FilteredAdsQuery#browser_context_ads`.
    def classify_billboard_browser_context(user_agent)
      return unless Native.respond_to?(:classify_billboard_browser_context)
      return unless user_agent.instance_of?(String)

      Native.classify_billboard_browser_context(user_agent)
    end

    # Checks whether an ISO 3166 code (e.g. `"US-CA"`) falls within any of `geo_codes`,
    # matching `Geolocation.code_covered_by?(code, geo_codes)` with zero allocations.
    # rubocop:disable Style/ReturnNilInPredicateMethodDefinition
    def geolocation_code_covered_by?(code, geo_codes)
      return unless Native.respond_to?(:geolocation_code_covered_by)
      return unless (code.nil? || code.instance_of?(String)) && geo_codes.is_a?(Array)

      Native.geolocation_code_covered_by(code, geo_codes)
    end
    # rubocop:enable Style/ReturnNilInPredicateMethodDefinition

    # Extracts the 2-letter uppercase ISO 3166-1 alpha-2 country code from a geolocation header,
    # matching `BillboardsController#viewer_country`. Returns `false` when no country code matches.
    def extract_viewer_country(geo)
      return unless Native.respond_to?(:extract_viewer_country)
      return unless geo.nil? || geo.instance_of?(String)

      Native.extract_viewer_country(geo)
    end

    # Compiles the SQL predicate for `Billboards::FilteredAdsQuery` tag matching in a single pass.
    # rubocop:disable Style/OptionalBooleanParameter
    def build_billboard_tag_clause_sql(tags, include_untagged = true, optimized_taggable = false)
      return unless Native.respond_to?(:build_billboard_tag_clause_sql)
      return unless tags.is_a?(Array)

      Native.build_billboard_tag_clause_sql(tags, include_untagged ? true : false, optimized_taggable ? true : false)
    end
    # rubocop:enable Style/OptionalBooleanParameter

    # Compiles the SQL predicate for `Billboards::FilteredAdsQuery#role_filtered_ads` in a single pass.
    def build_billboard_role_filter_sql(role_names)
      return unless Native.respond_to?(:build_billboard_role_filter_sql)
      return unless role_names.is_a?(Array)

      Native.build_billboard_role_filter_sql(role_names)
    end

    # Compiles the CTE SQL query for `Billboard.weighted_random_selection` in a single allocation.
    def build_billboard_weighted_random_sql(base_query, target_article_id, low_impressions, random_val)
      return unless Native.respond_to?(:build_billboard_weighted_random_sql)
      return unless base_query.instance_of?(String) &&
        (target_article_id.nil? || target_article_id.is_a?(Integer)) &&
        (low_impressions.nil? || low_impressions.is_a?(Integer))

      native_random = native_float(random_val)
      return unless native_random

      Native.build_billboard_weighted_random_sql(base_query, target_article_id, low_impressions, native_random)
    end

    # Compiles the CTE SQL query for `Billboard.new_only_random_selection` in a single allocation.
    def build_billboard_new_only_sql(base_query, low_impressions, fallback_limit)
      return unless Native.respond_to?(:build_billboard_new_only_sql)
      return unless base_query.instance_of?(String) &&
        low_impressions.is_a?(Integer) && fallback_limit.is_a?(Integer)

      Native.build_billboard_new_only_sql(base_query, low_impressions, fallback_limit)
    end

    # Compiles the combined SQL `WHERE` predicate for `Billboards::FilteredAdsQuery#call`.
    def build_filtered_ads_where_sql(params_array)
      return unless Native.respond_to?(:build_filtered_ads_where_sql) && params_array.is_a?(Array)

      Native.build_filtered_ads_where_sql(params_array)
    end

    # Returns the sorted Array of all 228 canonical syntax highlighting language tags,
    # matching `Articles::DetectCodeBlockLanguages::SUPPORTED_LANGUAGE_TAGS`.
    def syntax_supported_language_tags
      return unless Native.respond_to?(:syntax_supported_language_tags)

      Native.syntax_supported_language_tags
    end

    # Returns the `tag => title_or_criteria` Hash for all 228 supported language tags,
    # matching `Articles::DetectCodeBlockLanguages.language_criteria`.
    def syntax_language_criteria
      return unless Native.respond_to?(:syntax_language_criteria)

      Native.syntax_language_criteria
    end

    # Resolves a lexer name or alias to its canonical tag (e.g. `"js"` => `"javascript"`),
    # matching `Rouge::Lexer.find(name)&.tag`.
    def syntax_lexer_tag(name)
      return if name.nil?
      return unless Native.respond_to?(:syntax_lexer_tag)

      str = name.to_s
      str = str.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) unless str.encoding == Encoding::UTF_8
      return unless str.valid_encoding?

      Native.syntax_lexer_tag(str)
    end

    # Normalizes an arbitrary language hint to a supported canonical tag or `"plaintext"`,
    # matching `Articles::DetectCodeBlockLanguages#normalize_language`.
    def syntax_normalize_language(language)
      return "plaintext" unless Native.respond_to?(:syntax_normalize_language)

      str = language.to_s
      str = str.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) unless str.encoding == Encoding::UTF_8
      return "plaintext" unless str.valid_encoding?

      Native.syntax_normalize_language(str) || "plaintext"
    end

    # Resolves a lexer tag with CGI query options (`?mimetype=...`) and `"guess"` source/shebang
    # detection, matching `Rouge::Lexer.find_fancy(lang, code)&.tag`.
    def syntax_find_fancy_tag(lang, code = nil, rescue_ambiguous: true)
      return unless Native.respond_to?(:syntax_find_fancy_tag)

      lang_str = coerce_optional_utf8_string(lang)
      return if !lang.nil? && lang_str.nil?

      code_str = coerce_optional_utf8_string(code)
      Native.syntax_find_fancy_tag(lang_str, code_str, rescue_ambiguous ? true : false)
    end

    # Extracts the file extension from `path` and resolves its canonical lexer tag,
    # matching `AgentSessionsHelper#language_from_path`.
    def syntax_language_from_path(path)
      return if path.nil?
      return unless Native.respond_to?(:syntax_language_from_path)

      str = coerce_optional_utf8_string(path)
      return unless str

      Native.syntax_language_from_path(str)
    end

    # Highlights `code` for `lang` and returns the inner `<span class="...">` HTML stream,
    # matching `Rouge::Formatters::HTML.new.format(lexer.lex(code))`.
    def syntax_highlight_html(code, lang = nil)
      return "" if code.nil?
      return unless Native.respond_to?(:syntax_highlight_html)

      code_str = coerce_optional_utf8_string(code)
      return unless code_str

      lang_str = coerce_optional_utf8_string(lang)
      Native.syntax_highlight_html(code_str, lang_str)
    end

    # Highlights a fenced Markdown code block and wraps it in
    # `<div class="highlight"><pre class="highlight {tag}"><code>...</code></pre></div>`,
    # matching `Redcarpet::Render::HTMLRouge#block_code`.
    def syntax_highlight_code_block(code, lang = nil)
      return unless Native.respond_to?(:syntax_highlight_code_block)

      code_str = coerce_optional_utf8_string(code)
      return unless code_str

      lang_str = coerce_optional_utf8_string(lang)
      Native.syntax_highlight_code_block(code_str, lang_str)
    end

    # Decodes a PNG, JPEG, GIF (first frame), or WebP binary String into an in-memory
    # `ForemNative::SocialCanvas`.
    def social_image_decode(bytes)
      Native.social_image_decode(bytes.to_s)
    end

    # Loads and caches a static mask image (such as `app/assets/images/rounded_mask.png`)
    # in Rust memory, returning a fresh `ForemNative::SocialCanvas` clone.
    def social_image_open_cached_mask(path)
      Native.social_image_open_cached_mask(path.to_s)
    end

    # Opens a local file path, URI, or IO-like object and decodes it into an in-memory
    # `ForemNative::SocialCanvas` (using the in-memory Rust cache for static mask paths).
    def social_image_open(path_or_url)
      return social_image_open_cached_mask(path_or_url) if path_or_url == "app/assets/images/rounded_mask.png"

      bytes = if path_or_url.respond_to?(:open)
                path_or_url.open(&:read)
              elsif path_or_url.to_s.match?(%r{\A[A-Za-z][A-Za-z0-9+\-.]*://}) &&
                  (uri = URI.parse(path_or_url.to_s)).respond_to?(:open)
                uri.open(&:read)
              else
                File.binread(path_or_url.to_s)
              end
      social_image_decode(bytes)
    end

    # Draws the 400x209 ellipse mesh on `base_color`, applies `-blur 0x48`, and resizes to
    # `1200x627!` with `-filter Gaussian`, returning a `ForemNative::SocialCanvas`.
    def social_image_draw_background(base_color, blobs)
      Native.social_image_draw_background(base_color.to_s, blobs)
    end

    # Draws the article browser-window frame onto `canvas` in place and returns `canvas`.
    def social_image_draw_window(canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_draw_window(target)
      target
    end

    # Draws the profile browser-window frame with `brand_color` onto `canvas` in place and returns `canvas`.
    def social_image_draw_profile_window(canvas, brand_color)
      target = coerce_social_canvas(canvas)
      Native.social_image_draw_profile_window(target, brand_color.to_s)
      target
    end

    # Renders a `label:` or `caption:` text image in memory using the cached TrueType font at `font_path`.
    def social_image_render_text(kind, text, font_path, pointsize, color, width: nil)
      Native.social_image_render_text(
        kind.to_s,
        text.to_s,
        font_path.to_s,
        pointsize.to_f,
        color.to_s,
        width&.to_i,
      )
    end

    # Resizes `logo_canvas` to `x30` and composites it onto the window title bar of `canvas`.
    def social_image_add_logo(canvas, logo_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_logo(target, coerce_social_canvas(logo_canvas))
      target
    end

    # Draws the opening quote mark in `accent_color` and composites `quote_canvas` onto `canvas`.
    def social_image_add_quote(canvas, quote_canvas, font_path, accent_color)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_quote(
        target,
        coerce_social_canvas(quote_canvas),
        font_path.to_s,
        accent_color.to_s,
      )
      target
    end

    # Resizes `author_canvas` and `mask_canvas` to `64x64`, composites them onto `canvas`,
    # and draws the 3px circular border.
    def social_image_add_profile_image(canvas, author_canvas, mask_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_profile_image(
        target,
        coerce_social_canvas(author_canvas),
        coerce_social_canvas(mask_canvas),
      )
      target
    end

    # Resizes and `DstOut`-masks `author_canvas` to `112x112`, draws the white halo ring,
    # composites the circular avatar, and draws the 3px black border onto `canvas`.
    def social_image_add_profile_card_avatar(canvas, author_canvas, mask_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_profile_card_avatar(
        target,
        coerce_social_canvas(author_canvas),
        coerce_social_canvas(mask_canvas),
      )
      target
    end

    # Composites the profile name, `@handle`, and Follow button label onto `canvas`.
    def social_image_add_profile_header(canvas, name_canvas, handle_canvas, follow_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_profile_header(
        target,
        coerce_social_canvas(name_canvas),
        coerce_social_canvas(handle_canvas),
        coerce_social_canvas(follow_canvas),
      )
      target
    end

    # Composites the profile bio onto `canvas`.
    def social_image_add_profile_bio(canvas, bio_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_profile_bio(target, coerce_social_canvas(bio_canvas))
      target
    end

    # Composites the profile footer metadata line onto `canvas`.
    def social_image_add_profile_meta(canvas, meta_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_profile_meta(target, coerce_social_canvas(meta_canvas))
      target
    end

    # Composites the article author name and metadata line onto `canvas`.
    def social_image_add_byline(canvas, name_canvas, meta_canvas)
      target = coerce_social_canvas(canvas)
      Native.social_image_add_byline(
        target,
        coerce_social_canvas(name_canvas),
        coerce_social_canvas(meta_canvas),
      )
      target
    end

    # Renders a nested comment tree (`CommentsHelper#nested_comments`) and its full partial
    # hierarchy in a single native pass, returning `[html, current_comment_index, shown_billboard]`
    # or `nil` when any input falls outside the native domain.
    def render_comment_tree(static_ctx, view_ctx, authors_flat, nodes_flat, root_count)
      return unless Native.respond_to?(:render_comment_tree)
      return unless static_ctx.is_a?(Array) && view_ctx.is_a?(Array)
      return unless authors_flat.is_a?(Array) && nodes_flat.is_a?(Array)
      return unless root_count.is_a?(Integer) && root_count >= 0

      Native.render_comment_tree(static_ctx, view_ctx, authors_flat, nodes_flat, root_count)
    end

    # Renders a `<a class="crayons-tag ...">` pill matching `ApplicationHelper#render_tag_link`
    # byte-for-byte, or `nil` when any argument is a String subclass (`SafeBuffer`), non-UTF-8,
    # an empty/`/`-containing route segment, or a malformed `#rrggbb` color hex.
    def render_tag_link(tag_name, tag_route, bg_color_hex, filled: false, monochrome: false,
                        classes: "", path_suffix: "")
      return unless Native.respond_to?(:render_tag_link)
      return unless tag_name.instance_of?(String) && tag_route.instance_of?(String) &&
        bg_color_hex.instance_of?(String) && classes.instance_of?(String) && path_suffix.instance_of?(String)

      Native.render_tag_link(
        tag_name,
        tag_route,
        bg_color_hex,
        filled ? true : false,
        monochrome ? true : false,
        classes,
        path_suffix,
      )
    end

    # Renders `1..=N` story cards matching `app/views/articles/_single_story.html.erb` into a
    # single UTF-8 HTML buffer, or `nil` when any input falls outside the native domain.
    def render_story_cards(static_ctx, view_ctx, authors_flat, orgs_flat, cards_flat)
      return unless Native.respond_to?(:render_story_cards)
      return unless static_ctx.is_a?(Array) && view_ctx.is_a?(Array)
      return unless authors_flat.is_a?(Array) && orgs_flat.is_a?(Array) && cards_flat.is_a?(Array)

      Native.render_story_cards(static_ctx, view_ctx, authors_flat, orgs_flat, cards_flat)
    end

    # Renders a deterministic `400x400` 8-bit RGB PNG mascot avatar from `traits`
    # (`{ palette: { bg:, halo:, ... }, backdrop:, outfit:, arm:, head:, topper:, eyes:,
    # accessory:, cheeks:, mouth: }`), replacing `MiniMagick::Tool::Convert` in
    # `Images::ProfileImageGenerator`.
    def render_profile_image_png(traits)
      raise ArgumentError, "traits must be a Hash" unless traits.is_a?(Hash)

      palette = traits[:palette] || traits["palette"]
      raise ArgumentError, "traits[:palette] must be a Hash" unless palette.is_a?(Hash)

      flat = PROFILE_AVATAR_PALETTE_KEYS.map do |key|
        (palette.key?(key) ? palette[key] : palette[key.to_s]).to_s
      end
      PROFILE_AVATAR_STYLE_KEYS.each do |key|
        flat << (traits.key?(key) ? traits[key] : traits[key.to_s]).to_s
      end

      Native.render_profile_image_png(flat)
    end

    # Inspects raw image bytes without full pixel decompression, returning
    # `{ format: String, width: Integer, height: Integer, frame_count: Integer,
    # exif_orientation: Integer }`. Raises `ArgumentError` on unrecognized or corrupt bytes.
    def image_inspect(bytes)
      fmt, width, height, frame_count, exif_orientation = Native.image_inspect(bytes.to_s)
      {
        format: fmt,
        width: width,
        height: height,
        frame_count: frame_count,
        exif_orientation: exif_orientation
      }
    end

    # Inspects an image file at `path`, returning the `image_inspect` Hash.
    def image_inspect_file(path)
      image_inspect(File.binread(path.to_s))
    end

    # Counts animation frames / container pages in the image file at `path`.
    def image_frame_count(path)
      image_inspect_file(path)[:frame_count]
    end

    # Strips EXIF/XMP/IPTC/comment/trailing metadata (losslessly when EXIF orientation is `1`,
    # or orienting pixels and re-encoding when EXIF orientation is `2..=8`) for images with
    # `<= frame_strip_max` frames. Returns modified binary `String` or `nil` when unchanged.
    def image_strip_and_auto_orient(bytes, frame_strip_max: 150)
      Native.image_strip_and_auto_orient(bytes.to_s, frame_strip_max.to_i)
    end

    # Strips metadata and applies EXIF orientation in-place at `path` when modified.
    # Returns `true` when the file was updated, or `false` when already clean / skipped.
    def strip_and_auto_orient_file!(path, frame_strip_max: 150)
      file_path = path.to_s
      updated = image_strip_and_auto_orient(File.binread(file_path), frame_strip_max: frame_strip_max)
      return false if updated.nil?

      File.binwrite(file_path, updated)
      true
    end

    # Resizes to cover `width x height` and crops according to `gravity` (`"Center"`, `"North"`,
    # `"South"`, `"East"`, `"West"`, etc.), returning `[encoded_bytes, format_str]`.
    def image_resize_to_fill(bytes, width, height, gravity = "Center", font_path: nil)
      Native.image_resize_to_fill(
        bytes.to_s,
        width.to_i,
        height.to_i,
        gravity.to_s,
        font_path&.to_s,
      )
    end

    # Downscales proportionally so dimensions do not exceed `max_width x max_height` (never
    # upscaling smaller images), returning `[encoded_bytes, format_str]`.
    def image_resize_to_limit(bytes, max_width, max_height, font_path: nil)
      Native.image_resize_to_limit(
        bytes.to_s,
        max_width&.to_i,
        max_height&.to_i,
        font_path&.to_s,
      )
    end

    # Decodes any supported raster or SVG image and encodes it as an 8-bit PNG (preserving alpha).
    # Pass `reject_blank: true` to raise `ArgumentError` if the decoded canvas has no visible pixels.
    def image_convert_to_png(bytes, font_path: nil, reject_blank: false)
      Native.image_convert_to_png_checked(
        bytes.to_s,
        font_path&.to_s,
        reject_blank ? true : false,
      )
    end

    # Resizes an image to fit within `width x height` and encodes as PNG (`Images::GenerateSubforemImages`).
    def subforem_resize_png(bytes, width, height, font_path: nil)
      Native.subforem_resize_png(bytes.to_s, width.to_i, height.to_i, font_path&.to_s)
    end

    # Composites `logo_bytes` (`300x300` fit at `+350+100`) over `background_bytes` (cropped to
    # `1000x500` when `custom_background` is true) and encodes as PNG (`Images::GenerateSubforemImages`).
    def subforem_social_image_png(logo_bytes, background_bytes, custom_background: false, font_path: nil)
      Native.subforem_social_image_png(
        logo_bytes.to_s,
        background_bytes.to_s,
        custom_background ? true : false,
        font_path&.to_s,
      )
    end

    # Computes `AhoyEmail::Utils.signature(token:, campaign:, url:)` on the stack with zero
    # intermediate Base64 or OpenSSL allocations.
    def ahoy_signature(secret_token, token, campaign, url)
      return unless Native.respond_to?(:ahoy_signature)
      return unless secret_token.is_a?(String) && !secret_token.empty?

      Native.ahoy_signature(secret_token, token.to_s, campaign.to_s, url.to_s)
    end

    # Classifies and rewrites a single URL for Ahoy email click tracking.
    # Returns the decorated String, `false` when guaranteed unchanged/skipped, or `nil` when
    # the input falls outside the strict fast-path domain and should defer to Ruby.
    def ahoy_decorate_url(href, app_domain, token, campaign, secret_token, external_base_url = nil)
      return unless Native.respond_to?(:ahoy_decorate_url)
      return unless href.instance_of?(String) && app_domain.is_a?(String) &&
        token.is_a?(String) && secret_token.is_a?(String) && !secret_token.empty?
      return unless campaign.nil? || campaign.is_a?(String)
      return unless external_base_url.nil? || external_base_url.is_a?(String)

      Native.ahoy_decorate_url(href, app_domain, token, campaign, secret_token, external_base_url)
    end

    # Single-pass streaming `<a href>` rewriter for email HTML fragments, honoring
    # `data-skip-click` and `&amp;` unescaping without constructing a Nokogiri DOM.
    # Returns `nil` when the fragment falls outside the fast-path domain.
    def ahoy_decorate_html(html, app_domain, token, campaign, secret_token, external_base_url = nil)
      return unless Native.respond_to?(:ahoy_decorate_html)
      return unless html.instance_of?(String) && app_domain.is_a?(String) &&
        token.is_a?(String) && secret_token.is_a?(String) && !secret_token.empty?
      return unless campaign.nil? || campaign.is_a?(String)
      return unless external_base_url.nil? || external_base_url.is_a?(String)

      Native.ahoy_decorate_html(html, app_domain, token, campaign, secret_token, external_base_url)
    end

    # Single-FFI-crossing recursive decorator for Customer.io `message_data` Hash/Array/String
    # payloads. Returns untouched Ruby Strings by reference and `nil` on out-of-domain values.
    def ahoy_decorate_payload(payload, app_domain, token, campaign, secret_token, external_base_url = nil)
      return unless Native.respond_to?(:ahoy_decorate_payload)
      return unless app_domain.is_a?(String) && token.is_a?(String) &&
        secret_token.is_a?(String) && !secret_token.empty?
      return unless campaign.nil? || campaign.is_a?(String)
      return unless external_base_url.nil? || external_base_url.is_a?(String)

      Native.ahoy_decorate_payload(payload, app_domain, token, campaign, secret_token, external_base_url)
    end

    # Formats a UTC Unix epoch timestamp into Forem's English `readable_publish_date`
    # (`"%b %-e"` in `current_year`, `"%b %-d '%y"` otherwise). Returns `nil` when out of range.
    def format_readable_publish_date(epoch_secs, current_year)
      return unless Native.respond_to?(:format_readable_publish_date)
      return unless valid_i64_integer?(epoch_secs) && valid_i64_integer?(current_year)

      Native.format_readable_publish_date(epoch_secs, current_year)
    end

    # Single-pass streaming JSON serializer for `/api/articles` (v0 & v1).
    # Accepts flat article, user, organization, flare-tag, base-URL, and config Arrays
    # and returns the encoded JSON String, or `nil` when any entry falls outside the
    # strict fast-path domain and should fall back to Ruby.
    def serialize_api_articles_json(articles_flat, users_flat, orgs_flat, flare_tags_flat, base_urls, config)
      return unless Native.respond_to?(:serialize_api_articles_json)
      return unless articles_flat.is_a?(Array) && users_flat.is_a?(Array) &&
        orgs_flat.is_a?(Array) && flare_tags_flat.is_a?(Array) &&
        base_urls.is_a?(Array) && config.is_a?(Array)

      Native.serialize_api_articles_json(articles_flat, users_flat, orgs_flat, flare_tags_flat, base_urls, config)
    end

    # Formats a UTC Unix epoch timestamp with millisecond precision into
    # `"YYYY-MM-DDTHH:MM:SS.mmmZ"`, matching ActiveSupport's `TimeWithZone#as_json`.
    def format_utc_iso8601_millis(epoch_secs, millis)
      return unless Native.respond_to?(:format_utc_iso8601_millis)
      return unless valid_i64_integer?(epoch_secs) && valid_i64_integer?(millis)

      Native.format_utc_iso8601_millis(epoch_secs, millis)
    end

    # Single-pass streaming JSON serializer for `/api/articles/:id` and
    # `/api/articles/:username/:slug` (v0 & v1), including `body_html` and `body_markdown`.
    def serialize_api_article_show_json(
      article_flat,
      body_html,
      body_markdown,
      users_flat,
      orgs_flat,
      flare_tags_flat,
      base_urls,
      config
    )
      return unless Native.respond_to?(:serialize_api_article_show_json)
      return unless article_flat.is_a?(Array) && users_flat.is_a?(Array) &&
        orgs_flat.is_a?(Array) && flare_tags_flat.is_a?(Array) &&
        base_urls.is_a?(Array) && config.is_a?(Array)
      return unless (body_html.nil? || body_html.is_a?(String)) &&
        (body_markdown.nil? || body_markdown.is_a?(String))

      Native.serialize_api_article_show_json(
        article_flat, body_html, body_markdown, users_flat, orgs_flat, flare_tags_flat, base_urls, config
      )
    end

    # Single-pass streaming JSON serializer for `/api/articles/search` (v0 & v1).
    def serialize_api_articles_search_json(
      articles_flat,
      include_body_markdown,
      single_body_markdown,
      users_flat,
      orgs_flat,
      flare_tags_flat,
      base_urls,
      config
    )
      return unless Native.respond_to?(:serialize_api_articles_search_json)
      return unless articles_flat.is_a?(Array) && users_flat.is_a?(Array) &&
        orgs_flat.is_a?(Array) && flare_tags_flat.is_a?(Array) &&
        base_urls.is_a?(Array) && config.is_a?(Array)
      return unless single_body_markdown.nil? || single_body_markdown.is_a?(String)

      Native.serialize_api_articles_search_json(
        articles_flat, include_body_markdown ? true : false, single_body_markdown,
        users_flat, orgs_flat, flare_tags_flat, base_urls, config
      )
    end

    # Single-pass streaming JSON serializer for `/api/articles/me(/:status)` (v0 & v1).
    def serialize_api_articles_me_json(articles_flat, user_flat, orgs_flat, flare_tags_flat, base_urls, config)
      return unless Native.respond_to?(:serialize_api_articles_me_json)
      return unless articles_flat.is_a?(Array) && user_flat.is_a?(Array) &&
        orgs_flat.is_a?(Array) && flare_tags_flat.is_a?(Array) &&
        base_urls.is_a?(Array) && config.is_a?(Array)

      Native.serialize_api_articles_me_json(articles_flat, user_flat, orgs_flat, flare_tags_flat, base_urls, config)
    end

    # Selects up to 3 public reaction category indices sorted by `(-count, position)`
    # matching `Reactable#public_reaction_categories`.
    def select_top_public_reaction_categories(counts_flat, categories_flat)
      return unless Native.respond_to?(:select_top_public_reaction_categories)
      return unless counts_flat.is_a?(Array) && categories_flat.is_a?(Array)

      Native.select_top_public_reaction_categories(counts_flat, categories_flat)
    end

    # Single-pass streaming JSON serializer for `/search/feed_content`
    # (`Homepage::ArticleSerializer` / `Homepage::FetchArticles` / `Search::Article`).
    # Accepts flat article, user, organization, flare-tag, reaction-category,
    # reaction-count, reaction-count-lengths, and config Arrays and returns the
    # encoded `{"result":[...]}` JSON String, or `nil` when any entry falls outside
    # the strict fast-path domain and should fall back to Ruby.
    def serialize_homepage_articles_json(
      articles_flat,
      users_flat,
      orgs_flat,
      flare_tags_flat,
      reaction_categories_flat,
      reaction_counts_flat,
      reaction_counts_lens,
      config
    )
      return unless Native.respond_to?(:serialize_homepage_articles_v2_json)
      return unless articles_flat.is_a?(Array) && users_flat.is_a?(Array) &&
        orgs_flat.is_a?(Array) && flare_tags_flat.is_a?(Array) &&
        reaction_categories_flat.is_a?(Array) && reaction_counts_flat.is_a?(Array) &&
        reaction_counts_lens.is_a?(Array) && config.is_a?(Array)

      Native.serialize_homepage_articles_v2_json(
        articles_flat,
        users_flat,
        orgs_flat,
        flare_tags_flat,
        reaction_categories_flat,
        reaction_counts_flat,
        reaction_counts_lens,
        config,
      )
    end

    # Formats a finite Float matching Ruby's `Float#to_s` / `ActiveSupport::JSON.encode`
    # for `±0.0`, exact integer floats in `(-1e15, 1e15)`, and exact dyadic 1/16ths in
    # `(-1e9, 1e9)`. Returns `nil` for non-finite, non-dyadic, or scientific-notation floats.
    def format_json_float(value)
      return unless Native.respond_to?(:format_json_float)
      return unless value.is_a?(Float)

      Native.format_json_float(value)
    end

    # Single-pass streaming JSON serializer for `GET /reactions?article_id=...`.
    # Accepts `user_id` (Integer or nil), `column_names` (`Reaction.column_names`),
    # `reaction_rows` (Array of plucked column Arrays or attribute Hashes; `"readinglist"`
    # rows are partitioned after public reactions in place), and `article_counts`
    # (`[{ category:, count: }, ...]`). Returns `nil` for out-of-domain inputs.
    def serialize_article_reactions_json(user_id, column_names, reaction_rows, article_counts)
      return unless Native.respond_to?(:serialize_article_reactions_json)
      return unless (user_id.nil? || valid_i64_integer?(user_id)) &&
        column_names.is_a?(Array) && reaction_rows.is_a?(Array) && article_counts.is_a?(Array)

      Native.serialize_article_reactions_json(user_id, column_names, reaction_rows, article_counts)
    end

    # Single-pass streaming JSON serializer for `GET /reactions?commentable_id=...&commentable_type=...`.
    # Accepts `user_id` (Integer or nil), `column_names` (`Reaction.column_names`),
    # `reactions` (Array of attribute Hashes or plucked column Arrays), and `comment_rows`
    # (Array of `[id, count]` pairs or `{ id:, count: }` Hashes). Returns `nil` for
    # out-of-domain inputs.
    def serialize_comment_reactions_json(user_id, column_names, reactions, comment_rows)
      return unless Native.respond_to?(:serialize_comment_reactions_json)
      return unless (user_id.nil? || valid_i64_integer?(user_id)) &&
        column_names.is_a?(Array) && reactions.is_a?(Array) && comment_rows.is_a?(Array)

      Native.serialize_comment_reactions_json(user_id, column_names, reactions, comment_rows)
    end

    # Formats a UTC Unix epoch timestamp (Integer seconds) as `"%b %e, %Y"` (e.g.
    # `"Jan  5, 2026"` / `"Nov 24, 2026"`), matching English `I18n.l(time, format: :json)`.
    # Returns `nil` for non-integers or years outside `1000..=9999`.
    def format_joined_at_date(epoch_secs)
      return unless Native.respond_to?(:format_joined_at_date)
      return unless valid_i64_integer?(epoch_secs)

      Native.format_joined_at_date(epoch_secs)
    end

    # Single-pass streaming JSON serializer for `Api::UsersController` (`show`, `me`, `search`).
    # `user_fields` is a 10-element flat Array:
    # `[id, username, name, twitter_username, github_username, summary, location,`
    # ` website_url, created_at_sec, profile_image]`.
    def serialize_api_user_json(user_fields, extended: false, email: nil, badge_ids: nil, followers_count: nil)
      return unless Native.respond_to?(:serialize_api_user_json)
      return unless user_fields.is_a?(Array) && user_fields.size == 10
      return unless followers_count.nil? || valid_i64_integer?(followers_count)

      Native.serialize_api_user_json(user_fields, extended ? true : false, email, badge_ids, followers_count)
    end

    # Single-pass streaming JSON serializer for `Api::OrganizationsController#users`.
    # `users_flat` is a flat Array with a 10-element stride matching `serialize_api_user_json`.
    def serialize_api_users_json(users_flat)
      return unless Native.respond_to?(:serialize_api_users_json)
      return unless users_flat.is_a?(Array) && (users_flat.size % 10).zero?

      Native.serialize_api_users_json(users_flat)
    end

    # Single-pass streaming JSON serializer for `Api::OrganizationsController#show` (v0 & v1).
    # `org_fields` is a 13-element flat Array:
    # `[id, username, name, summary, twitter_username, github_username, url, location,`
    # ` tech_stack, tag_line, story, created_at_sec, profile_image]`.
    def serialize_api_organization_json(org_fields)
      return unless Native.respond_to?(:serialize_api_organization_json)
      return unless org_fields.is_a?(Array) && org_fields.size == 13

      Native.serialize_api_organization_json(org_fields)
    end

    # Escapes `text` for XML 1.0 text nodes matching `Builder::XChar.encode`
    # (CP1252 `U+0080..=U+009F` remapping, invalid XML 1.0 char replacement,
    # and `&`/`<`/`>` escaping). Returns `nil` for non-String or non-UTF-8 inputs.
    def xml_escape_text(text)
      return unless Native.respond_to?(:xml_escape_text)
      return unless text.is_a?(String)

      Native.xml_escape_text(text)
    end

    # Escapes `text` for XML 1.0 double-quoted attribute values matching
    # `Builder::XmlBase#_escape_attribute` (text escaping plus `\n`, `\r`, `"`).
    # Returns `nil` for non-String or non-UTF-8 inputs.
    def xml_escape_attribute(text)
      return unless Native.respond_to?(:xml_escape_attribute)
      return unless text.is_a?(String)

      Native.xml_escape_attribute(text)
    end

    # Formats `(epoch_secs, utc_offset_secs)` as RFC 822 (`%a, %d %b %Y %H:%M:%S %z`)
    # matching `Time#to_fs(:rfc822)`. Returns `nil` for out-of-domain offsets/years.
    def format_rfc822_timestamp(epoch_secs, utc_offset_secs = 0)
      return unless Native.respond_to?(:format_rfc822_timestamp)
      return unless valid_i64_integer?(epoch_secs) && valid_i64_integer?(utc_offset_secs)

      Native.format_rfc822_timestamp(epoch_secs, utc_offset_secs)
    end

    # Streams a complete `indent: 2` RSS 2.0 XML document matching
    # `app/views/articles/feed.rss.builder` into a single UTF-8 String.
    #
    # `channel_fields` is a 9-element flat Array:
    # `[title, description, link, has_image, image_url, image_title, image_link, self_href, language]`.
    # `items_flat` is a flat Array with 8 elements per item:
    # `[title, creator, pub_sec, pub_offset, link, guid, description, cached_tag_list]`.
    # Returns `nil` when any input falls outside the native UTF-8 / RFC 822 domain.
    def serialize_rss_feed_xml(channel_fields, items_flat)
      return unless Native.respond_to?(:serialize_rss_feed_xml)
      return unless channel_fields.is_a?(Array) && channel_fields.size == 9
      return unless items_flat.is_a?(Array) && (items_flat.size % 8).zero?

      Native.serialize_rss_feed_xml(channel_fields, items_flat)
    end

    # Streams a JSON array matching `api/v{0,1}/tags/index.json.jbuilder`.
    # `tags_flat` is a flat Array with stride 5:
    # `[id, name, bg_color_hex, text_color_hex, short_summary]`.
    def serialize_api_tags_json(tags_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_api_tags_json)
      return unless tags_flat.is_a?(Array) && (tags_flat.size % 5).zero?

      Native.serialize_api_tags_json(tags_flat, escape_html ? true : false)
    end

    # Streams a JSON array matching `api/v{0,1}/follows/tags.json.jbuilder`.
    # `tags_flat` is a flat Array with stride 3: `[id, name, points]`.
    def serialize_api_followed_tags_json(tags_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_api_followed_tags_json)
      return unless tags_flat.is_a?(Array) && (tags_flat.size % 3).zero?

      Native.serialize_api_followed_tags_json(tags_flat, escape_html ? true : false)
    end

    # Streams a JSON array matching `api/v{0,1}/followers/users.json.jbuilder`.
    # `followers_flat` is a flat Array with stride 7:
    # `[id, created_at_sec, user_id, name, path, username, profile_image]`.
    def serialize_api_followers_json(followers_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_api_followers_json)
      return unless followers_flat.is_a?(Array) && (followers_flat.size % 7).zero?

      Native.serialize_api_followers_json(followers_flat, escape_html ? true : false)
    end

    # Streams a JSON array matching `api/v{0,1}/podcast_episodes/index.json.jbuilder`.
    # `episodes_flat` is a flat Array with stride 7:
    # `[id, slug, title, image_url, podcast_title, podcast_slug, podcast_image_url]`.
    def serialize_api_podcast_episodes_json(episodes_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_api_podcast_episodes_json)
      return unless episodes_flat.is_a?(Array) && (episodes_flat.size % 7).zero?

      Native.serialize_api_podcast_episodes_json(episodes_flat, escape_html ? true : false)
    end

    # Streams a JSON array matching `api/v{0,1}/videos/index.json.jbuilder`.
    # `videos_flat` is a flat Array with stride 9:
    # `[id, path, video_thumbnail_url, video, title, user_id, video_duration_in_seconds, video_source_url, user_name]`.
    # `config` is `[optimizer_mode_int, cloudflare_domain, cloudflare_directory, escape_html]`.
    def serialize_api_videos_json(videos_flat, config)
      return unless Native.respond_to?(:serialize_api_videos_json)
      return unless videos_flat.is_a?(Array) && (videos_flat.size % 9).zero?
      return unless config.is_a?(Array) && config.size == 4

      Native.serialize_api_videos_json(normalize_video_durations(videos_flat), config)
    end

    # Streams a JSON array matching `api/v{0,1}/readinglist/index.json.jbuilder`.
    # `reactions_flat` is a flat Array with stride 3 (`[id, status, created_at_sec]`),
    # paired 1-to-1 with `articles_flat` (same stride-28 format as `serialize_api_articles_json`).
    def serialize_api_readinglist_json(reactions_flat, articles_flat, users_flat, orgs_flat, base_urls, config)
      return unless Native.respond_to?(:serialize_api_readinglist_json)
      return unless reactions_flat.is_a?(Array) && (reactions_flat.size % 3).zero?
      return unless articles_flat.is_a?(Array) && (articles_flat.size % 28).zero?
      return unless reactions_flat.size / 3 == articles_flat.size / 28
      return unless users_flat.is_a?(Array) && orgs_flat.is_a?(Array) &&
        base_urls.is_a?(Array) && config.is_a?(Array)

      Native.serialize_api_readinglist_json(
        reactions_flat, articles_flat, users_flat, orgs_flat, base_urls, config
      )
    end

    def billboard_prepare_shadow_inner_html(raw_html, script_mime_type)
      return unless Native.respond_to?(:billboard_prepare_shadow_inner_html)
      return unless utf8_compatible_string?(raw_html) && utf8_compatible_string?(script_mime_type)

      Native.billboard_prepare_shadow_inner_html(raw_html, script_mime_type)
    end

    def billboard_wrap_shadow_dom(raw_html, billboard_id, template, base_styles, bootstrap_script, script_mime_type)
      return unless Native.respond_to?(:billboard_wrap_shadow_dom)

      id_str = billboard_id.to_s
      tmpl_str = template.to_s
      return unless utf8_compatible_string?(raw_html) && utf8_compatible_string?(id_str) &&
        utf8_compatible_string?(tmpl_str) && utf8_compatible_string?(base_styles) &&
        utf8_compatible_string?(bootstrap_script) && utf8_compatible_string?(script_mime_type)

      Native.billboard_wrap_shadow_dom(raw_html, id_str, tmpl_str, base_styles, bootstrap_script, script_mime_type)
    end

    def billboard_append_bb_param(html, billboard_id)
      return unless Native.respond_to?(:billboard_append_bb_param)

      id_str = billboard_id.to_s
      return unless utf8_compatible_string?(html) && utf8_compatible_string?(id_str)

      Native.billboard_append_bb_param(html, id_str)
    end

    def billboard_extract_internal_article_paths(html, internal_hosts)
      return unless Native.respond_to?(:billboard_extract_internal_article_paths)
      return unless utf8_compatible_string?(html) && internal_hosts.is_a?(Array)

      Native.billboard_extract_internal_article_paths(html, internal_hosts)
    end

    def normalize_overly_nested_lists(content)
      return unless Native.respond_to?(:normalize_overly_nested_lists)
      return unless valid_utf8_string?(content)

      Native.normalize_overly_nested_lists(content)
    end

    def redcarpet_slugify_header(title)
      return unless Native.respond_to?(:redcarpet_slugify_header)
      return unless valid_utf8_string?(title)

      Native.redcarpet_slugify_header(title)
    end

    def redcarpet_render_header(title, header_number)
      return unless Native.respond_to?(:redcarpet_render_header)
      return unless valid_utf8_string?(title) && valid_i64_integer?(header_number)

      Native.redcarpet_render_header(title, header_number)
    end

    def redcarpet_extract_img_attrs(content)
      return unless Native.respond_to?(:redcarpet_extract_img_attrs)
      return unless valid_utf8_string?(content)

      Native.redcarpet_extract_img_attrs(content)
    end

    def redcarpet_render_image(link, resolved_url, title, alt_text)
      return unless Native.respond_to?(:redcarpet_render_image)
      return unless (link.nil? || valid_utf8_string?(link)) &&
        (resolved_url.nil? || valid_utf8_string?(resolved_url)) &&
        (title.nil? || valid_utf8_string?(title)) &&
        (alt_text.nil? || valid_utf8_string?(alt_text))

      Native.redcarpet_render_image(link, resolved_url, title, alt_text)
    end

    def redcarpet_render_link(link, content, link_attrs_html, app_protocol, app_domain, raw_href: false)
      return unless Native.respond_to?(:redcarpet_render_link)
      return unless (link.nil? || valid_utf8_string?(link)) &&
        (content.nil? || valid_utf8_string?(content)) &&
        valid_utf8_string?(link_attrs_html) &&
        valid_utf8_string?(app_protocol) &&
        valid_utf8_string?(app_domain)

      Native.redcarpet_render_link(link, content, link_attrs_html, app_protocol, app_domain, raw_href ? true : false)
    end

    # Formats `(unix_secs, utc_offset_secs)` as `"YYYY-MM-DD"`, matching `Time#strftime("%F")`.
    # Returns `nil` when the year falls outside `0000..=9999` or arguments are out of range.
    def format_iso_date(unix_secs, utc_offset_secs = 0)
      return unless Native.respond_to?(:format_iso_date)
      return unless valid_i64_integer?(unix_secs)
      return unless utc_offset_secs.is_a?(Integer) && utc_offset_secs >= -2**31 && utc_offset_secs < 2**31

      Native.format_iso_date(unix_secs, utc_offset_secs)
    end

    # Streams `app/views/sitemaps/index.xml.erb` into a single pre-allocated UTF-8 XML string.
    # Returns `nil` on out-of-domain inputs so the controller falls back to ERB.
    def serialize_sitemap_index_xml(base_url, articles_count, page_limit, include_users_and_tags: true)
      return unless Native.respond_to?(:serialize_sitemap_index_xml)
      return unless utf8_compatible_string?(base_url)
      return unless valid_i64_integer?(articles_count) && valid_i64_integer?(page_limit)

      Native.serialize_sitemap_index_xml(
        base_url,
        articles_count,
        page_limit,
        include_users_and_tags ? true : false,
      )
    end

    # Streams `app/views/sitemaps/{posts,users,tags}.xml.erb` for plucked `[path, timestamp]`
    # pairs into a single pre-allocated UTF-8 XML string with an optional `path_prefix`
    # (`""`, `"/"`, or `"/t/"`). Returns `nil` on any out-of-domain URL, non-String path,
    # or non-Time timestamp so the controller transparently falls back to ERB.
    def serialize_sitemap_urlset_xml(base_url, rows, path_prefix: "")
      return unless Native.respond_to?(:serialize_sitemap_urlset_xml)
      return unless utf8_compatible_string?(base_url) && utf8_compatible_string?(path_prefix)
      return unless rows.instance_of?(Array)

      Native.serialize_sitemap_urlset_xml(base_url, path_prefix, rows)
    end

    # Single-pass Rust aggregator over raw `article_activities` JSONB text columns for
    # `AnalyticsService#totals_from_activities`. Returns a 12-element Array or `nil` on
    # out-of-domain JSON types so the caller transparently falls back to Ruby.
    def analytics_aggregate_totals(pv_jsons, rx_jsons, cm_jsons, start_iso: nil, end_iso: nil)
      return unless Native.respond_to?(:analytics_aggregate_totals)
      return unless pv_jsons.instance_of?(Array) && rx_jsons.instance_of?(Array) && cm_jsons.instance_of?(Array)

      Native.analytics_aggregate_totals(pv_jsons, rx_jsons, cm_jsons, start_iso, end_iso)
    end

    # Single-pass Rust aggregator over raw `daily_referrers` JSONB text columns for
    # `AnalyticsService#referrers_from_activities`. Returns `[[domain, count], ...]` or `nil`.
    def analytics_aggregate_referrers(ref_jsons, start_iso: nil, end_iso: nil, top: 20)
      return unless Native.respond_to?(:analytics_aggregate_referrers)
      return unless ref_jsons.instance_of?(Array) && valid_i64_integer?(top)

      Native.analytics_aggregate_referrers(ref_jsons, start_iso, end_iso, top)
    end

    # Single-pass Rust daily/weekly bucket aggregator for `AnalyticsService#grouped_by_day_from_activities`.
    # Returns the nested Hash `{ "YYYY-MM-DD" => { comments:, follows:, reactions:, page_views: } }` or `nil`.
    def analytics_aggregate_grouped_by_day(pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
                                           start_iso:, end_iso:, weekly_bucketing: false,
                                           weekly_start_iso: nil, cutoff_iso: nil)
      return unless Native.respond_to?(:analytics_aggregate_grouped_by_day)
      return unless pv_jsons.instance_of?(Array) && rx_jsons.instance_of?(Array) && cm_jsons.instance_of?(Array)
      return unless follows_by_iso.nil? || follows_by_iso.instance_of?(Hash)

      Native.analytics_aggregate_grouped_by_day(
        pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
        start_iso, end_iso, weekly_bucketing ? true : false, weekly_start_iso, cutoff_iso
      )
    end

    # Single-pass Rust streaming JSON serializer for `AnalyticsService#grouped_by_day_json`.
    def analytics_grouped_by_day_json(pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
                                      start_iso:, end_iso:, weekly_bucketing: false,
                                      weekly_start_iso: nil, cutoff_iso: nil)
      return unless Native.respond_to?(:analytics_grouped_by_day_json)
      return unless pv_jsons.instance_of?(Array) && rx_jsons.instance_of?(Array) && cm_jsons.instance_of?(Array)
      return unless follows_by_iso.nil? || follows_by_iso.instance_of?(Hash)

      Native.analytics_grouped_by_day_json(
        pv_jsons, rx_jsons, cm_jsons, follows_by_iso,
        start_iso, end_iso, weekly_bucketing ? true : false, weekly_start_iso, cutoff_iso
      )
    end

    # Tier 2 fused kernel: scans raw `article_activities` JSONB columns once to compute
    # `historical`, all-time `totals`, and `referrers` simultaneously, streaming the full
    # `/api/analytics/dashboard` JSON payload into a single pre-sized UTF-8 String.
    def analytics_dashboard_json(activity_columns, follows_by_iso:, follows_total:, window:,
                                 top_contributors_json:, follower_engagement_json:,
                                 start_date_floor_iso:, top_referrers: 20)
      return unless Native.respond_to?(:analytics_dashboard_json)
      return unless activity_columns.instance_of?(Array) && activity_columns.size == 4
      return unless window.instance_of?(Array) && window.size == 5
      return unless follows_by_iso.nil? || follows_by_iso.instance_of?(Hash)
      return unless valid_i64_integer?(follows_total) && valid_i64_integer?(top_referrers)

      Native.analytics_dashboard_json(
        activity_columns, follows_by_iso, follows_total, window, top_referrers,
        top_contributors_json, follower_engagement_json, start_date_floor_iso
      )
    end

    # Splices per-request tail fields (`url`, `current_user_signed_in`, `feed_config`)
    # onto a pre-serialized cached story JSON object fragment (`{...}`) without parsing
    # JSON or allocating intermediate Ruby hashes.
    def splice_stories_feed_item_json(cached_fragment, url, current_user_signed_in,
                                      feed_config_id = nil, escape_html_entities: true)
      return unless Native.respond_to?(:splice_stories_feed_item_json)
      return unless valid_utf8_string?(cached_fragment) && valid_utf8_string?(url)
      return unless feed_config_id.nil? || valid_i64_integer?(feed_config_id)

      Native.splice_stories_feed_item_json(
        cached_fragment,
        url,
        current_user_signed_in ? true : false,
        feed_config_id,
        escape_html_entities ? true : false,
      )
    end

    # Streams the complete `Stories::FeedsController#show` JSON array (`[{...}, ...]`)
    # in a single pass across mixed cached fragments and uncached story payloads.
    # Returns `[full_json_string, newly_serialized_fragments]` or `nil` on out-of-domain input.
    def serialize_stories_feed_json(entries_flat, uncached_items_flat, comments_flat, comment_lens,
                                    reaction_counts_flat, reaction_counts_lens,
                                    reaction_categories_flat, config)
      return unless Native.respond_to?(:serialize_stories_feed_json)
      return unless entries_flat.is_a?(Array) && uncached_items_flat.is_a?(Array) &&
        comments_flat.is_a?(Array) && comment_lens.is_a?(Array) &&
        reaction_counts_flat.is_a?(Array) && reaction_counts_lens.is_a?(Array) &&
        reaction_categories_flat.is_a?(Array) && config.is_a?(Array) && config.size == 10

      Native.serialize_stories_feed_json(
        entries_flat,
        uncached_items_flat,
        comments_flat,
        comment_lens,
        reaction_counts_flat,
        reaction_counts_lens,
        reaction_categories_flat,
        config,
      )
    end

    # Streams `{"result":[...],"total":N}` for `Search::ReadingList` / `SearchController#reactions`.
    def serialize_search_reading_list_json(items_flat, users_flat, total, current_year, escape_html: true)
      return unless Native.respond_to?(:serialize_search_reading_list_json)
      return unless items_flat.is_a?(Array) && users_flat.is_a?(Array) &&
        valid_i64_integer?(total) && valid_i64_integer?(current_year)

      Native.serialize_search_reading_list_json(
        items_flat,
        users_flat,
        total,
        current_year,
        escape_html ? true : false,
      )
    end

    # Streams `{"result":[...]}` for `Search::Comment` / `SearchController#feed_content`.
    def serialize_search_comments_json(comments_flat, users_flat, current_year, escape_html: true)
      return unless Native.respond_to?(:serialize_search_comments_json)
      return unless comments_flat.is_a?(Array) && users_flat.is_a?(Array) && valid_i64_integer?(current_year)

      Native.serialize_search_comments_json(
        comments_flat,
        users_flat,
        current_year,
        escape_html ? true : false,
      )
    end

    # Streams `{"result":[...]}` for `Search::Organization` / `SearchController#feed_content`.
    def serialize_search_organizations_json(orgs_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_search_organizations_json)
      return unless orgs_flat.is_a?(Array)

      Native.serialize_search_organizations_json(orgs_flat, escape_html ? true : false)
    end

    # Streams `{"result":[...]}` for `Search::PodcastEpisode` / `SearchController#feed_content`.
    def serialize_search_podcast_episodes_json(episodes_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_search_podcast_episodes_json)
      return unless episodes_flat.is_a?(Array)

      Native.serialize_search_podcast_episodes_json(episodes_flat, escape_html ? true : false)
    end

    # Streams `{"result":[...]}` for `Search::Tag` / `SearchController#tags` & `feed_content`.
    def serialize_search_tags_json(tags_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_search_tags_json)
      return unless tags_flat.is_a?(Array)

      Native.serialize_search_tags_json(tags_flat, escape_html ? true : false)
    end

    # Streams `{"result":[...]}` for `Search::User` (`Search::SimpleUserSerializer`).
    def serialize_search_users_json(users_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_search_users_json)
      return unless users_flat.is_a?(Array)

      Native.serialize_search_users_json(users_flat, escape_html ? true : false)
    end

    # Streams `{"result":[...]}` for `Search::Username` (`Search::NestedUserSerializer`).
    def serialize_search_usernames_json(users_flat, escape_html: true)
      return unless Native.respond_to?(:serialize_search_usernames_json)
      return unless users_flat.is_a?(Array)

      Native.serialize_search_usernames_json(users_flat, escape_html ? true : false)
    end

    # Streams `{user:...,article:...,organization?:...}` JSON for article notifications.
    def serialize_article_notification_json(user_fields, article_fields, org_fields = nil)
      return unless Native.respond_to?(:serialize_article_notification_json)
      return unless user_fields.is_a?(Array) && article_fields.is_a?(Array)
      return unless org_fields.nil? || org_fields.is_a?(Array)

      Native.serialize_article_notification_json(user_fields, article_fields, org_fields)
    end

    # Builds a single-statement PostgreSQL `unnest` bulk upsert SQL query for `notifications`.
    def build_notification_bulk_upsert_sql(user_ids, notifiable_id, notifiable_type, subforem_id,
                                           action, json_data, now_sec, now_usec, returning_id: false)
      return unless Native.respond_to?(:build_notification_bulk_upsert_sql)
      return unless user_ids.is_a?(Array) && valid_i64_integer?(notifiable_id)
      return unless utf8_compatible_string?(notifiable_type) && utf8_compatible_string?(json_data)
      return unless action.nil? || utf8_compatible_string?(action)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_notification_bulk_upsert_sql(
        user_ids, notifiable_id, notifiable_type, subforem_id, action, json_data,
        now_sec, now_usec, returning_id ? true : false
      )
    end

    # Fused Tier 2 kernel: serializes article notification JSON and builds the bulk upsert SQL in one FFI call.
    def build_article_notification_bulk_upsert_sql(user_ids, notifiable_type, subforem_id, action,
                                                   user_fields, article_fields, org_fields,
                                                   now_sec, now_usec, returning_id: false)
      return unless Native.respond_to?(:build_article_notification_bulk_upsert_sql)
      return unless user_ids.is_a?(Array) && utf8_compatible_string?(notifiable_type)
      return unless action.nil? || utf8_compatible_string?(action)
      return unless user_fields.is_a?(Array) && article_fields.is_a?(Array)
      return unless org_fields.nil? || org_fields.is_a?(Array)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_article_notification_bulk_upsert_sql(
        user_ids, notifiable_type, subforem_id, action, user_fields, article_fields, org_fields,
        now_sec, now_usec, returning_id ? true : false
      )
    end

    # Tier 1: Single-pass streaming JSON serializer for `Notifications::Reactions::Send#reaction_json_data`.
    # Accepts deduplicated reactor `users_flat` (stride 7), `siblings_flat` (stride 4),
    # `recent_updated_sec`/`recent_updated_ms`, and `reactable_fields` (len 5).
    def serialize_reaction_notification_json(users_flat, siblings_flat, recent_updated_sec, recent_updated_ms,
                                             reactable_fields)
      return unless Native.respond_to?(:serialize_reaction_notification_json)
      return unless users_flat.is_a?(Array) && siblings_flat.is_a?(Array) && reactable_fields.is_a?(Array)

      Native.serialize_reaction_notification_json(
        users_flat, siblings_flat, recent_updated_sec, recent_updated_ms, reactable_fields
      )
    end

    # Tier 2: Fused single-pass reaction notification JSON serializer + atomic PostgreSQL
    # `INSERT ... ON CONFLICT DO UPDATE ... RETURNING "id"` SQL builder that preserves `read`
    # unless `aggregated_siblings` grew.
    def build_reaction_notification_upsert_sql(receiver_type, receiver_id, subforem_id,
                                               users_flat, siblings_flat,
                                               recent_updated_sec, recent_updated_ms,
                                               reactable_fields, now_sec, now_usec)
      return unless Native.respond_to?(:build_reaction_notification_upsert_sql)
      return unless utf8_compatible_string?(receiver_type) && valid_i64_integer?(receiver_id)
      return unless users_flat.is_a?(Array) && siblings_flat.is_a?(Array) && reactable_fields.is_a?(Array)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_reaction_notification_upsert_sql(
        receiver_type, receiver_id, subforem_id,
        users_flat, siblings_flat,
        recent_updated_sec, recent_updated_ms,
        reactable_fields, now_sec, now_usec
      )
    end

    # Tier 1: Single-pass streaming JSON serializer for `Notifications::NewComment::Send`.
    # Matches `ActiveSupport::JSON.encode({ user: user_data(...), comment: comment_data(...) })`.
    def serialize_comment_notification_json(user_fields, comment_fields, ancestors_flat)
      return unless Native.respond_to?(:serialize_comment_notification_json)
      return unless user_fields.is_a?(Array) && comment_fields.is_a?(Array) && ancestors_flat.is_a?(Array)

      Native.serialize_comment_notification_json(user_fields, comment_fields, ancestors_flat)
    end

    # Tier 2: Fused single-pass comment notification JSON serializer + PostgreSQL `unnest`
    # bulk upsert SQL builder (`action IS NULL`) in a single FFI call.
    def build_comment_notification_bulk_upsert_sql(user_ids, notifiable_type, subforem_id,
                                                   user_fields, comment_fields, ancestors_flat,
                                                   now_sec, now_usec, returning_id: false)
      return unless Native.respond_to?(:build_comment_notification_bulk_upsert_sql)
      return unless user_ids.is_a?(Array) && utf8_compatible_string?(notifiable_type)
      return unless user_fields.is_a?(Array) && comment_fields.is_a?(Array) && ancestors_flat.is_a?(Array)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_comment_notification_bulk_upsert_sql(
        user_ids, notifiable_type, subforem_id,
        user_fields, comment_fields, ancestors_flat,
        now_sec, now_usec, returning_id ? true : false
      )
    end

    # Tier 1: Single-pass streaming JSON serializer for `Notifications::NewFollower::Send`.
    # Matches `ActiveSupport::JSON.encode({ user: user_data(...), aggregated_siblings: [...] })`.
    def serialize_follower_notification_json(users_flat, primary_user_idx, sibling_count)
      return unless Native.respond_to?(:serialize_follower_notification_json)
      return unless users_flat.is_a?(Array) &&
        valid_i64_integer?(primary_user_idx) && valid_i64_integer?(sibling_count)

      Native.serialize_follower_notification_json(users_flat, primary_user_idx, sibling_count)
    end

    # Tier 2: Fused single-pass follower notification JSON serializer + atomic PostgreSQL CTE
    # (`UPDATE` existing `Follow` notification or `INSERT` if absent, embedding `json_data` once).
    def build_follower_notification_upsert_sql(receiver_type, receiver_id, notifiable_id, is_read,
                                               users_flat, primary_user_idx, sibling_count,
                                               now_sec, now_usec)
      return unless Native.respond_to?(:build_follower_notification_upsert_sql)
      return unless utf8_compatible_string?(receiver_type) &&
        valid_i64_integer?(receiver_id) && valid_i64_integer?(notifiable_id)
      return unless users_flat.is_a?(Array) &&
        valid_i64_integer?(primary_user_idx) && valid_i64_integer?(sibling_count)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_follower_notification_upsert_sql(
        receiver_type, receiver_id, notifiable_id, is_read ? true : false,
        users_flat, primary_user_idx, sibling_count, now_sec, now_usec
      )
    end

    # Tier 2: Fused single-pass Article mention notification JSON serializer + PostgreSQL
    # `INSERT ... ON CONFLICT DO NOTHING RETURNING id` SQL builder for `Notifications::NewMention::Send`.
    def build_article_mention_notification_insert_sql(user_id, mention_id, subforem_id,
                                                      user_fields, article_fields,
                                                      now_sec, now_usec)
      return unless Native.respond_to?(:build_article_mention_notification_insert_sql)
      return unless valid_i64_integer?(user_id) && valid_i64_integer?(mention_id)
      return unless user_fields.is_a?(Array) && article_fields.is_a?(Array)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_article_mention_notification_insert_sql(
        user_id, mention_id, subforem_id, user_fields, article_fields, now_sec, now_usec
      )
    end

    # Tier 2: Fused single-pass Comment mention notification JSON serializer + PostgreSQL
    # `INSERT ... ON CONFLICT DO NOTHING RETURNING id` SQL builder for `Notifications::NewMention::Send`.
    def build_comment_mention_notification_insert_sql(user_id, mention_id, subforem_id,
                                                      user_fields, comment_fields, ancestors_flat,
                                                      now_sec, now_usec)
      return unless Native.respond_to?(:build_comment_mention_notification_insert_sql)
      return unless valid_i64_integer?(user_id) && valid_i64_integer?(mention_id)
      return unless user_fields.is_a?(Array) && comment_fields.is_a?(Array) && ancestors_flat.is_a?(Array)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_comment_mention_notification_insert_sql(
        user_id, mention_id, subforem_id, user_fields, comment_fields, ancestors_flat, now_sec, now_usec
      )
    end

    # Tier 1: Single-pass streaming JSON serializer for `Notifications::Milestone::Send`.
    # Matches `ActiveSupport::JSON.encode({ article: article_data(...), gif_id: gif_id })`.
    def serialize_milestone_notification_json(article_fields, gif_id)
      return unless Native.respond_to?(:serialize_milestone_notification_json)
      return unless article_fields.is_a?(Array) && utf8_compatible_string?(gif_id)

      Native.serialize_milestone_notification_json(article_fields, gif_id)
    end

    # Tier 2: Fused single-pass milestone notification JSON serializer + single multi-row SQL
    # `INSERT` (collapsing user + optional organization milestone inserts into one round-trip).
    def build_milestone_notification_insert_sql(user_id, organization_id, action, article_fields,
                                                user_gif_id, org_gif_id, now_sec, now_usec)
      return unless Native.respond_to?(:build_milestone_notification_insert_sql)
      return unless valid_i64_integer?(user_id) && utf8_compatible_string?(action)
      return unless article_fields.is_a?(Array) && utf8_compatible_string?(user_gif_id)
      return unless org_gif_id.nil? || utf8_compatible_string?(org_gif_id)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_milestone_notification_insert_sql(
        user_id, organization_id, action, article_fields, user_gif_id, org_gif_id, now_sec, now_usec
      )
    end

    # Tier 1: Single-pass streaming JSON serializer for `Notifications::NewBadgeAchievement::Send`.
    def serialize_badge_achievement_notification_json(user_fields, badge_fields)
      return unless Native.respond_to?(:serialize_badge_achievement_notification_json)
      return unless user_fields.is_a?(Array) && badge_fields.is_a?(Array)

      Native.serialize_badge_achievement_notification_json(user_fields, badge_fields)
    end

    # Tier 2: Fused single-pass badge achievement notification JSON serializer + PostgreSQL
    # `INSERT ... ON CONFLICT DO NOTHING RETURNING ...` SQL builder.
    def build_badge_achievement_notification_insert_sql(user_id, badge_achievement_id,
                                                        user_fields, badge_fields,
                                                        now_sec, now_usec)
      return unless Native.respond_to?(:build_badge_achievement_notification_insert_sql)
      return unless valid_i64_integer?(user_id) && valid_i64_integer?(badge_achievement_id)
      return unless user_fields.is_a?(Array) && badge_fields.is_a?(Array)
      return unless valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)

      Native.build_badge_achievement_notification_insert_sql(
        user_id, badge_achievement_id, user_fields, badge_fields, now_sec, now_usec
      )
    end

    # Tier 1: folds `ArticleActivity` aggregate rows into the encoded `daily_*` jsonb documents.
    # Returns `[page_views_json, reactions_json, comments_json, referrers_json,
    # total_page_views, total_reactions, total_comments]`, or nil outside the fast-path domain.
    def article_activity_rollup_json(page_view_rows, reaction_rows, comment_rows)
      return unless Native.respond_to?(:article_activity_rollup_json)
      return unless page_view_rows.is_a?(Array) && reaction_rows.is_a?(Array) && comment_rows.is_a?(Array)

      Native.article_activity_rollup_json(page_view_rows, reaction_rows, comment_rows)
    end

    # Tier 2: builds the single `UPDATE "article_activities"` statement for `ArticleActivity#recompute_all!`.
    def article_activity_recompute_sql(id, page_view_rows, reaction_rows, comment_rows, now_sec, now_usec)
      return unless Native.respond_to?(:article_activity_recompute_sql)
      return unless valid_i64_integer?(id) && valid_i64_integer?(now_sec) && valid_i64_integer?(now_usec)
      return unless page_view_rows.is_a?(Array) && reaction_rows.is_a?(Array) && comment_rows.is_a?(Array)

      Native.article_activity_recompute_sql(id, page_view_rows, reaction_rows, comment_rows, now_sec, now_usec)
    end

    # Tier 2: the single aggregate `SELECT` behind `Article#update_score`. Returns nil
    # for non-Integer ids or category slugs outside `[a-z0-9_]+`.
    def article_score_aggregates_sql(article_id, user_id, organization_id, privileged_categories)
      return unless Native.respond_to?(:article_score_aggregates_sql)
      return unless valid_i64_integer?(article_id) && valid_i64_integer?(user_id)
      return unless organization_id.nil? || valid_i64_integer?(organization_id)
      return unless privileged_categories.is_a?(Array) && privileged_categories.all? { |c| c.instance_of?(String) }

      Native.article_score_aggregates_sql(article_id, user_id, organization_id, privileged_categories)
    end

    # Tier 2: `[score, comment_score]` for `Article#update_score` from its 16 flat
    # inputs. Returns nil outside the exact-arithmetic domain (non-finite floats,
    # magnitudes over 2**40, nil max scores, negative badge sums, ...).
    def article_update_score(inputs)
      return unless Native.respond_to?(:article_update_score)
      return unless inputs.is_a?(Array) && inputs.size == 16

      Native.article_update_score(inputs)
    end

    # Tier 1: `BlackBox.article_hotness_score` for a published article. Times are
    # integer nanoseconds since the epoch; `now_ns` must come from a UTC zone.
    def article_hotness_score(published_at_ns, crossposted_at_ns, now_ns, our_epoch, score, comment_score, featured,
                              favorited, cached_tag_list)
      return unless Native.respond_to?(:article_hotness_score)
      return unless cached_tag_list.nil? || cached_tag_list.instance_of?(String)

      Native.article_hotness_score(published_at_ns, crossposted_at_ns, now_ns, our_epoch, score, comment_score,
                                   featured, favorited, cached_tag_list)
    end

    # Tier 1: Streams Schema.org `Person` JSON-LD matching `StoriesController#set_user_json_ld`
    # (including `.compact_blank` semantics). Returns nil outside the fast UTF-8 / ASCII-blank
    # domain so callers can fall back to the legacy Hash + `structured_data_json` path.
    def serialize_user_json_ld(url, twitter_username, github_username, website_url, image, name, description,
                               escape_html_entities: true)
      return unless Native.respond_to?(:serialize_user_json_ld)

      Native.serialize_user_json_ld(url, twitter_username, github_username, website_url, image, name, description,
                                    escape_html_entities ? true : false)
    end

    # Tier 1: Streams Schema.org `Organization` JSON-LD matching
    # `StoriesController#set_organization_json_ld`.
    def serialize_organization_json_ld(url, image, name, description, escape_html_entities: true)
      return unless Native.respond_to?(:serialize_organization_json_ld)

      Native.serialize_organization_json_ld(url, image, name, description, escape_html_entities ? true : false)
    end

    # Tier 2: Single-pass streaming Schema.org `Article` (+ optional `DiscussionForumPosting`
    # and nested `Comment` threads) JSON-LD matching `StoriesController#build_article_json_ld`
    # + `ApplicationHelper#structured_data_json`. Returns nil outside the fast domain (non-UTC
    # timestamps, non-numeric ancestry, non-UTF-8 strings) so callers fall back transparently.
    def serialize_article_json_ld(article_fields, root_comments = nil, reply_comments = nil,
                                  escape_html_entities: true)
      return unless Native.respond_to?(:serialize_article_json_ld)
      return unless article_fields.is_a?(Array) && article_fields.size == 13

      Native.serialize_article_json_ld(article_fields, root_comments, reply_comments,
                                       escape_html_entities ? true : false)
    end

    # Case-insensitively checks whether `text` contains any literal term in `terms`.
    # Returns `true`/`false`, or `nil` when any term is non-ASCII or `text` contains
    # Unicode characters that Ruby Onigmo `/i` folds to ASCII.
    def spam_text_matches_any_term_ci(text, terms)
      return unless Native.respond_to?(:spam_text_matches_any_term_ci)
      return false if text.nil?
      return unless utf8_compatible_string?(text) && terms.is_a?(Array)

      Native.spam_text_matches_any_term_ci(text, terms)
    end

    # Detects mathematical/fullwidth/circled alphanumeric characters or adjacent
    # mixed-script Latin and Cyrillic/Greek homoglyphs in a single pass.
    def spam_unicode_obfuscated(text)
      return unless Native.respond_to?(:spam_unicode_obfuscated)
      return false if text.nil?
      return unless utf8_compatible_string?(text)

      Native.spam_unicode_obfuscated(text)
    end

    # Strips zero-width characters and maps Cyrillic/Greek confusables to ASCII in one pass,
    # returning the original `String` with zero allocations for non-blank ASCII input and
    # `nil` when NFKC-decomposable characters require Ruby's `unicode_normalize(:nfkc)`.
    def spam_normalize_obfuscated_text(text)
      return unless Native.respond_to?(:spam_normalize_obfuscated_text)
      return "" if text.nil?
      return unless utf8_compatible_string?(text)

      Native.spam_normalize_obfuscated_text(text)
    end

    # Extracts the host of the first `<a href="...">` link in `html` (preserving case).
    # Returns a host `String`, `false` when definitively no host exists, or `nil` to defer
    # out-of-domain URIs to Ruby's `URI.parse`.
    def spam_extract_first_html_link_domain(html)
      return unless Native.respond_to?(:spam_extract_first_html_link_domain)
      return false if html.nil?
      return unless utf8_compatible_string?(html)

      Native.spam_extract_first_html_link_domain(html)
    end

    # Extracts up to `limit` unique lowercased link hosts from `<a ... href="...">` tags.
    # Returns an `Array<String>`, or `nil` to defer ambiguous tags or out-of-domain URIs to Ruby.
    def spam_extract_html_link_domains(html, limit = 25)
      return unless Native.respond_to?(:spam_extract_html_link_domains)
      return [] if html.nil?
      return unless utf8_compatible_string?(html) && valid_i64_integer?(limit)

      Native.spam_extract_html_link_domains(html, limit)
    end

    # Single-pass fused phishing/impersonation/shortener/linked-signup detector backing
    # `Spam::Handler.text_has_phishing_or_signup_cues?`. Returns `true`/`false`, or `nil`
    # when NFKC-decomposable or ASCII-folding Unicode characters require Ruby fallback.
    def spam_text_has_phishing_or_signup_cues(text, html = nil)
      return unless Native.respond_to?(:spam_text_has_phishing_or_signup_cues)
      return false if text.nil?
      return unless utf8_compatible_string?(text)
      return unless html.nil? || utf8_compatible_string?(html)

      Native.spam_text_has_phishing_or_signup_cues(text, html)
    end

    # Single-pass fused profile spam trigger term and impersonation detector backing
    # `Spam::Handler.profile_spam_trigger_term_match?`. Returns `true`/`false`, or `nil`
    # when NFKC-decomposable or ASCII-folding Unicode characters require Ruby fallback.
    def spam_profile_trigger_term_match(text)
      return unless Native.respond_to?(:spam_profile_trigger_term_match)
      return false if text.nil?
      return unless utf8_compatible_string?(text)

      Native.spam_profile_trigger_term_match(text)
    end

    # Zero-allocation path exclusion check backing `AgentPages::Config.excluded_path?`.
    def agent_pages_excluded_path(path)
      return unless Native.respond_to?(:agent_pages_excluded_path)
      return true if path.nil?
      return unless utf8_compatible_string?(path)

      Native.agent_pages_excluded_path(path)
    end

    # Single-pass code-fence and inline-code aware Liquid tag rewriter backing
    # `AgentPages::HtmlConverter.simplify_liquid_tags`. Returns the original String
    # with zero allocations when no `{%` is present, or `nil` on out-of-domain inputs.
    def agent_pages_simplify_liquid_tags(markdown)
      return unless Native.respond_to?(:agent_pages_simplify_liquid_tags)
      return unless utf8_compatible_string?(markdown)

      Native.agent_pages_simplify_liquid_tags(markdown)
    end

    # Single-pass Markdown whitespace and newline normalizer backing
    # `AgentPages::HtmlConverter.tidy_markdown`.
    def agent_pages_tidy_markdown(markdown)
      return unless Native.respond_to?(:agent_pages_tidy_markdown)
      return unless utf8_compatible_string?(markdown)

      Native.agent_pages_tidy_markdown(markdown)
    end

    # Fused single-FFI Liquid tag simplification + Markdown tidying kernel backing
    # `AgentPages::HtmlConverter.normalize_article_markdown`.
    def agent_pages_normalize_markdown_body(markdown)
      return unless Native.respond_to?(:agent_pages_normalize_markdown_body)
      return unless utf8_compatible_string?(markdown)

      Native.agent_pages_normalize_markdown_body(markdown)
    end

    # Single-pass block/fence-aware Markdown ad inserter backing
    # `AgentPages::MarkdownInserter#insert`.
    def agent_pages_insert_markdown_ad(body_markdown, ad_block, target_paragraph)
      return unless Native.respond_to?(:agent_pages_insert_markdown_ad)
      return unless utf8_compatible_string?(body_markdown) && utf8_compatible_string?(ad_block)
      return unless valid_i64_integer?(target_paragraph)

      Native.agent_pages_insert_markdown_ad(body_markdown, ad_block, target_paragraph)
    end

    # Zero-Nokogiri top-level `<p>` scanner and HTML ad splicer backing
    # `AgentPages::SlimHtmlRenderer#insert_ad_html`. Returns `nil` for ambiguous
    # or out-of-domain HTML so the caller transparently falls back to `Nokogiri::HTML5`.
    def agent_pages_insert_html_ad(body_html, ad_html, target_paragraph)
      return unless Native.respond_to?(:agent_pages_insert_html_ad)
      return unless utf8_compatible_string?(body_html) && utf8_compatible_string?(ad_html)
      return unless valid_i64_integer?(target_paragraph)

      Native.agent_pages_insert_html_ad(body_html, ad_html, target_paragraph)
    end

    # Tier 1: Zero-allocation leftmost-longest-first matcher for all 62 built-in AI
    # agents in `AgentPages::AgentRegistry.match_user_agent`. Returns the canonical
    # token String on match, `false` when definitively not a built-in agent, or `nil`
    # on non-ASCII/non-String inputs so Ruby's Onigmo regex handles Unicode folding.
    def agent_pages_match_user_agent(user_agent)
      return unless Native.respond_to?(:agent_pages_match_user_agent)
      return unless utf8_compatible_string?(user_agent)

      Native.agent_pages_match_user_agent(user_agent)
    end

    # Tier 1: Single-pass HTML5 allowlist sanitizer + strict `href`/`src` URL scheme
    # scrubber matching `AgentPages::SlimHtmlRenderer#sanitize_slim_html`. Eliminates
    # both `Rails::HTML5::SafeListSanitizer` and `Nokogiri::HTML5.fragment` DOM parses.
    # Returns `nil` for `<pre>` or out-of-domain HTML/URIs so Ruby falls back cleanly.
    def agent_pages_sanitize_ad_html(html)
      return unless Native.respond_to?(:agent_pages_sanitize_ad_html)
      return unless utf8_compatible_string?(html)

      Native.agent_pages_sanitize_ad_html(html)
    end

    # Tier 2: Single-pass HTML5 document assembler + ad splicer backing
    # `AgentPages::SlimHtmlRenderer#render`. Returns `nil` if ad insertion or payload
    # types fall outside the fast-path domain so Ruby falls back cleanly.
    def agent_pages_render_slim_html_document(payload)
      return unless Native.respond_to?(:agent_pages_render_slim_html_document)
      return unless payload.is_a?(Array) && payload.length == 14

      Native.agent_pages_render_slim_html_document(payload)
    end

    # Tier 1: Extracts `[title, description, canonical]` metadata from an HTML document
    # without constructing a `Nokogiri::HTML` DOM tree. Returns `nil` for out-of-domain
    # HTML so Ruby falls back cleanly.
    def agent_pages_extract_html_metadata(html)
      return unless Native.respond_to?(:agent_pages_extract_html_metadata)
      return unless utf8_compatible_string?(html)

      Native.agent_pages_extract_html_metadata(html)
    end

    # Tier 1/2: Single-pass HTML-to-Markdown converter backing `AgentPages::HtmlConverter.from_html`.
    # Eliminates `Nokogiri::HTML` DOM construction, CSS selector queries, and `ReverseMarkdown`
    # Ruby object churn on well-formed HTML. Returns `nil` for out-of-domain HTML so Ruby
    # transparently falls back to `legacy_from_html`.
    def agent_pages_html_to_markdown(html, prefer_main_content: false)
      return unless Native.respond_to?(:agent_pages_html_to_markdown)
      return unless utf8_compatible_string?(html)

      Native.agent_pages_html_to_markdown(html, !!prefer_main_content)
    end

    # Tier 2: Fused single-pass HTML metadata extractor + main-content Markdown converter
    # backing `AgentPages::Builders::HtmlFallbackBuilder#build`. Returns
    # `[title, description, canonical, body_markdown]` or `nil` for out-of-domain HTML.
    def agent_pages_extract_html_fallback(html)
      return unless Native.respond_to?(:agent_pages_extract_html_fallback)
      return unless utf8_compatible_string?(html)

      Native.agent_pages_extract_html_fallback(html)
    end

    # Tier 1: Strips `.highlight__panel` elements matching `Article#plain_html` without
    # constructing a `Nokogiri::HTML.fragment` DOM tree. Returns the original String when
    # `"highlight__panel"` is absent, or `nil` for out-of-domain HTML so Ruby falls back.
    def strip_highlight_panels(html)
      return unless Native.respond_to?(:strip_highlight_panels)
      return unless utf8_compatible_string?(html)

      Native.strip_highlight_panels(html)
    end

    # Tier 2: Single-pass fused `.highlight__panel` stripper and RSS feed HTML5 allowlist
    # sanitizer matching `sanitize(article.plain_html, scrubber: FeedMarkdownScrubber.new)`.
    # Returns `nil` for out-of-domain HTML so callers transparently fall back to Ruby.
    def sanitize_feed_html(html)
      return unless Native.respond_to?(:sanitize_feed_html)
      return unless utf8_compatible_string?(html)

      Native.sanitize_feed_html(html)
    end

    # Tier 1: General-purpose single-pass HTML5 allowlist sanitizer matching
    # `Rails::HTML5::SafeListSanitizer.new.sanitize(html, tags:, attributes:)`.
    # Returns `nil` for out-of-domain HTML so callers transparently fall back to Ruby.
    def sanitize_html_allowlist(html, tags, attributes)
      return unless Native.respond_to?(:sanitize_html_allowlist)
      return unless utf8_compatible_string?(html) && tags.is_a?(Array) && attributes.is_a?(Array)

      Native.sanitize_html_allowlist(html, tags, attributes)
    end

    # Tier 2: Single-pass HTML5 sanitizer matching
    # `ActionController::Base.helpers.sanitize(html, scrubber: RenderedMarkdownScrubber.new)`.
    # Returns `nil` for out-of-domain HTML so callers transparently fall back to Ruby.
    def sanitize_rendered_markdown(html)
      return unless Native.respond_to?(:sanitize_rendered_markdown)
      return unless utf8_compatible_string?(html)

      Native.sanitize_rendered_markdown(html)
    end

    # Tier 2: Single-pass HTML5 sanitizer matching
    # `ActionController::Base.helpers.sanitize(html, scrubber: DetailsTag::EmbedFriendlyScrubber.new)`.
    # Returns `nil` for out-of-domain HTML so callers transparently fall back to Ruby.
    def sanitize_embed_friendly_markdown(html)
      return unless Native.respond_to?(:sanitize_embed_friendly_markdown)
      return unless utf8_compatible_string?(html)

      Native.sanitize_embed_friendly_markdown(html)
    end

    # Tier 2: Single-pass HTML5 sanitizer matching `AgentSessionRenderers::MarkdownRenderer`'s
    # fixed `Rails::HTML5::SafeListSanitizer` allowlist without per-call array marshaling.
    # Returns `nil` for out-of-domain HTML so callers transparently fall back to Ruby.
    def sanitize_transcript_html(html)
      return unless Native.respond_to?(:sanitize_transcript_html)
      return unless utf8_compatible_string?(html)

      Native.sanitize_transcript_html(html)
    end

    # Tier 1: Strips leading `https://`, `http://`, and `/www./` (when `www.` is present)
    # and truncates to 37 characters when no space is present, matching `Comment#strip_url`.
    # Returns `nil` for non-UTF-8 inputs so callers transparently fall back to Ruby.
    def shorten_comment_url_text(url)
      return unless Native.respond_to?(:shorten_comment_url_text)
      return unless utf8_compatible_html_string?(url)

      Native.shorten_comment_url_text(url)
    end

    # Tier 2: Single-pass HTML fragment scanner matching `Comment#shorten_urls!`,
    # shortening URL link text inside `<a>` elements without constructing a Nokogiri DOM.
    # Returns `nil` for non-canonical HTML so `Comment#shorten_urls!` falls back to Nokogiri.
    def shorten_comment_urls(html)
      return unless Native.respond_to?(:shorten_comment_urls)
      return unless utf8_compatible_html_string?(html)

      Native.shorten_comment_urls(html)
    end

    # Tier 2: Zero-allocation early-exit content check matching `Comment#body_has_content`,
    # returning `true` on the first media tag or visible non-whitespace character, `false`
    # when only whitespace and non-media tags are present, or `nil` when entities/comments/
    # rawtext require Ruby's `strip_tags` + `CGI.unescapeHTML`.
    def comment_html_has_content(html)
      return unless Native.respond_to?(:comment_html_has_content)
      return unless utf8_compatible_html_string?(html)

      Native.comment_html_has_content(html)
    end

    # Tier 2: Zero-allocation `.mentioned-user` element counter matching
    # `Nokogiri::HTML(html).css(".mentioned-user").size` for `Article` and `Comment`
    # mention rate-limit validations. Returns `nil` on entity-encoded classes, comments,
    # rawtext elements, or malformed tags so callers fall back to Nokogiri.
    def count_mentioned_user_links(html)
      return unless Native.respond_to?(:count_mentioned_user_links)
      return unless utf8_compatible_html_string?(html)

      Native.count_mentioned_user_links(html)
    end

    # Tier 1: SVG attribute value safety predicate matching
    # `SvgIconScrubber.safe_attribute_value?(name, value)` without Ruby regex/string
    # allocations.
    def svg_safe_attribute_value(name, value)
      return unless Native.respond_to?(:svg_safe_attribute_value)
      return unless utf8_compatible_string?(name) && utf8_compatible_string?(value)

      Native.svg_safe_attribute_value(name, value)
    end

    # Tier 2: Single-pass SVG icon sanitizer matching `SvgIconScrubber.sanitize(svg)`
    # without `Loofah.html5_fragment` / `libxml2` DOM parses. Returns `nil` for
    # out-of-domain markup (disallowed elements, attribute entities, unclosed tags,
    # NBSP, CR/NUL, CDATA/PI) so `SvgIconScrubber` falls back to Loofah.
    def sanitize_svg_icon(svg)
      return unless Native.respond_to?(:sanitize_svg_icon)
      return unless utf8_compatible_html_string?(svg)

      Native.sanitize_svg_icon(svg)
    end

    # Tier 2: Single-pass SVG icon validator matching `SvgIconScrubber.valid_svg?(svg)`
    # without `Loofah.html5_fragment` / `libxml2` DOM parses. Returns `nil` for
    # out-of-domain markup so `SvgIconScrubber` falls back to Loofah.
    def valid_svg_icon(svg)
      return unless Native.respond_to?(:valid_svg_icon)
      return unless utf8_compatible_html_string?(svg)

      Native.valid_svg_icon(svg)
    end

    # Tier 1: Single-pass Rails 8 `simple_format(text)` implementation (default
    # `sanitize: true`, `wrapper_tag: "p"`, empty `html_options`) without Loofah/Nokogiri
    # DOM parses. Returns `nil` for out-of-domain HTML so callers fall back to Rails.
    def simple_format_html(text)
      return unless Native.respond_to?(:simple_format_html)
      return "<p></p>" if text.nil?
      return unless utf8_compatible_html_string?(text)

      Native.simple_format_html(text)
    end

    # Tier 2: Fused single-pass kernel matching
    # `ActionController::Base.helpers.sanitize(simple_format(text), tags: SIDEBAR)`.
    # Eliminates two Loofah/Nokogiri DOM parses per profile sidebar field.
    # Returns `nil` for out-of-domain HTML so callers fall back to Rails/Loofah.
    def sanitized_sidebar(text)
      return unless Native.respond_to?(:sanitized_sidebar)
      return "<p></p>" if text.nil?
      return unless utf8_compatible_html_string?(text)

      Native.sanitized_sidebar(text)
    end

    # Tier 2: Single-pass HTML5 sanitizer matching
    # `ApplicationController.helpers.sanitize(html, scrubber: CommentEmailScrubber.new)`.
    # Performs O(1) stack-based bottom-up empty-element pruning and `<script>` subtree removal.
    # Returns `nil` for out-of-domain HTML so callers fall back to `CommentEmailScrubber`.
    def sanitize_comment_email(html)
      return unless Native.respond_to?(:sanitize_comment_email)
      return unless utf8_compatible_html_string?(html)

      Native.sanitize_comment_email(html)
    end

    # Tier 1: Strips NUL bytes and leading UTF-8 BOM from raw embed HTML, returning the
    # original Ruby String with zero allocations when the input is already clean.
    def embed_html_clean_raw_string(raw)
      return unless Native.respond_to?(:embed_html_clean_raw_string)
      return unless utf8_compatible_html_string?(raw)

      Native.embed_html_clean_raw_string(raw)
    end

    # Tier 1: Single-pass HTML5 element depth and node-count validator for
    # `Pages::EmbedHtmlWrapper.validate_complexity`. Returns `:ok`, `:too_deep`,
    # `:too_many_nodes`, or `nil` when out-of-domain HTML requires `Nokogiri::HTML5`.
    def embed_html_validate_complexity(raw, max_depth:, max_nodes:)
      return unless Native.respond_to?(:embed_html_validate_complexity)
      return unless utf8_compatible_html_string?(raw)
      return unless valid_i64_integer?(max_depth) && valid_i64_integer?(max_nodes)

      Native.embed_html_validate_complexity(raw, max_depth, max_nodes)
    end

    # Tier 2: Single-pass HTML5 complexity checker, security sanitizer, and hardened
    # standards-mode document wrapper for `Pages::EmbedHtmlWrapper#call`.
    # Returns wrapped HTML String, `:too_complex`, or `nil` for `Nokogiri::HTML5` fallback.
    def embed_html_sanitize_and_wrap(raw, csp_content:, base_css:, guard_bootstrap_js:, max_depth:, max_nodes:)
      return unless Native.respond_to?(:embed_html_sanitize_and_wrap)
      return unless utf8_compatible_html_string?(raw) &&
        utf8_compatible_string?(csp_content) &&
        utf8_compatible_string?(base_css) &&
        utf8_compatible_string?(guard_bootstrap_js)
      return unless valid_i64_integer?(max_depth) && valid_i64_integer?(max_nodes)

      Native.embed_html_sanitize_and_wrap(raw, csp_content, base_css, guard_bootstrap_js, max_depth, max_nodes)
    end

    # Unified Rust SSR engine entrypoints (`forem_core::ssr`). Each takes pre-packed positional
    # arrays (static context cached per locale/deploy + dynamic request data) and returns a
    # single rendered UTF-8 HTML String (or nil on out-of-domain input).
    def ssr_render_billboard(static_ctx, input)
      return unless static_ctx.is_a?(Array) && input.is_a?(Array)

      Native.ssr_render_billboard(static_ctx, input)
    end

    def ssr_render_application_layout(static_ctx, req)
      return unless static_ctx.is_a?(Array) && req.is_a?(Array)

      Native.ssr_render_application_layout(static_ctx, req)
    end

    def ssr_render_article_page_meta(args)
      return unless args.is_a?(Array)

      Native.ssr_render_article_page_meta(args)
    end

    def ssr_render_article_actions(static_ctx, reaction_categories_flat, dyn)
      return unless static_ctx.is_a?(Array) && reaction_categories_flat.is_a?(Array) && dyn.is_a?(Array)

      Native.ssr_render_article_actions(static_ctx, reaction_categories_flat, dyn)
    end

    def ssr_render_article_sticky_nav_articles(meta, items_flat)
      return unless meta.is_a?(Array) && items_flat.is_a?(Array)

      Native.ssr_render_article_sticky_nav_articles(meta, items_flat)
    end

    def ssr_render_article_show(actions_static, show_static, reaction_categories_flat, dyn,
                                profile_card, profile_fields_flat, tag_pills_flat, collection,
                                body_notices_flat, discussion_notices_flat, extra_scripts,
                                quickie_subforems_flat)
      return unless actions_static.is_a?(Array) && show_static.is_a?(Array) &&
        reaction_categories_flat.is_a?(Array) && dyn.is_a?(Array) &&
        profile_card.is_a?(Array) && profile_fields_flat.is_a?(Array) &&
        tag_pills_flat.is_a?(Array) && body_notices_flat.is_a?(Array) &&
        discussion_notices_flat.is_a?(Array) && extra_scripts.is_a?(Array) &&
        quickie_subforems_flat.is_a?(Array)

      Native.ssr_render_article_show(
        actions_static, show_static, reaction_categories_flat, dyn,
        profile_card, profile_fields_flat, tag_pills_flat, collection,
        body_notices_flat, discussion_notices_flat, extra_scripts, quickie_subforems_flat
      )
    end

    def ssr_render_user_meta(args)
      return unless args.is_a?(Array)

      Native.ssr_render_user_meta(args)
    end

    def ssr_render_user_profile_header(static_ctx, dyn, social_links_flat, header_fields_flat, badges_flat)
      return unless static_ctx.is_a?(Array) && dyn.is_a?(Array) &&
        social_links_flat.is_a?(Array) && header_fields_flat.is_a?(Array) &&
        badges_flat.is_a?(Array)

      Native.ssr_render_user_profile_header(static_ctx, dyn, social_links_flat, header_fields_flat, badges_flat)
    end

    def ssr_render_user_sidebar_additional(static_ctx, badge_count, badges_flat, orgs_flat, repos_flat)
      return unless static_ctx.is_a?(Array) && badge_count.is_a?(Integer) && badge_count >= 0 &&
        badges_flat.is_a?(Array) && orgs_flat.is_a?(Array) && repos_flat.is_a?(Array)

      Native.ssr_render_user_sidebar_additional(static_ctx, badge_count, badges_flat, orgs_flat, repos_flat)
    end

    def ssr_render_user_sidebar_profile_details(fields_flat)
      return unless fields_flat.is_a?(Array)

      Native.ssr_render_user_sidebar_profile_details(fields_flat)
    end

    def ssr_render_user_sidebar_stats(args)
      return unless args.is_a?(Array)

      Native.ssr_render_user_sidebar_stats(args)
    end

    def ssr_render_user_profile_page(args)
      return unless args.is_a?(Array)

      Native.ssr_render_user_profile_page(args)
    end

    private

    def utf8_compatible_string?(str)
      str.instance_of?(String) && (str.encoding == Encoding::UTF_8 || str.encoding == Encoding::US_ASCII)
    end

    def utf8_compatible_html_string?(str)
      (str.instance_of?(String) ||
        (defined?(ActiveSupport::SafeBuffer) && str.instance_of?(ActiveSupport::SafeBuffer))) &&
        (str.encoding == Encoding::UTF_8 || str.encoding == Encoding::US_ASCII)
    end

    # `articles.video_duration_in_seconds` is a float column. Truncate finite Floats to
    # Integers, matching the `.to_i` in `Article#video_duration_in_minutes`; non-finite
    # values are left untouched so the native serializer returns nil (Jbuilder fallback).
    def normalize_video_durations(videos_flat)
      return videos_flat unless 6.step(videos_flat.size - 1, 9).any? { |i| videos_flat[i].is_a?(Float) }

      normalized = videos_flat.dup
      6.step(normalized.size - 1, 9) do |i|
        duration = normalized[i]
        normalized[i] = duration.to_i if duration.is_a?(Float) && duration.finite?
      end
      normalized
    end

    def coerce_social_canvas(image)
      return image if defined?(SocialCanvas) && image.is_a?(SocialCanvas)
      return social_image_decode(File.binread(image.path)) if image.respond_to?(:path) && image.path

      social_image_decode(image.to_s)
    end

    def coerce_optional_utf8_string(value)
      return if value.nil?

      str = value.to_s
      str = str.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) unless str.encoding == Encoding::UTF_8
      str if str.valid_encoding?
    end

    # Integer * Integer stays exact in Ruby; below 2**31 the f64 product is exact too.
    def native_float(amount)
      case amount
      when Float then amount
      when Integer then amount.to_f if amount.abs < 2**31
      end
    end

    def candidate_binaries
      [["forem_native/forem_native", Builder.extension_binary_path]] +
        Builder.platform_candidates.map do |dir|
          ["forem_native/#{dir}/forem_native", Builder.extension_binary_path(platform_dir: dir)]
        end
    end

    def require_candidate_binary(require_symbol: LATEST_NATIVE_SYMBOL)
      candidate_binaries.each do |require_name, binary_path|
        next unless File.file?(binary_path)
        next if require_symbol && !Builder.binary_exports_symbol?(binary_path, require_symbol)

        require require_name
        return true if defined?(ForemNative::Native) && (!require_symbol || Native.respond_to?(require_symbol))
      rescue LoadError
        next
      end

      false
    end

    def require_fresh_staged_binary(require_symbol: LATEST_NATIVE_SYMBOL)
      staged_path = Builder.extension_binary_path
      return false if require_symbol && !Builder.binary_exports_symbol?(staged_path, require_symbol)

      require "forem_native/forem_native"
      defined?(ForemNative::Native) && (!require_symbol || Native.respond_to?(require_symbol)) ? true : false
    rescue LoadError
      require_candidate_binary(require_symbol: require_symbol)
    end

    def valid_i64_integer?(value)
      value.is_a?(Integer) && value >= -2**63 && value < 2**63
    end

    def valid_utf8_string?(str)
      str.instance_of?(String) && str.encoding == Encoding::UTF_8
    end

    def postprocess_rendered_html_full(html, app_domain, fullscreen_action_html, existing_usernames,
                                       base_url, run_target_blank, normalize_document,
                                       prefix_images_config, alert_labels)
      return unless Native.respond_to?(:postprocess_rendered_html_full)
      return unless [prefix_images_config, alert_labels].all? { |v| v.nil? || (v.is_a?(Array) && v.size == 5) }

      Native.postprocess_rendered_html_full(
        html, app_domain.to_s, fullscreen_action_html.to_s, existing_usernames,
        base_url.to_s, run_target_blank ? true : false, normalize_document ? true : false,
        prefix_images_config, alert_labels
      )
    end
  end
end

ForemNative.load_native!
