//! Pure-Rust single-pass SVG icon sanitizer and validator matching `SvgIconScrubber`.
//!
//! Eliminates `Loofah.html5_fragment` (Gumbo HTML5 C-heap DOM parse + libxml2 tree
//! traversal + `.to_html` serialization) for well-formed SVG icons rendered on every
//! sidebar/navigation link and validated on `NavigationLink` saves.
//!
//! Strict fast-path domain: returns `None` on malformed/unclosed tags, non-comment `<!`
//! or `<?` markup, entity references in attributes, NBSP (`\u{00A0}`), `\r`/`\0`, or
//! disallowed elements during sanitization so `SvgIconScrubber` transparently falls back
//! to `Loofah.html5_fragment` with 100% bit-for-bit parity.

const SVG_NAMESPACE: &str = "http://www.w3.org/2000/svg";
/// Matches `Nokogiri::Gumbo::DEFAULT_MAX_ATTRIBUTES` (400) so tags exceeding Gumbo's
/// per-element attribute ceiling defer to Ruby (`ArgumentError`) instead of silently succeeding.
const MAX_ATTRS_PER_TAG: usize = 400;
/// Conservative nesting cap below `Nokogiri::Gumbo::DEFAULT_MAX_TREE_DEPTH` (400).
const MAX_NESTING_DEPTH: usize = 256;

/// HTML5 SVG foreign-content tag name case adjustments for tags relevant to `SvgIconScrubber`.
fn adjust_svg_tag_name(raw: &str) -> Option<&'static str> {
    if raw.eq_ignore_ascii_case("svg") {
        Some("svg")
    } else if raw.eq_ignore_ascii_case("g") {
        Some("g")
    } else if raw.eq_ignore_ascii_case("defs") {
        Some("defs")
    } else if raw.eq_ignore_ascii_case("clipPath") {
        Some("clipPath")
    } else if raw.eq_ignore_ascii_case("mask") {
        Some("mask")
    } else if raw.eq_ignore_ascii_case("symbol") {
        Some("symbol")
    } else if raw.eq_ignore_ascii_case("path") {
        Some("path")
    } else if raw.eq_ignore_ascii_case("circle") {
        Some("circle")
    } else if raw.eq_ignore_ascii_case("ellipse") {
        Some("ellipse")
    } else if raw.eq_ignore_ascii_case("rect") {
        Some("rect")
    } else if raw.eq_ignore_ascii_case("line") {
        Some("line")
    } else if raw.eq_ignore_ascii_case("polyline") {
        Some("polyline")
    } else if raw.eq_ignore_ascii_case("polygon") {
        Some("polygon")
    } else if raw.eq_ignore_ascii_case("linearGradient") {
        Some("linearGradient")
    } else if raw.eq_ignore_ascii_case("radialGradient") {
        Some("radialGradient")
    } else if raw.eq_ignore_ascii_case("stop") {
        Some("stop")
    } else if raw.eq_ignore_ascii_case("title") {
        Some("title")
    } else if raw.eq_ignore_ascii_case("desc") {
        Some("desc")
    } else if raw.eq_ignore_ascii_case("filter") {
        Some("filter")
    } else if raw.eq_ignore_ascii_case("feBlend") {
        Some("feBlend")
    } else if raw.eq_ignore_ascii_case("feColorMatrix") {
        Some("feColorMatrix")
    } else if raw.eq_ignore_ascii_case("feComposite") {
        Some("feComposite")
    } else if raw.eq_ignore_ascii_case("feFlood") {
        Some("feFlood")
    } else if raw.eq_ignore_ascii_case("feGaussianBlur") {
        Some("feGaussianBlur")
    } else if raw.eq_ignore_ascii_case("feMerge") {
        Some("feMerge")
    } else if raw.eq_ignore_ascii_case("feMergeNode") {
        Some("feMergeNode")
    } else if raw.eq_ignore_ascii_case("feOffset") {
        Some("feOffset")
    } else {
        None
    }
}

