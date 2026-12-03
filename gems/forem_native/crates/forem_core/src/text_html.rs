//! Single-pass HTML formatting & sanitization kernels for Forem's profile sidebars,
//! event descriptions, and comment notification emails.
//!
//! Provides two tiers of composable kernels built on [`crate::rendered_markdown_sanitize`]
//! and [`crate::rss_sanitize`]:
//! - **Tier 1** [`simple_format_html`]: matches Rails 8 `ActionView::Helpers::TextHelper#simple_format`
//!   (with default `sanitize: true`, `wrapper_tag: "p"`, empty `html_options`).
//! - **Tier 2** fused zero-Nokogiri pipeline kernels:
//!   - [`sanitized_sidebar`]: fuses `simple_format(text)` + `sanitize(..., tags: SIDEBAR)` into a
//!     single pass (eliminating TWO `Loofah`/`Nokogiri::HTML5` DOM parses per profile sidebar field).
//!   - [`sanitize_comment_email`]: matches `ApplicationController.helpers.sanitize(html, scrubber: CommentEmailScrubber.new)`
//!     with O(1) stack-based bottom-up empty-element pruning and `<script>` subtree removal.
//!
//! Every kernel enforces a strict HTML5 fast-path domain and returns `None` on any
//! out-of-domain construct so Ruby callers transparently fall back to Rails/Loofah.

use crate::rendered_markdown_sanitize::sanitize_html_allowlist;
use crate::rss_sanitize::{
    check_fast_path_uri, closes_open_paragraph, decode_attr_value, has_duplicate_attrs,
    has_open_in_dl_scope, has_open_in_list_scope, has_open_p_in_scope, is_deferred_special_tag,
    is_foreign_breakout_tag, is_heading_tag, is_html_space, is_tag_name_start, is_void_html_tag,
    parse_comment, parse_end_tag, parse_start_tag, push_html5_attr_char, text_is_whitespace_only,
    validate_table_open, write_sanitized_text, OpenFrame, MAX_NESTING_DEPTH,
};
use std::borrow::Cow;

/// Sorted default allowed tags from `Rails::HTML5::SafeListSanitizer.allowed_tags`.
const DEFAULT_SAFE_LIST_TAGS: [&str; 43] = [
    "a",
    "abbr",
    "acronym",
    "address",
    "b",
    "big",
    "blockquote",
    "br",
    "cite",
    "code",
    "dd",
    "del",
    "dfn",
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
    "hr",
    "i",
    "img",
    "ins",
    "kbd",
    "li",
    "mark",
    "ol",
    "p",
    "pre",
    "samp",
    "small",
    "span",
    "strong",
    "sub",
    "sup",
    "time",
    "tt",
    "ul",
    "var",
];

/// Sorted default allowed attributes from `Rails::HTML5::SafeListSanitizer.allowed_attributes`.
const DEFAULT_SAFE_LIST_ATTRS: [&str; 13] = [
    "abbr", "alt", "cite", "class", "datetime", "height", "href", "lang", "name", "src", "title",
    "width", "xml:lang",
];

/// Sorted allowed tags from `MarkdownProcessor::AllowedTags::SIDEBAR`.
const SIDEBAR_ALLOWED_TAGS: [&str; 8] = ["b", "br", "em", "i", "p", "strike", "strong", "u"];

/// Sorted allowed tags from `MarkdownProcessor::AllowedTags::EMAIL_COMMENT`.
const EMAIL_COMMENT_ALLOWED_TAGS: [&str; 5] = ["a", "em", "p", "span", "strong"];

/// Returns `true` when `bytes` cannot be modified or deferred by HTML5 sanitization
/// (other than `\r\n`/`\r` line-ending normalization, which [`format_paragraphs`] performs).
#[inline]
fn is_plain_text_fast_path(bytes: &[u8]) -> bool {
    !bytes
        .iter()
        .any(|&b| matches!(b, b'<' | b'>' | b'&' | 0 | 0xC2 | 0xEF))
}

/// Matches ActiveSupport `String#blank?` (`/\A[[:space:]]*\z/`).
#[inline]
fn is_blank(s: &str) -> bool {
    s.is_empty() || s.chars().all(char::is_whitespace)
}

