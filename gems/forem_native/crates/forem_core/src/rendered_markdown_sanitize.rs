//! Single-pass HTML5 sanitizers for Forem's Markdown & transcript rendering pipelines.
//!
//! Provides two tiers of composable kernels built on the shared WHATWG HTML5 fast-path
//! tokenizer/entity/URI helpers in [`crate::rss_sanitize`]:
//! - **Tier 1** [`sanitize_html_allowlist`]: general-purpose `Rails::HTML5::SafeListSanitizer`
//!   allowlist sanitizer matching `SafeListSanitizer.new.sanitize(html, tags:, attributes:)`.
//! - **Tier 2** specialized zero-FFI-marshaling pipeline kernels:
//!   - [`sanitize_rendered_markdown`]: matches `RenderedMarkdownScrubber` (used by
//!     `MarkdownProcessor::Parser#finalize` and `ApplicationHelper#sanitize_rendered_markdown`).
//!   - [`sanitize_embed_friendly_markdown`]: matches `DetailsTag::EmbedFriendlyScrubber`
//!     (used by `DetailsTag` and `LiquidTagHelpers#sanitize_block_content`).
//!   - [`sanitize_transcript_html`]: matches `AgentSessionRenderers::MarkdownRenderer`'s
//!     fixed `Rails::HTML5::SafeListSanitizer` allowlist.
//!
//! Every kernel enforces a strict HTML5 fast-path domain and returns `None` on any
//! out-of-domain construct (SVG/MathML foreign content when allowed, exotic entities,
//! implicit HTML5 tag closure, foster-parenting, malformed markup, or unsafe/exotic URIs)
//! so Ruby callers transparently fall back to `Loofah`/`Nokogiri::HTML5`.

use crate::rss_sanitize::{
    check_fast_path_uri, closes_open_paragraph, decode_attr_value, has_duplicate_attrs,
    has_open_in_dl_scope, has_open_in_list_scope, has_open_p_in_scope, is_deferred_special_tag,
    is_foreign_breakout_tag, is_heading_tag, is_html_space, is_tag_name_start, is_void_html_tag,
    parse_comment, parse_end_tag, parse_start_tag, push_html5_attr_char, text_is_whitespace_only,
    validate_table_open, write_sanitized_text, OpenFrame, ParsedStartTag, MAX_NESTING_DEPTH,
};
use std::borrow::Cow;

/// Sorted HTML-context tag allowlist from `MarkdownProcessor::AllowedTags::RENDERED_MARKDOWN_SCRUBBER`
/// (excluding `svg`, `title`, `ruby`, `rt`, `rp` which are deferred to Ruby).
const ALLOWED_RENDERED_MARKDOWN_TAGS: [&str; 61] = [
    "a",
    "abbr",
    "add",
    "b",
    "blockquote",
    "br",
    "center",
    "circle",
    "cite",
    "code",
    "col",
    "colgroup",
    "dd",
    "defs",
    "del",
    "dl",
    "dt",
    "ellipse",
    "em",
    "figcaption",
    "filter",
    "g",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "hr",
    "img",
    "kbd",
    "li",
    "line",
    "mark",
    "ol",
    "p",
    "path",
    "polygon",
    "polyline",
    "pre",
    "q",
    "rect",
    "small",
    "source",
    "span",
    "stop",
    "strong",
    "sub",
    "sup",
    "table",
    "tbody",
    "td",
    "tfoot",
    "th",
    "thead",
    "time",
    "tr",
    "u",
    "ul",
    "use",
    "video",
];

/// Sorted HTML-context attribute allowlist from `MarkdownProcessor::AllowedAttributes::RENDERED_MARKDOWN_SCRUBBER`.
const ALLOWED_RENDERED_MARKDOWN_ATTRS: [&str; 47] = [
    "alt",
    "autoplay",
    "colspan",
    "controls",
    "cx",
    "cy",
    "d",
    "data-alert",
    "data-alert-label",
    "data-conversation",
    "data-gif-video",
    "data-lang",
    "data-no-instant",
    "data-url",
    "fill",
    "height",
    "href",
    "id",
    "loop",
    "muted",
    "name",
    "playsinline",
    "points",
    "poster",
    "preload",
    "r",
    "ref",
    "rel",
    "rowspan",
    "rx",
    "ry",
    "span",
    "src",
    "start",
    "stroke",
    "stroke-linecap",
    "stroke-linejoin",
    "stroke-width",
    "title",
    "type",
    "value",
    "width",
    "x1",
    "x2",
    "xmlns",
    "y1",
    "y2",
];

/// Sorted tag allowlist from `AgentSessionRenderers::MarkdownRenderer::ALLOWED_TAGS`.
const ALLOWED_TRANSCRIPT_TAGS: [&str; 28] = [
    "a",
    "b",
    "blockquote",
    "br",
    "code",
    "div",
    "em",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "hr",
    "i",
    "li",
    "ol",
    "p",
    "pre",
    "span",
    "strong",
    "table",
    "tbody",
    "td",
    "th",
    "thead",
    "tr",
    "ul",
];

/// Sorted attribute allowlist from `AgentSessionRenderers::MarkdownRenderer::ALLOWED_ATTRS`.
const ALLOWED_TRANSCRIPT_ATTRS: [&str; 5] = ["class", "href", "id", "rel", "target"];