/// HTML5 SVG foreign-content attribute name case adjustments for allowed SVG attributes.
/// Returns `Some(canonical_name)` iff the attribute is in `SvgIconScrubber::ALLOWED_ATTRIBUTES`.
fn adjust_allowed_svg_attr(raw: &str) -> Option<&'static str> {
    if raw.eq_ignore_ascii_case("xmlns") {
        Some("xmlns")
    } else if raw.eq_ignore_ascii_case("version") {
        Some("version")
    } else if raw.eq_ignore_ascii_case("viewBox") {
        Some("viewBox")
    } else if raw.eq_ignore_ascii_case("width") {
        Some("width")
    } else if raw.eq_ignore_ascii_case("height") {
        Some("height")
    } else if raw.eq_ignore_ascii_case("x") {
        Some("x")
    } else if raw.eq_ignore_ascii_case("y") {
        Some("y")
    } else if raw.eq_ignore_ascii_case("x1") {
        Some("x1")
    } else if raw.eq_ignore_ascii_case("y1") {
        Some("y1")
    } else if raw.eq_ignore_ascii_case("x2") {
        Some("x2")
    } else if raw.eq_ignore_ascii_case("y2") {
        Some("y2")
    } else if raw.eq_ignore_ascii_case("cx") {
        Some("cx")
    } else if raw.eq_ignore_ascii_case("cy") {
        Some("cy")
    } else if raw.eq_ignore_ascii_case("r") {
        Some("r")
    } else if raw.eq_ignore_ascii_case("rx") {
        Some("rx")
    } else if raw.eq_ignore_ascii_case("ry") {
        Some("ry")
    } else if raw.eq_ignore_ascii_case("dx") {
        Some("dx")
    } else if raw.eq_ignore_ascii_case("dy") {
        Some("dy")
    } else if raw.eq_ignore_ascii_case("fx") {
        Some("fx")
    } else if raw.eq_ignore_ascii_case("fy") {
        Some("fy")
    } else if raw.eq_ignore_ascii_case("fr") {
        Some("fr")
    } else if raw.eq_ignore_ascii_case("d") {
        Some("d")
    } else if raw.eq_ignore_ascii_case("points") {
        Some("points")
    } else if raw.eq_ignore_ascii_case("pathLength") {
        Some("pathLength")
    } else if raw.eq_ignore_ascii_case("transform") {
        Some("transform")
    } else if raw.eq_ignore_ascii_case("preserveAspectRatio") {
        Some("preserveAspectRatio")
    } else if raw.eq_ignore_ascii_case("fill") {
        Some("fill")
    } else if raw.eq_ignore_ascii_case("fill-opacity") {
        Some("fill-opacity")
    } else if raw.eq_ignore_ascii_case("fill-rule") {
        Some("fill-rule")
    } else if raw.eq_ignore_ascii_case("stroke") {
        Some("stroke")
    } else if raw.eq_ignore_ascii_case("stroke-dasharray") {
        Some("stroke-dasharray")
    } else if raw.eq_ignore_ascii_case("stroke-dashoffset") {
        Some("stroke-dashoffset")
    } else if raw.eq_ignore_ascii_case("stroke-linecap") {
        Some("stroke-linecap")
    } else if raw.eq_ignore_ascii_case("stroke-linejoin") {
        Some("stroke-linejoin")
    } else if raw.eq_ignore_ascii_case("stroke-miterlimit") {
        Some("stroke-miterlimit")
    } else if raw.eq_ignore_ascii_case("stroke-opacity") {
        Some("stroke-opacity")
    } else if raw.eq_ignore_ascii_case("stroke-width") {
        Some("stroke-width")
    } else if raw.eq_ignore_ascii_case("opacity") {
        Some("opacity")
    } else if raw.eq_ignore_ascii_case("color") {
        Some("color")
    } else if raw.eq_ignore_ascii_case("stop-color") {
        Some("stop-color")
    } else if raw.eq_ignore_ascii_case("stop-opacity") {
        Some("stop-opacity")
    } else if raw.eq_ignore_ascii_case("flood-color") {
        Some("flood-color")
    } else if raw.eq_ignore_ascii_case("flood-opacity") {
        Some("flood-opacity")
    } else if raw.eq_ignore_ascii_case("clip-path") {
        Some("clip-path")
    } else if raw.eq_ignore_ascii_case("clip-rule") {
        Some("clip-rule")
    } else if raw.eq_ignore_ascii_case("clipPathUnits") {
        Some("clipPathUnits")
    } else if raw.eq_ignore_ascii_case("mask") {
        Some("mask")
    } else if raw.eq_ignore_ascii_case("maskUnits") {
        Some("maskUnits")
    } else if raw.eq_ignore_ascii_case("maskContentUnits") {
        Some("maskContentUnits")
    } else if raw.eq_ignore_ascii_case("filter") {
        Some("filter")
    } else if raw.eq_ignore_ascii_case("filterUnits") {
        Some("filterUnits")
    } else if raw.eq_ignore_ascii_case("gradientUnits") {
        Some("gradientUnits")
    } else if raw.eq_ignore_ascii_case("gradientTransform") {
        Some("gradientTransform")
    } else if raw.eq_ignore_ascii_case("spreadMethod") {
        Some("spreadMethod")
    } else if raw.eq_ignore_ascii_case("offset") {
        Some("offset")
    } else if raw.eq_ignore_ascii_case("in") {
        Some("in")
    } else if raw.eq_ignore_ascii_case("in2") {
        Some("in2")
    } else if raw.eq_ignore_ascii_case("mode") {
        Some("mode")
    } else if raw.eq_ignore_ascii_case("operator") {
        Some("operator")
    } else if raw.eq_ignore_ascii_case("result") {
        Some("result")
    } else if raw.eq_ignore_ascii_case("stdDeviation") {
        Some("stdDeviation")
    } else if raw.eq_ignore_ascii_case("values") {
        Some("values")
    } else if raw.eq_ignore_ascii_case("color-interpolation-filters") {
        Some("color-interpolation-filters")
    } else if raw.eq_ignore_ascii_case("id") {
        Some("id")
    } else if raw.eq_ignore_ascii_case("class") {
        Some("class")
    } else if raw.eq_ignore_ascii_case("role") {
        Some("role")
    } else if raw.eq_ignore_ascii_case("aria-hidden") {
        Some("aria-hidden")
    } else if raw.eq_ignore_ascii_case("aria-label") {
        Some("aria-label")
    } else if raw.eq_ignore_ascii_case("aria-labelledby") {
        Some("aria-labelledby")
    } else if raw.eq_ignore_ascii_case("focusable") {
        Some("focusable")
    } else if raw.eq_ignore_ascii_case("shape-rendering") {
        Some("shape-rendering")
    } else if raw.eq_ignore_ascii_case("image-rendering") {
        Some("image-rendering")
    } else if raw.eq_ignore_ascii_case("text-rendering") {
        Some("text-rendering")
    } else if raw.eq_ignore_ascii_case("vector-effect") {
        Some("vector-effect")
    } else {
        None
    }
}

