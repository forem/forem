module CrayonsHelper
  # The +inline_svg_tag+ options supported by the native rendering path.
  NATIVE_ICON_OPTIONS = %i[width height title aria_hidden id].freeze
  # Icon name => the icon's SVG as Nokogiri serializes it, the starting point for every
  # +inline_svg_tag+ transformation. The configured asset file never changes after boot.
  CANONICAL_ICON_SVGS = Concurrent::Map.new
  EMBEDDED_TITLE_ICON_SVGS = Concurrent::Map.new
  TITLE_ID_PLACEHOLDER = "__FOREM_SVG_TITLE_ID__".freeze
  ARIA_LABELLEDBY_PLACEHOLDER = %( aria-labelledby="#{TITLE_ID_PLACEHOLDER}").freeze
  EmbeddedTitleIcon = Data.define(:root_stub, :body_prefix, :body_suffix, :title_base, :title_text)
  private_constant :EMBEDDED_TITLE_ICON_SVGS, :TITLE_ID_PLACEHOLDER, :ARIA_LABELLEDBY_PLACEHOLDER, :EmbeddedTitleIcon

  # A wrapper for the +inline_svg_tag+ helper specifically for Crayons icons.
  #
  # @param name [String|Symbol] the icon name. The ".svg" file extension will
  #   be added automatically if missing.
  # @param native [Boolean] when set to +true+ the icon will not inherit its
  #   parent's color.
  # @param opts [Hash] additional keyword arguments (like e.g. +class+) to be passed
  #   through to the +inline_svg_tag+ helper.
  # @return [String] the SVG tag.
  #
  # @example Simplest form
  #   crayons_icon_tag(:twitter)
  #
  # @example Disabling color inheritance
  #   crayons_icon_tag("twemoji/heart", native: true)
  #
  # @example Specifying additional CSS classes
  #   crayons_icon_tag("twitter.svg", class: "pointer-events-none")
  #
  # @example Specifying additional kwards to be passed to +inline_svg_tag+
  #   crayons_icon_tag(:home, title: "Home")
  def crayons_icon_tag(name, native: false, **opts)
    name = name.to_s
    icon_name = name.ends_with?(".svg") ? name : "#{name}.svg"
    icon_class = [
      "crayons-icon",
      ("crayons-icon--default" if native),
      opts.delete(:class),
    ].compact.join(" ")

    opts[:width] ||= 24
    opts[:height] ||= 24

    native_crayons_icon_tag(icon_name, icon_class, opts) ||
      inline_svg_tag(icon_name, aria: true, class: icon_class, **opts)
  end

  private

  # Splices the transformations into the icon's serialized SVG with ForemNative instead of
  # re-parsing it with Nokogiri once per transformation, as +inline_svg_tag+ does.
  def native_crayons_icon_tag(icon_name, icon_class, opts)
    return unless (opts.keys - NATIVE_ICON_OPTIONS).empty? && InlineSvg.configuration.custom_transformations.empty?
    return unless (svg = canonical_icon_svg(icon_name))
    return native_embedded_title_icon_tag(icon_name, svg, icon_class, opts) if svg.include?("<title")

    if opts.key?(:id)
      svg = icon_svg_with_id(svg, opts[:id])
      return unless svg
    end

    width, height, title, aria_hidden = normalize_native_svg_options(opts)
    title_id = InlineSvg::IdGenerator.generate("title", title) if title.is_a?(String)

    # Escaped like inline_svg_tag's output, which it also marks html_safe.
    ForemNative.inline_svg_icon(svg, icon_class, width, height,
                                aria_hidden: aria_hidden, title: title, title_id: title_id)&.html_safe # rubocop:disable Rails/OutputSafety
  end

  # Icons whose asset SVG already carries a single <title> (e.g. mlh-icon.svg) rewrite only the
  # root <svg> stub through ForemNative and splice the generated title id into the cached body.
  def native_embedded_title_icon_tag(icon_name, svg, icon_class, opts)
    width, height, title, aria_hidden = normalize_native_svg_options(opts)
    return unless (title.nil? || title == false) && (icon = embedded_title_icon(icon_name, svg))

    root_stub = opts.key?(:id) ? icon_svg_with_id(icon.root_stub, opts[:id]) : icon.root_stub
    rendered_root = root_stub && ForemNative.inline_svg_icon(
      root_stub, icon_class, width, height, aria_hidden: aria_hidden, title: "", title_id: TITLE_ID_PLACEHOLDER
    )
    return unless rendered_root && (gt_byte_index = rendered_root.byteindex(">"))

    tag_prefix, tag_suffix = rendered_root.byteslice(0, gt_byte_index + 1).split(ARIA_LABELLEDBY_PLACEHOLDER, 2)
    return unless tag_suffix

    title_id = InlineSvg::IdGenerator.generate(icon.title_base, icon.title_text)
    return unless title_id.is_a?(String) && title_id.match?(/\A[\w-]+\z/)

    %(#{tag_prefix} aria-labelledby="#{title_id}"#{tag_suffix}#{icon.body_prefix}#{title_id}#{icon.body_suffix})
      .html_safe # rubocop:disable Rails/OutputSafety
  end

  def normalize_native_svg_options(opts)
    width, height, title, aria_hidden = opts.values_at(:width, :height, :title, :aria_hidden)
    width = width.to_s if width.is_a?(Integer)
    height = height.to_s if height.is_a?(Integer)
    [width, height, title, aria_hidden == true ? "true" : (aria_hidden unless aria_hidden == false)]
  end

  # InlineSvg applies the ID first. Leave escaping and replacement of existing IDs to Nokogiri.
  def icon_svg_with_id(svg, id)
    return unless id.instance_of?(String) && id.ascii_only? && id.match?(/\A[\w-]+\z/)
    return if svg.include?(" id=")

    svg.sub(">", %( id="#{id}">))
  end

  def embedded_title_icon(icon_name, svg)
    EMBEDDED_TITLE_ICON_SVGS.compute_if_absent(icon_name) { build_embedded_title_icon(svg) || false } || nil
  end

  def build_embedded_title_icon(svg)
    return if svg.include?("<desc") || svg.include?(TITLE_ID_PLACEHOLDER)

    root = Nokogiri::XML::Document.parse(svg, nil, "UTF-8").at_css("svg")
    titles = root&.search("title")
    return unless titles&.size == 1 && root.search("desc").empty?

    title_node = titles.first
    title_base = (title_node["id"] || "title").freeze
    title_node["id"] = TITLE_ID_PLACEHOLDER
    serialized = root.document.to_html(encoding: "UTF-8")
    return unless serialized.start_with?("<svg") && (gt = serialized.byteindex(">"))

    prefix, suffix, extra = serialized.byteslice((gt + 1)..).split(TITLE_ID_PLACEHOLDER, 3)
    return unless prefix && suffix && extra.nil?

    EmbeddedTitleIcon.new(root_stub: "#{serialized.byteslice(0, gt + 1)}</svg>".freeze, body_prefix: prefix.freeze,
                          body_suffix: suffix.freeze, title_base: title_base, title_text: title_node.text.freeze)
  end

  def canonical_icon_svg(icon_name)
    CANONICAL_ICON_SVGS[icon_name] ||= begin
      document = Nokogiri::XML::Document.parse(InlineSvg.configuration.asset_file.named(icon_name))
      InlineSvg::TransformPipeline::Transformations::NullTransformation.new(nil).with_svg(document).to_html
    end
  rescue InlineSvg::AssetFile::FileNotFound
    nil
  end
end
