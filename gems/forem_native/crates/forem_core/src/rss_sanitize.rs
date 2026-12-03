//! Single-pass RSS feed HTML sanitizer and `.highlight__panel` stripper.
//!
//! Provides two composable kernels for Forem's RSS feed pipeline:
//! - Tier 1 [`strip_highlight_panels`]: removes elements matching `.highlight__panel`
//!   (matching `Article#plain_html`'s `Nokogiri::HTML.fragment` removal) with zero
//!   allocation when `"highlight__panel"` is absent.
//! - Tier 2 [`sanitize_feed_html`]: fuses `.highlight__panel` subtree removal with
//!   `Rails::HTML5::SafeListSanitizer` + `FeedMarkdownScrubber` allowlist sanitization
//!   in a single pass over the input bytes, eliminating both `Nokogiri::HTML.fragment`
//!   and `Loofah::HTML5::DocumentFragment` C-heap DOM parses and the intermediate
//!   `plain_html` string allocation.
//!
//! Both functions enforce a strict HTML5 fast-path domain and return `None` whenever an
//! input requires full HTML5/HTML4 tree construction, foreign-content breakout handling,
//! uncommon named entities, or exotic URI scrubbing, so callers transparently fall back
//! to Ruby.

use std::borrow::Cow;

/// Windows-1252 replacements for numeric character references in `0x80..=0x9F`
/// (WHATWG HTML5 numeric character reference end state).
const C1_REPLACEMENTS: [char; 32] = [
    '\u{20AC}', '\u{0081}', '\u{201A}', '\u{0192}', '\u{201E}', '\u{2026}', '\u{2020}', '\u{2021}',
    '\u{02C6}', '\u{2030}', '\u{0160}', '\u{2039}', '\u{0152}', '\u{008D}', '\u{017D}', '\u{008F}',
    '\u{0090}', '\u{2018}', '\u{2019}', '\u{201C}', '\u{201D}', '\u{2022}', '\u{2013}', '\u{2014}',
    '\u{02DC}', '\u{2122}', '\u{0161}', '\u{203A}', '\u{0153}', '\u{009D}', '\u{017E}', '\u{0178}',
];

/// The 106 WHATWG HTML5 legacy character reference names that may match without `;`.
const LEGACY_ENTITY_NAMES: [&str; 106] = [
    "AElig", "AMP", "Aacute", "Acirc", "Agrave", "Aring", "Atilde", "Auml", "COPY", "Ccedil",
    "ETH", "Eacute", "Ecirc", "Egrave", "Euml", "GT", "Iacute", "Icirc", "Igrave", "Iuml", "LT",
    "Ntilde", "Oacute", "Ocirc", "Ograve", "Oslash", "Otilde", "Ouml", "QUOT", "REG", "THORN",
    "Uacute", "Ucirc", "Ugrave", "Uuml", "Yacute", "aacute", "acirc", "acute", "aelig", "agrave",
    "amp", "aring", "atilde", "auml", "brvbar", "ccedil", "cedil", "cent", "copy", "curren", "deg",
    "divide", "eacute", "ecirc", "egrave", "eth", "euml", "frac12", "frac14", "frac34", "gt",
    "iacute", "icirc", "iexcl", "igrave", "iquest", "iuml", "laquo", "lt", "macr", "micro",
    "middot", "nbsp", "not", "ntilde", "oacute", "ocirc", "ograve", "ordf", "ordm", "oslash",
    "otilde", "ouml", "para", "plusmn", "pound", "quot", "raquo", "reg", "sect", "shy", "sup1",
    "sup2", "sup3", "szlig", "thorn", "times", "uacute", "ucirc", "ugrave", "uml", "uuml",
    "yacute", "yen", "yuml",
];

/// Exact tag allowlist from `MarkdownProcessor::AllowedTags::FEED` (sorted).
const ALLOWED_FEED_TAGS: [&str; 43] = [
    "a",
    "b",
    "blockquote",
    "br",
    "center",
    "cite",
    "code",
    "col",
    "colgroup",
    "dd",
    "del",
    "div",
    "dl",
    "dt",
    "em",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "i",
    "iframe",
    "img",
    "li",
    "ol",
    "p",
    "pre",
    "q",
    "small",
    "span",
    "strong",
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
];

/// Exact attribute allowlist from `MarkdownProcessor::AllowedAttributes::FEED` (sorted).
const ALLOWED_FEED_ATTRS: [&str; 24] = [
    "allow",
    "alt",
    "class",
    "colspan",
    "credentialless",
    "data-conversation",
    "data-lang",
    "em",
    "height",
    "href",
    "id",
    "ref",
    "referrerpolicy",
    "rel",
    "rowspan",
    "sandbox",
    "size",
    "span",
    "src",
    "start",
    "strong",
    "title",
    "value",
    "width",
];

pub(crate) const MAX_NESTING_DEPTH: usize = 256;
/// Matches `Nokogiri::Gumbo::DEFAULT_MAX_ATTRIBUTES` (400) so tags exceeding Gumbo's
/// per-element attribute ceiling defer to Ruby instead of silently succeeding or doing
/// excessive per-tag work on untrusted user HTML.
pub(crate) const MAX_ATTRS_PER_TAG: usize = 400;

#[inline]
fn is_allowed_feed_tag(lower_name: &str) -> bool {
    ALLOWED_FEED_TAGS.binary_search(&lower_name).is_ok()
}

#[inline]
fn is_allowed_feed_attr(lower_name: &str) -> bool {
    ALLOWED_FEED_ATTRS.binary_search(&lower_name).is_ok()
}

#[inline]
pub(crate) fn is_void_html_tag(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "area"
            | "base"
            | "br"
            | "col"
            | "embed"
            | "hr"
            | "img"
            | "input"
            | "link"
            | "meta"
            | "param"
            | "source"
            | "track"
            | "wbr"
    )
}

#[inline]
pub(crate) fn is_deferred_special_tag(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "script"
            | "style"
            | "textarea"
            | "title"
            | "xmp"
            | "noembed"
            | "noframes"
            | "plaintext"
            | "noscript"
            | "html"
            | "head"
            | "body"
            | "frameset"
            | "frame"
            | "template"
            | "applet"
            | "object"
            | "marquee"
            | "listing"
            | "isindex"
            | "keygen"
            | "basefont"
            | "bgsound"
            | "menuitem"
            | "select"
            | "option"
            | "optgroup"
            | "button"
            | "form"
            | "ruby"
            | "rt"
            | "rp"
            | "rb"
            | "rtc"
            | "image"
            | "mglyph"
            | "malignmark"
            | "nobr"
    )
}