fn is_disallowed_attr_name_ci(raw: &str) -> bool {
    raw.eq_ignore_ascii_case("href")
        || raw.eq_ignore_ascii_case("xlink:href")
        || raw.eq_ignore_ascii_case("src")
        || raw.eq_ignore_ascii_case("style")
        || raw.eq_ignore_ascii_case("formaction")
        || raw.eq_ignore_ascii_case("action")
        || raw.eq_ignore_ascii_case("srcdoc")
        || raw.eq_ignore_ascii_case("srcset")
        || raw.eq_ignore_ascii_case("ping")
        || raw.eq_ignore_ascii_case("dynsrc")
        || raw.eq_ignore_ascii_case("lowsrc")
        || raw.eq_ignore_ascii_case("xml:base")
        || raw.eq_ignore_ascii_case("data-action")
        || raw.eq_ignore_ascii_case("data-controller")
}

#[inline]
fn is_ruby_strip_byte(b: u8) -> bool {
    matches!(b, 0x00 | b'\t' | b'\n' | 0x0b | 0x0c | b'\r' | b' ')
}

#[inline]
fn is_html_space(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | 0x0c | b'\r')
}

#[inline]
fn is_regex_space(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | 0x0b | 0x0c | b'\r')
}

fn strip_ruby_ascii(s: &str) -> &str {
    let bytes = s.as_bytes();
    let mut start = 0;
    let mut end = bytes.len();
    while start < end && is_ruby_strip_byte(bytes[start]) {
        start += 1;
    }
    while end > start && is_ruby_strip_byte(bytes[end - 1]) {
        end -= 1;
    }
    &s[start..end]
}

fn is_blank_str(s: &str) -> bool {
    s.chars().all(char::is_whitespace)
}

#[inline]
fn is_ascii_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

/// Checks whether `compact` matches Ruby's `/\b(?:javascript|vbscript|data)\s*:/i`
/// (after stripping ASCII `0x00..=0x20` and `U+FFFD`).
/// Returns `None` if a non-ASCII byte immediately precedes a candidate scheme so Ruby's
/// Onigmo Unicode `\b` word-boundary semantics apply with 100% parity (e.g. `caféjavascript:`).
fn has_disallowed_uri_scheme(compact: &str) -> Option<bool> {
    let bytes = compact.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    while i < len {
        let is_scheme = (len - i >= 11 && bytes[i..i + 11].eq_ignore_ascii_case(b"javascript:"))
            || (len - i >= 9 && bytes[i..i + 9].eq_ignore_ascii_case(b"vbscript:"))
            || (len - i >= 5 && bytes[i..i + 5].eq_ignore_ascii_case(b"data:"));
        if is_scheme {
            if i == 0 {
                return Some(true);
            }
            let prev = bytes[i - 1];
            if !prev.is_ascii() {
                return None;
            }
            if !is_ascii_word(prev) {
                return Some(true);
            }
        }
        i += 1;
    }
    Some(false)
}

fn contains_url_paren_ci(compact: &str) -> bool {
    let bytes = compact.as_bytes();
    if bytes.len() < 4 {
        return false;
    }
    for w in bytes.windows(4) {
        if w.eq_ignore_ascii_case(b"url(") {
            return true;
        }
    }
    false
}

