//! Pure-Rust HTML kernels for the Comment & Article save/validation pipeline:
//! - Tier 1: [`shorten_comment_url_text`] (`Comment#strip_url`)
//! - Tier 2: [`shorten_comment_urls`] (`Comment#shorten_urls!`),
//!   [`comment_html_has_content`] (`Comment#body_has_content`), and
//!   [`count_mentioned_user_links`] (`Article#user_mentions_in_markdown` /
//!   `Comment#mentioned_user_link_count`).
//!
//! All HTML kernels enforce strict fast-path domains and return `None` whenever an
//! input falls outside that domain so Ruby callers transparently fall back to the
//! legacy Nokogiri / Loofah implementation with 100% behavioral parity.

use std::borrow::Cow;

use crate::html::{
    is_valid_child, parse_closing_tag_name, parse_opening_tag, record_element_on_parent,
    record_text_on_parent, validate_closed_frame, validate_text_node, Frame, Tag, MAX_TAG_DEPTH,
};

const MAX_SHORTENED_URL_CHARS: usize = 37;
const TRUNCATE_PREFIX_CHARS: usize = 34;

/// Tier 1 primitive matching `Comment#strip_url(url)`:
/// strips the first `"https://"`, first `"http://"`, first `/www./` (when `"www."` is present),
/// and truncates to 37 Unicode characters (`34 + "..."`) when the result contains no ASCII space.
///
/// Returns `Cow::Borrowed(url)` with zero allocations when no modification is needed.
pub fn shorten_comment_url_text(url: &str) -> Cow<'_, str> {
    let has_https = url.contains("https://");
    let has_http = url.contains("http://");
    let has_www_dot = url.contains("www.");

    if !has_https && !has_http && !has_www_dot {
        if url.contains(' ') {
            return Cow::Borrowed(url);
        }
        if let Some((cut_idx, _)) = url.char_indices().nth(TRUNCATE_PREFIX_CHARS) {
            // Only truncate if total Unicode char count exceeds 37.
            if url[cut_idx..]
                .chars()
                .nth(MAX_SHORTENED_URL_CHARS - TRUNCATE_PREFIX_CHARS)
                .is_some()
            {
                let mut out = String::with_capacity(cut_idx + 3);
                out.push_str(&url[..cut_idx]);
                out.push_str("...");
                return Cow::Owned(out);
            }
        }
        return Cow::Borrowed(url);
    }

    let mut s = url.to_string();

    if let Some(pos) = s.find("https://") {
        s.replace_range(pos..pos + 8, "");
    }
    if let Some(pos) = s.find("http://") {
        s.replace_range(pos..pos + 7, "");
    }
    if s.contains("www.") {
        // Ruby `url.sub!(/www./, "")` matches `"www"` followed by any single Unicode char != '\n'.
        let mut search_from = 0usize;
        while let Some(rel) = s[search_from..].find("www") {
            let pos = search_from + rel;
            let after = pos + 3;
            if let Some(ch) = s[after..].chars().next() {
                if ch != '\n' {
                    s.replace_range(pos..after + ch.len_utf8(), "");
                    break;
                }
            }
            search_from = pos + 1;
        }
    }

    if !s.contains(' ') {
        if let Some((cut_idx, _)) = s.char_indices().nth(TRUNCATE_PREFIX_CHARS) {
            if s[cut_idx..]
                .chars()
                .nth(MAX_SHORTENED_URL_CHARS - TRUNCATE_PREFIX_CHARS)
                .is_some()
            {
                s.truncate(cut_idx);
                s.push_str("...");
            }
        }
    }

    Cow::Owned(s)
}

#[derive(Default)]
struct AnchorState {
    active: bool,
    inner_start: usize,
    has_img: bool,
    has_entity: bool,
    text_node_count: usize,
    first_text_range: (usize, usize),
    concatenated_text: String,
}

impl AnchorState {
    fn reset(&mut self, inner_start: usize) {
        self.active = true;
        self.inner_start = inner_start;
        self.has_img = false;
        self.has_entity = false;
        self.text_node_count = 0;
        self.first_text_range = (0, 0);
        self.concatenated_text.clear();
    }

    fn clear(&mut self) {
        self.active = false;
        self.concatenated_text.clear();
    }
}