#[inline]
fn is_uri_attr(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "action"
            | "cite"
            | "href"
            | "longdesc"
            | "poster"
            | "preload"
            | "src"
            | "xlink:href"
            | "xml:base"
    )
}

#[inline]
fn is_svg_ref_attr(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "clip-path"
            | "color-profile"
            | "cursor"
            | "fill"
            | "filter"
            | "marker"
            | "marker-end"
            | "marker-mid"
            | "marker-start"
            | "mask"
            | "stroke"
    )
}

#[inline]
fn is_rendered_markdown_tag(lower_name: &str, embed_friendly: bool) -> bool {
    if embed_friendly && matches!(lower_name, "div" | "iframe") {
        return true;
    }
    ALLOWED_RENDERED_MARKDOWN_TAGS
        .binary_search(&lower_name)
        .is_ok()
}

#[inline]
fn is_rendered_markdown_attr(lower_name: &str, embed_friendly: bool) -> bool {
    if embed_friendly && matches!(lower_name, "allowfullscreen" | "class" | "loading") {
        return true;
    }
    ALLOWED_RENDERED_MARKDOWN_ATTRS
        .binary_search(&lower_name)
        .is_ok()
}

/// Removes all occurrences of `{%` and `%}` in a single left-to-right pass,
/// matching Ruby's `value.remove(/\{%|%\}/)`.
fn strip_liquid_tag_syntax(value: &str) -> Cow<'_, str> {
    if !value.contains("{%") && !value.contains("%}") {
        return Cow::Borrowed(value);
    }
    let bytes = value.as_bytes();
    let len = bytes.len();
    let mut out = String::with_capacity(len);
    let mut i = 0;
    let mut chunk_start = 0;
    while i + 1 < len {
        if (bytes[i] == b'{' && bytes[i + 1] == b'%') || (bytes[i] == b'%' && bytes[i + 1] == b'}')
        {
            out.push_str(&value[chunk_start..i]);
            i += 2;
            chunk_start = i;
        } else {
            i += 1;
        }
    }
    out.push_str(&value[chunk_start..]);
    Cow::Owned(out)
}

/// Ruby `String#strip` ASCII whitespace trimmer.
#[inline]
fn ruby_ascii_strip(s: &str) -> &str {
    s.trim_matches(|c: char| matches!(c, '\0' | '\t' | '\n' | '\x0B' | '\x0C' | '\r' | ' '))
}

/// Matches `RenderedMarkdownScrubber#cell_text_align(node)`:
/// extracts the first valid `text-align` keyword (`left`, `center`, `right`) from a
/// `style` attribute on `<td>` or `<th>`.
fn extract_cell_text_align(style: &str) -> Option<&'static str> {
    if style.bytes().all(is_html_space) {
        return None;
    }
    for declaration in style.split(';') {
        let Some((property, value)) = declaration.split_once(':') else {
            continue;
        };
        if !ruby_ascii_strip(property).eq_ignore_ascii_case("text-align") {
            continue;
        }
        let keyword = ruby_ascii_strip(value);
        if keyword.eq_ignore_ascii_case("left") {
            return Some("left");
        }
        if keyword.eq_ignore_ascii_case("center") {
            return Some("center");
        }
        if keyword.eq_ignore_ascii_case("right") {
            return Some("right");
        }
    }
    None
}

/// Checks whether `html[pos..]` begins immediately with a `<pre` start tag
/// (matching `node.children.first&.name == "pre"` in `RenderedMarkdownScrubber#valid_codeblock_div?`).
#[inline]
fn starts_with_pre_tag(bytes: &[u8], pos: usize) -> bool {
    if pos + 4 >= bytes.len() {
        return false;
    }
    bytes[pos] == b'<'
        && bytes[pos + 1].eq_ignore_ascii_case(&b'p')
        && bytes[pos + 2].eq_ignore_ascii_case(&b'r')
        && bytes[pos + 3].eq_ignore_ascii_case(&b'e')
        && (bytes[pos + 4] == b'>' || bytes[pos + 4] == b'/' || is_html_space(bytes[pos + 4]))
}

#[derive(Clone, Copy)]
enum SanitizerMode<'a> {
    RenderedMarkdown {
        embed_friendly: bool,
    },
    Allowlist {
        allowed_tags: &'a [&'a str],
        allowed_attrs: &'a [&'a str],
        sorted: bool,
    },
    AgentAdHtml,
}

/// Sorted tag allowlist from `AgentPages::SlimHtmlRenderer::ALLOWED_AD_TAGS`.
const ALLOWED_AGENT_AD_TAGS: [&str; 37] = [
    "a",
    "b",
    "blockquote",
    "br",
    "code",
    "del",
    "div",
    "em",
    "figcaption",
    "figure",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "hr",
    "i",
    "img",
    "li",
    "ol",
    "p",
    "pre",
    "s",
    "small",
    "span",
    "strong",
    "sub",
    "sup",
    "table",
    "tbody",
    "td",
    "th",
    "thead",
    "tr",
    "u",
    "ul",
];