/// Matches `/\Aurl\(\s*['"]?#[\w\-.:]+['"]?\s*\)\z/i`.
fn is_local_url_ref(normalized: &str) -> bool {
    let bytes = normalized.as_bytes();
    let len = bytes.len();
    if len < 6 || !bytes[..4].eq_ignore_ascii_case(b"url(") {
        return false;
    }
    let mut i = 4;
    while i < len && is_regex_space(bytes[i]) {
        i += 1;
    }
    if i < len && (bytes[i] == b'\'' || bytes[i] == b'"') {
        i += 1;
    }
    if i >= len || bytes[i] != b'#' {
        return false;
    }
    i += 1;
    let id_start = i;
    while i < len && (is_ascii_word(bytes[i]) || matches!(bytes[i], b'-' | b'.' | b':')) {
        i += 1;
    }
    if i == id_start {
        return false;
    }
    if i < len && (bytes[i] == b'\'' || bytes[i] == b'"') {
        i += 1;
    }
    while i < len && is_regex_space(bytes[i]) {
        i += 1;
    }
    i + 1 == len && bytes[i] == b')'
}

/// Tier 1 composable primitive matching `SvgIconScrubber.safe_attribute_value?(name, value)`.
/// Returns `None` only when a non-ASCII byte immediately precedes a candidate URI scheme
/// (`javascript:`/`vbscript:`/`data:`) so Ruby's Onigmo Unicode `\b` decides.
pub fn svg_safe_attribute_value(name: &str, value: &str) -> Option<bool> {
    let normalized = strip_ruby_ascii(value);
    if name == "xmlns" {
        return Some(normalized == SVG_NAMESPACE);
    }

    // Fast path: when there are no ASCII control/space chars <= 0x20 or U+FFFD,
    // `compact` is identical to `normalized` with zero allocation.
    let needs_compact = normalized
        .chars()
        .any(|c| (c as u32) <= 0x20 || c == '\u{FFFD}');
    if !needs_compact {
        if has_disallowed_uri_scheme(normalized)? {
            return Some(false);
        }
        if contains_url_paren_ci(normalized) {
            return Some(is_local_url_ref(normalized));
        }
        return Some(true);
    }

    let mut compact = String::with_capacity(normalized.len());
    for c in normalized.chars() {
        if (c as u32) > 0x20 && c != '\u{FFFD}' {
            compact.push(c);
        }
    }
    if has_disallowed_uri_scheme(&compact)? {
        return Some(false);
    }
    if contains_url_paren_ci(&compact) {
        return Some(is_local_url_ref(normalized));
    }
    Some(true)
}

/// Case-insensitive attribute-name deduplication tracker: zero-allocation linear scan up to 16
/// attributes, automatically promoting to a `HashSet` above 16 to avoid O(N²) work on wide tags.
struct SeenAttrs<'a> {
    small: Vec<&'a str>,
    large: Option<std::collections::HashSet<String>>,
}

impl<'a> SeenAttrs<'a> {
    fn new() -> Self {
        Self {
            small: Vec::with_capacity(16),
            large: None,
        }
    }

    fn clear(&mut self) {
        self.small.clear();
        if let Some(ref mut set) = self.large {
            set.clear();
        }
    }

    /// Returns `true` if `name` was NOT previously seen (case-insensitively) and records it.
    fn insert_ci(&mut self, name: &'a str) -> bool {
        if let Some(ref mut set) = self.large {
            return set.insert(name.to_ascii_lowercase());
        }
        if self.small.iter().any(|s| s.eq_ignore_ascii_case(name)) {
            return false;
        }
        if self.small.len() < 16 {
            self.small.push(name);
            return true;
        }
        let mut set = std::collections::HashSet::with_capacity(32);
        for &prev in &self.small {
            set.insert(prev.to_ascii_lowercase());
        }
        self.small.clear();
        let inserted = set.insert(name.to_ascii_lowercase());
        self.large = Some(set);
        inserted
    }
}

#[inline]
fn is_valid_tag_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'-'
}

#[inline]
fn is_valid_attr_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b':' | b'.')
}

struct ParsedAttr<'a> {
    raw_name: &'a str,
    value: &'a str,
}