/// Tier 2 single-pass HTML kernel matching `Comment#shorten_urls!`:
/// validates canonical `Nokogiri::HTML.fragment(html).to_html` structure and shortens URL text
/// inside `<a>` elements (skipping anchors containing `<img`), returning `Cow::Borrowed(html)`
/// with zero allocations when no anchor text changes.
///
/// Returns `None` on non-canonical HTML or ambiguous anchor edits so Ruby falls back to
/// `legacy_shorten_urls!`.
pub fn shorten_comment_urls(html: &str) -> Option<Cow<'_, str>> {
    if html.is_empty() {
        return Some(Cow::Borrowed(html));
    }
    if html.starts_with('\u{FEFF}') {
        return None;
    }

    let bytes = html.as_bytes();
    let mut stack = [Frame::EMPTY; MAX_TAG_DEPTH];
    let mut depth = 0usize;
    let mut in_code = false;
    let mut anchor = AnchorState::default();
    let mut out: Option<String> = None;
    let mut last_copied = 0usize;
    let mut i = 0usize;

    while i < bytes.len() {
        if bytes[i] == b'<' {
            if bytes.get(i + 1) == Some(&b'/') {
                let (name_start, name_end, close_end) = parse_closing_tag_name(bytes, i)?;
                if depth == 0 {
                    return None;
                }
                depth -= 1;
                let frame = stack[depth];
                if !validate_closed_frame(&frame, bytes, name_start, name_end) {
                    return None;
                }
                if frame.tag == Tag::Code {
                    in_code = false;
                }

                if frame.tag == Tag::A {
                    if !anchor.active {
                        return None;
                    }
                    if !anchor.has_img && anchor.text_node_count > 0 {
                        let content: &str = if anchor.text_node_count == 1 {
                            &html[anchor.first_text_range.0..anchor.first_text_range.1]
                        } else {
                            &anchor.concatenated_text
                        };

                        // Ruby's `legacy_shorten_urls` unconditionally executes
                        // `anchor.inner_html.sub(/#{Regexp.escape(anchor.content)}/, anchor_content)`
                        // on every non-`<img>` anchor (even when `shortened == content` or
                        // `content` contains `\n`), where `String#sub` interprets `\` escapes
                        // (`\\`, `\&`, `\'`, etc.) in the replacement string. Defer any anchor
                        // whose text contains `\` (or an HTML entity that could decode to `\`).
                        if anchor.has_entity || content.contains('\\') {
                            return None;
                        }

                        // `URI_REGEXP` matches the full `anchor.content` iff it is non-empty
                        // and contains no newline.
                        if !content.is_empty() && !content.contains('\n') {
                            let shortened = shorten_comment_url_text(content);
                            if shortened.as_ref() != content {
                                // Assigning `anchor.inner_html=` re-parses `<`, `>`, `&`, and
                                // `String#sub` interprets `\` escapes in the replacement string.
                                // Defer any such case to Nokogiri.
                                if shortened.contains(['\\', '<', '>', '&'])
                                    || content.contains(['<', '>', '&'])
                                {
                                    return None;
                                }

                                let inner_html = &html[anchor.inner_start..i];
                                if anchor.text_node_count == 1 {
                                    let expected_rel =
                                        anchor.first_text_range.0 - anchor.inner_start;
                                    match inner_html.find(content) {
                                        Some(found_rel) if found_rel == expected_rel => {
                                            let buf = out.get_or_insert_with(|| {
                                                String::with_capacity(html.len())
                                            });
                                            buf.push_str(
                                                &html[last_copied..anchor.first_text_range.0],
                                            );
                                            buf.push_str(&shortened);
                                            last_copied = anchor.first_text_range.1;
                                        }
                                        _ => return None,
                                    }
                                } else if inner_html.contains(content) {
                                    return None;
                                }
                                // Otherwise `inner_html.sub(content, shortened)` is a no-op.
                            }
                        }
                    }
                    anchor.clear();
                }

                i = close_end;
            } else {
                let parsed = parse_opening_tag(bytes, i)?;
                let active_stack = &stack[..depth];
                let parent_tag = active_stack.last().map(|f| f.tag);
                if !is_valid_child(parent_tag, parsed.tag, active_stack, in_code) {
                    return None;
                }
                if !record_element_on_parent(&mut stack, depth, parsed.tag) {
                    return None;
                }

                if anchor.active && parsed.tag == Tag::Img {
                    anchor.has_img = true;
                }

                if !parsed.tag.is_void() {
                    if depth >= MAX_TAG_DEPTH {
                        return None;
                    }
                    if parsed.tag == Tag::Code {
                        in_code = true;
                    }
                    if parsed.tag == Tag::A {
                        anchor.reset(parsed.tag_end);
                    }
                    stack[depth] = Frame {
                        raw_name_start: parsed.name_start,
                        raw_name_end: parsed.name_end,
                        open_tag_start: i,
                        open_tag_end: parsed.tag_end,
                        tag: parsed.tag,
                        child_count: 0,
                        first_child_is_text: false,
                        last_child_is_text: false,
                        first_child_was_block_elem: false,
                        prev_child_was_block_elem: false,
                        flag: false,
                    };
                    depth += 1;
                }
                i = parsed.tag_end;
            }
        } else {
            let text_end = bytes[i..]
                .iter()
                .position(|&b| b == b'<')
                .map_or(bytes.len(), |rel| i + rel);
            let parent_tag = if depth > 0 {
                Some(stack[depth - 1].tag)
            } else {
                None
            };
            if !validate_text_node(&bytes[i..text_end], parent_tag) {
                return None;
            }
            record_text_on_parent(&mut stack, depth);

            if anchor.active && !anchor.has_img {
                let slice = &html[i..text_end];
                if slice.contains('&') {
                    anchor.has_entity = true;
                }
                if anchor.text_node_count == 0 {
                    anchor.first_text_range = (i, text_end);
                } else {
                    if anchor.text_node_count == 1 {
                        anchor
                            .concatenated_text
                            .push_str(&html[anchor.first_text_range.0..anchor.first_text_range.1]);
                    }
                    anchor.concatenated_text.push_str(slice);
                }
                anchor.text_node_count += 1;
            }

            i = text_end;
        }
    }

    if depth != 0 {
        return None;
    }

    match out {
        None => Some(Cow::Borrowed(html)),
        Some(mut s) => {
            s.push_str(&html[last_copied..]);
            Some(Cow::Owned(s))
        }
    }
}