#[inline]
pub(crate) fn is_foreign_breakout_tag(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "b" | "big"
            | "blockquote"
            | "body"
            | "br"
            | "center"
            | "code"
            | "dd"
            | "div"
            | "dl"
            | "dt"
            | "em"
            | "embed"
            | "font"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "head"
            | "hr"
            | "i"
            | "img"
            | "li"
            | "listing"
            | "menu"
            | "meta"
            | "nobr"
            | "ol"
            | "p"
            | "pre"
            | "ruby"
            | "s"
            | "small"
            | "span"
            | "strike"
            | "strong"
            | "sub"
            | "sup"
            | "table"
            | "tt"
            | "u"
            | "ul"
            | "var"
    )
}

#[inline]
pub(crate) fn closes_open_paragraph(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "address"
            | "article"
            | "aside"
            | "blockquote"
            | "center"
            | "dd"
            | "details"
            | "dialog"
            | "dir"
            | "div"
            | "dl"
            | "dt"
            | "fieldset"
            | "figcaption"
            | "figure"
            | "footer"
            | "form"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "header"
            | "hgroup"
            | "hr"
            | "li"
            | "main"
            | "menu"
            | "nav"
            | "ol"
            | "p"
            | "pre"
            | "search"
            | "section"
            | "summary"
            | "table"
            | "ul"
    )
}

#[inline]
pub(crate) fn is_heading_tag(lower_name: &str) -> bool {
    matches!(lower_name, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
}

#[inline]
fn is_table_structure_tag(lower_name: &str) -> bool {
    matches!(
        lower_name,
        "table" | "caption" | "colgroup" | "col" | "thead" | "tbody" | "tfoot" | "tr" | "td" | "th"
    )
}

#[inline]
pub(crate) fn is_html_space(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0C)
}

#[inline]
pub(crate) fn is_tag_name_start(b: u8) -> bool {
    b.is_ascii_alphabetic()
}

#[inline]
fn is_tag_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'-' || b == b':' || b == b'_'
}

#[inline]
fn is_attr_name_byte(b: u8) -> bool {
    !is_html_space(b) && !matches!(b, b'/' | b'>' | b'=' | b'"' | b'\'' | b'<' | 0)
}

#[inline]
fn class_contains_token(class_val: &str, token: &str) -> bool {
    // Match libxml2 XPath `normalize-space(@class)` delimiters (XML whitespace only; not `\x0C`).
    class_val.split([' ', '\t', '\n', '\r']).any(|t| t == token)
}

fn starts_with_legacy_entity(name: &str) -> bool {
    LEGACY_ENTITY_NAMES.iter().any(|leg| name.starts_with(leg))
}

fn decode_numeric_entity(body: &str) -> Option<char> {
    if body.is_empty() {
        return None;
    }
    let code = if let Some(hex) = body.strip_prefix('x').or_else(|| body.strip_prefix('X')) {
        if hex.is_empty() || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let mut val: u32 = 0;
        for b in hex.bytes() {
            let d = match b {
                b'0'..=b'9' => (b - b'0') as u32,
                b'a'..=b'f' => (b - b'a' + 10) as u32,
                b'A'..=b'F' => (b - b'A' + 10) as u32,
                _ => return None,
            };
            val = val.saturating_mul(16).saturating_add(d);
            if val > 0x10_FFFF {
                val = 0x11_0000;
            }
        }
        val
    } else {
        if !body.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        let mut val: u32 = 0;
        for b in body.bytes() {
            val = val.saturating_mul(10).saturating_add((b - b'0') as u32);
            if val > 0x10_FFFF {
                val = 0x11_0000;
            }
        }
        val
    };

    let ch = match code {
        0x00 | 0xD800..=0xDFFF | 0x11_0000.. => '\u{FFFD}',
        0x80..=0x9F => C1_REPLACEMENTS[(code - 0x80) as usize],
        _ => char::from_u32(code).unwrap_or('\u{FFFD}'),
    };
    Some(ch)
}

/// Decodes a character reference starting at `bytes[amp_pos] == b'&'`.
/// Returns `Some((decoded_char, next_pos))` on success, `Some(('&', amp_pos + 1))` for a literal
/// ampersand, or `None` when the reference must be deferred to Ruby's full HTML5 entity table.
fn decode_entity(bytes: &[u8], amp_pos: usize, in_attr: bool) -> Option<(char, usize)> {
    let len = bytes.len();
    let start = amp_pos + 1;
    if start >= len {
        return Some(('&', start));
    }

    if bytes[start] == b'#' {
        let mut i = start + 1;
        if i < len && (bytes[i] == b'x' || bytes[i] == b'X') {
            i += 1;
            let hex_start = i;
            while i < len && bytes[i].is_ascii_hexdigit() {
                i += 1;
            }
            if i == hex_start {
                return Some(('&', start));
            }
            if i >= len || bytes[i] != b';' {
                return None;
            }
            let body = std::str::from_utf8(&bytes[start + 1..i]).ok()?;
            let ch = decode_numeric_entity(body)?;
            return Some((ch, i + 1));
        } else {
            let dec_start = i;
            while i < len && bytes[i].is_ascii_digit() {
                i += 1;
            }
            if i == dec_start {
                return Some(('&', start));
            }
            if i >= len || bytes[i] != b';' {
                return None;
            }
            let body = std::str::from_utf8(&bytes[start + 1..i]).ok()?;
            let ch = decode_numeric_entity(body)?;
            return Some((ch, i + 1));
        }
    }

    if !bytes[start].is_ascii_alphabetic() {
        return Some(('&', start));
    }

    let mut i = start;
    while i < len && bytes[i].is_ascii_alphanumeric() {
        i += 1;
    }
    let name = std::str::from_utf8(&bytes[start..i]).ok()?;

    if i < len && bytes[i] == b';' {
        let ch = match name {
            "amp" | "AMP" => '&',
            "lt" | "LT" => '<',
            "gt" | "GT" => '>',
            "quot" | "QUOT" => '"',
            "apos" => '\'',
            "nbsp" => '\u{00A0}',
            _ => return None,
        };
        return Some((ch, i + 1));
    }

    if in_attr && i < len && (bytes[i] == b'=' || bytes[i].is_ascii_alphanumeric()) {
        return Some(('&', start));
    }

    if starts_with_legacy_entity(name) {
        return None;
    }

    Some(('&', start))
}

#[inline]
fn push_html5_text_char(out: &mut String, ch: char) {
    match ch {
        '&' => out.push_str("&amp;"),
        '<' => out.push_str("&lt;"),
        '>' => out.push_str("&gt;"),
        '\u{00A0}' => out.push_str("&nbsp;"),
        _ => out.push(ch),
    }
}

#[inline]
pub(crate) fn push_html5_attr_char(out: &mut String, ch: char) {
    match ch {
        '&' => out.push_str("&amp;"),
        '"' => out.push_str("&quot;"),
        '\u{00A0}' => out.push_str("&nbsp;"),
        _ => out.push(ch),
    }
}