/// Parses the attribute list of an opening tag starting right after the tag name.
/// Returns `(attrs, self_closing, next_pos_after_gt)` or `None` if outside the strict fast-path domain.
fn parse_tag_attrs<'a>(
    input: &'a str,
    mut pos: usize,
) -> Option<(Vec<ParsedAttr<'a>>, bool, usize)> {
    let bytes = input.as_bytes();
    let len = bytes.len();
    let mut attrs = Vec::new();

    loop {
        while pos < len && is_html_space(bytes[pos]) {
            pos += 1;
        }
        if pos >= len {
            return None;
        }
        if bytes[pos] == b'>' {
            return Some((attrs, false, pos + 1));
        }
        if bytes[pos] == b'/' {
            if pos + 1 < len && bytes[pos + 1] == b'>' {
                return Some((attrs, true, pos + 2));
            }
            return None;
        }

        let name_start = pos;
        while pos < len && is_valid_attr_name_byte(bytes[pos]) {
            pos += 1;
        }
        if pos == name_start {
            return None;
        }
        let raw_name = &input[name_start..pos];

        while pos < len && is_html_space(bytes[pos]) {
            pos += 1;
        }
        if pos < len && bytes[pos] == b'=' {
            pos += 1;
            while pos < len && is_html_space(bytes[pos]) {
                pos += 1;
            }
            if pos >= len {
                return None;
            }
            let quote = bytes[pos];
            if quote != b'"' && quote != b'\'' {
                // Defer unquoted attribute values to Loofah HTML5.
                return None;
            }
            pos += 1;
            let val_start = pos;
            while pos < len && bytes[pos] != quote {
                if bytes[pos] == b'&' || bytes[pos] == b'<' {
                    return None;
                }
                pos += 1;
            }
            if pos >= len {
                return None;
            }
            let value = &input[val_start..pos];
            pos += 1;
            // Require whitespace, `>`, or `/` immediately after closing quote.
            if pos < len && !is_html_space(bytes[pos]) && bytes[pos] != b'>' && bytes[pos] != b'/' {
                return None;
            }
            if attrs.len() >= MAX_ATTRS_PER_TAG {
                return None;
            }
            attrs.push(ParsedAttr { raw_name, value });
        } else {
            // Boolean attribute with empty value (e.g. `<svg fill></svg>`).
            if attrs.len() >= MAX_ATTRS_PER_TAG {
                return None;
            }
            attrs.push(ParsedAttr {
                raw_name,
                value: "",
            });
        }
    }
}

/// Scans a `<!-- ... -->` comment starting at `pos` (where `input[pos..]` starts with `<!--`).
/// Returns the byte offset immediately after `-->`, or `None` if unclosed or contains `--!>`.
fn scan_comment(input: &str, pos: usize) -> Option<usize> {
    let bytes = input.as_bytes();
    let rest = &bytes[pos + 4..];
    // Reject HTML5 abrupt-closing comments like `<!-->` or `<!--->` by deferring to Loofah.
    if rest.starts_with(b">") || rest.starts_with(b"->") {
        return None;
    }
    let mut i = 0;
    while i + 2 < rest.len() {
        if rest[i] == b'-' && rest[i + 1] == b'-' {
            if rest[i + 2] == b'>' {
                return Some(pos + 4 + i + 3);
            }
            if i + 3 < rest.len() && rest[i + 2] == b'!' && rest[i + 3] == b'>' {
                return None;
            }
        }
        i += 1;
    }
    None
}

/// Checks whether a text segment contains only allowed `&` entities (`&amp;`, `&lt;`, `&gt;`).
fn text_entities_safe(text: &str) -> bool {
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'&' {
            let tail = &bytes[i..];
            if tail.starts_with(b"&amp;") {
                i += 5;
                continue;
            }
            if tail.starts_with(b"&lt;") || tail.starts_with(b"&gt;") {
                i += 4;
                continue;
            }
            return false;
        }
        i += 1;
    }
    true
}