#[inline]
fn is_ruby_ascii_whitespace(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | b'\x0c' | b'\x0b')
}

/// HTML tag/attribute delimiter whitespace (excludes `\x0B` vertical tab, which neither
/// HTML4/libxml2 nor HTML5 treats as tag whitespace).
#[inline]
fn is_html_tag_whitespace(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | b'\x0c')
}

#[inline]
fn is_media_tag_name(name: &[u8]) -> bool {
    name.eq_ignore_ascii_case(b"img")
        || name.eq_ignore_ascii_case(b"iframe")
        || name.eq_ignore_ascii_case(b"video")
        || name.eq_ignore_ascii_case(b"audio")
        || name.eq_ignore_ascii_case(b"object")
        || name.eq_ignore_ascii_case(b"embed")
        || name.eq_ignore_ascii_case(b"script")
}

#[inline]
fn is_raw_or_hidden_text_tag(name: &[u8]) -> bool {
    name.eq_ignore_ascii_case(b"style")
        || name.eq_ignore_ascii_case(b"script")
        || name.eq_ignore_ascii_case(b"textarea")
        || name.eq_ignore_ascii_case(b"title")
        || name.eq_ignore_ascii_case(b"xmp")
        || name.eq_ignore_ascii_case(b"noembed")
        || name.eq_ignore_ascii_case(b"noframes")
        || name.eq_ignore_ascii_case(b"noscript")
        || name.eq_ignore_ascii_case(b"iframe")
        || name.eq_ignore_ascii_case(b"plaintext")
}

/// Document-structure tags that libxml2 HTML4 (`Nokogiri::HTML`) may ignore or merge when
/// encountered after body content has already started.
#[inline]
fn is_html_document_structure_tag(name: &[u8]) -> bool {
    name.eq_ignore_ascii_case(b"html")
        || name.eq_ignore_ascii_case(b"head")
        || name.eq_ignore_ascii_case(b"body")
        || name.eq_ignore_ascii_case(b"frameset")
}

/// Checks if `bytes[tag_start..]` begins with `/<(img|iframe|video|audio|object|embed|script)(>|\s)/i`.
#[inline]
fn matches_media_tag_at(bytes: &[u8], tag_start: usize) -> bool {
    let mut end = tag_start + 1;
    while end < bytes.len() && bytes[end].is_ascii_alphabetic() {
        end += 1;
    }
    if end == tag_start + 1 || end >= bytes.len() {
        return false;
    }
    let delim = bytes[end];
    (delim == b'>' || is_ruby_ascii_whitespace(delim))
        && is_media_tag_name(&bytes[tag_start + 1..end])
}