/// Normalizes `\r\n` and lone `\r` to `\n`, borrowing when no `\r` is present.
fn normalize_newlines(text: &str) -> Cow<'_, str> {
    let bytes = text.as_bytes();
    if !bytes.contains(&b'\r') {
        return Cow::Borrowed(text);
    }
    let mut out = String::with_capacity(bytes.len());
    let mut i = 0;
    let mut chunk_start = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            out.push_str(&text[chunk_start..i]);
            out.push('\n');
            if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                i += 2;
            } else {
                i += 1;
            }
            chunk_start = i;
        } else {
            i += 1;
        }
    }
    out.push_str(&text[chunk_start..]);
    Cow::Owned(out)
}

/// Formats `text` into `<p>...</p>` paragraphs joined by `\n\n`, inserting `br_tag` after
/// single internal newlines (`gsub(/([^\n]\n)(?=[^\n])/, '\1' + br_tag)`), matching
/// `ActionView::Helpers::TextHelper#simple_format` + `#split_paragraphs`.
fn format_paragraphs(text: &str, br_tag: &str) -> String {
    if is_blank(text) {
        return String::from("<p></p>");
    }

    let normalized = normalize_newlines(text);
    let src = normalized.as_ref();
    let bytes = src.as_bytes();
    let len = bytes.len();

    // Collect paragraph slices matching Ruby's `src.split(/\n\n+/)` (limit = 0 drops trailing empty strings).
    let mut paragraphs: Vec<&str> = Vec::with_capacity(4);
    let mut seg_start = 0;
    let mut i = 0;
    while i < len {
        if bytes[i] == b'\n' && i + 1 < len && bytes[i + 1] == b'\n' {
            paragraphs.push(&src[seg_start..i]);
            i += 2;
            while i < len && bytes[i] == b'\n' {
                i += 1;
            }
            seg_start = i;
        } else {
            i += 1;
        }
    }
    if seg_start <= len {
        paragraphs.push(&src[seg_start..len]);
    }
    while paragraphs.last() == Some(&"") {
        paragraphs.pop();
    }

    if paragraphs.is_empty() {
        return String::from("<p></p>");
    }

    let mut out = String::with_capacity(len + paragraphs.len() * 12);
    for (idx, para) in paragraphs.iter().enumerate() {
        if idx > 0 {
            out.push_str("\n\n");
        }
        out.push_str("<p>");
        let pbytes = para.as_bytes();
        let plen = pbytes.len();
        let mut pstart = 0;
        let mut j = 0;
        while j < plen {
            if pbytes[j] == b'\n' && j > 0 && pbytes[j - 1] != b'\n' && j + 1 < plen {
                // Inside a split(/\n\n+/) segment, pbytes[j + 1] cannot be b'\n',
                // so `([^\n]\n)(?=[^\n])` matches whenever 0 < j < plen - 1.
                out.push_str(&para[pstart..=j]);
                out.push_str(br_tag);
                j += 1;
                pstart = j;
            } else {
                j += 1;
            }
        }
        out.push_str(&para[pstart..]);
        out.push_str("</p>");
    }

    out
}

/// Tier 1 primitive: matches Rails 8 `ActionView::Helpers::TextHelper#simple_format(text)`
/// (default `sanitize: true`, `wrapper_tag: "p"`, empty `html_options`).
///
/// Returns `None` if HTML5 sanitization defers an out-of-domain construct to Ruby.
pub fn simple_format_html(text: &str) -> Option<String> {
    if is_plain_text_fast_path(text.as_bytes()) {
        return Some(format_paragraphs(text, "<br />"));
    }

    let sanitized =
        sanitize_html_allowlist(text, &DEFAULT_SAFE_LIST_TAGS, &DEFAULT_SAFE_LIST_ATTRS)?;
    Some(format_paragraphs(&sanitized, "<br />"))
}

/// Tier 2 fused kernel: matches
/// `ActionController::Base.helpers.sanitize(simple_format(text), tags: MarkdownProcessor::AllowedTags::SIDEBAR)`.
///
/// For plain text (99%+ of user/organization profile sidebar fields), runs in a single pass
/// with a single output allocation and zero HTML DOM parsing. For HTML-containing inputs,
/// composes [`simple_format_html`] + [`sanitize_html_allowlist`] in pure Rust and returns
/// `None` on any HTML5 edge case so Ruby transparently falls back to Loofah.
pub fn sanitized_sidebar(text: &str) -> Option<String> {
    if is_plain_text_fast_path(text.as_bytes()) {
        // HTML5 `sanitize` serializes `<br />` emitted by `simple_format` as `<br>`.
        return Some(format_paragraphs(text, "<br>"));
    }

    let formatted = simple_format_html(text)?;
    sanitize_html_allowlist(&formatted, &SIDEBAR_ALLOWED_TAGS, &DEFAULT_SAFE_LIST_ATTRS)
}