/// Tier 2 single-pass SVG icon sanitizer matching `SvgIconScrubber.sanitize(svg)`.
///
/// Returns `Some(sanitized_html)` on the fast path, or `None` to defer to `Loofah.html5_fragment`.
pub fn sanitize_svg_icon(svg: &str) -> Option<String> {
    if is_blank_str(svg) {
        return Some(String::new());
    }
    if svg.starts_with('\u{FEFF}')
        || svg.as_bytes().iter().any(|&b| b == 0 || b == b'\r')
        || svg.contains('\u{00A0}')
    {
        return None;
    }

    let bytes = svg.as_bytes();
    let len = bytes.len();
    let mut pos = 0;
    let mut out = String::with_capacity(len + 64);
    let mut stack: Vec<&'static str> = Vec::with_capacity(8);
    let mut seen_attrs = SeenAttrs::new();

    while pos < len {
        if bytes[pos] == b'<' {
            if pos + 1 >= len {
                return None;
            }
            let next = bytes[pos + 1];
            if next == b'!' {
                if svg[pos..].starts_with("<!--") {
                    pos = scan_comment(svg, pos)?;
                    continue;
                }
                return None;
            }
            if next == b'?' {
                return None;
            }
            if next == b'/' {
                let name_start = pos + 2;
                let mut name_end = name_start;
                while name_end < len && is_valid_tag_name_byte(bytes[name_end]) {
                    name_end += 1;
                }
                if name_end == name_start {
                    return None;
                }
                let raw_name = &svg[name_start..name_end];
                let mut after = name_end;
                while after < len && is_html_space(bytes[after]) {
                    after += 1;
                }
                if after >= len || bytes[after] != b'>' {
                    return None;
                }
                let adjusted = adjust_svg_tag_name(raw_name)?;
                let expected = stack.pop()?;
                if expected != adjusted {
                    return None;
                }
                out.push_str("</");
                out.push_str(adjusted);
                out.push('>');
                pos = after + 1;
                continue;
            }

            // Opening tag
            // SVG `<title>` and `<desc>` are HTML integration points in HTML5: nested elements
            // switch to HTML namespace (no SVG case adjustment / self-closing). Defer to Loofah.
            if matches!(stack.last().copied(), Some("title" | "desc")) {
                return None;
            }
            let name_start = pos + 1;
            let mut name_end = name_start;
            while name_end < len && is_valid_tag_name_byte(bytes[name_end]) {
                name_end += 1;
            }
            if name_end == name_start
                || name_end >= len
                || (!is_html_space(bytes[name_end])
                    && bytes[name_end] != b'>'
                    && bytes[name_end] != b'/')
            {
                return None;
            }
            let raw_name = &svg[name_start..name_end];
            let adjusted = adjust_svg_tag_name(raw_name)?;
            if stack.is_empty() && adjusted != "svg" {
                // Non-<svg> top-level element: defer to Loofah.
                return None;
            }

            let (attrs, self_closing, next_pos) = parse_tag_attrs(svg, name_end)?;

            out.push('<');
            out.push_str(adjusted);
            seen_attrs.clear();

            for attr in attrs {
                if attr.raw_name.contains(':') {
                    return None;
                }
                if let Some(canon_attr) = adjust_allowed_svg_attr(attr.raw_name) {
                    if !seen_attrs.insert_ci(canon_attr) {
                        continue;
                    }
                    if svg_safe_attribute_value(canon_attr, attr.value)? {
                        out.push(' ');
                        out.push_str(canon_attr);
                        out.push_str("=\"");
                        if attr.value.contains('"') {
                            for ch in attr.value.chars() {
                                if ch == '"' {
                                    out.push_str("&quot;");
                                } else {
                                    out.push(ch);
                                }
                            }
                        } else {
                            out.push_str(attr.value);
                        }
                        out.push('"');
                    }
                } else {
                    // Track disallowed/unknown attr names too so duplicate attr names
                    // with different case are still deduplicated like HTML5.
                    seen_attrs.insert_ci(attr.raw_name);
                }
            }

            out.push('>');
            if self_closing {
                out.push_str("</");
                out.push_str(adjusted);
                out.push('>');
            } else {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                stack.push(adjusted);
            }
            pos = next_pos;
        } else {
            let text_start = pos;
            while pos < len && bytes[pos] != b'<' {
                pos += 1;
            }
            let text = &svg[text_start..pos];
            if stack.is_empty() {
                if !is_blank_str(text) {
                    // Top-level non-whitespace text: defer to Loofah.
                    return None;
                }
            } else {
                if !text_entities_safe(text) {
                    return None;
                }
                if text.contains('>') {
                    for ch in text.chars() {
                        if ch == '>' {
                            out.push_str("&gt;");
                        } else {
                            out.push(ch);
                        }
                    }
                } else {
                    out.push_str(text);
                }
            }
        }
    }

    if !stack.is_empty() {
        return None;
    }

    Some(out)
}