/// Advances past a well-formed opening or closing HTML tag starting at `bytes[tag_start] == b'<'`.
/// Returns `Some(next_index_after_gt)` or `None` on comments, doctypes, rawtext tags, unquoted
/// attributes, `<` inside quoted attribute values (which could match Ruby's media tag regex),
/// invalid tag delimiters, or malformed markup.
fn skip_simple_html_tag(bytes: &[u8], tag_start: usize) -> Option<usize> {
    let mut i = tag_start + 1;
    let first = *bytes.get(i)?;
    if first == b'!' || first == b'?' {
        return None;
    }
    let is_closing = first == b'/';
    if is_closing {
        i += 1;
    }

    let name_start = i;
    if !bytes.get(i)?.is_ascii_alphabetic() {
        return None;
    }
    i += 1;
    while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'-') {
        i += 1;
    }
    let name = &bytes[name_start..i];
    if is_raw_or_hidden_text_tag(name) {
        return None;
    }

    // Require a valid HTML tag-name delimiter so e.g. `<p.foo>` or `<a:b>` defers to Ruby.
    let delim = *bytes.get(i)?;
    if delim != b'>' && delim != b'/' && !is_html_tag_whitespace(delim) {
        return None;
    }

    if is_closing {
        while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
            i += 1;
        }
        return if bytes.get(i) == Some(&b'>') {
            Some(i + 1)
        } else {
            None
        };
    }

    while i < bytes.len() {
        while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
            i += 1;
        }
        let b = *bytes.get(i)?;
        if b == b'>' {
            return Some(i + 1);
        }
        if b == b'/' {
            return if bytes.get(i + 1) == Some(&b'>') {
                Some(i + 2)
            } else {
                None
            };
        }
        if matches!(b, b'<' | b'=' | b'"' | b'\'') {
            return None;
        }

        // Attribute name
        while i < bytes.len()
            && !is_html_tag_whitespace(bytes[i])
            && !matches!(bytes[i], b'=' | b'>' | b'/' | b'<' | b'"' | b'\'')
        {
            i += 1;
        }
        while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
            i += 1;
        }
        if bytes.get(i) == Some(&b'=') {
            i += 1;
            while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
                i += 1;
            }
            let quote = *bytes.get(i)?;
            if quote != b'"' && quote != b'\'' {
                return None;
            }
            i += 1;
            while i < bytes.len() && bytes[i] != quote {
                if bytes[i] == b'<' {
                    // Defer `<` inside attribute values (e.g. `title="<img src=x>"`),
                    // because Ruby's `legacy_body_has_content?` media-tag regex scans raw HTML.
                    return None;
                }
                i += 1;
            }
            if i >= bytes.len() {
                return None;
            }
            i += 1;
        }
    }
    None
}

/// Tier 2 zero-allocation early-exit kernel matching `Comment#body_has_content`:
/// returns `Some(true)` on the first media tag (`img`, `iframe`, `video`, `audio`, `object`,
/// `embed`, `script`) or definite visible non-whitespace character outside HTML tags,
/// `Some(false)` when the HTML contains only whitespace and non-media tags, and `None` when
/// entities/comments/rawtext/non-ASCII whitespace/BOM/malformed HTML require Ruby's `strip_tags`
/// + `CGI.unescapeHTML`.
pub fn comment_html_has_content(html: &str) -> Option<bool> {
    if html.is_empty() {
        return Some(false);
    }
    if html.starts_with('\u{FEFF}') || html.as_bytes().contains(&0) {
        return None;
    }

    let bytes = html.as_bytes();
    let mut i = 0usize;
    let mut saw_ambiguous_text = false;

    while i < bytes.len() {
        if bytes[i] == b'<' {
            if matches_media_tag_at(bytes, i) {
                return Some(true);
            }
            i = skip_simple_html_tag(bytes, i)?;
        } else {
            let text_end = bytes[i..]
                .iter()
                .position(|&b| b == b'<')
                .map_or(bytes.len(), |rel| i + rel);
            for ch in html[i..text_end].chars() {
                if matches!(ch, ' ' | '\t' | '\n' | '\r' | '\x0C' | '\x0B') {
                    continue;
                }
                // Defer entities (`&`), stray `>`, NUL, BOM, and non-ASCII whitespace (e.g.
                // U+00A0 NBSP which `Rails::HTML5::FullSanitizer` serializes as `&nbsp;`).
                if ch == '&' || ch == '>' || ch == '\0' || ch == '\u{FEFF}' || ch.is_whitespace() {
                    saw_ambiguous_text = true;
                    break;
                }
                return Some(true);
            }
            i = text_end;
        }
    }

    if saw_ambiguous_text {
        None
    } else {
        Some(false)
    }
}