/// Sorted attribute allowlist from `AgentPages::SlimHtmlRenderer::ALLOWED_AD_ATTRIBUTES`.
const ALLOWED_AGENT_AD_ATTRS: [&str; 8] = [
    "alt", "height", "href", "rel", "src", "target", "title", "width",
];

/// Strict RFC 2396 ASCII URI check for `AgentPages::SlimHtmlRenderer#safe_ad_url?`.
/// Returns `Some(true)` if the URI is guaranteed accepted by both `URI.parse` and the
/// attribute's scheme allowlist, `Some(false)` if guaranteed rejected, or `None` to
/// defer edge cases to Ruby's `URI.parse`.
fn check_agent_ad_url(attr_name: &str, decoded: &str) -> Option<bool> {
    if decoded.is_empty() || decoded.starts_with("//") {
        return Some(false);
    }

    let bytes = decoded.as_bytes();

    // Defer non-ASCII, characters outside RFC 2396 URI syntax, or multiple `#` fragments
    // (`URI.parse` raises `URI::InvalidURIError` on a second `#`) to Ruby's `URI.parse`.
    let mut i = 0;
    let mut seen_hash = false;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'%' {
            if i + 2 >= bytes.len()
                || !bytes[i + 1].is_ascii_hexdigit()
                || !bytes[i + 2].is_ascii_hexdigit()
            {
                return None;
            }
            i += 3;
            continue;
        }
        if b == b'#' {
            if seen_hash {
                return None;
            }
            seen_hash = true;
            i += 1;
            continue;
        }
        let valid = b.is_ascii_alphanumeric()
            || matches!(
                b,
                b'-' | b'_'
                    | b'.'
                    | b'!'
                    | b'~'
                    | b'*'
                    | b'\''
                    | b'('
                    | b')'
                    | b';'
                    | b'/'
                    | b'?'
                    | b':'
                    | b'@'
                    | b'&'
                    | b'='
                    | b'+'
                    | b'$'
                    | b','
            );
        if !valid {
            return None;
        }
        i += 1;
    }

    // Check whether the URI has an explicit scheme (first `:` before any `/`, `?`, `#`).
    if let Some(delim_pos) = bytes
        .iter()
        .position(|&b| matches!(b, b':' | b'/' | b'?' | b'#'))
    {
        if bytes[delim_pos] == b':' {
            let scheme = &bytes[..delim_pos];
            if scheme.eq_ignore_ascii_case(b"https") || scheme.eq_ignore_ascii_case(b"http") {
                let after_colon = &bytes[delim_pos + 1..];
                if !after_colon.starts_with(b"//") {
                    // Opaque `http:foo` / `https:foo`: defer to Ruby's `URI.parse`.
                    return None;
                }
                let rest = &after_colon[2..];
                let auth_end = rest
                    .iter()
                    .position(|&b| matches!(b, b'/' | b'?' | b'#'))
                    .unwrap_or(rest.len());
                let auth = &rest[..auth_end];
                if auth.is_empty() || auth.contains(&b'@') {
                    return None;
                }
                let (host, port) = match auth.iter().position(|&b| b == b':') {
                    Some(colon) => (&auth[..colon], Some(&auth[colon + 1..])),
                    None => (auth, None),
                };
                if host.is_empty()
                    || host.starts_with(b".")
                    || host.starts_with(b"-")
                    || host.ends_with(b"-")
                    || !host
                        .iter()
                        .all(|&b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
                {
                    return None;
                }
                if let Some(p) = port {
                    if !p.iter().all(|&b| b.is_ascii_digit()) {
                        return None;
                    }
                }
                return Some(true);
            }

            if scheme.eq_ignore_ascii_case(b"mailto") {
                // `src` never permits `mailto:` (and malformed `mailto:` fails `URI.parse` too).
                // For `href`, defer to Ruby's `URI::MailTo` parser for exact structural validation.
                return if attr_name == "src" {
                    Some(false)
                } else {
                    None
                };
            }

            // Any other valid RFC 2396 scheme (e.g. `ftp:`, `tel:`, `ssh:`, `irc:`, `git:`,
            // `sms:`, `magnet:`) is outside `ALLOWED_HREF_SCHEMES` / `ALLOWED_SRC_SCHEMES`.
            if !scheme.is_empty()
                && scheme[0].is_ascii_alphabetic()
                && scheme[1..]
                    .iter()
                    .all(|&b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
            {
                return Some(false);
            }

            // Non-scheme prefix before `:` (e.g. `:foo`, `123:bar`): defer to Ruby's `URI.parse`.
            return None;
        }
    }

    Some(true)
}

impl<'a> SanitizerMode<'a> {
    #[inline]
    fn allows_tag(&self, lower_name: &str) -> bool {
        match *self {
            SanitizerMode::RenderedMarkdown { embed_friendly } => {
                is_rendered_markdown_tag(lower_name, embed_friendly)
            }
            SanitizerMode::Allowlist {
                allowed_tags,
                sorted,
                ..
            } => {
                if sorted {
                    allowed_tags.binary_search(&lower_name).is_ok()
                } else {
                    allowed_tags.contains(&lower_name)
                }
            }
            SanitizerMode::AgentAdHtml => ALLOWED_AGENT_AD_TAGS.binary_search(&lower_name).is_ok(),
        }
    }

    #[inline]
    fn allows_attr(&self, lower_name: &str) -> bool {
        match *self {
            SanitizerMode::RenderedMarkdown { embed_friendly } => {
                is_rendered_markdown_attr(lower_name, embed_friendly)
            }
            SanitizerMode::Allowlist {
                allowed_attrs,
                sorted,
                ..
            } => {
                if sorted {
                    allowed_attrs.binary_search(&lower_name).is_ok()
                } else {
                    allowed_attrs.contains(&lower_name)
                }
            }
            SanitizerMode::AgentAdHtml => ALLOWED_AGENT_AD_ATTRS.binary_search(&lower_name).is_ok(),
        }
    }

    #[inline]
    fn is_rendered_markdown(&self) -> bool {
        matches!(self, SanitizerMode::RenderedMarkdown { .. })
    }

    #[inline]
    fn allows_foreign_tag(&self, lower_name: &str) -> bool {
        match *self {
            SanitizerMode::RenderedMarkdown { .. } => lower_name == "svg",
            SanitizerMode::Allowlist { .. } => self.allows_tag(lower_name),
            SanitizerMode::AgentAdHtml => false,
        }
    }
}

fn write_rendered_or_allowlist_start_tag(
    tag: &ParsedStartTag<'_>,
    parent_tag: Option<&str>,
    mode: SanitizerMode<'_>,
    out: &mut String,
) -> Option<()> {
    out.push('<');
    out.push_str(&tag.name_lower);

    if tag.attrs.is_empty() {
        out.push('>');
        return Some(());
    }

    let is_rm = mode.is_rendered_markdown();

    // Decode all attribute values once (and strip liquid syntax in RenderedMarkdown mode).
    let mut decoded_attrs: Vec<(&str, String)> = Vec::with_capacity(tag.attrs.len());
    for attr in &tag.attrs {
        let mut decoded = decode_attr_value(attr.raw_value)?;
        if is_rm {
            if let Cow::Owned(stripped) = strip_liquid_tag_syntax(&decoded) {
                decoded = stripped;
            }
        }
        decoded_attrs.push((&attr.name_lower, decoded));
    }

    let inside_codeblock = if is_rm {
        let is_highlight_tag = matches!(tag.name_lower.as_str(), "div" | "pre" | "code");
        (is_highlight_tag
            && decoded_attrs
                .iter()
                .any(|(name, val)| *name == "class" && val.contains("highlight")))
            || (tag.name_lower == "span" && parent_tag == Some("code"))
    } else {
        false
    };

    let cell_alignment =
        if is_rm && !inside_codeblock && matches!(tag.name_lower.as_str(), "td" | "th") {
            decoded_attrs
                .iter()
                .find(|(name, _)| *name == "style")
                .and_then(|(_, val)| extract_cell_text_align(val))
        } else {
            None
        };

    for (attr_name, decoded) in &decoded_attrs {
        let keep = if inside_codeblock {
            *attr_name == "class" || mode.allows_attr(attr_name)
        } else {
            mode.allows_attr(attr_name)
        };
        if !keep {
            continue;
        }

        // Defer `style`, `xmlns`, namespaced attributes (e.g. `xlink:href`, `xml:base`),
        // and SVG local-ref attributes (`fill`, `stroke`, etc.) to Ruby.
        if *attr_name == "style"
            || *attr_name == "xmlns"
            || attr_name.contains(':')
            || is_svg_ref_attr(attr_name)
        {
            return None;
        }

        // `Loofah::LibxmlWorkarounds::BROKEN_ESCAPING_ATTRIBUTES`:
        // `a[name]` and `action` percent-encode space and `"` in libxml2.
        if ((*attr_name == "name" && tag.name_lower == "a") || *attr_name == "action")
            && (decoded.contains(' ') || decoded.contains('"'))
        {
            return None;
        }

        if is_uri_attr(attr_name) {
            match check_fast_path_uri(attr_name, decoded, false)? {
                true => {}
                false => continue,
            }
            if matches!(mode, SanitizerMode::AgentAdHtml)
                && (*attr_name == "href" || *attr_name == "src")
            {
                match check_agent_ad_url(attr_name, decoded)? {
                    true => {}
                    false => continue,
                }
            }
        }

        out.push(' ');
        out.push_str(attr_name);
        out.push_str("=\"");
        for ch in decoded.chars() {
            push_html5_attr_char(out, ch);
        }
        out.push('"');
    }

    // `RenderedMarkdownScrubber` re-applies validated `text-align` on `td`/`th` AFTER `super`
    // strips `style`, placing `style="text-align: ..."` at the end of the attribute list.
    if let Some(alignment) = cell_alignment {
        out.push_str(" style=\"text-align: ");
        out.push_str(alignment);
        out.push('"');
    }

    out.push('>');
    Some(())
}

fn sanitize_with_mode(html: &str, mode: SanitizerMode<'_>) -> Option<String> {
    let bytes = html.as_bytes();
    if bytes.is_empty() {
        return Some(String::new());
    }
    if bytes.contains(&0) || bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return None;
    }

    let mut out = String::with_capacity(bytes.len());
    let mut stack: Vec<OpenFrame> = Vec::with_capacity(16);
    let mut foreign_depth: usize = 0;
    let mut strip_pre_nl = false;
    let mut i = 0;
    let len = bytes.len();

    while i < len {
        let next_lt = bytes[i..].iter().position(|&b| b == b'<').map(|p| i + p);
        let text_end = next_lt.unwrap_or(len);

        if text_end > i {
            let text = &html[i..text_end];
            if foreign_depth == 0 {
                if let Some(top) = stack.last() {
                    if matches!(
                        top.tag.as_str(),
                        "table" | "colgroup" | "thead" | "tbody" | "tfoot" | "tr"
                    ) && !text_is_whitespace_only(text)
                    {
                        return None;
                    }
                }
                write_sanitized_text(text, &mut out, strip_pre_nl)?;
            }
            i = text_end;
            if i >= len {
                break;
            }
        }

        if i + 1 >= len {
            return None;
        }

        let next_b = bytes[i + 1];

        // Comment `<!-- ... -->`
        if next_b == b'!' {
            if mode.allows_tag("comment") {
                return None;
            }
            let after_comment = parse_comment(bytes, i)?;
            strip_pre_nl = false;
            i = after_comment;
            continue;
        }

        // Processing instruction `<?...`
        if next_b == b'?' {
            return None;
        }

        // End tag `</...>`
        if next_b == b'/' {
            let (end_name_raw, after_end) = parse_end_tag(html, i)?;
            let end_name = end_name_raw.to_ascii_lowercase();
            strip_pre_nl = false;

            if foreign_depth == 0 && is_void_html_tag(&end_name) {
                return None;
            }

            let top = stack.pop()?;
            if top.tag != end_name {
                return None;
            }
            if top.pruned_foreign {
                foreign_depth -= 1;
            }
            if top.emitted {
                out.push_str("</");
                out.push_str(&top.tag);
                out.push('>');
            }
            i = after_end;
            continue;
        }

        if !is_tag_name_start(next_b) {
            return None;
        }

        let tag = parse_start_tag(html, i)?;
        strip_pre_nl = false;

        // Inside pruned foreign content (`<svg>` or `<math>` when not allowed):
        if foreign_depth > 0 {
            if is_foreign_breakout_tag(&tag.name_lower) {
                return None;
            }
            if !tag.self_closing {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                stack.push(OpenFrame::new(tag.name_lower, false, false, false));
            }
            i = tag.end_pos;
            continue;
        }

        // Opening `<svg>` or `<math>`:
        if tag.name_lower == "svg" || tag.name_lower == "math" {
            // If the sanitizer allows `<svg>`/`<math>`, defer to Ruby for full foreign-content
            // case-adjustment and SVG attribute scrubbing. Otherwise prune the subtree.
            if mode.allows_foreign_tag(&tag.name_lower) {
                return None;
            }
            if !validate_table_open(&stack, &tag.name_lower) {
                return None;
            }
            if !tag.self_closing {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                foreign_depth += 1;
                stack.push(OpenFrame::new(tag.name_lower, false, false, true));
            }
            i = tag.end_pos;
            continue;
        }

        if is_deferred_special_tag(&tag.name_lower) {
            return None;
        }
        if matches!(mode, SanitizerMode::AgentAdHtml) && tag.name_lower == "pre" {
            return None;
        }

        let is_void = is_void_html_tag(&tag.name_lower);
        if tag.self_closing && !is_void {
            return None;
        }

        if !validate_table_open(&stack, &tag.name_lower) {
            return None;
        }

        if closes_open_paragraph(&tag.name_lower) && has_open_p_in_scope(&stack) {
            return None;
        }
        if tag.name_lower == "li" && has_open_in_list_scope(&stack, "li") {
            return None;
        }
        if matches!(tag.name_lower.as_str(), "dt" | "dd") && has_open_in_dl_scope(&stack) {
            return None;
        }
        if is_heading_tag(&tag.name_lower) && stack.iter().any(|f| is_heading_tag(&f.tag)) {
            return None;
        }
        if tag.name_lower == "a" && stack.iter().any(|f| f.tag == "a") {
            return None;
        }

        // Duplicate attribute check (first wins in HTML5; defer to Ruby).
        if has_duplicate_attrs(&tag.attrs) {
            return None;
        }

        // `<iframe>` is rawtext in HTML5: if allowed, accept empty `<iframe></iframe>` directly
        // and defer non-empty `<iframe>` body (or disallowed `<iframe>`) to Ruby.
        if tag.name_lower == "iframe" {
            if !mode.allows_tag("iframe") {
                return None;
            }
            let (end_name_raw, after_end) = if tag.end_pos + 2 < len
                && bytes[tag.end_pos] == b'<'
                && bytes[tag.end_pos + 1] == b'/'
            {
                parse_end_tag(html, tag.end_pos)?
            } else {
                return None;
            };
            if !end_name_raw.eq_ignore_ascii_case("iframe") {
                return None;
            }
            let parent_tag = stack.last().map(|f| f.tag.as_str());
            write_rendered_or_allowlist_start_tag(&tag, parent_tag, mode, &mut out)?;
            out.push_str("</iframe>");
            i = after_end;
            continue;
        }

        let allowed = if mode.allows_tag(&tag.name_lower) {
            true
        } else if matches!(
            mode,
            SanitizerMode::RenderedMarkdown {
                embed_friendly: false
            }
        ) && tag.name_lower == "div"
            && stack.is_empty()
            && tag.attrs.len() == 1
            && tag.attrs[0].name_lower == "class"
            && decode_attr_value(tag.attrs[0].raw_value)? == "highlight"
        {
            // `RenderedMarkdownScrubber#valid_codeblock_div?` checks `node["class"] == "highlight"`
            // before `scrub_valid_attributes` runs, and `PermitScrubber` traverses `:bottom_up`.
            // If the div opens directly with `<pre`, it is guaranteed valid; if it opens with a
            // comment or another element (not `</div>` and not a text node), bottom-up scrubbing
            // may remove/unwrap that child and promote a following `<pre>` to `children.first`,
            // so defer to Ruby.
            if starts_with_pre_tag(bytes, tag.end_pos) {
                true
            } else if tag.end_pos < len
                && bytes[tag.end_pos] == b'<'
                && bytes.get(tag.end_pos + 1) != Some(&b'/')
            {
                return None;
            } else {
                false
            }
        } else {
            false
        };

        if allowed {
            let parent_tag = stack.last().map(|f| f.tag.as_str());
            write_rendered_or_allowlist_start_tag(&tag, parent_tag, mode, &mut out)?;
        }

        if !is_void {
            if stack.len() >= MAX_NESTING_DEPTH {
                return None;
            }
            if tag.name_lower == "pre" {
                strip_pre_nl = true;
            }
            stack.push(OpenFrame::new(tag.name_lower, allowed, false, false));
        }

        i = tag.end_pos;
    }

    if !stack.is_empty() {
        return None;
    }

    Some(out)
}