/// Decodes an HTML attribute value (normalizing `\r\n`/`\r` to `\n` and decoding entities).
/// Returns `None` if any character reference requires Ruby's full HTML5 entity table.
pub(crate) fn decode_attr_value(raw: &str) -> Option<String> {
    let bytes = raw.as_bytes();
    let mut out = String::with_capacity(raw.len());
    let mut i = 0;
    let mut chunk_start = 0;

    while i < bytes.len() {
        match bytes[i] {
            b'\r' => {
                out.push_str(&raw[chunk_start..i]);
                out.push('\n');
                i += if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                    2
                } else {
                    1
                };
                chunk_start = i;
            }
            b'&' => {
                out.push_str(&raw[chunk_start..i]);
                let (ch, next) = decode_entity(bytes, i, true)?;
                out.push(ch);
                i = next;
                chunk_start = i;
            }
            _ => i += 1,
        }
    }
    out.push_str(&raw[chunk_start..]);
    Some(out)
}

/// Strict fast-path URI check matching `Loofah::HTML5::Scrub.allowed_uri?` +
/// `force_correct_attribute_escaping!` + `PermitScrubber` blank-`src` removal.
///
/// Returns:
/// - `Some(true)`: keep URI attribute unchanged.
/// - `Some(false)`: remove URI attribute (specifically blank/whitespace-only `src`).
/// - `None`: defer the entire document to Ruby (`Loofah::HTML5::Scrub`).
pub(crate) fn check_fast_path_uri(
    attr_name: &str,
    decoded: &str,
    has_highlight_panel: bool,
) -> Option<bool> {
    // Matches `PermitScrubber#scrub_attribute`: `attr_node.value !~ /[^[:space:]]/` (Unicode whitespace).
    if attr_name == "src" && decoded.chars().all(|c| c.is_whitespace()) {
        return Some(false);
    }

    // `force_correct_attribute_escaping!` percent-encodes space and `"` in `href`/`src`,
    // and `Loofah::HTML5::Scrub::CONTROL_CHARACTERS` strips backtick, ASCII controls, and U+0080..=U+0101.
    // When `has_highlight_panel` is true, legacy `Article#plain_html` parses via libxml2 HTML4, which
    // percent-encodes non-ASCII bytes in `href`/`src` (e.g. `café` -> `caf%C3%A9`), so defer non-ASCII URIs.
    if has_highlight_panel && !decoded.is_ascii() {
        return None;
    }
    for ch in decoded.chars() {
        if ch <= ' '
            || ch == '\x7F'
            || ch == '"'
            || ch == '`'
            || ('\u{0080}'..='\u{0101}').contains(&ch)
        {
            return None;
        }
    }

    if decoded.contains("&#") || contains_ascii_ci(decoded.as_bytes(), b"&colon;") {
        return None;
    }

    if starts_with_ascii_ci(decoded.as_bytes(), b"http://")
        || starts_with_ascii_ci(decoded.as_bytes(), b"https://")
        || starts_with_ascii_ci(decoded.as_bytes(), b"mailto:")
    {
        return Some(true);
    }

    // Relative URI: no `:` before the first `/`, `?`, or `#`.
    for b in decoded.bytes() {
        match b {
            b':' => return None,
            b'/' | b'?' | b'#' => return Some(true),
            _ => {}
        }
    }

    Some(true)
}

#[inline]
fn starts_with_ascii_ci(haystack: &[u8], needle_lower: &[u8]) -> bool {
    if haystack.len() < needle_lower.len() {
        return false;
    }
    haystack[..needle_lower.len()]
        .iter()
        .zip(needle_lower.iter())
        .all(|(&h, &n)| h.to_ascii_lowercase() == n)
}

fn contains_ascii_ci(haystack: &[u8], needle_lower: &[u8]) -> bool {
    if needle_lower.is_empty() || haystack.len() < needle_lower.len() {
        return false;
    }
    haystack.windows(needle_lower.len()).any(|w| {
        w.iter()
            .zip(needle_lower)
            .all(|(&h, &n)| h.to_ascii_lowercase() == n)
    })
}

pub(crate) struct ParsedAttr<'a> {
    pub(crate) name_lower: String,
    pub(crate) raw_value: &'a str,
    quote: Option<u8>,
    had_equals: bool,
}

pub(crate) struct ParsedStartTag<'a> {
    name_raw: &'a str,
    pub(crate) name_lower: String,
    pub(crate) attrs: Vec<ParsedAttr<'a>>,
    pub(crate) self_closing: bool,
    pub(crate) end_pos: usize,
}

/// Parses an HTML start tag starting at `bytes[lt_pos] == b'<'` where `bytes[lt_pos + 1]` is ASCII alpha.
pub(crate) fn parse_start_tag(html: &str, lt_pos: usize) -> Option<ParsedStartTag<'_>> {
    let bytes = html.as_bytes();
    let len = bytes.len();
    let mut i = lt_pos + 1;
    let name_start = i;
    while i < len && is_tag_name_byte(bytes[i]) {
        i += 1;
    }
    if i == name_start || i >= len {
        return None;
    }
    let name_raw = &html[name_start..i];
    // Reject colons in HTML tag names (namespaces / XML syntax) and require a valid HTML5
    // tag-name delimiter (whitespace, `/`, or `>`) so `<br.note>` is never split into `<br>`.
    if name_raw.contains(':') || (!is_html_space(bytes[i]) && bytes[i] != b'/' && bytes[i] != b'>')
    {
        return None;
    }
    let name_lower = name_raw.to_ascii_lowercase();

    let mut attrs = Vec::new();
    let mut self_closing = false;

    loop {
        while i < len && is_html_space(bytes[i]) {
            i += 1;
        }
        if i >= len {
            return None;
        }
        if bytes[i] == b'>' {
            return Some(ParsedStartTag {
                name_raw,
                name_lower,
                attrs,
                self_closing,
                end_pos: i + 1,
            });
        }
        if bytes[i] == b'/' {
            if i + 1 < len && bytes[i + 1] == b'>' {
                self_closing = true;
                return Some(ParsedStartTag {
                    name_raw,
                    name_lower,
                    attrs,
                    self_closing,
                    end_pos: i + 2,
                });
            }
            return None;
        }

        let attr_start = i;
        while i < len && is_attr_name_byte(bytes[i]) {
            i += 1;
        }
        if i == attr_start {
            return None;
        }
        let attr_raw = &html[attr_start..i];
        let attr_lower = attr_raw.to_ascii_lowercase();

        while i < len && is_html_space(bytes[i]) {
            i += 1;
        }

        let (raw_value, quote, had_equals) = if i < len && bytes[i] == b'=' {
            i += 1;
            while i < len && is_html_space(bytes[i]) {
                i += 1;
            }
            if i >= len {
                return None;
            }
            match bytes[i] {
                b'"' | b'\'' => {
                    let q = bytes[i];
                    i += 1;
                    let val_start = i;
                    while i < len && bytes[i] != q {
                        i += 1;
                    }
                    if i >= len {
                        return None;
                    }
                    let val = &html[val_start..i];
                    i += 1;
                    (val, Some(q), true)
                }
                _ => {
                    let val_start = i;
                    while i < len
                        && !is_html_space(bytes[i])
                        && !matches!(bytes[i], b'>' | b'"' | b'\'' | b'<' | b'=' | b'`')
                    {
                        i += 1;
                    }
                    if i == val_start {
                        return None;
                    }
                    (&html[val_start..i], None, true)
                }
            }
        } else {
            ("", None, false)
        };

        if attrs.len() >= MAX_ATTRS_PER_TAG {
            return None;
        }
        attrs.push(ParsedAttr {
            name_lower: attr_lower,
            raw_value,
            quote,
            had_equals,
        });
    }
}