/// Returns true if `html` contains any numeric/hex character reference (`&#...`) other than
/// `&#39;` (the apostrophe escape emitted in code spans).
#[inline]
fn has_non_apostrophe_numeric_entity(html: &str) -> bool {
    let bytes = html.as_bytes();
    let mut i = 0usize;
    while i + 1 < bytes.len() {
        if let Some(rel) = bytes[i..].windows(2).position(|w| w == b"&#") {
            let pos = i + rel;
            if bytes.get(pos + 2..pos + 5) != Some(b"39;") {
                return true;
            }
            i = pos + 5;
        } else {
            break;
        }
    }
    false
}

/// Parses an opening HTML tag for `count_mentioned_user_links`, returning
/// `Some((next_index_after_gt, has_mentioned_user_class))` or `None` on comments, doctypes,
/// rawtext/RCDATA elements, unquoted attributes, duplicate `class` attributes, or entities inside
/// `class`.
fn parse_tag_for_mentioned_user_class(html: &str, tag_start: usize) -> Option<(usize, bool)> {
    let bytes = html.as_bytes();
    let mut i = tag_start + 1;
    let first = *bytes.get(i)?;
    if first == b'!' || first == b'?' {
        return None;
    }

    if first == b'/' {
        i += 1;
        if !bytes.get(i)?.is_ascii_alphabetic() {
            return None;
        }
        i += 1;
        while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'-') {
            i += 1;
        }
        while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
            i += 1;
        }
        return if bytes.get(i) == Some(&b'>') {
            Some((i + 1, false))
        } else {
            None
        };
    }

    let name_start = i;
    if !first.is_ascii_alphabetic() {
        return None;
    }
    i += 1;
    while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'-') {
        i += 1;
    }
    let tag_name = &bytes[name_start..i];
    if is_raw_or_hidden_text_tag(tag_name) || is_html_document_structure_tag(tag_name) {
        return None;
    }

    // Require a valid HTML tag-name delimiter so e.g. `<a.foo>` or `<a\x0Bclass=...>` defers.
    let delim = *bytes.get(i)?;
    if delim != b'>' && delim != b'/' && !is_html_tag_whitespace(delim) {
        return None;
    }

    let mut seen_class = false;
    let mut matched = false;

    while i < bytes.len() {
        while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
            i += 1;
        }
        let b = *bytes.get(i)?;
        if b == b'>' {
            return Some((i + 1, matched));
        }
        if b == b'/' {
            return if bytes.get(i + 1) == Some(&b'>') {
                Some((i + 2, matched))
            } else {
                None
            };
        }
        if b == b'<' || b == b'=' || b == b'"' || b == b'\'' {
            return None;
        }

        // Parse attribute name
        let attr_start = i;
        while i < bytes.len()
            && !is_html_tag_whitespace(bytes[i])
            && !matches!(bytes[i], b'=' | b'>' | b'/' | b'<' | b'"' | b'\'')
        {
            i += 1;
        }
        let attr_name = &bytes[attr_start..i];
        let is_class_attr = attr_name.eq_ignore_ascii_case(b"class");

        while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
            i += 1;
        }

        if bytes.get(i) == Some(&b'=') {
            i += 1;
            while i < bytes.len() && is_html_tag_whitespace(bytes[i]) {
                i += 1;
            }
            let quote = *bytes.get(i)?;
            if quote != b'"' && quote != b'\'' {
                // Defer unquoted attribute values to Nokogiri.
                return None;
            }
            i += 1;
            let val_start = i;
            while i < bytes.len() && bytes[i] != quote {
                i += 1;
            }
            if i >= bytes.len() {
                return None;
            }
            let val_end = i;
            i += 1;

            if is_class_attr {
                if seen_class {
                    return None;
                }
                seen_class = true;
                let class_val = &html[val_start..val_end];
                if class_val.contains(['&', '\x0B', '\x0C']) {
                    return None;
                }
                // Match libxml2 XPath `normalize-space(@class)` delimiters (XML whitespace only).
                if class_val
                    .split([' ', '\t', '\n', '\r'])
                    .any(|tok| tok == "mentioned-user")
                {
                    matched = true;
                }
            }
        } else if is_class_attr {
            if seen_class {
                return None;
            }
            seen_class = true;
        }
    }

    None
}