/// Stack frame for [`sanitize_comment_email`], tracking output byte offsets so empty
/// allowed elements can be pruned bottom-up in O(1) via `out.truncate(start_out_pos)`.
struct EmailOpenFrame {
    tag: String,
    emitted: bool,
    start_out_pos: usize,
    content_start_pos: usize,
}

/// Advances past a `<script ...>...</script>` subtree in raw-text mode.
/// Returns `None` if unclosed or if `<!--` / `<script` appears inside the body
/// (deferring HTML5 script-data-escaped-state subtleties to Ruby).
fn skip_script_element(bytes: &[u8], body_start: usize) -> Option<usize> {
    let len = bytes.len();
    let mut i = body_start;
    while i < len {
        if bytes[i] == b'<' {
            // Defer HTML5 script-data-escaped-state (`<!--` or nested `<script`).
            if i + 3 < len && &bytes[i..i + 4] == b"<!--" {
                return None;
            }
            if i + 7 <= len && bytes[i + 1..i + 7].eq_ignore_ascii_case(b"script") {
                return None;
            }
            if i + 8 <= len
                && bytes[i + 1] == b'/'
                && bytes[i + 2..i + 8].eq_ignore_ascii_case(b"script")
            {
                let mut k = i + 8;
                if k < len && (bytes[k] == b'>' || is_html_space(bytes[k]) || bytes[k] == b'/') {
                    while k < len && is_html_space(bytes[k]) {
                        k += 1;
                    }
                    if k < len && bytes[k] == b'>' {
                        return Some(k + 1);
                    }
                    return None;
                }
            }
        }
        i += 1;
    }
    None
}