/// Tier 2 single-pass SVG icon validator matching `SvgIconScrubber.valid_svg?(svg)`.
///
/// Returns `Some(true/false)` on the fast path, or `None` to defer to `Loofah.html5_fragment`.
pub fn valid_svg_icon(svg: &str) -> Option<bool> {
    if is_blank_str(svg) {
        return Some(false);
    }
    if svg.starts_with('\u{FEFF}') || svg.as_bytes().iter().any(|&b| b == 0 || b == b'\r') {
        return None;
    }

    let bytes = svg.as_bytes();
    let len = bytes.len();
    let mut pos = 0;
    let mut stack: Vec<&'static str> = Vec::with_capacity(8);
    let mut seen_attrs = SeenAttrs::new();
    let mut root_svg_count: usize = 0;

    while pos < len {
        if bytes[pos] == b'<' {
            if pos + 1 >= len {
                return None;
            }
            let next = bytes[pos + 1];
            if next == b'!' {
                if svg[pos..].starts_with("<!--") {
                    pos = scan_comment(svg, pos)?;
                    continue;
                }
                return None;
            }
            if next == b'?' {
                return None;
            }
            if next == b'/' {
                let name_start = pos + 2;
                let mut name_end = name_start;
                while name_end < len && is_valid_tag_name_byte(bytes[name_end]) {
                    name_end += 1;
                }
                if name_end == name_start {
                    return None;
                }
                let raw_name = &svg[name_start..name_end];
                let mut after = name_end;
                while after < len && is_html_space(bytes[after]) {
                    after += 1;
                }
                if after >= len || bytes[after] != b'>' {
                    return None;
                }
                let adjusted = adjust_svg_tag_name(raw_name)?;
                let expected = stack.pop()?;
                if expected != adjusted {
                    return None;
                }
                pos = after + 1;
                continue;
            }

            // Opening tag
            // SVG `<title>` and `<desc>` are HTML integration points in HTML5: defer nested tags.
            if matches!(stack.last().copied(), Some("title" | "desc")) {
                return None;
            }
            let name_start = pos + 1;
            let mut name_end = name_start;
            while name_end < len && is_valid_tag_name_byte(bytes[name_end]) {
                name_end += 1;
            }
            if name_end == name_start
                || name_end >= len
                || (!is_html_space(bytes[name_end])
                    && bytes[name_end] != b'>'
                    && bytes[name_end] != b'/')
            {
                return None;
            }
            let raw_name = &svg[name_start..name_end];
            let (attrs, self_closing, next_pos) = parse_tag_attrs(svg, name_end)?;

            let adjusted = adjust_svg_tag_name(raw_name)?;

            if stack.is_empty() {
                if adjusted != "svg" {
                    return Some(false);
                }
                root_svg_count += 1;
                if root_svg_count > 1 {
                    return Some(false);
                }
            }

            seen_attrs.clear();

            for attr in attrs {
                // HTML5 keeps only the first occurrence of duplicate attributes (case-insensitively).
                if !seen_attrs.insert_ci(attr.raw_name) {
                    continue;
                }

                let raw_attr = attr.raw_name;
                if raw_attr.len() >= 2 && raw_attr.as_bytes()[..2].eq_ignore_ascii_case(b"on") {
                    return Some(false);
                }
                if raw_attr.len() >= 6 && raw_attr.as_bytes()[..6].eq_ignore_ascii_case(b"xlink:") {
                    return Some(false);
                }
                if is_disallowed_attr_name_ci(raw_attr) {
                    return Some(false);
                }
                if raw_attr.contains(':') {
                    // Other namespaced attributes (e.g. `xmlns:xlink`): defer to Loofah so
                    // namespace prefix handling matches `qualified_attribute_name`.
                    return None;
                }
                if raw_attr.eq_ignore_ascii_case("xmlns") {
                    if strip_ruby_ascii(attr.value) == SVG_NAMESPACE {
                        continue;
                    }
                    // Gumbo sets namespace prefix `"xmlns"` on `xmlns` attributes, so
                    // `qualified_attribute_name` becomes `"xmlns:xmlns"`; defer non-SVG
                    // `xmlns` values to Loofah for exact parity.
                    return None;
                }
                if !svg_safe_attribute_value(raw_attr, attr.value)? {
                    return Some(false);
                }
            }

            if !self_closing {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                stack.push(adjusted);
            }
            pos = next_pos;
        } else {
            let text_start = pos;
            while pos < len && bytes[pos] != b'<' {
                pos += 1;
            }
            let text = &svg[text_start..pos];
            if stack.is_empty() && !is_blank_str(text) {
                if text.as_bytes().contains(&b'&') {
                    // Character references (e.g. `&#32;`, `&nbsp;`) may decode to whitespace in
                    // HTML5; defer to Loofah so `valid_svg?` matches exactly.
                    return None;
                }
                return Some(false);
            }
        }
    }

    if !stack.is_empty() {
        return None;
    }

    Some(root_svg_count == 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn safe_attribute_value_checks() {
        assert_eq!(
            svg_safe_attribute_value("xmlns", "http://www.w3.org/2000/svg"),
            Some(true)
        );
        assert_eq!(
            svg_safe_attribute_value("xmlns", "  http://www.w3.org/2000/svg  "),
            Some(true)
        );
        assert_eq!(
            svg_safe_attribute_value("xmlns", "http://example.com/svg"),
            Some(false)
        );
        assert_eq!(svg_safe_attribute_value("fill", "url(#clip0)"), Some(true));
        assert_eq!(
            svg_safe_attribute_value("clip-path", "url('#clip0')"),
            Some(true)
        );
        assert_eq!(
            svg_safe_attribute_value("fill", "url(\"#paint0_linear_1:2\")"),
            Some(true)
        );
        assert_eq!(
            svg_safe_attribute_value("fill", "url(https://evil.com/x)"),
            Some(false)
        );
        assert_eq!(
            svg_safe_attribute_value("fill", "javascript:alert(1)"),
            Some(false)
        );
        assert_eq!(
            svg_safe_attribute_value("fill", "java\tscript:alert(1)"),
            Some(false)
        );
        assert_eq!(
            svg_safe_attribute_value("fill", "vbscript:msgbox(1)"),
            Some(false)
        );
        assert_eq!(
            svg_safe_attribute_value("fill", "data:text/html,hi"),
            Some(false)
        );
        assert_eq!(svg_safe_attribute_value("d", "M0 0h24v24H0z"), Some(true));
        // Non-ASCII char immediately preceding scheme defers to Ruby Onigmo `\b`
        assert_eq!(
            svg_safe_attribute_value("fill", "caféjavascript:alert(1)"),
            None
        );
    }

    #[test]
    fn sanitize_standard_svg_and_case_adjustments() {
        let input = r#"  <svg viewbox="0 0 24 24" onload="1" foo="bar"><!-- c --><clippath id="c"><rect width="10"/></clippath><path d="M0 0" fill="url('#c')"/></svg>  "#;
        let expected = r#"<svg viewBox="0 0 24 24"><clipPath id="c"><rect width="10"></rect></clipPath><path d="M0 0" fill="url('#c')"></path></svg>"#;
        assert_eq!(sanitize_svg_icon(input).as_deref(), Some(expected));
    }

    #[test]
    fn sanitize_strips_unsafe_attr_values_and_dedups() {
        let input = r#"<svg viewBox="0 0 24 24" d="a" d="b"><path d="M0 0" fill="url(https://evil.com/x)"/></svg>"#;
        let expected = r#"<svg viewBox="0 0 24 24" d="a"><path d="M0 0"></path></svg>"#;
        assert_eq!(sanitize_svg_icon(input).as_deref(), Some(expected));
    }

    #[test]
    fn sanitize_defers_on_disallowed_tags_and_entities_and_nbsp() {
        assert!(sanitize_svg_icon("<svg><script>1</script></svg>").is_none());
        assert!(sanitize_svg_icon("<svg fill='java&#x09;script:alert(1)'></svg>").is_none());
        assert!(sanitize_svg_icon("<svg><title>a\u{00A0}b</title></svg>").is_none());
        assert!(sanitize_svg_icon("<svg foo='bar'>").is_none());
    }

    #[test]
    fn valid_svg_icon_cases() {
        assert_eq!(
            valid_svg_icon(
                r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M0 0"/></svg>"#
            ),
            Some(true)
        );
        assert_eq!(valid_svg_icon("<svg foo='bar'></svg>"), Some(true));
        assert_eq!(valid_svg_icon("<svg onload='1'></svg>"), Some(false));
        assert_eq!(valid_svg_icon("<svg><script>1</script></svg>"), None);
        assert_eq!(
            valid_svg_icon("<svg><a xlink:href='javascript:void(0)'></a></svg>"),
            None
        );
        assert_eq!(valid_svg_icon("<body><svg></svg></body>"), None);
        assert_eq!(valid_svg_icon("<svg><body></svg>"), None);
        assert_eq!(valid_svg_icon("<svg></svg>&#32;"), None);
        assert_eq!(valid_svg_icon("<svg></svg>&nbsp;"), None);
        assert_eq!(
            valid_svg_icon("<svg xml:base='https://example.com/'></svg>"),
            Some(false)
        );
        assert_eq!(
            valid_svg_icon("<svg data-controller='x'></svg>"),
            Some(false)
        );
        assert_eq!(valid_svg_icon("<svg></svg><svg></svg>"), Some(false));
        assert_eq!(valid_svg_icon("text <svg></svg>"), Some(false));
        assert_eq!(valid_svg_icon("   "), Some(false));
        // Unclosed root defers to Loofah
        assert_eq!(valid_svg_icon("<svg foo='bar'>"), None);
    }

    #[test]
    fn defers_delimiters_integration_points_bom_wide_tags_and_unicode_word_boundaries() {
        // Missing tag-name delimiter (`<path.foo/>`) must defer, not treat `.foo` as attr
        assert_eq!(sanitize_svg_icon("<svg><path.foo/></svg>"), None);
        assert_eq!(valid_svg_icon("<svg><path.foo/></svg>"), None);
        // HTML integration points (`<title>`, `<desc>`) with nested elements must defer
        assert_eq!(
            sanitize_svg_icon("<svg><title><clipPath/></title></svg>"),
            None
        );
        assert_eq!(
            valid_svg_icon("<svg><title><clipPath/></title></svg>"),
            None
        );
        assert_eq!(
            sanitize_svg_icon("<svg><desc><path d=\"M0 0\"/></desc></svg>"),
            None
        );
        // Leading BOM defers (Gumbo strips leading U+FEFF)
        assert_eq!(sanitize_svg_icon("\u{FEFF}<svg></svg>"), None);
        assert_eq!(valid_svg_icon("\u{FEFF}<svg></svg>"), None);
        // Wide tags exceeding `Nokogiri::Gumbo::DEFAULT_MAX_ATTRIBUTES` (400) defer
        let mut wide = String::from("<svg><path");
        for idx in 0..401 {
            wide.push_str(&format!(" a{idx}=\"1\""));
        }
        wide.push_str("/></svg>");
        assert_eq!(sanitize_svg_icon(&wide), None);
        assert_eq!(valid_svg_icon(&wide), None);
        // Non-ASCII byte right before `javascript:` defers to Ruby Onigmo `\b`
        assert_eq!(
            sanitize_svg_icon("<svg><path fill=\"caféjavascript:alert(1)\"/></svg>"),
            None
        );
        assert_eq!(
            valid_svg_icon("<svg><path fill=\"caféjavascript:alert(1)\"/></svg>"),
            None
        );
    }
}