/// Tier 1 composable primitive: single-pass HTML5 allowlist sanitizer matching
/// `Rails::HTML5::SafeListSanitizer.new.sanitize(html, tags: allowed_tags, attributes: allowed_attrs)`.
pub fn sanitize_html_allowlist(
    html: &str,
    allowed_tags: &[&str],
    allowed_attrs: &[&str],
) -> Option<String> {
    sanitize_with_mode(
        html,
        SanitizerMode::Allowlist {
            allowed_tags,
            allowed_attrs,
            sorted: false,
        },
    )
}

/// Tier 2 single-pass kernel matching `ActionController::Base.helpers.sanitize(html, scrubber: RenderedMarkdownScrubber.new)`.
pub fn sanitize_rendered_markdown(html: &str) -> Option<String> {
    sanitize_with_mode(
        html,
        SanitizerMode::RenderedMarkdown {
            embed_friendly: false,
        },
    )
}

/// Tier 2 single-pass kernel matching `ActionController::Base.helpers.sanitize(html, scrubber: DetailsTag::EmbedFriendlyScrubber.new)`.
pub fn sanitize_embed_friendly_markdown(html: &str) -> Option<String> {
    sanitize_with_mode(
        html,
        SanitizerMode::RenderedMarkdown {
            embed_friendly: true,
        },
    )
}