/// Checks whether a parsed start tag contains any duplicate attribute names (case-insensitively
/// normalized to lowercase). Uses a zero-allocation linear scan for small attribute lists and
/// switches to a `HashSet` above 16 attributes to avoid quadratic work on wide tags.
pub(crate) fn has_duplicate_attrs(attrs: &[ParsedAttr<'_>]) -> bool {
    if attrs.len() <= 1 {
        return false;
    }
    if attrs.len() <= 16 {
        for idx in 1..attrs.len() {
            let name = attrs[idx].name_lower.as_str();
            if attrs[..idx].iter().any(|prev| prev.name_lower == name) {
                return true;
            }
        }
        return false;
    }
    let mut seen = std::collections::HashSet::with_capacity(attrs.len());
    attrs
        .iter()
        .any(|attr| !seen.insert(attr.name_lower.as_str()))
}

/// Parses an HTML end tag `</name>` starting at `bytes[lt_pos] == b'<'` and `bytes[lt_pos + 1] == b'/'`.
pub(crate) fn parse_end_tag(html: &str, lt_pos: usize) -> Option<(&str, usize)> {
    let bytes = html.as_bytes();
    let len = bytes.len();
    let mut i = lt_pos + 2;
    if i >= len || !is_tag_name_start(bytes[i]) {
        return None;
    }
    let name_start = i;
    while i < len && is_tag_name_byte(bytes[i]) {
        i += 1;
    }
    let name_raw = &html[name_start..i];
    if name_raw.contains(':') {
        return None;
    }
    while i < len && is_html_space(bytes[i]) {
        i += 1;
    }
    if i >= len || bytes[i] != b'>' {
        return None;
    }
    Some((name_raw, i + 1))
}

/// Parses a well-formed HTML comment `<!-- ... -->` starting at `bytes[lt_pos] == b'<'`.
/// Rejects abrupt comments (`<!-->`, `<!--->`) and unclosed comments.
pub(crate) fn parse_comment(bytes: &[u8], lt_pos: usize) -> Option<usize> {
    if !bytes[lt_pos..].starts_with(b"<!--") {
        return None;
    }
    let body_start = lt_pos + 4;
    if body_start >= bytes.len() {
        return None;
    }
    if bytes[body_start] == b'>'
        || (body_start + 1 < bytes.len() && &bytes[body_start..body_start + 2] == b"->")
    {
        return None;
    }
    let mut i = body_start;
    while i + 2 < bytes.len() {
        if bytes[i] == b'-' && bytes[i + 1] == b'-' {
            if bytes[i + 2] == b'>' {
                return Some(i + 3);
            }
            // HTML5 alternate comment terminator `--!>` — defer to Ruby so content between
            // `--!>` and a later `-->` is never swallowed.
            if bytes[i + 2] == b'!' && i + 3 < bytes.len() && bytes[i + 3] == b'>' {
                return None;
            }
        }
        i += 1;
    }
    None
}

/// Validates table nesting when opening `lower_name` given the current open element stack.
pub(crate) fn validate_table_open(stack: &[OpenFrame], lower_name: &str) -> bool {
    let parent = stack.last().map(|f| f.tag.as_str());
    match lower_name {
        "table" => !matches!(
            parent,
            Some("table" | "colgroup" | "thead" | "tbody" | "tfoot" | "tr")
        ),
        "caption" | "colgroup" | "thead" | "tbody" | "tfoot" => parent == Some("table"),
        "col" => parent == Some("colgroup"),
        "tr" => matches!(parent, Some("thead" | "tbody" | "tfoot")),
        "td" | "th" => parent == Some("tr"),
        _ => !matches!(
            parent,
            Some("table" | "colgroup" | "thead" | "tbody" | "tfoot" | "tr")
        ),
    }
}

#[derive(Clone, Debug)]
pub(crate) struct OpenFrame {
    pub(crate) tag: String,
    pub(crate) emitted: bool,
    pub(crate) pruned_panel: bool,
    pub(crate) pruned_foreign: bool,
}

impl OpenFrame {
    #[inline]
    pub(crate) fn new(
        tag: String,
        emitted: bool,
        pruned_panel: bool,
        pruned_foreign: bool,
    ) -> Self {
        Self {
            tag,
            emitted,
            pruned_panel,
            pruned_foreign,
        }
    }
}

#[inline]
fn is_html5_only_void_tag(lower_name: &str) -> bool {
    matches!(lower_name, "source" | "track" | "wbr" | "embed")
}

/// Writes sanitized text chunk `text` to `out` (normalizing `\r\n`/`\r` -> `\n` and decoding
/// character references), returning `None` if an out-of-domain entity is encountered.
pub(crate) fn write_sanitized_text(
    text: &str,
    out: &mut String,
    strip_leading_nl: bool,
) -> Option<()> {
    let bytes = text.as_bytes();
    let mut i = 0;

    if strip_leading_nl && !bytes.is_empty() {
        if bytes[0] == b'\n' {
            i = 1;
        } else if bytes[0] == b'\r' {
            i = if bytes.len() > 1 && bytes[1] == b'\n' {
                2
            } else {
                1
            };
        } else if bytes[0] == b'&' {
            // HTML5 strips a single leading LF token after `<pre>`, including numeric entities
            // such as `&#10;` or `&#x0A;`.
            let (ch, next) = decode_entity(bytes, 0, false)?;
            if ch == '\n' {
                i = next;
            }
        }
    }

    let mut chunk_start = i;
    while i < bytes.len() {
        match bytes[i] {
            b'\r' => {
                out.push_str(&text[chunk_start..i]);
                out.push('\n');
                i += if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                    2
                } else {
                    1
                };
                chunk_start = i;
            }
            b'>' => {
                out.push_str(&text[chunk_start..i]);
                out.push_str("&gt;");
                i += 1;
                chunk_start = i;
            }
            b'&' => {
                out.push_str(&text[chunk_start..i]);
                let (ch, next) = decode_entity(bytes, i, false)?;
                push_html5_text_char(out, ch);
                i = next;
                chunk_start = i;
            }
            0xC2 if i + 1 < bytes.len() && bytes[i + 1] == 0xA0 => {
                out.push_str(&text[chunk_start..i]);
                out.push_str("&nbsp;");
                i += 2;
                chunk_start = i;
            }
            _ => i += 1,
        }
    }
    out.push_str(&text[chunk_start..]);
    Some(())
}