/// Tier 2 single-pass HTML5 sanitizer matching
/// `ApplicationController.helpers.sanitize(html, scrubber: CommentEmailScrubber.new)`.
///
/// Enforces:
/// - Allowed tags: `a`, `em`, `p`, `span`, `strong` (ONLY when they have non-empty kept children).
/// - Allowed attributes: `href` (URI-scrubbed via `check_fast_path_uri`).
/// - `<script>` elements and their entire contents are dropped.
/// - Disallowed elements are unwrapped (children preserved) unless void or `<script>`.
/// - Returns `None` on out-of-domain HTML5 constructs so Ruby falls back to `CommentEmailScrubber`.
pub fn sanitize_comment_email(html: &str) -> Option<String> {
    let bytes = html.as_bytes();
    if bytes.is_empty() {
        return Some(String::new());
    }
    if bytes.contains(&0) || bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return None;
    }

    let mut out = String::with_capacity(bytes.len());
    let mut stack: Vec<EmailOpenFrame> = Vec::with_capacity(16);
    // Parallel lightweight OpenFrame stack for reusing rss_sanitize scope validators.
    let mut scope_stack: Vec<OpenFrame> = Vec::with_capacity(16);
    let mut strip_pre_nl = false;
    let mut i = 0;
    let len = bytes.len();

    while i < len {
        let next_lt = bytes[i..].iter().position(|&b| b == b'<').map(|p| i + p);
        let text_end = next_lt.unwrap_or(len);

        if text_end > i {
            let text = &html[i..text_end];
            if let Some(top) = scope_stack.last() {
                if matches!(
                    top.tag.as_str(),
                    "table" | "colgroup" | "thead" | "tbody" | "tfoot" | "tr"
                ) && !text_is_whitespace_only(text)
                {
                    return None;
                }
            }
            write_sanitized_text(text, &mut out, strip_pre_nl)?;
            i = text_end;
            if i >= len {
                break;
            }
        }

        if i + 1 >= len {
            return None;
        }

        let b1 = bytes[i + 1];
        if b1 == b'!' {
            if i + 3 < len && bytes[i + 2] == b'-' && bytes[i + 3] == b'-' {
                i = parse_comment(bytes, i)?;
                strip_pre_nl = false;
                continue;
            }
            return None;
        }
        if b1 == b'?' {
            return None;
        }

        if b1 == b'/' {
            let (end_name_raw, next_i) = parse_end_tag(html, i)?;
            let end_name = end_name_raw.to_ascii_lowercase();
            let frame = stack.pop()?;
            let _ = scope_stack.pop()?;
            if frame.tag != end_name {
                return None;
            }
            if frame.emitted {
                if out.len() == frame.content_start_pos {
                    // Bottom-up empty-element pruning: matches `allowed_node?` checking `node.children.present?`.
                    out.truncate(frame.start_out_pos);
                } else {
                    out.push_str("</");
                    out.push_str(&frame.tag);
                    out.push('>');
                }
            }
            i = next_i;
            strip_pre_nl = false;
            continue;
        }

        if !is_tag_name_start(b1) {
            return None;
        }

        let tag = parse_start_tag(html, i)?;
        let next_i = tag.end_pos;
        let name = tag.name_lower.as_str();

        // Fast-path `<script>...</script>` removal (drops tag AND contents).
        if name == "script" {
            if tag.self_closing {
                return None;
            }
            i = skip_script_element(bytes, next_i)?;
            strip_pre_nl = false;
            continue;
        }

        if matches!(name, "svg" | "math" | "iframe") || is_deferred_special_tag(name) {
            return None;
        }

        // Reject implicit HTML5 auto-closure & foster-parenting cases.
        if closes_open_paragraph(name) && has_open_p_in_scope(&scope_stack) {
            return None;
        }
        if name == "li" && has_open_in_list_scope(&scope_stack, "li") {
            return None;
        }
        if matches!(name, "dd" | "dt") && has_open_in_dl_scope(&scope_stack) {
            return None;
        }
        if is_heading_tag(name) && scope_stack.last().is_some_and(|f| is_heading_tag(&f.tag)) {
            return None;
        }
        if matches!(name, "a" | "button") && scope_stack.iter().any(|f| f.tag == name) {
            return None;
        }
        if !validate_table_open(&scope_stack, name) {
            return None;
        }
        if is_foreign_breakout_tag(name) && scope_stack.iter().any(|f| f.tag == "table") {
            return None;
        }
        if has_duplicate_attrs(&tag.attrs) {
            return None;
        }

        if is_void_html_tag(name) {
            // None of EMAIL_COMMENT_ALLOWED_TAGS are void tags; void tags have no children and are dropped.
            i = next_i;
            strip_pre_nl = false;
            continue;
        }

        if stack.len() >= MAX_NESTING_DEPTH {
            return None;
        }

        let allowed = EMAIL_COMMENT_ALLOWED_TAGS.binary_search(&name).is_ok();
        let start_out_pos = out.len();
        if allowed {
            out.push('<');
            out.push_str(name);
            for attr in &tag.attrs {
                if attr.name_lower != "href" {
                    continue;
                }
                let decoded = decode_attr_value(attr.raw_value)?;
                if check_fast_path_uri("href", &decoded, false)? {
                    out.push_str(" href=\"");
                    for ch in decoded.chars() {
                        push_html5_attr_char(&mut out, ch);
                    }
                    out.push('"');
                }
            }
            out.push('>');
        }
        let content_start_pos = out.len();

        strip_pre_nl = matches!(name, "pre" | "listing");
        stack.push(EmailOpenFrame {
            tag: tag.name_lower.clone(),
            emitted: allowed,
            start_out_pos,
            content_start_pos,
        });
        scope_stack.push(OpenFrame::new(tag.name_lower, allowed, false, false));
        i = next_i;
    }

    if !stack.is_empty() {
        return None;
    }

    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn simple_format_plain_text_cases() {
        assert_eq!(simple_format_html(""), Some("<p></p>".to_string()));
        assert_eq!(simple_format_html("   \t\n  "), Some("<p></p>".to_string()));
        assert_eq!(
            simple_format_html("Hello world"),
            Some("<p>Hello world</p>".to_string())
        );
        assert_eq!(
            simple_format_html("Line 1\nLine 2"),
            Some("<p>Line 1\n<br />Line 2</p>".to_string())
        );
        assert_eq!(
            simple_format_html("Para 1\n\nPara 2"),
            Some("<p>Para 1</p>\n\n<p>Para 2</p>".to_string())
        );
        assert_eq!(
            simple_format_html("Line 1\r\nLine 2\r\n\r\nPara 2"),
            Some("<p>Line 1\n<br />Line 2</p>\n\n<p>Para 2</p>".to_string())
        );
        assert_eq!(
            simple_format_html("\nLeading"),
            Some("<p>\nLeading</p>".to_string())
        );
        assert_eq!(
            simple_format_html("Trailing\n"),
            Some("<p>Trailing\n</p>".to_string())
        );
        assert_eq!(
            simple_format_html("A\n\n\nB"),
            Some("<p>A</p>\n\n<p>B</p>".to_string())
        );
        assert_eq!(simple_format_html("A\n\n"), Some("<p>A</p>".to_string()));
        assert_eq!(
            simple_format_html("\n\nA"),
            Some("<p></p>\n\n<p>A</p>".to_string())
        );
    }

    #[test]
    fn simple_format_and_sidebar_html_cases() {
        assert_eq!(
            sanitized_sidebar("Line 1\nLine 2"),
            Some("<p>Line 1\n<br>Line 2</p>".to_string())
        );
        assert_eq!(
            sanitized_sidebar("Hello <b>bold</b> and <a href=\"https://dev.to\">link</a>"),
            Some("<p>Hello <b>bold</b> and link</p>".to_string())
        );
        assert_eq!(
            sanitized_sidebar("a\u{00A0}b"),
            Some("<p>a&nbsp;b</p>".to_string())
        );
        assert_eq!(
            sanitized_sidebar("\u{00A0}"),
            Some("<p>&nbsp;</p>".to_string())
        );
        // Nested <p> or split inline tags defer to Ruby's HTML5 tree builder.
        assert_eq!(sanitized_sidebar("<p>Nested</p>"), None);
        assert_eq!(sanitized_sidebar("<b>Bold\n\nSplit</b>"), None);
    }

    #[test]
    fn sanitize_comment_email_cases() {
        assert_eq!(
            sanitize_comment_email(
                "<p>Hello <strong>world</strong> and <a href=\"https://dev.to\">link</a></p>"
            ),
            Some(
                "<p>Hello <strong>world</strong> and <a href=\"https://dev.to\">link</a></p>"
                    .to_string()
            )
        );
        assert_eq!(
            sanitize_comment_email("<p>Hello</p><script>alert(1)</script>"),
            Some("<p>Hello</p>".to_string())
        );
        assert_eq!(sanitize_comment_email("<p></p>"), Some(String::new()));
        assert_eq!(
            sanitize_comment_email("<p>   </p>"),
            Some("<p>   </p>".to_string())
        );
        assert_eq!(
            sanitize_comment_email("<p><strong></strong></p>"),
            Some(String::new())
        );
        assert_eq!(
            sanitize_comment_email("<p><strong></strong>text</p>"),
            Some("<p>text</p>".to_string())
        );
        assert_eq!(
            sanitize_comment_email("<p><script>alert(1)</script></p>"),
            Some(String::new())
        );
        assert_eq!(
            sanitize_comment_email("<p><img src=\"x.png\"></p>"),
            Some(String::new())
        );
        assert_eq!(
            sanitize_comment_email("<p><span><!-- comment --></span></p>"),
            Some(String::new())
        );
        // Unsafe URI schemes defer cleanly to Loofah/Ruby.
        assert_eq!(
            sanitize_comment_email("<p><a href=\"javascript:alert(1)\">bad</a></p>"),
            None
        );
        assert_eq!(
            sanitize_comment_email(
                "<p><a href=\"https://dev.to\" class=\"foo\" target=\"_blank\">good</a></p>"
            ),
            Some("<p><a href=\"https://dev.to\">good</a></p>".to_string())
        );
        assert_eq!(
            sanitize_comment_email("<pre><code>const x = 1;</code></pre>"),
            Some("const x = 1;".to_string())
        );
        // Unclosed script, style, or HTML5 RAWTEXT iframe defers to Ruby.
        assert_eq!(sanitize_comment_email("<script>alert(1)"), None);
        assert_eq!(
            sanitize_comment_email("<style>body{color:red}</style><p>Hi</p>"),
            None
        );
        assert_eq!(
            sanitize_comment_email("<iframe><a href=\"https://evil.example\">click</a></iframe>"),
            None
        );
        assert_eq!(
            sanitize_comment_email("<iframe><script>alert(1)</script></iframe>"),
            None
        );
        assert_eq!(sanitize_comment_email("<p><iframe></iframe></p>"), None);
    }
}