/// Tier 2 single-pass kernel matching `Rails::HTML5::SafeListSanitizer.new.sanitize(html, tags: ALLOWED_TAGS, attributes: ALLOWED_ATTRS)`
/// in `AgentSessionRenderers::MarkdownRenderer`.
pub fn sanitize_transcript_html(html: &str) -> Option<String> {
    sanitize_with_mode(
        html,
        SanitizerMode::Allowlist {
            allowed_tags: &ALLOWED_TRANSCRIPT_TAGS,
            allowed_attrs: &ALLOWED_TRANSCRIPT_ATTRS,
            sorted: true,
        },
    )
}

/// Tier 2 single-pass kernel matching `AgentPages::SlimHtmlRenderer#sanitize_slim_html(html)`.
///
/// Fuses `Rails::HTML5::SafeListSanitizer` (`ALLOWED_AD_TAGS` / `ALLOWED_AD_ATTRIBUTES`)
/// and the second-pass `Nokogiri::HTML5.fragment` `href`/`src` URL scheme scrub
/// (`http`/`https`/`mailto` for `href`, `http`/`https` for `src`, no protocol-relative `//`)
/// into a single zero-DOM Rust pass, then trims leading/trailing Ruby ASCII whitespace.
/// Defers `<pre>` tags (double-parse leading newline normalization) and out-of-domain
/// HTML5/URI constructs to Ruby (`None`).
pub fn sanitize_agent_ad_html(html: &str) -> Option<String> {
    let cleaned = sanitize_with_mode(html, SanitizerMode::AgentAdHtml)?;
    let trimmed = ruby_ascii_strip(&cleaned);
    if trimmed.len() == cleaned.len() {
        Some(cleaned)
    } else {
        Some(trimmed.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allowed_arrays_are_strictly_sorted() {
        for w in ALLOWED_RENDERED_MARKDOWN_TAGS.windows(2) {
            assert!(w[0] < w[1], "unsorted tag: {} >= {}", w[0], w[1]);
        }
        for w in ALLOWED_RENDERED_MARKDOWN_ATTRS.windows(2) {
            assert!(w[0] < w[1], "unsorted attr: {} >= {}", w[0], w[1]);
        }
        for w in ALLOWED_TRANSCRIPT_TAGS.windows(2) {
            assert!(w[0] < w[1], "unsorted transcript tag: {} >= {}", w[0], w[1]);
        }
        for w in ALLOWED_TRANSCRIPT_ATTRS.windows(2) {
            assert!(
                w[0] < w[1],
                "unsorted transcript attr: {} >= {}",
                w[0],
                w[1]
            );
        }
    }

    #[test]
    fn keeps_valid_codeblock_div_and_highlight_classes() {
        let html = r#"<div class="highlight"><pre class="highlight ruby" onclick="alert(1)"><code class="highlight" onmouseover="alert(2)"><span class="k" onclick="alert(3)">def</span></code></pre></div>"#;
        let expected = r#"<div class="highlight"><pre class="highlight ruby"><code class="highlight"><span class="k">def</span></code></pre></div>"#;
        assert_eq!(sanitize_rendered_markdown(html).as_deref(), Some(expected));
    }

    #[test]
    fn strips_non_codeblock_div_and_preserves_children() {
        let html = r#"<div class="highlight"> <pre class="highlight"><code>x</code></pre></div>"#;
        assert_eq!(
            sanitize_rendered_markdown(html).as_deref(),
            Some(r#" <pre class="highlight"><code>x</code></pre>"#)
        );

        let nested = r#"<div><div class="highlight"><pre class="highlight"><code>x</code></pre></div></div>"#;
        assert_eq!(
            sanitize_rendered_markdown(nested).as_deref(),
            Some(r#"<pre class="highlight"><code>x</code></pre>"#)
        );
    }

    #[test]
    fn table_cell_text_align_reapplied_at_end() {
        let html = r#"<table><tbody><tr><td style="background: red; text-align: center" colspan="2">x</td></tr></tbody></table>"#;
        let expected = r#"<table><tbody><tr><td colspan="2" style="text-align: center">x</td></tr></tbody></table>"#;
        assert_eq!(sanitize_rendered_markdown(html).as_deref(), Some(expected));

        let unsafe_style = r#"<table><tbody><tr><td style="text-align: expression(alert(1))">x</td></tr></tbody></table>"#;
        assert_eq!(
            sanitize_rendered_markdown(unsafe_style).as_deref(),
            Some("<table><tbody><tr><td>x</td></tr></tbody></table>")
        );
    }

    #[test]
    fn strips_liquid_syntax_from_attributes() {
        let html = r#"<pre class="highlight {% cta %}"><code class="highlight"><span class="k {% raw %}">x</span></code></pre>"#;
        let expected = r#"<pre class="highlight  cta "><code class="highlight"><span class="k  raw ">x</span></code></pre>"#;
        assert_eq!(sanitize_rendered_markdown(html).as_deref(), Some(expected));
    }

    #[test]
    fn embed_friendly_keeps_div_iframe_class_loading() {
        let html = r#"<div class="ltag_embed"><iframe src="https://example.com/e" loading="lazy" allowfullscreen></iframe></div>"#;
        let expected = r#"<div class="ltag_embed"><iframe src="https://example.com/e" loading="lazy" allowfullscreen=""></iframe></div>"#;
        assert_eq!(
            sanitize_embed_friendly_markdown(html).as_deref(),
            Some(expected)
        );
    }

    #[test]
    fn transcript_sanitizer_allows_expected_tags_and_prunes_svg() {
        let html = r#"<h2 id="s-1">Heading</h2><p>Hello <a href="https://example.com" target="_blank" rel="noopener">link</a><svg><path d="M0 0"/></svg></p><pre class="highlight ruby"><code><span class="k">def</span></code></pre>"#;
        let expected = r#"<h2 id="s-1">Heading</h2><p>Hello <a href="https://example.com" target="_blank" rel="noopener">link</a></p><pre class="highlight ruby"><code><span class="k">def</span></code></pre>"#;
        assert_eq!(sanitize_transcript_html(html).as_deref(), Some(expected));
    }

    #[test]
    fn defers_svg_in_rendered_markdown_and_unsafe_uris() {
        assert_eq!(
            sanitize_rendered_markdown("<svg><circle r=\"5\"/></svg>"),
            None
        );
        assert_eq!(
            sanitize_rendered_markdown(r#"<a href="javascript:alert(1)">x</a>"#),
            None
        );
        assert_eq!(
            sanitize_rendered_markdown(r#"<a name="foo bar">x</a>"#),
            None
        );
    }

    #[test]
    fn allowlist_primitive_works_with_custom_lists() {
        let html = r#"<p class="x"><strong>Hi</strong> <a href="https://dev.to" title="t">DEV</a> <script>alert(1)</script></p>"#;
        // `<script>` defers to Ruby
        assert_eq!(
            sanitize_html_allowlist(html, &["p", "strong", "a"], &["href"]),
            None
        );
        let clean = r#"<p class="x"><strong>Hi</strong> <a href="https://dev.to" title="t">DEV</a> <span>ok</span></p>"#;
        assert_eq!(
            sanitize_html_allowlist(clean, &["p", "strong", "a"], &["href"]).as_deref(),
            Some(r#"<p><strong>Hi</strong> <a href="https://dev.to">DEV</a> ok</p>"#)
        );
    }

    #[test]
    fn defers_html5_aliases_bottom_up_codeblock_divs_wide_tags_and_special_allowlists() {
        // HTML5 `<image>` alias normalizes to `<img>`
        assert_eq!(
            sanitize_rendered_markdown(r#"<image src="https://example.com/a.png"></image>"#),
            None
        );
        // HTML5 `<nobr>` implicitly closes open `<nobr>`
        assert_eq!(
            sanitize_html_allowlist("<nobr>a<nobr>b</nobr></nobr>", &["nobr"], &[]),
            None
        );
        // `PermitScrubber#validate!` strips `mglyph` / `malignmark`
        assert_eq!(
            sanitize_html_allowlist("<mglyph>x</mglyph>", &["mglyph"], &[]),
            None
        );
        assert_eq!(
            sanitize_html_allowlist("<malignmark>y</malignmark>", &["malignmark"], &[]),
            None
        );
        // Namespaced attributes like `xlink:href` defer for `SVG_ALLOW_LOCAL_HREF` parity
        assert_eq!(
            sanitize_html_allowlist(
                r#"<use xlink:href="https://example.com"></use>"#,
                &["use"],
                &["xlink:href"]
            ),
            None
        );
        // `PermitScrubber` keeps comments when `"comment"` is in `allowed_tags`
        assert_eq!(
            sanitize_html_allowlist("<p>a<!-- keep -->b</p>", &["p", "comment"], &[]),
            None
        );
        // Bottom-up scrubbing can remove comments or unwrap disallowed tags before `<pre>`
        assert_eq!(
            sanitize_rendered_markdown(r#"<div class="highlight"><!-- c --><pre>x</pre></div>"#),
            None
        );
        assert_eq!(
            sanitize_rendered_markdown(
                r#"<div class="highlight"><bogus></bogus><pre>x</pre></div>"#
            ),
            None
        );
        assert_eq!(
            sanitize_rendered_markdown(
                r#"<div class="highlight"><div class="x"><pre>a</pre></div></div>"#
            ),
            None
        );
        // Empty `<div class="highlight"></div>` still strips directly on the fast path
        assert_eq!(
            sanitize_rendered_markdown(r#"<div class="highlight"></div>"#).as_deref(),
            Some("")
        );
        // Wide tags exceeding `Nokogiri::Gumbo::DEFAULT_MAX_ATTRIBUTES` (400) defer to Ruby
        let mut wide = String::from("<p");
        for idx in 0..401 {
            wide.push_str(&format!(" a{idx}=\"1\""));
        }
        wide.push_str(">hi</p>");
        assert_eq!(sanitize_rendered_markdown(&wide), None);
        // Duplicate attribute past the 16-attr HashSet threshold still defers cleanly
        let mut dup_wide = String::from("<p");
        for idx in 0..25 {
            dup_wide.push_str(&format!(" a{idx}=\"1\""));
        }
        dup_wide.push_str(" a5=\"2\">hi</p>");
        assert_eq!(sanitize_rendered_markdown(&dup_wide), None);
    }

    #[test]
    fn test_sanitize_agent_ad_html() {
        assert_eq!(
            sanitize_agent_ad_html("  <p><a href=\"https://partner.example.com/offer?bb=7\" onclick=\"evil()\">Safe</a></p>  ").as_deref(),
            Some("<p><a href=\"https://partner.example.com/offer?bb=7\">Safe</a></p>")
        );
        assert_eq!(
            sanitize_agent_ad_html("<p><a href=\"/offers/1#top\">Rel</a> <a href=\"//evil.example.com/x\">ProtoRel</a></p>").as_deref(),
            Some("<p><a href=\"/offers/1#top\">Rel</a> <a>ProtoRel</a></p>")
        );
        // `mailto:` is stripped on `src`, and deferred on `href` so Ruby's `URI::MailTo` validates it
        assert_eq!(
            sanitize_agent_ad_html("<img src=\"mailto:hi@example.com\" alt=\"bad\"><img src=\"https://cdn.example.com/a.png\" alt=\"ok\">").as_deref(),
            Some("<img alt=\"bad\"><img src=\"https://cdn.example.com/a.png\" alt=\"ok\">")
        );
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"mailto:hi@example.com\">Mail</a>"),
            None
        );
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"mailto:foo/bar\">BadMail</a>"),
            None
        );
        // Non-allowlisted schemes (`ftp:`, `tel:`), multi-`#` fragments, and opaque `http:`
        // defer cleanly to Ruby's `URI.parse`
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"ftp://evil.example/f\">FTP</a>"),
            None
        );
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"tel:+15551234567\">Tel</a>"),
            None
        );
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"http://example.com/a#b#c\">x</a>"),
            None
        );
        assert_eq!(sanitize_agent_ad_html("<a href=\"/a#b#c\">x</a>"), None);
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"http:relative\">x</a>"),
            None
        );
        // `<pre>` defers to Ruby for double-parse newline normalization
        assert_eq!(sanitize_agent_ad_html("<pre>\n\nX</pre>"), None);
        // `javascript:` / `data:` / `<script>` defer cleanly to Ruby
        assert_eq!(
            sanitize_agent_ad_html("<a href=\"javascript:alert(1)\">x</a>"),
            None
        );
        assert_eq!(
            sanitize_agent_ad_html("<script>alert(1)</script><p>ok</p>"),
            None
        );
    }
}