/// Tier 2 zero-allocation kernel matching `Nokogiri::HTML(html).css(".mentioned-user").size`,
/// used by both `Article#user_mentions_in_markdown` and `Comment#mentioned_user_link_count`.
///
/// Fast-exits with `Some(0)` when neither `"mentioned-user"` nor a non-apostrophe numeric
/// character reference appears in `html`. Returns `None` on comments, rawtext elements,
/// document-structure tags, entity-encoded `class` attributes, NUL bytes, or malformed tags so
/// Ruby falls back to Nokogiri.
pub fn count_mentioned_user_links(html: &str) -> Option<usize> {
    if html.is_empty() {
        return Some(0);
    }
    if html.as_bytes().contains(&0) {
        return None;
    }
    if !html.contains("mentioned-user") {
        return if has_non_apostrophe_numeric_entity(html) {
            None
        } else {
            Some(0)
        };
    }

    let bytes = html.as_bytes();
    let mut i = 0usize;
    let mut count = 0usize;

    while i < bytes.len() {
        if bytes[i] == b'<' {
            let (next_i, matched) = parse_tag_for_mentioned_user_class(html, i)?;
            if matched {
                count += 1;
            }
            i = next_i;
        } else {
            i = bytes[i..]
                .iter()
                .position(|&b| b == b'<')
                .map_or(bytes.len(), |rel| i + rel);
        }
    }

    Some(count)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shorten_url_text_strips_schemes_www_and_truncates() {
        assert_eq!(
            shorten_comment_url_text("https://www.example.com/path"),
            "example.com/path"
        );
        assert_eq!(
            shorten_comment_url_text("http://example.com/path"),
            "example.com/path"
        );
        let long = format!("https://longurl.com/{}?{}", "x".repeat(50), "y".repeat(50));
        let shortened = shorten_comment_url_text(&long);
        assert_eq!(shortened.chars().count(), 37);
        assert!(shortened.ends_with("..."));
        assert!(shortened.starts_with("longurl.com/"));
    }

    #[test]
    fn shorten_url_text_preserves_strings_with_spaces_and_unicode() {
        let with_space = format!("Does not strip out text without urls {}", "x".repeat(80));
        assert_eq!(shorten_comment_url_text(&with_space), with_space);
        assert!(matches!(
            shorten_comment_url_text(&with_space),
            Cow::Borrowed(_)
        ));

        let unicode_long = format!("{}😀bbbbb", "a".repeat(34));
        assert_eq!(
            shorten_comment_url_text(&unicode_long),
            format!("{}...", "a".repeat(34))
        );
    }

    #[test]
    fn shorten_url_text_matches_ruby_www_dot_regex() {
        assert_eq!(
            shorten_comment_url_text("wwwXwww.example.com"),
            "www.example.com"
        );
        assert_eq!(
            shorten_comment_url_text("https://www\nwww.example.com"),
            "www\nexample.com"
        );
    }

    #[test]
    fn shorten_comment_urls_fast_path_and_formatting() {
        let plain = "<p>Hello world without any links!</p>\n";
        let res = shorten_comment_urls(plain).unwrap();
        assert!(matches!(res, Cow::Borrowed(_)));
        assert_eq!(res, plain);

        let long_url = format!("https://longurl.com/{}", "x".repeat(60));
        let html = format!(
            "<p>Check <a href=\"{long_url}\" rel=\"nofollow\"><strong>{long_url}</strong></a></p>"
        );
        let out = shorten_comment_urls(&html).unwrap();
        assert!(out.contains("<strong>longurl.com/xxxxxxxxxxxxxxxxxxxxxx...</strong>"));
        assert!(out.contains(&format!("href=\"{long_url}\"")));
    }

    #[test]
    fn shorten_comment_urls_skips_img_anchors_and_defers_non_canonical() {
        let img_html = "<p><a href=\"https://example.com\"><img src=\"https://example.com/a.png\" alt=\"a\"></a></p>";
        let res = shorten_comment_urls(img_html).unwrap();
        assert!(matches!(res, Cow::Borrowed(_)));

        assert!(shorten_comment_urls(
            "<p><a href='https://example.com'>https://example.com</a></p>"
        )
        .is_none());
        assert!(shorten_comment_urls("<p>unclosed").is_none());

        // Backslash-containing labels must defer even when shortening changes nothing
        // or when the label spans multiple lines (Ruby `String#sub` interprets `\` escapes).
        assert!(shorten_comment_urls("<p><a href=\"/x\">a\\\\b</a></p>").is_none());
        assert!(shorten_comment_urls("<p><a href=\"/x\">a\\\\b\nc</a></p>").is_none());

        // Ordinary short labels stay on the zero-allocation borrowed fast path.
        let short_label = "<p><a href=\"/x\">short label</a></p>";
        let short_res = shorten_comment_urls(short_label).unwrap();
        assert!(matches!(short_res, Cow::Borrowed(_)));
        assert_eq!(short_res, short_label);
    }

    #[test]
    fn comment_html_has_content_checks_text_and_media() {
        assert_eq!(comment_html_has_content(""), Some(false));
        assert_eq!(comment_html_has_content("<p>   </p>"), Some(false));
        assert_eq!(comment_html_has_content("<hr>"), Some(false));
        assert_eq!(
            comment_html_has_content("<p><strong> </strong></p>"),
            Some(false)
        );
        assert_eq!(comment_html_has_content("<p>Hello world</p>"), Some(true));
        assert_eq!(
            comment_html_has_content("<p><img src=\"x.png\"></p>"),
            Some(true)
        );
        assert_eq!(
            comment_html_has_content("<p><IFRAME src=\"x\"></IFRAME></p>"),
            Some(true)
        );
        assert_eq!(comment_html_has_content("<p>&nbsp;</p>"), None);
        assert_eq!(comment_html_has_content("<style>body{}</style>"), None);
        assert_eq!(comment_html_has_content("<!-- hi -->"), None);
    }

    #[test]
    fn count_mentioned_user_links_handles_fast_exit_and_tags() {
        assert_eq!(count_mentioned_user_links(""), Some(0));
        assert_eq!(
            count_mentioned_user_links("<p>No mentions, don&#39;t parse!</p>"),
            Some(0)
        );
        assert_eq!(
            count_mentioned_user_links(
                "<p>Hi <a class=\"mentioned-user\" href=\"/alice\">@alice</a> and <a class='foo mentioned-user bar' href='/bob'>@bob</a></p>"
            ),
            Some(2)
        );
        assert_eq!(
            count_mentioned_user_links("<p>Literal text mentioned-user without class</p>"),
            Some(0)
        );
        assert_eq!(
            count_mentioned_user_links("<a class=\"mentioned&#45;user\" href=\"/x\">@x</a>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<!-- <a class=\"mentioned-user\"></a> -->"),
            None
        );
    }

    #[test]
    fn defers_unicode_whitespace_bom_attr_lt_formfeed_vtab_and_doc_tags() {
        // `comment_html_has_content` edge cases
        assert_eq!(comment_html_has_content("<p>\u{00A0}</p>"), None);
        assert_eq!(comment_html_has_content("\u{FEFF}<p></p>"), None);
        assert_eq!(
            comment_html_has_content("<p title=\"<img src=x>\"></p>"),
            None
        );
        assert_eq!(comment_html_has_content("<p a=1\"b>hi<p c=2\">"), None);
        assert_eq!(comment_html_has_content("<p.foo></p.foo>"), None);
        // Visible text after NBSP still short-circuits to Some(true)
        assert_eq!(
            comment_html_has_content("<p>\u{00A0}</p><p>Hi</p>"),
            Some(true)
        );

        // `count_mentioned_user_links` edge cases
        assert_eq!(
            count_mentioned_user_links("<a class=\"foo\x0Cmentioned-user\">x</a>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<a\x0Bclass=\"mentioned-user\">x</a>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<a.foo class=\"mentioned-user\">x</a.foo>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<p>x</p><body class=\"mentioned-user\">y</body>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<p>x</p><html class=\"mentioned-user\">y</html>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<p>x</p><head class=\"mentioned-user\"></head>"),
            None
        );
        assert_eq!(
            count_mentioned_user_links("<a class=\"mentioned-user\0\">x</a>"),
            None
        );
    }
}