/// Checks whether a text segment inside a pruned subtree contains any out-of-domain construct
/// (currently just validates no NUL bytes, already checked globally).
#[inline]
pub(crate) fn text_is_whitespace_only(text: &str) -> bool {
    text.bytes().all(is_html_space)
}

/// Tier 2 single-pass fused RSS feed HTML sanitizer.
///
/// Matches `Rails::HTML5::SafeListSanitizer.new.sanitize(article.plain_html, scrubber: FeedMarkdownScrubber.new)`:
/// 1. Strips `.highlight__panel` subtrees in-place (no intermediate `plain_html` string).
/// 2. Prunes `<svg>` and `<math>` foreign content subtrees and HTML comments.
/// 3. Keeps only `MarkdownProcessor::AllowedTags::FEED` tags (except `<a href="#...">`, which
///    is stripped while hoisting its children), hoisting children of disallowed HTML tags.
/// 4. Keeps only `MarkdownProcessor::AllowedAttributes::FEED` attributes, validating `href`/`src`
///    against the safe URI fast-path domain and removing blank `src`.
/// 5. Emits HTML5-normalized serialization matching `Nokogiri::HTML5`.
///
/// Returns `None` on any out-of-domain construct so the caller transparently falls back to Ruby.
pub fn sanitize_feed_html(html: &str) -> Option<String> {
    let bytes = html.as_bytes();
    if bytes.is_empty() {
        return Some(String::new());
    }
    // Reject NUL bytes and leading UTF-8 BOM.
    if bytes.contains(&0) || bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return None;
    }
    // When `highlight__panel` is present, legacy `Article#plain_html` runs libxml2 HTML4,
    // which strips form-feed bytes (`0x0C`) and percent-encodes non-ASCII URI attributes.
    let has_highlight_panel = html.contains("highlight__panel");
    if has_highlight_panel && bytes.contains(&0x0C) {
        return None;
    }

    let mut out = String::with_capacity(bytes.len());
    let mut stack: Vec<OpenFrame> = Vec::with_capacity(16);
    let mut panel_depth: usize = 0;
    let mut foreign_depth: usize = 0;
    let mut strip_pre_nl = false;
    let mut i = 0;
    let len = bytes.len();

    while i < len {
        // Find next '<'
        let next_lt = bytes[i..].iter().position(|&b| b == b'<').map(|p| i + p);
        let text_end = next_lt.unwrap_or(len);

        if text_end > i {
            let text = &html[i..text_end];
            if panel_depth == 0 && foreign_depth == 0 {
                // Table foster-parenting guard: non-whitespace text directly inside
                // table/colgroup/thead/tbody/tfoot/tr is foster-parented by HTML5.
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

        // We are at bytes[i] == b'<'
        if i + 1 >= len {
            // Bare trailing '<' -> HTML5 emits `&lt;` in text? Actually in HTML5 tokenization
            // a bare `<` before EOF is a parse error emitted as `&lt;`, defer to Ruby to be safe.
            return None;
        }

        let next_b = bytes[i + 1];

        // Comment or doctype: `<!-- ... -->`
        if next_b == b'!' {
            let after_comment = parse_comment(bytes, i)?;
            strip_pre_nl = false;
            i = after_comment;
            continue;
        }

        // Processing instruction `<?...` -> defer to Ruby.
        if next_b == b'?' {
            return None;
        }

        // End tag `</...>`
        if next_b == b'/' {
            let (end_name_raw, after_end) = parse_end_tag(html, i)?;
            let end_name = end_name_raw.to_ascii_lowercase();
            strip_pre_nl = false;

            // Void element end tags like `</br>` have special HTML5 behavior -> defer.
            if foreign_depth == 0 && is_void_html_tag(&end_name) {
                return None;
            }

            let top = stack.pop()?;
            if top.tag != end_name {
                return None;
            }
            if top.pruned_panel {
                panel_depth -= 1;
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

        // Bare '<' not starting a tag (e.g. `< ` or `<3`) -> in HTML5 text, defer to Ruby
        // if followed by non-space or emit `&lt;`? Better: emit `&lt;` only if space/digit?
        // Actually in HTML5, `<` followed by non-ASCII-alpha and not `/`, `!`, `?` is ALWAYS
        // emitted as literal `<` (serialized `&lt;`) in data state! Let's handle `<` + space
        // or defer to Ruby for safety. Wait: `< ` is common in prose/code? In processed_html
        // Redcarpet already escaped `<` to `&lt;`, so raw `<` followed by non-alpha is rare.
        // Deferring to Ruby keeps the fast path 100% airtight.
        if !is_tag_name_start(next_b) {
            return None;
        }

        let tag = parse_start_tag(html, i)?;
        let was_strip_pre_nl = strip_pre_nl;
        strip_pre_nl = false;

        // Inside foreign content (`<svg>` or `<math>`):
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
            // Check table context when not already inside a pruned panel.
            if panel_depth == 0 && !validate_table_open(&stack, &tag.name_lower) {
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

        // Inside a pruned `.highlight__panel` HTML subtree (outside `<svg>`/`<math>`):
        // Still enforce implicit-close and table guards so constructs like
        // `<p class="highlight__panel"><div>Keep me</div></p>` defer to Ruby instead of
        // swallowing sibling content that HTML4/HTML5 would lift outside the panel.
        if panel_depth > 0 {
            if is_deferred_special_tag(&tag.name_lower) || tag.name_lower == "iframe" {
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
            if !is_void {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                stack.push(OpenFrame::new(tag.name_lower, false, false, false));
            }
            i = tag.end_pos;
            continue;
        }

        // Normal HTML mode (not pruned):
        if is_deferred_special_tag(&tag.name_lower) {
            return None;
        }

        let is_void = is_void_html_tag(&tag.name_lower);
        if tag.self_closing && !is_void {
            return None;
        }

        // Table structure validation
        if !validate_table_open(&stack, &tag.name_lower) {
            return None;
        }

        // Implicit-close guards for HTML5 tree builder parity:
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

        // Check if this element has class="... highlight__panel ..."
        let mut is_highlight_panel = false;
        let mut a_is_hash_href = false;

        // Duplicate attribute check (first wins in HTML5; defer to Ruby to be 100% exact).
        if has_duplicate_attrs(&tag.attrs) {
            return None;
        }

        // Decode class / href if needed.
        for attr in &tag.attrs {
            if has_highlight_panel && attr.name_lower == "class" {
                let decoded = decode_attr_value(attr.raw_value)?;
                if class_contains_token(&decoded, "highlight__panel") {
                    is_highlight_panel = true;
                }
            } else if tag.name_lower == "a" && attr.name_lower == "href" {
                let decoded = decode_attr_value(attr.raw_value)?;
                if decoded.starts_with('#') {
                    a_is_hash_href = true;
                }
            }
        }

        if is_highlight_panel {
            // Defer if `<iframe>` (rawtext body) or immediately after `<pre>` (where removing
            // the panel exposes a leading newline for HTML5 to strip).
            if tag.name_lower == "iframe" || was_strip_pre_nl {
                return None;
            }
            if !is_void {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                panel_depth += 1;
                stack.push(OpenFrame::new(tag.name_lower, false, true, false));
            }
            i = tag.end_pos;
            continue;
        }

        // Special handling for `<iframe>`: rawtext in HTML5; allow empty `<iframe></iframe>`
        // directly, defer non-empty `<iframe>` body to Ruby.
        if tag.name_lower == "iframe" {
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
            write_allowed_start_tag(&tag, has_highlight_panel, &mut out)?;
            out.push_str("</iframe>");
            i = after_end;
            continue;
        }

        let allowed = is_allowed_feed_tag(&tag.name_lower) && !a_is_hash_href;
        if allowed {
            write_allowed_start_tag(&tag, has_highlight_panel, &mut out)?;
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

fn write_allowed_start_tag(
    tag: &ParsedStartTag<'_>,
    has_highlight_panel: bool,
    out: &mut String,
) -> Option<()> {
    out.push('<');
    out.push_str(&tag.name_lower);
    for attr in &tag.attrs {
        if !is_allowed_feed_attr(&attr.name_lower) {
            continue;
        }
        let decoded = decode_attr_value(attr.raw_value)?;
        if attr.name_lower == "href" || attr.name_lower == "src" {
            match check_fast_path_uri(&attr.name_lower, &decoded, has_highlight_panel)? {
                true => {}
                false => continue,
            }
        }
        out.push(' ');
        out.push_str(&attr.name_lower);
        out.push_str("=\"");
        for ch in decoded.chars() {
            push_html5_attr_char(out, ch);
        }
        out.push('"');
    }
    out.push('>');
    Some(())
}

pub(crate) fn has_open_p_in_scope(stack: &[OpenFrame]) -> bool {
    for frame in stack.iter().rev() {
        if frame.tag == "p" {
            return true;
        }
        if matches!(
            frame.tag.as_str(),
            "td" | "th" | "caption" | "table" | "svg" | "math"
        ) {
            return false;
        }
    }
    false
}

pub(crate) fn has_open_in_list_scope(stack: &[OpenFrame], target: &str) -> bool {
    for frame in stack.iter().rev() {
        if frame.tag == target {
            return true;
        }
        if matches!(
            frame.tag.as_str(),
            "ul" | "ol" | "dir" | "menu" | "td" | "th" | "caption" | "table"
        ) {
            return false;
        }
    }
    false
}

pub(crate) fn has_open_in_dl_scope(stack: &[OpenFrame]) -> bool {
    for frame in stack.iter().rev() {
        if frame.tag == "dt" || frame.tag == "dd" {
            return true;
        }
        if matches!(frame.tag.as_str(), "dl" | "td" | "th" | "caption" | "table") {
            return false;
        }
    }
    false
}

/// Tier 1 primitive: removes elements with CSS class `highlight__panel` (matching
/// `Article#plain_html`'s `Nokogiri::HTML.fragment(html)` + `doc.search(".highlight__panel").each(&:remove)`).
///
/// Returns `Some(Cow::Borrowed(html))` with zero allocation when `"highlight__panel"` is absent.
/// Returns `None` if any construct outside a stripped `.highlight__panel` could be normalized
/// differently by `Nokogiri::HTML.fragment` (HTML4 libxml2 serializer), so `Article#plain_html`
/// transparently falls back to `legacy_plain_html`.
pub fn strip_highlight_panels(html: &str) -> Option<Cow<'_, str>> {
    if !html.contains("highlight__panel") {
        return Some(Cow::Borrowed(html));
    }

    let bytes = html.as_bytes();
    if bytes.contains(&0) || bytes.contains(&0x0C) || bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return None;
    }

    let mut out = String::with_capacity(bytes.len());
    let mut stack: Vec<OpenFrame> = Vec::with_capacity(16);
    let mut panel_depth: usize = 0;
    let mut foreign_depth: usize = 0;
    let mut i = 0;
    let len = bytes.len();

    while i < len {
        let next_lt = bytes[i..].iter().position(|&b| b == b'<').map(|p| i + p);
        let text_end = next_lt.unwrap_or(len);

        if text_end > i {
            let text = &html[i..text_end];
            if panel_depth == 0 {
                // Outside `.highlight__panel`, verify libxml2 HTML4 would emit `text` verbatim.
                if !is_html4_verbatim_text(text) {
                    return None;
                }
                out.push_str(text);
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

        if next_b == b'!' || next_b == b'?' {
            if panel_depth > 0 && next_b == b'!' {
                let after = parse_comment(bytes, i)?;
                i = after;
                continue;
            }
            return None;
        }

        if next_b == b'/' {
            let (end_name_raw, after_end) = parse_end_tag(html, i)?;
            let end_name = end_name_raw.to_ascii_lowercase();
            if panel_depth == 0 && end_name_raw != end_name {
                return None;
            }
            if foreign_depth == 0 && is_void_html_tag(&end_name) {
                return None;
            }
            let top = stack.pop()?;
            if top.tag != end_name {
                return None;
            }
            if top.pruned_panel {
                panel_depth -= 1;
            }
            if top.pruned_foreign {
                foreign_depth -= 1;
            }
            if top.emitted {
                // Emit canonical closing tag (avoiding trailing whitespace like `</p >`).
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

        // Inside foreign content (`<svg>`/`<math>` inside a `.highlight__panel`):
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

        if tag.name_lower == "svg" || tag.name_lower == "math" {
            if panel_depth == 0 {
                // `<svg>` outside `.highlight__panel` may be normalized by HTML4 libxml2 -> defer.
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

        if panel_depth > 0 {
            if is_deferred_special_tag(&tag.name_lower)
                || tag.name_lower == "iframe"
                || is_table_structure_tag(&tag.name_lower)
            {
                return None;
            }
            let is_void = is_void_html_tag(&tag.name_lower);
            if tag.self_closing && !is_void {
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
            if !is_void {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                stack.push(OpenFrame::new(tag.name_lower, false, false, false));
            }
            i = tag.end_pos;
            continue;
        }

        // Outside `.highlight__panel`: check for `.highlight__panel` class or verbatim HTML4 safety.
        if is_deferred_special_tag(&tag.name_lower)
            || is_table_structure_tag(&tag.name_lower)
            || is_html5_only_void_tag(&tag.name_lower)
        {
            return None;
        }
        let is_void = is_void_html_tag(&tag.name_lower);
        if tag.self_closing {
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

        let mut is_highlight_panel = false;
        for idx in 0..tag.attrs.len() {
            let attr = &tag.attrs[idx];
            if tag.attrs[..idx]
                .iter()
                .any(|prev| prev.name_lower == attr.name_lower)
            {
                return None;
            }
            if attr.name_lower == "class" {
                let decoded = decode_attr_value(attr.raw_value)?;
                if class_contains_token(&decoded, "highlight__panel") {
                    is_highlight_panel = true;
                }
            }
        }

        if is_highlight_panel {
            if tag.name_lower == "iframe" {
                return None;
            }
            if !is_void {
                if stack.len() >= MAX_NESTING_DEPTH {
                    return None;
                }
                panel_depth += 1;
                stack.push(OpenFrame::new(tag.name_lower, false, true, false));
            }
            i = tag.end_pos;
            continue;
        }

        // Verify HTML4 libxml2 would preserve this start tag verbatim:
        if tag.name_raw != tag.name_lower
            || !is_html4_verbatim_start_tag(&html[i..tag.end_pos], &tag)
        {
            return None;
        }
        // `<pre>\n` has leading newline stripped by libxml2 too.
        if tag.name_lower == "pre"
            && tag.end_pos < len
            && matches!(bytes[tag.end_pos], b'\n' | b'\r')
        {
            return None;
        }

        out.push_str(&html[i..tag.end_pos]);

        if !is_void {
            if stack.len() >= MAX_NESTING_DEPTH {
                return None;
            }
            stack.push(OpenFrame::new(tag.name_lower, true, false, false));
        }

        i = tag.end_pos;
    }

    if !stack.is_empty() {
        return None;
    }

    Some(Cow::Owned(out))
}

fn is_html4_verbatim_text(text: &str) -> bool {
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'\r' | b'>' => return false,
            b'&' => {
                if bytes[i..].starts_with(b"&amp;") {
                    i += 5;
                } else if bytes[i..].starts_with(b"&lt;") || bytes[i..].starts_with(b"&gt;") {
                    i += 4;
                } else {
                    return false;
                }
            }
            _ => i += 1,
        }
    }
    true
}

fn is_html4_uri_attr(name: &str) -> bool {
    matches!(
        name,
        "action"
            | "background"
            | "cite"
            | "codebase"
            | "data"
            | "href"
            | "longdesc"
            | "profile"
            | "src"
            | "usemap"
    )
}

fn is_html4_boolean_attr(name: &str) -> bool {
    matches!(
        name,
        "checked"
            | "compact"
            | "declare"
            | "defer"
            | "disabled"
            | "ismap"
            | "multiple"
            | "nohref"
            | "noresize"
            | "noshade"
            | "nowrap"
            | "readonly"
            | "selected"
    )
}

fn is_html4_verbatim_start_tag(raw_tag: &str, tag: &ParsedStartTag<'_>) -> bool {
    // Reject extra whitespace or non-lowercase attr names or non-double-quoted attrs.
    let mut expected_len = 1 + tag.name_lower.len() + 1;
    for attr in &tag.attrs {
        if !attr.had_equals || attr.quote != Some(b'"') {
            return false;
        }
        // libxml2 HTML4 serializes boolean attrs (`disabled=""`) without `=""`.
        if is_html4_boolean_attr(&attr.name_lower)
            && (attr.raw_value.is_empty() || attr.raw_value.eq_ignore_ascii_case(&attr.name_lower))
        {
            return false;
        }
        let is_uri_attr = is_html4_uri_attr(&attr.name_lower);
        // Reject chars libxml2 HTML4 re-escapes or re-quotes in attributes.
        let vbytes = attr.raw_value.as_bytes();
        let mut j = 0;
        while j < vbytes.len() {
            let b = vbytes[j];
            if is_uri_attr && (b <= 0x20 || b >= 0x7F) {
                return false;
            }
            match b {
                b'\r' | b'<' | b'>' | b'"' => return false,
                b'&' => {
                    if vbytes[j..].starts_with(b"&amp;") {
                        j += 5;
                    } else {
                        return false;
                    }
                }
                _ => j += 1,
            }
        }
        expected_len += 1 + attr.name_lower.len() + 3 + attr.raw_value.len();
    }
    // Ensure single spaces and exact lowercase attr names (no weird spacing libxml2 strips).
    if raw_tag.len() != expected_len {
        return false;
    }
    // Check raw_tag matches lowercase attr names.
    let mut pos = 1 + tag.name_lower.len();
    for attr in &tag.attrs {
        if raw_tag.as_bytes().get(pos) != Some(&b' ') {
            return false;
        }
        pos += 1;
        if !raw_tag[pos..].starts_with(&attr.name_lower) {
            return false;
        }
        pos += attr.name_lower.len();
        if !raw_tag[pos..].starts_with("=\"") {
            return false;
        }
        pos += 2 + attr.raw_value.len() + 1;
    }
    pos + 1 == raw_tag.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strip_highlight_panels_borrows_when_absent() {
        let html = "<p>Hello &amp; world</p>";
        let res = strip_highlight_panels(html).unwrap();
        assert!(matches!(res, Cow::Borrowed(_)));
        assert_eq!(res, html);
    }

    #[test]
    fn strip_highlight_panels_removes_nested_panel_with_svg() {
        let html = concat!(
            "<p>text before</p>\n",
            "<div class=\"highlight js-code-highlight\">\n",
            "<pre class=\"highlight ruby\"><code><span class=\"k\">def</span> foo</code></pre>\n",
            "<div class=\"highlight__panel js-actions-panel\">\n",
            "<div class=\"highlight__panel-action js-fullscreen-code-action\">\n",
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20px\" height=\"20px\" viewBox=\"0 0 24 24\">",
            "<title>Enter fullscreen mode</title><path d=\"M16 3h6v6\"></path></svg>\n",
            "</div>\n",
            "</div>\n",
            "</div>\n",
            "<p>text after</p>\n",
        );
        let expected = concat!(
            "<p>text before</p>\n",
            "<div class=\"highlight js-code-highlight\">\n",
            "<pre class=\"highlight ruby\"><code><span class=\"k\">def</span> foo</code></pre>\n",
            "\n",
            "</div>\n",
            "<p>text after</p>\n",
        );
        assert_eq!(strip_highlight_panels(html).unwrap(), expected);
    }

    #[test]
    fn sanitize_feed_html_basic_allowlist_and_scrubber() {
        let html = "<p>Hello <em>world</em>!</p><figure><picture><source srcset=\"x\"><img src=\"https://x.com/1.jpg\" alt=\"pic\" loading=\"lazy\"></picture><figcaption>cap</figcaption></figure>";
        assert_eq!(
            sanitize_feed_html(html).unwrap(),
            "<p>Hello <em>world</em>!</p><img src=\"https://x.com/1.jpg\" alt=\"pic\">cap"
        );
    }

    #[test]
    fn sanitize_feed_html_strips_relative_hash_links_and_keeps_absolute() {
        assert_eq!(
            sanitize_feed_html("<a href=\"#top\"><h1>Title</h1></a>").unwrap(),
            "<h1>Title</h1>"
        );
        assert_eq!(
            sanitize_feed_html("<a href=\"https://dev.to#top\" target=\"_blank\">Link</a>")
                .unwrap(),
            "<a href=\"https://dev.to#top\">Link</a>"
        );
        assert_eq!(
            sanitize_feed_html("<a>No href</a>").unwrap(),
            "<a>No href</a>"
        );
    }

    #[test]
    fn sanitize_feed_html_strips_highlight_panel_and_svg_in_single_pass() {
        let html = concat!(
            "<div class=\"highlight\"><pre><code>x</code></pre>",
            "<div class=\"highlight__panel\"><svg><path d=\"M0 0\"/><text>no</text></svg></div></div>",
            "<svg><path d=\"M1 1\"/><text>alert</text></svg><p>ok</p>"
        );
        assert_eq!(
            sanitize_feed_html(html).unwrap(),
            "<div class=\"highlight\"><pre><code>x</code></pre></div><p>ok</p>"
        );
    }

    #[test]
    fn sanitize_feed_html_handles_pre_leading_newline_and_entities() {
        assert_eq!(
            sanitize_feed_html("<pre>\ncode\n</pre>").unwrap(),
            "<pre>code\n</pre>"
        );
        assert_eq!(
            sanitize_feed_html("<pre>&#10;code</pre>").unwrap(),
            "<pre>code</pre>"
        );
        assert_eq!(
            sanitize_feed_html("<pre>&#x0A;code</pre>").unwrap(),
            "<pre>code</pre>"
        );
        assert_eq!(
            sanitize_feed_html("<p class=\"highlight&#95;&#95;panel\">Keep me</p>").unwrap(),
            "<p class=\"highlight__panel\">Keep me</p>"
        );
        assert_eq!(
            sanitize_feed_html("<p class=\"highlight__panel\"><div>Keep me</div></p>"),
            None
        );
        assert_eq!(
            strip_highlight_panels("<p class=\"highlight__panel\"><div>Keep me</div></p>"),
            None
        );
        assert_eq!(
            sanitize_feed_html("<p>Hello &amp; &nbsp; \u{00A0} &apos;hi&apos;</p>").unwrap(),
            "<p>Hello &amp; &nbsp; &nbsp; 'hi'</p>"
        );
        assert_eq!(
            sanitize_feed_html(
                "<iframe src=\"https://example.com\" credentialless sandbox></iframe>"
            )
            .unwrap(),
            "<iframe src=\"https://example.com\" credentialless=\"\" sandbox=\"\"></iframe>"
        );
    }

    #[test]
    fn sanitize_feed_html_defers_unsafe_or_exotic_inputs() {
        assert_eq!(
            sanitize_feed_html("<a href=\"javascript:alert(1)\">x</a>"),
            None
        );
        assert_eq!(
            sanitize_feed_html("<a href=\"java`script:alert(1)\">x</a>"),
            None
        );
        assert_eq!(sanitize_feed_html("<a href=\" #top\">x</a>"), None);
        assert_eq!(sanitize_feed_html("<script>x</script>"), None);
        assert_eq!(
            sanitize_feed_html("<table><tr><td>1</td></tr></table>"),
            None
        );
        assert_eq!(sanitize_feed_html("<p>unclosed"), None);
        assert_eq!(sanitize_feed_html("<p>hi<center>x</center></p>"), None);
        assert_eq!(sanitize_feed_html("<p>&mdash;</p>"), None);
        assert_eq!(sanitize_feed_html("<b><i></b></i>"), None);
        assert_eq!(
            sanitize_feed_html("<pre><div class=\"highlight__panel\">x</div>\ncode</pre>"),
            None
        );
        assert_eq!(
            sanitize_feed_html(
                "<a href=\"https://example.com/café\">x</a><div class=\"highlight__panel\">y</div>"
            ),
            None
        );
        assert_eq!(
            sanitize_feed_html("<div class=\"a\x0Chighlight__panel\">y</div>"),
            None
        );
        assert_eq!(
            sanitize_feed_html("<div class=\"highlight__panel\"><iframe></div></iframe></div>"),
            None
        );
        // Unicode whitespace-only `src` is stripped identically to `PermitScrubber`
        assert_eq!(
            sanitize_feed_html("<img src=\"\u{00A0}\" alt=\"nbsp\">").unwrap(),
            "<img alt=\"nbsp\">"
        );
        assert_eq!(
            sanitize_feed_html("<img src=\"\x0B\" alt=\"vtab\">").unwrap(),
            "<img alt=\"vtab\">"
        );
        // HTML4 URI encoding & boolean attrs defer in strip_highlight_panels
        assert_eq!(
            strip_highlight_panels(
                "<a href=\"https://example.com/café\">x</a><div class=\"highlight__panel\">y</div>"
            ),
            None
        );
        assert_eq!(
            strip_highlight_panels("<input disabled=\"\"><div class=\"highlight__panel\">x</div>"),
            None
        );
        assert_eq!(sanitize_feed_html("<p>One<br.note>Two</p>"), None);
        assert_eq!(
            sanitize_feed_html("<!-- note --!><p>Keep</p><!-- end -->"),
            None
        );
        assert_eq!(
            strip_highlight_panels("<p>Keep</p ><div class=\"highlight__panel\">x</div>").unwrap(),
            "<p>Keep</p>"
        );
        assert_eq!(
            strip_highlight_panels(
                "<div><p>a</p><div class=\"highlight__panel\">x</div><p>b</p></div>"
            )
            .unwrap(),
            "<div><p>a</p><p>b</p></div>"
        );
        assert_eq!(
            sanitize_feed_html(
                "<div><p>a</p><div class=\"highlight__panel\">x</div><p>b</p></div>"
            )
            .unwrap(),
            "<div><p>a</p><p>b</p></div>"
        );
    }
}
