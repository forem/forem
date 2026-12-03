//! Pure-Rust fast paths for `Pages::EmbedHtmlWrapper`.
//!
//! Provides Tier 1 composable primitives (`clean_raw_string`, `is_unsafe_uri_scheme`,
//! `is_unsafe_link_href`, `validate_complexity`) and the Tier 2 single-pass
//! HTML5 sanitizer and document wrapper (`sanitize_and_wrap`).
//!
//! Strict fast-path domain: returns `None` whenever the input contains ambiguous
//! HTML5 tree-construction constructs (unclosed or mismatched tags, foreign `<svg>`/`<math>`,
//! `<table>` implicit `<tbody>`, `<p>` containing block elements, `<noscript>`/`<template>`,
//! non-trivial HTML entities, duplicate attributes, or `<!--` inside rawtext) so the
//! Ruby caller transparently falls back to `Nokogiri::HTML5.parse`.

use std::borrow::Cow;
use std::collections::HashSet;

/// Matches Nokogiri 1.19 / Gumbo `DEFAULT_MAX_ATTRIBUTES` per-element limit.
const MAX_ATTRIBUTES_PER_ELEMENT: usize = 400;

const DANGEROUS_ELEMENTS: &[&str] = &["base", "iframe", "portal", "object", "embed", "applet"];

const DANGEROUS_META_HTTP_EQUIV: &[&str] = &[
    "refresh",
    "set-cookie",
    "content-security-policy",
    "x-frame-options",
    "location",
    "window-target",
];

const DISALLOWED_META_NAMES: &[&str] = &["referrer", "viewport"];
const DISALLOWED_FORM_TARGETS: &[&str] = &["_top", "_parent"];
const DISALLOWED_LINK_RELS: &[&str] = &["dns-prefetch", "preconnect", "prefetch", "prerender"];
const ALLOWED_LINK_SCHEMES: &[&str] = &["http", "https", "mailto"];

/// HTML5 void elements that have no closing tag and cannot contain children.
const VOID_ELEMENTS: &[&str] = &[
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source",
    "track", "wbr",
];

/// Elements whose contents are parsed as raw text (no child tags or entity decoding).
const RAWTEXT_ELEMENTS: &[&str] = &["script", "style", "iframe"];

/// Elements whose contents are parsed as RCDATA (no child tags, basic text escaping).
const RCDATA_ELEMENTS: &[&str] = &["title", "textarea"];

/// Elements that trigger complex HTML5 tree-construction rules (foreign content,
/// foster parenting, implicit `<tbody>`, rawtext quirks, or template inertness).
const DEFER_ELEMENTS: &[&str] = &[
    "svg",
    "math",
    "table",
    "thead",
    "tbody",
    "tfoot",
    "tr",
    "td",
    "th",
    "colgroup",
    "col",
    "caption",
    "noscript",
    "template",
    "plaintext",
    "xmp",
    "listing",
    "noembed",
    "noframes",
    "frame",
    "frameset",
    "select",
    "option",
    "optgroup",
    "isindex",
    "marquee",
    "keygen",
    "image",
    "bgsound",
    "basefont",
];

/// Block elements that implicitly close an open `<p>` in HTML5.
const P_CLOSING_ELEMENTS: &[&str] = &[
    "address",
    "article",
    "aside",
    "blockquote",
    "center",
    "details",
    "dialog",
    "dd",
    "dir",
    "div",
    "dl",
    "dt",
    "fieldset",
    "figcaption",
    "figure",
    "footer",
    "form",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "header",
    "hgroup",
    "hr",
    "li",
    "main",
    "menu",
    "nav",
    "ol",
    "p",
    "pre",
    "search",
    "section",
    "summary",
    "table",
    "ul",
];

/// Elements that HTML5 places into `<head>` when encountered at the start of a fragment.
const HEAD_ONLY_FRAGMENT_ELEMENTS: &[&str] = &["base", "link", "meta", "style", "title", "script"];

/// Result of `validate_complexity`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ComplexityStatus {
    Ok,
    TooDeep,
    TooManyNodes,
}

/// Result of `sanitize_and_wrap`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WrapResult {
    Wrapped(String),
    TooComplex,
}

#[derive(Debug, Clone)]
struct Attr {
    name: String,
    value: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TargetSection {
    Head,
    Body,
}

/// Tier 1 primitive: strips NUL bytes (`\0`) and a leading UTF-8 BOM (`\u{FEFF}`).
/// Returns `Cow::Borrowed` with zero allocations when the input is already clean.
#[must_use]
pub fn clean_raw_string(raw: &str) -> Cow<'_, str> {
    let has_nul = raw.as_bytes().contains(&0);
    if !has_nul {
        return match raw.strip_prefix('\u{FEFF}') {
            Some(stripped) => Cow::Borrowed(stripped),
            None => Cow::Borrowed(raw),
        };
    }

    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        if ch != '\0' {
            out.push(ch);
        }
    }
    if let Some(stripped) = out.strip_prefix('\u{FEFF}') {
        Cow::Owned(stripped.to_owned())
    } else {
        Cow::Owned(out)
    }
}

/// Tier 1 primitive: returns true if `value` starts with an unsafe URI scheme
/// (`javascript:`, `vbscript:`, `data:`, `file:`) ignoring leading ASCII control/space bytes.
#[must_use]
pub fn is_unsafe_uri_scheme(value: &str) -> bool {
    let bytes = value.as_bytes();
    let mut i = 0;
    while i < bytes.len() && bytes[i] <= 0x20 {
        i += 1;
    }
    let rest = &bytes[i..];
    starts_with_ci(rest, b"javascript:")
        || starts_with_ci(rest, b"vbscript:")
        || starts_with_ci(rest, b"data:")
        || starts_with_ci(rest, b"file:")
}

/// Tier 1 primitive: validates an `<a href>` / `<area href>` value identically to
/// `Pages::EmbedHtmlWrapper#sanitize_link_node!`.
/// Returns `true` when the `href` must be removed.
#[must_use]
pub fn is_unsafe_link_href(href: &str) -> bool {
    let trimmed = ruby_strip(href);
    if trimmed.is_empty() || trimmed.starts_with('#') {
        return false;
    }

    // Build normalized scheme prefix ignoring all [\x00-\x20] bytes, up to the first ':'.
    let mut scheme = [0u8; 32];
    let mut scheme_len = 0usize;
    let mut found_colon = false;

    for &b in trimmed.as_bytes() {
        if b <= 0x20 {
            continue;
        }
        if b == b':' {
            found_colon = true;
            break;
        }
        if scheme_len == 0 {
            if !b.is_ascii_alphabetic() {
                // Does not start with an explicit URI scheme (e.g. relative URL "/foo" or "./bar").
                return false;
            }
        } else if !(b.is_ascii_alphanumeric() || b == b'+' || b == b'.' || b == b'-') {
            // Non-scheme character before ':' => relative URL with ':' later in path/query.
            return false;
        }
        if scheme_len < scheme.len() {
            scheme[scheme_len] = b.to_ascii_lowercase();
            scheme_len += 1;
        } else {
            // Scheme longer than 32 bytes cannot be in ALLOWED_LINK_SCHEMES.
            scheme_len = scheme.len() + 1;
        }
    }

    if !found_colon || scheme_len == 0 {
        return false;
    }

    if scheme_len > scheme.len() {
        return true;
    }

    let scheme_str = std::str::from_utf8(&scheme[..scheme_len]).unwrap_or("");
    !ALLOWED_LINK_SCHEMES.contains(&scheme_str)
}

/// Tier 1 primitive: single-pass HTML5 element depth and node-count validator.
///
/// Mirrors `Pages::EmbedHtmlWrapper.validate_complexity(raw_html)` without constructing
/// a `Nokogiri::HTML5` DOM tree. Returns `None` when the input falls outside the strict
/// well-formed fast-path domain so the caller defers to `Nokogiri::HTML5.parse`.
#[must_use]
pub fn validate_complexity(
    raw: &str,
    max_depth: usize,
    max_nodes: usize,
) -> Option<ComplexityStatus> {
    let cleaned = clean_raw_string(raw);
    let normalized = normalize_newlines(skip_parser_bom(&cleaned));
    scan_complexity(normalized.as_ref(), max_depth, max_nodes)
}

/// Tier 2 single-pass pipeline kernel: cleans, validates complexity, sanitizes, and wraps
/// an embed HTML document or fragment into the hardened standards-mode output document.
///
/// Returns `None` on out-of-domain HTML5 inputs so the caller transparently falls back
/// to `Nokogiri::HTML5.parse`.
#[must_use]
pub fn sanitize_and_wrap(
    raw: &str,
    csp_content: &str,
    base_css: &str,
    guard_bootstrap_js: &str,
    max_depth: usize,
    max_nodes: usize,
) -> Option<WrapResult> {
    let cleaned = clean_raw_string(raw);
    let normalized = normalize_newlines(skip_parser_bom(&cleaned));
    let src = normalized.as_ref();

    let mut parser = EmbedHtmlParser::new(src, max_depth, max_nodes);
    match parser.parse_and_sanitize() {
        ParseOutcome::Ok => {
            let output = parser.assemble(csp_content, base_css, guard_bootstrap_js);
            Some(WrapResult::Wrapped(output))
        }
        ParseOutcome::TooComplex => Some(WrapResult::TooComplex),
        ParseOutcome::Defer => None,
    }
}

// Gumbo consumes one additional BOM at parser startup after the wrapper cleans the raw input.
fn skip_parser_bom(cleaned: &str) -> &str {
    cleaned.strip_prefix('\u{FEFF}').unwrap_or(cleaned)
}

fn normalize_newlines(input: &str) -> Cow<'_, str> {
    if !input.as_bytes().contains(&b'\r') {
        return Cow::Borrowed(input);
    }
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            out.push('\n');
            if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                i += 2;
            } else {
                i += 1;
            }
        } else {
            let start = i;
            while i < bytes.len() && bytes[i] != b'\r' {
                i += 1;
            }
            out.push_str(&input[start..i]);
        }
    }
    Cow::Owned(out)
}

#[inline]
fn starts_with_ci(haystack: &[u8], needle_lower: &[u8]) -> bool {
    haystack.len() >= needle_lower.len()
        && haystack[..needle_lower.len()]
            .iter()
            .zip(needle_lower.iter())
            .all(|(a, b)| a.to_ascii_lowercase() == *b)
}

#[inline]
fn is_ascii_html_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0C)
}

#[inline]
fn is_all_ascii_ws(s: &str) -> bool {
    s.bytes().all(is_ascii_html_ws)
}

fn split_leading_ascii_ws(s: &str) -> (&str, &str) {
    let split_at = s
        .bytes()
        .position(|b| !is_ascii_html_ws(b))
        .unwrap_or(s.len());
    (&s[..split_at], &s[split_at..])
}

#[inline]
fn ruby_strip(s: &str) -> &str {
    s.trim_matches(|c| matches!(c, '\0' | ' ' | '\t' | '\n' | '\r' | '\x0B' | '\x0C'))
}

fn ruby_split_whitespace(s: &str) -> impl Iterator<Item = &str> {
    s.split(|c: char| c.is_ascii_whitespace() || c == '\x0B')
        .filter(|token| !token.is_empty())
}

#[inline]
fn is_blank_rails(s: &str) -> bool {
    s.chars().all(char::is_whitespace)
}

#[inline]
fn is_void_element(tag: &str) -> bool {
    VOID_ELEMENTS.contains(&tag)
}

#[inline]
fn is_rawtext_element(tag: &str) -> bool {
    RAWTEXT_ELEMENTS.contains(&tag)
}

#[inline]
fn is_rcdata_element(tag: &str) -> bool {
    RCDATA_ELEMENTS.contains(&tag)
}

#[inline]
fn is_defer_element(tag: &str) -> bool {
    DEFER_ELEMENTS.contains(&tag)
}

#[inline]
fn is_dangerous_element(tag: &str) -> bool {
    DANGEROUS_ELEMENTS.contains(&tag)
}

#[inline]
fn is_p_closing_element(tag: &str) -> bool {
    P_CLOSING_ELEMENTS.contains(&tag)
}

/// Scans a strictly unambiguous HTML5 comment starting at `start` (where `bytes[start..]`
/// begins with `<!--`). Returns `Some(end_exclusive)` immediately after `-->`, or `None`
/// to defer on unclosed comments, abruptly-closed empty comments (`<!-->`, `<!--->`), or
/// incorrectly-closed comments (`--!>` occurring before `-->`).
fn scan_strict_html_comment(bytes: &[u8], start: usize) -> Option<usize> {
    let body_start = start + 4;
    if body_start >= bytes.len() {
        return None;
    }
    if bytes[body_start] == b'>' || bytes[body_start..].starts_with(b"->") {
        return None;
    }
    let end = find_subslice(bytes, body_start, b"-->")?;
    if find_subslice(&bytes[..end], body_start, b"--!>").is_some() {
        return None;
    }
    Some(end + 3)
}

/// Returns true if opening `tag_lower` inside `open_tags` triggers HTML5 implicit closure,
/// adoption agency, or ignored-start-tag rules (open `<p>` + block element, nested `<a>`,
/// nested `<form>`, nested headings, nested `<button>`/`<nobr>`, ruby annotation implied end
/// tags, unclosed sibling `<li>` in list scope, or unclosed `<dt>`/`<dd>` in `<dl>` scope).
fn triggers_html5_implicit_tree_rule<'a, I>(open_tags: I, tag_lower: &str) -> bool
where
    I: DoubleEndedIterator<Item = &'a str> + Clone,
{
    if is_p_closing_element(tag_lower) && open_tags.clone().any(|t| t == "p") {
        return true;
    }
    if tag_lower == "a" && open_tags.clone().any(|t| t == "a") {
        return true;
    }
    if tag_lower == "form" && open_tags.clone().any(|t| t == "form") {
        return true;
    }
    let is_heading = |t: &str| matches!(t, "h1" | "h2" | "h3" | "h4" | "h5" | "h6");
    if is_heading(tag_lower) && open_tags.clone().next_back().is_some_and(is_heading) {
        return true;
    }
    if matches!(tag_lower, "button" | "nobr") && open_tags.clone().any(|t| t == tag_lower) {
        return true;
    }
    if matches!(tag_lower, "rb" | "rt" | "rtc" | "rp")
        && open_tags
            .clone()
            .any(|t| matches!(t, "rb" | "rt" | "rtc" | "rp" | "p" | "dd" | "dt" | "li"))
    {
        return true;
    }
    if tag_lower == "li"
        && open_tags
            .clone()
            .rev()
            .take_while(|t| !matches!(*t, "ul" | "ol" | "menu"))
            .any(|t| t == "li")
    {
        return true;
    }
    if matches!(tag_lower, "dt" | "dd")
        && open_tags
            .rev()
            .take_while(|t| *t != "dl")
            .any(|t| matches!(t, "dt" | "dd"))
    {
        return true;
    }
    false
}

/// Fast complexity-only scanner sharing the same strict well-formed HTML5 domain.
fn scan_complexity(src: &str, max_depth: usize, max_nodes: usize) -> Option<ComplexityStatus> {
    let bytes = src.as_bytes();
    let len = bytes.len();
    let mut pos = 0usize;

    // Base elements: html (1), head (2), body (3).
    let mut node_count: usize = 3;
    let mut seen_html = false;
    let mut seen_head = false;
    let mut seen_body = false;

    // Stack of open user elements (excluding implicit html/head/body).
    // Current DOM depth of an element on this stack is `2 + stack.len()`.
    let mut stack: Vec<String> = Vec::with_capacity(32);
    let mut in_document_shell = false;
    let mut in_head = false;
    let mut in_body = false;

    if max_depth < 2 {
        return Some(ComplexityStatus::TooDeep);
    }

    while pos < len {
        if bytes[pos] != b'<' {
            let next_lt = memchr_lt(bytes, pos);
            pos = next_lt;
            continue;
        }

        // Comment or DOCTYPE or bogus markup
        if pos + 1 < len && bytes[pos + 1] == b'!' {
            if bytes[pos..].starts_with(b"<!--") {
                pos = scan_strict_html_comment(bytes, pos)?;
                continue;
            }
            if starts_with_ci(&bytes[pos..], b"<!doctype") {
                let end = find_byte(bytes, pos + 9, b'>')?;
                pos = end + 1;
                continue;
            }
            return None;
        }

        if pos + 1 < len && bytes[pos + 1] == b'?' {
            return None;
        }

        // Closing tag
        if pos + 1 < len && bytes[pos + 1] == b'/' {
            let (tag_lower, next_pos) = parse_closing_tag(src, pos)?;
            pos = next_pos;

            if is_defer_element(&tag_lower) {
                return None;
            }

            if tag_lower == "html" {
                if !in_document_shell || !stack.is_empty() {
                    return None;
                }
                in_head = false;
                in_body = false;
                continue;
            }
            if tag_lower == "head" {
                if !in_head || !stack.is_empty() {
                    return None;
                }
                in_head = false;
                continue;
            }
            if tag_lower == "body" {
                if !in_body || !stack.is_empty() {
                    return None;
                }
                in_body = false;
                continue;
            }

            if is_void_element(&tag_lower) {
                // Closing tag for void element (e.g. </br>) has special HTML5 behavior.
                return None;
            }

            let top = stack.pop()?;
            if top != tag_lower {
                return None;
            }
            continue;
        }

        // Opening tag
        let (tag_lower, self_closing, next_pos) = scan_opening_tag_header(src, pos)?;
        pos = next_pos;

        if is_defer_element(&tag_lower) {
            return None;
        }

        if tag_lower == "html" {
            if seen_html || !stack.is_empty() || self_closing {
                return None;
            }
            seen_html = true;
            in_document_shell = true;
            continue;
        }
        if tag_lower == "head" {
            if seen_head || !stack.is_empty() || self_closing {
                return None;
            }
            seen_head = true;
            in_head = true;
            continue;
        }
        if tag_lower == "body" {
            if seen_body || !stack.is_empty() || self_closing {
                return None;
            }
            seen_body = true;
            in_head = false;
            in_body = true;
            continue;
        }

        // Defer on HTML5 implicit closure, adoption agency, or ignored nested start tags.
        if triggers_html5_implicit_tree_rule(stack.iter().map(String::as_str), &tag_lower) {
            return None;
        }

        // Body element inside an explicit `<head>` implicitly closes `<head>` and opens `<body>`.
        if in_head && !HEAD_ONLY_FRAGMENT_ELEMENTS.contains(&tag_lower.as_str()) {
            return None;
        }

        // Self-closing non-void HTML elements (e.g. `<div/>`) are NOT void in HTML5!
        if self_closing && !is_void_element(&tag_lower) {
            return None;
        }

        node_count += 1;
        if !is_void_element(&tag_lower) {
            let elem_depth = 2 + stack.len() + 1;
            if elem_depth > max_depth {
                return Some(ComplexityStatus::TooDeep);
            }
        }

        if is_rawtext_element(&tag_lower) || is_rcdata_element(&tag_lower) {
            let (raw_body, after_close) = scan_raw_element_body(src, pos, &tag_lower)?;
            if tag_lower == "script" && raw_body.contains("<!--") {
                return None;
            }
            pos = after_close;
        } else if !is_void_element(&tag_lower) {
            stack.push(tag_lower);
        }
    }

    if !stack.is_empty() {
        return None;
    }

    if node_count > max_nodes {
        return Some(ComplexityStatus::TooManyNodes);
    }

    Some(ComplexityStatus::Ok)
}

enum ParseOutcome {
    Ok,
    TooComplex,
    Defer,
}

struct EmbedHtmlParser<'a> {
    src: &'a str,
    bytes: &'a [u8],
    pos: usize,
    max_depth: usize,
    max_nodes: usize,
    node_count: usize,
    html_attrs: Vec<Attr>,
    body_attrs: Vec<Attr>,
    head_buf: String,
    body_buf: String,
    seen_html: bool,
    seen_head: bool,
    seen_body: bool,
    in_head: bool,
    in_body: bool,
    after_body: bool,
    body_content_started: bool,
    fragment_head_mode: bool,
    fragment_has_head_node: bool,
    pending_fragment_ws: String,
    stack: Vec<(String, bool)>, // (tag_name, suppressed_subtree)
    suppress_depth: usize,
}

impl<'a> EmbedHtmlParser<'a> {
    fn new(src: &'a str, max_depth: usize, max_nodes: usize) -> Self {
        Self {
            src,
            bytes: src.as_bytes(),
            pos: 0,
            max_depth,
            max_nodes,
            node_count: 3, // html, head, body
            html_attrs: Vec::new(),
            body_attrs: Vec::new(),
            head_buf: String::with_capacity(256),
            body_buf: String::with_capacity(src.len().saturating_add(64)),
            seen_html: false,
            seen_head: false,
            seen_body: false,
            in_head: false,
            in_body: false,
            after_body: false,
            body_content_started: false,
            fragment_head_mode: true,
            fragment_has_head_node: false,
            pending_fragment_ws: String::new(),
            stack: Vec::with_capacity(32),
            suppress_depth: 0,
        }
    }

    fn current_target(&self) -> TargetSection {
        if self.in_head || (!self.seen_html && !self.seen_body && self.fragment_head_mode) {
            TargetSection::Head
        } else {
            TargetSection::Body
        }
    }

    fn target_buf_mut(&mut self) -> &mut String {
        if self.current_target() == TargetSection::Head {
            &mut self.head_buf
        } else {
            &mut self.body_buf
        }
    }

    fn parse_and_sanitize(&mut self) -> ParseOutcome {
        if self.max_depth < 2 {
            return ParseOutcome::TooComplex;
        }

        let len = self.bytes.len();

        while self.pos < len {
            if self.bytes[self.pos] != b'<' {
                let start = self.pos;
                let end = memchr_lt(self.bytes, start);
                self.pos = end;
                let text = &self.src[start..end];
                if !self.handle_text(text) {
                    return ParseOutcome::Defer;
                }
                continue;
            }

            // Comment or DOCTYPE
            if self.pos + 1 < len && self.bytes[self.pos + 1] == b'!' {
                if self.bytes[self.pos..].starts_with(b"<!--") {
                    let Some(end_exclusive) = scan_strict_html_comment(self.bytes, self.pos) else {
                        return ParseOutcome::Defer;
                    };
                    let comment = &self.src[self.pos..end_exclusive];
                    self.pos = end_exclusive;
                    if !self.handle_comment(comment) {
                        return ParseOutcome::Defer;
                    }
                    continue;
                }
                if starts_with_ci(&self.bytes[self.pos..], b"<!doctype") {
                    if self.seen_html
                        || self.seen_head
                        || self.seen_body
                        || !self.stack.is_empty()
                        || !self.head_buf.is_empty()
                        || !self.body_buf.is_empty()
                    {
                        return ParseOutcome::Defer;
                    }
                    let Some(end) = find_byte(self.bytes, self.pos + 9, b'>') else {
                        return ParseOutcome::Defer;
                    };
                    self.pos = end + 1;
                    continue;
                }
                return ParseOutcome::Defer;
            }

            if self.pos + 1 < len && self.bytes[self.pos + 1] == b'?' {
                return ParseOutcome::Defer;
            }

            // Closing tag
            if self.pos + 1 < len && self.bytes[self.pos + 1] == b'/' {
                let Some((tag_lower, next_pos)) = parse_closing_tag(self.src, self.pos) else {
                    return ParseOutcome::Defer;
                };
                self.pos = next_pos;

                if is_defer_element(&tag_lower) {
                    return ParseOutcome::Defer;
                }

                if tag_lower == "html" {
                    if !self.seen_html || !self.stack.is_empty() {
                        return ParseOutcome::Defer;
                    }
                    self.in_head = false;
                    self.in_body = false;
                    self.after_body = true;
                    continue;
                }
                if tag_lower == "head" {
                    if !self.in_head || !self.stack.is_empty() {
                        return ParseOutcome::Defer;
                    }
                    self.in_head = false;
                    continue;
                }
                if tag_lower == "body" {
                    if !self.in_body || !self.stack.is_empty() {
                        return ParseOutcome::Defer;
                    }
                    self.in_body = false;
                    self.after_body = true;
                    continue;
                }

                if is_void_element(&tag_lower) {
                    return ParseOutcome::Defer;
                }

                let Some((top_tag, was_suppressed)) = self.stack.pop() else {
                    return ParseOutcome::Defer;
                };
                if top_tag != tag_lower {
                    return ParseOutcome::Defer;
                }
                if was_suppressed {
                    self.suppress_depth -= 1;
                } else if self.suppress_depth == 0 {
                    let buf = self.target_buf_mut();
                    buf.push_str("</");
                    buf.push_str(&tag_lower);
                    buf.push('>');
                }
                continue;
            }

            // Opening tag
            let Some((tag_lower, attrs, self_closing, next_pos)) =
                parse_opening_tag(self.src, self.pos)
            else {
                return ParseOutcome::Defer;
            };
            self.pos = next_pos;

            if is_defer_element(&tag_lower) {
                return ParseOutcome::Defer;
            }

            if tag_lower == "html" {
                if self.seen_html
                    || self.fragment_has_head_node
                    || self.body_content_started
                    || self.seen_head
                    || self.seen_body
                    || !self.stack.is_empty()
                    || self_closing
                {
                    return ParseOutcome::Defer;
                }
                self.seen_html = true;
                self.fragment_head_mode = false;
                self.pending_fragment_ws.clear();
                self.html_attrs = filter_safe_root_attrs(attrs);
                continue;
            }
            if tag_lower == "head" {
                if self.seen_head
                    || self.fragment_has_head_node
                    || self.body_content_started
                    || self.seen_body
                    || !self.stack.is_empty()
                    || self_closing
                    || (!self.seen_html && !self.fragment_head_mode)
                {
                    return ParseOutcome::Defer;
                }
                self.seen_head = true;
                self.in_head = true;
                self.fragment_head_mode = false;
                self.pending_fragment_ws.clear();
                continue;
            }
            if tag_lower == "body" {
                if self.seen_body
                    || self.body_content_started
                    || !self.stack.is_empty()
                    || self_closing
                {
                    return ParseOutcome::Defer;
                }
                if self.fragment_has_head_node {
                    self.head_buf.push_str(&self.pending_fragment_ws);
                }
                self.seen_body = true;
                self.in_head = false;
                self.in_body = true;
                self.body_content_started = true;
                self.fragment_head_mode = false;
                self.pending_fragment_ws.clear();
                self.body_attrs = filter_safe_root_attrs(attrs);
                continue;
            }

            // Defer on HTML5 implicit closure, adoption agency, or ignored nested start tags.
            if triggers_html5_implicit_tree_rule(
                self.stack.iter().map(|(t, _)| t.as_str()),
                &tag_lower,
            ) {
                return ParseOutcome::Defer;
            }

            if self_closing && !is_void_element(&tag_lower) {
                return ParseOutcome::Defer;
            }

            // Content after </body> or between </head> and <body> in a full doc: defer!
            if self.after_body {
                return ParseOutcome::Defer;
            }
            if self.seen_html && !self.in_head && !self.in_body {
                return ParseOutcome::Defer;
            }
            // Body content inside an explicit <head> implicitly closes <head> and opens <body>.
            if self.in_head && !HEAD_ONLY_FRAGMENT_ELEMENTS.contains(&tag_lower.as_str()) {
                return ParseOutcome::Defer;
            }
            // In HTML5 "after head" mode (before body content starts), head-only elements
            // are inserted back into <head>; defer to Nokogiri for exact placement.
            if self.seen_head
                && !self.in_head
                && !self.seen_body
                && !self.body_content_started
                && HEAD_ONLY_FRAGMENT_ELEMENTS.contains(&tag_lower.as_str())
            {
                return ParseOutcome::Defer;
            }

            // Fragment head-vs-body placement rules.
            if !self.seen_html
                && !self.seen_head
                && !self.seen_body
                && self.stack.is_empty()
                && self.fragment_head_mode
            {
                if HEAD_ONLY_FRAGMENT_ELEMENTS.contains(&tag_lower.as_str()) {
                    if self.fragment_has_head_node && !self.pending_fragment_ws.is_empty() {
                        self.head_buf.push_str(&self.pending_fragment_ws);
                    }
                    self.pending_fragment_ws.clear();
                    self.fragment_has_head_node = true;
                } else {
                    // Transition from fragment head mode to body mode!
                    // Any whitespace collected after a head element stays in <head>;
                    // leading whitespace before any head element is dropped.
                    if self.fragment_has_head_node && !self.pending_fragment_ws.is_empty() {
                        self.head_buf.push_str(&self.pending_fragment_ws);
                    }
                    self.pending_fragment_ws.clear();
                    self.fragment_head_mode = false;
                }
            }

            if self.current_target() == TargetSection::Body {
                self.body_content_started = true;
            }

            self.node_count += 1;
            if !is_void_element(&tag_lower) {
                let elem_depth = 2 + self.stack.len() + 1;
                if elem_depth > self.max_depth {
                    return ParseOutcome::TooComplex;
                }
            }

            // Check element-level removal rules.
            let remove_elem = self.suppress_depth > 0
                || is_dangerous_element(&tag_lower)
                || (tag_lower == "meta" && is_dangerous_meta(&attrs))
                || (tag_lower == "link" && is_disallowed_link(&attrs));

            if is_rawtext_element(&tag_lower) || is_rcdata_element(&tag_lower) {
                let Some((raw_body, after_close)) =
                    scan_raw_element_body(self.src, self.pos, &tag_lower)
                else {
                    return ParseOutcome::Defer;
                };
                self.pos = after_close;

                if tag_lower == "script" && raw_body.contains("<!--") {
                    return ParseOutcome::Defer;
                }

                if !remove_elem {
                    let rcdata_decoded = if is_rcdata_element(&tag_lower) {
                        let body_slice = if tag_lower == "textarea" {
                            raw_body.strip_prefix('\n').unwrap_or(raw_body)
                        } else {
                            raw_body
                        };
                        let Some(decoded) = decode_basic_entities_strict(body_slice) else {
                            return ParseOutcome::Defer;
                        };
                        Some(decoded)
                    } else {
                        None
                    };
                    let Some(sanitized_attrs) = sanitize_element_attrs(&tag_lower, attrs) else {
                        return ParseOutcome::Defer;
                    };
                    let buf = self.target_buf_mut();
                    write_open_tag(buf, &tag_lower, &sanitized_attrs);
                    if let Some(decoded) = rcdata_decoded {
                        write_escaped_text(buf, decoded.as_ref());
                    } else {
                        buf.push_str(raw_body);
                    }
                    buf.push_str("</");
                    buf.push_str(&tag_lower);
                    buf.push('>');
                }
                continue;
            }

            if is_void_element(&tag_lower) {
                if !remove_elem {
                    let Some(sanitized_attrs) = sanitize_element_attrs(&tag_lower, attrs) else {
                        return ParseOutcome::Defer;
                    };
                    let buf = self.target_buf_mut();
                    write_open_tag(buf, &tag_lower, &sanitized_attrs);
                }
                continue;
            }

            // Normal container element
            if remove_elem {
                let started_suppression = self.suppress_depth == 0;
                if started_suppression {
                    self.suppress_depth += 1;
                    self.stack.push((tag_lower, true));
                } else {
                    self.stack.push((tag_lower, false));
                }
            } else {
                let Some(sanitized_attrs) = sanitize_element_attrs(&tag_lower, attrs) else {
                    return ParseOutcome::Defer;
                };
                let is_pre = tag_lower == "pre";
                let buf = self.target_buf_mut();
                write_open_tag(buf, &tag_lower, &sanitized_attrs);
                self.stack.push((tag_lower, false));
                // HTML5 strips a single leading newline immediately after `<pre>`.
                if is_pre && self.pos < len && self.bytes[self.pos] == b'\n' {
                    self.pos += 1;
                }
            }
        }

        if !self.stack.is_empty() {
            return ParseOutcome::Defer;
        }

        if self.fragment_head_mode
            && self.fragment_has_head_node
            && !self.pending_fragment_ws.is_empty()
        {
            self.head_buf.push_str(&self.pending_fragment_ws);
            self.pending_fragment_ws.clear();
        }

        if self.node_count > self.max_nodes {
            return ParseOutcome::TooComplex;
        }

        ParseOutcome::Ok
    }

    fn handle_text(&mut self, text: &str) -> bool {
        if self.suppress_depth > 0 {
            return true;
        }

        // Between <html> and <head> or between </head> and <body>:
        // ignore pure ASCII whitespace; defer if non-whitespace text appears outside head/body.
        if self.seen_html && !self.in_head && !self.in_body && !self.after_body {
            return is_all_ascii_ws(text);
        }

        // Inside an explicit <head>: only ASCII whitespace text is valid; non-whitespace
        // text implicitly closes <head> and opens <body> in HTML5.
        if self.in_head {
            if is_all_ascii_ws(text) {
                self.head_buf.push_str(text);
                return true;
            }
            return false;
        }

        // After </body> or </html>: HTML5 appends trailing ASCII whitespace to <body>.
        if self.after_body {
            if is_all_ascii_ws(text) {
                self.body_buf.push_str(text);
                return true;
            }
            return false;
        }

        let mut text = text;

        // Fragment mode before entering body:
        if !self.seen_html
            && !self.seen_head
            && !self.seen_body
            && self.stack.is_empty()
            && self.fragment_head_mode
        {
            let (leading_ws, rest) = split_leading_ascii_ws(text);
            if rest.is_empty() {
                if self.fragment_has_head_node {
                    self.pending_fragment_ws.push_str(leading_ws);
                }
                return true;
            }
            if self.fragment_has_head_node {
                if !self.pending_fragment_ws.is_empty() {
                    self.head_buf.push_str(&self.pending_fragment_ws);
                    self.pending_fragment_ws.clear();
                }
                if !leading_ws.is_empty() {
                    self.head_buf.push_str(leading_ws);
                }
            }
            self.fragment_head_mode = false;
            self.body_content_started = true;
            text = rest;
        } else if self.seen_head
            && !self.in_head
            && !self.seen_body
            && !self.body_content_started
            && self.stack.is_empty()
        {
            // HTML5 "after head" mode without an explicit <body>: leading ASCII whitespace
            // attaches to <html> (not copied into body), and the first non-whitespace
            // character implicitly opens <body>.
            let (_leading_ws, rest) = split_leading_ascii_ws(text);
            if rest.is_empty() {
                return true;
            }
            self.body_content_started = true;
            text = rest;
        }

        let Some(decoded) = decode_basic_entities_strict(text) else {
            return false;
        };
        if self.current_target() == TargetSection::Body {
            self.body_content_started = true;
        }
        let buf = self.target_buf_mut();
        write_escaped_text(buf, decoded.as_ref());
        true
    }

    fn handle_comment(&mut self, comment: &str) -> bool {
        if self.suppress_depth > 0 {
            return true;
        }
        // Comments outside head/body in full document, after </head> before body content,
        // or before first element in fragment can attach to document/html rather than
        // head/body; defer to Nokogiri.
        if self.after_body
            || (self.seen_html && !self.in_head && !self.in_body)
            || (self.seen_head && !self.in_head && !self.seen_body && !self.body_content_started)
        {
            return false;
        }
        if !self.seen_html
            && !self.seen_head
            && !self.seen_body
            && self.stack.is_empty()
            && self.fragment_head_mode
        {
            return false;
        }
        let buf = self.target_buf_mut();
        buf.push_str(comment);
        true
    }

    fn assemble(&self, csp_content: &str, base_css: &str, guard_bootstrap_js: &str) -> String {
        let estimated = 384
            + csp_content.len()
            + base_css.len()
            + guard_bootstrap_js.len()
            + self.head_buf.len()
            + self.body_buf.len();
        let mut out = String::with_capacity(estimated);

        out.push_str("<!DOCTYPE html><html");
        for attr in &self.html_attrs {
            write_attr(&mut out, &attr.name, &attr.value);
        }
        out.push_str(r#" data-forem-embed="1" data-forem-theme="light"><head>"#);
        out.push_str(r#"<meta charset="utf-8">"#);
        out.push_str(r#"<meta name="viewport" content="width=device-width, initial-scale=1">"#);
        out.push_str(r#"<meta name="referrer" content="no-referrer" data-forem-wrapper-meta="1">"#);
        out.push_str(r#"<meta http-equiv="Content-Security-Policy" content=""#);
        write_escaped_attr_value(&mut out, csp_content);
        out.push_str(r#"" data-forem-wrapper-meta="1">"#);
        out.push_str(r#"<style data-forem-wrapper-style="1">"#);
        out.push_str(base_css);
        out.push_str("</style>");
        out.push_str(r#"<script data-forem-wrapper-script="1">"#);
        out.push_str(guard_bootstrap_js);
        out.push_str("</script>");
        out.push_str(&self.head_buf);
        out.push_str("</head><body");
        for attr in &self.body_attrs {
            write_attr(&mut out, &attr.name, &attr.value);
        }
        out.push('>');
        out.push_str(&self.body_buf);
        out.push_str("</body></html>");
        out
    }
}

fn filter_safe_root_attrs(attrs: Vec<Attr>) -> Vec<Attr> {
    attrs
        .into_iter()
        .filter(|a| !a.name.starts_with("data-forem-") && a.name != "autofocus")
        .collect()
}

fn is_dangerous_meta(attrs: &[Attr]) -> bool {
    for attr in attrs {
        if attr.name == "charset" {
            return true;
        }
        if attr.name == "http-equiv" {
            let equiv = ruby_strip(&attr.value).to_lowercase();
            if DANGEROUS_META_HTTP_EQUIV.contains(&equiv.as_str()) {
                return true;
            }
        }
        if attr.name == "name" {
            let name = ruby_strip(&attr.value).to_lowercase();
            if DISALLOWED_META_NAMES.contains(&name.as_str()) {
                return true;
            }
        }
    }
    false
}

fn is_disallowed_link(attrs: &[Attr]) -> bool {
    for attr in attrs {
        if attr.name == "rel" {
            for token in ruby_split_whitespace(&attr.value) {
                let lower = token.to_lowercase();
                if DISALLOWED_LINK_RELS.contains(&lower.as_str()) {
                    return true;
                }
            }
        }
        if attr.name == "href" && is_unsafe_uri_scheme(&attr.value) {
            return true;
        }
    }
    false
}

fn sanitize_element_attrs(tag: &str, attrs: Vec<Attr>) -> Option<Vec<Attr>> {
    let mut out: Vec<Attr> = Vec::with_capacity(attrs.len() + 2);

    for attr in attrs {
        // [autofocus] removed on every element
        if attr.name == "autofocus" {
            continue;
        }
        // a[ping], area[ping]
        if (tag == "a" || tag == "area") && attr.name == "ping" {
            continue;
        }
        // button[formaction], input[formaction]
        if (tag == "button" || tag == "input") && attr.name == "formaction" {
            continue;
        }
        // audio[autoplay], video[autoplay]
        if (tag == "audio" || tag == "video") && attr.name == "autoplay" {
            continue;
        }
        // form[action], form[target]
        if tag == "form" {
            if attr.name == "action" && is_unsafe_uri_scheme(&attr.value) {
                continue;
            }
            if attr.name == "target" {
                let target = ruby_strip(&attr.value).to_lowercase();
                if DISALLOWED_FORM_TARGETS.contains(&target.as_str()) {
                    continue;
                }
            }
        }
        out.push(attr);
    }

    // a[href], area[href]
    if tag == "a" || tag == "area" {
        if let Some(href_idx) = out.iter().position(|a| a.name == "href") {
            let trimmed = ruby_strip(&out[href_idx].value);
            if !is_blank_rails(trimmed) && !trimmed.starts_with('#') {
                if is_unsafe_link_href(trimmed) {
                    out.remove(href_idx);
                } else {
                    set_or_append_attr(&mut out, "target", "_blank".to_owned());
                    let merged_rel = merge_link_rel(
                        out.iter()
                            .find(|a| a.name == "rel")
                            .map(|a| a.value.as_str())
                            .unwrap_or(""),
                    );
                    set_or_append_attr(&mut out, "rel", merged_rel);
                }
            }
        }
    }

    // img: loading="lazy", decoding="async" when absent or blank
    if tag == "img" {
        let needs_loading = match out.iter().find(|a| a.name == "loading") {
            None => true,
            Some(a) => is_blank_rails(&a.value),
        };
        if needs_loading {
            set_or_append_attr(&mut out, "loading", "lazy".to_owned());
        }

        let needs_decoding = match out.iter().find(|a| a.name == "decoding") {
            None => true,
            Some(a) => is_blank_rails(&a.value),
        };
        if needs_decoding {
            set_or_append_attr(&mut out, "decoding", "async".to_owned());
        }
    }

    Some(out)
}

fn set_or_append_attr(attrs: &mut Vec<Attr>, name: &str, value: String) {
    if let Some(existing) = attrs.iter_mut().find(|a| a.name == name) {
        existing.value = value;
    } else {
        attrs.push(Attr {
            name: name.to_owned(),
            value,
        });
    }
}

fn merge_link_rel(existing: &str) -> String {
    let mut seen = HashSet::new();
    let mut rel = String::new();
    for token in ruby_split_whitespace(existing).chain(["noopener", "noreferrer"]) {
        if !is_blank_rails(token) && seen.insert(token) {
            if !rel.is_empty() {
                rel.push(' ');
            }
            rel.push_str(token);
        }
    }
    rel
}

fn write_open_tag(buf: &mut String, tag: &str, attrs: &[Attr]) {
    buf.push('<');
    buf.push_str(tag);
    for attr in attrs {
        write_attr(buf, &attr.name, &attr.value);
    }
    buf.push('>');
}

fn write_attr(buf: &mut String, name: &str, value: &str) {
    buf.push(' ');
    buf.push_str(name);
    buf.push_str("=\"");
    write_escaped_attr_value(buf, value);
    buf.push('"');
}

fn write_escaped_text(buf: &mut String, text: &str) {
    let bytes = text.as_bytes();
    let mut last = 0usize;
    let mut i = 0usize;
    while i < bytes.len() {
        let replacement = match bytes[i] {
            b'&' => Some("&amp;"),
            b'<' => Some("&lt;"),
            b'>' => Some("&gt;"),
            0xC2 if i + 1 < bytes.len() && bytes[i + 1] == 0xA0 => Some("&nbsp;"),
            _ => None,
        };
        if let Some(rep) = replacement {
            if last < i {
                buf.push_str(&text[last..i]);
            }
            buf.push_str(rep);
            i += if bytes[i] == 0xC2 { 2 } else { 1 };
            last = i;
        } else {
            i += 1;
        }
    }
    if last < bytes.len() {
        buf.push_str(&text[last..]);
    }
}

fn write_escaped_attr_value(buf: &mut String, value: &str) {
    let bytes = value.as_bytes();
    let mut last = 0usize;
    let mut i = 0usize;
    while i < bytes.len() {
        let replacement = match bytes[i] {
            b'&' => Some("&amp;"),
            b'"' => Some("&quot;"),
            0xC2 if i + 1 < bytes.len() && bytes[i + 1] == 0xA0 => Some("&nbsp;"),
            _ => None,
        };
        if let Some(rep) = replacement {
            if last < i {
                buf.push_str(&value[last..i]);
            }
            buf.push_str(rep);
            i += if bytes[i] == 0xC2 { 2 } else { 1 };
            last = i;
        } else {
            i += 1;
        }
    }
    if last < bytes.len() {
        buf.push_str(&value[last..]);
    }
}

/// Decodes only the 4 basic entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`).
/// Returns `None` if `&` starts any other entity or ambiguous reference so we defer to Nokogiri.
fn decode_basic_entities_strict(input: &str) -> Option<Cow<'_, str>> {
    let bytes = input.as_bytes();
    if !bytes.contains(&b'&') {
        return Some(Cow::Borrowed(input));
    }

    let mut out = String::with_capacity(input.len());
    let mut i = 0usize;
    let mut last = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'&' {
            if last < i {
                out.push_str(&input[last..i]);
            }
            let rest = &bytes[i..];
            if rest.starts_with(b"&amp;") {
                out.push('&');
                i += 5;
            } else if rest.starts_with(b"&lt;") {
                out.push('<');
                i += 4;
            } else if rest.starts_with(b"&gt;") {
                out.push('>');
                i += 4;
            } else if rest.starts_with(b"&quot;") {
                out.push('"');
                i += 6;
            } else {
                // Any other entity (e.g. &nbsp;, &#64;, &#x3c;, bare &) -> defer to Nokogiri HTML5.
                return None;
            }
            last = i;
        } else {
            i += 1;
        }
    }
    if last < bytes.len() {
        out.push_str(&input[last..]);
    }
    Some(Cow::Owned(out))
}

#[inline]
fn memchr_lt(bytes: &[u8], start: usize) -> usize {
    let mut i = start;
    while i < bytes.len() {
        if bytes[i] == b'<' {
            return i;
        }
        i += 1;
    }
    bytes.len()
}

#[inline]
fn find_byte(bytes: &[u8], start: usize, needle: u8) -> Option<usize> {
    let mut i = start;
    while i < bytes.len() {
        if bytes[i] == needle {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn find_subslice(bytes: &[u8], start: usize, needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || start + needle.len() > bytes.len() {
        return None;
    }
    bytes[start..]
        .windows(needle.len())
        .position(|w| w == needle)
        .map(|offset| start + offset)
}

fn parse_closing_tag(src: &str, start: usize) -> Option<(String, usize)> {
    let bytes = src.as_bytes();
    let len = bytes.len();
    let mut i = start + 2; // skip "</"
    if i >= len || !bytes[i].is_ascii_alphabetic() {
        return None;
    }
    let name_start = i;
    while i < len && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'-') {
        i += 1;
    }
    let tag_lower = src[name_start..i].to_ascii_lowercase();
    while i < len && is_ascii_html_ws(bytes[i]) {
        i += 1;
    }
    if i >= len || bytes[i] != b'>' {
        return None;
    }
    Some((tag_lower, i + 1))
}

fn scan_opening_tag_header(src: &str, start: usize) -> Option<(String, bool, usize)> {
    let bytes = src.as_bytes();
    let len = bytes.len();
    let mut i = start + 1; // skip '<'
    if i >= len || !bytes[i].is_ascii_alphabetic() {
        return None;
    }
    let name_start = i;
    while i < len && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'-') {
        i += 1;
    }
    if i < len && !(is_ascii_html_ws(bytes[i]) || bytes[i] == b'/' || bytes[i] == b'>') {
        return None;
    }
    let tag_lower = src[name_start..i].to_ascii_lowercase();

    // Scan attributes cleanly without allocating attribute Strings.
    let mut self_closing = false;
    let mut attr_count: usize = 0;
    loop {
        while i < len && is_ascii_html_ws(bytes[i]) {
            i += 1;
        }
        if i >= len {
            return None;
        }
        if bytes[i] == b'>' {
            return Some((tag_lower, self_closing, i + 1));
        }
        if bytes[i] == b'/' {
            if i + 1 < len && bytes[i + 1] == b'>' {
                self_closing = true;
                return Some((tag_lower, self_closing, i + 2));
            }
            return None;
        }
        // Attribute name
        let attr_start = i;
        while i < len && is_valid_attr_name_byte(bytes[i]) {
            i += 1;
        }
        if i == attr_start {
            return None;
        }
        attr_count += 1;
        if attr_count > MAX_ATTRIBUTES_PER_ELEMENT {
            return None;
        }
        while i < len && is_ascii_html_ws(bytes[i]) {
            i += 1;
        }
        if i < len && bytes[i] == b'=' {
            i += 1;
            while i < len && is_ascii_html_ws(bytes[i]) {
                i += 1;
            }
            if i >= len {
                return None;
            }
            if bytes[i] == b'"' || bytes[i] == b'\'' {
                let quote = bytes[i];
                i += 1;
                let close = find_byte(bytes, i, quote)?;
                i = close + 1;
            } else {
                let val_start = i;
                while i < len
                    && !is_ascii_html_ws(bytes[i])
                    && bytes[i] != b'>'
                    && bytes[i] != b'"'
                    && bytes[i] != b'\''
                    && bytes[i] != b'<'
                    && bytes[i] != b'='
                    && bytes[i] != b'`'
                {
                    i += 1;
                }
                if i == val_start {
                    return None;
                }
            }
        }
    }
}

fn parse_opening_tag(src: &str, start: usize) -> Option<(String, Vec<Attr>, bool, usize)> {
    let bytes = src.as_bytes();
    let len = bytes.len();
    let mut i = start + 1; // skip '<'
    if i >= len || !bytes[i].is_ascii_alphabetic() {
        return None;
    }
    let name_start = i;
    while i < len && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'-') {
        i += 1;
    }
    if i < len && !(is_ascii_html_ws(bytes[i]) || bytes[i] == b'/' || bytes[i] == b'>') {
        return None;
    }
    let tag_lower = src[name_start..i].to_ascii_lowercase();
    let mut attrs: Vec<Attr> = Vec::new();
    let mut seen_names: Option<HashSet<String>> = None;
    let mut self_closing = false;

    loop {
        while i < len && is_ascii_html_ws(bytes[i]) {
            i += 1;
        }
        if i >= len {
            return None;
        }
        if bytes[i] == b'>' {
            return Some((tag_lower, attrs, self_closing, i + 1));
        }
        if bytes[i] == b'/' {
            if i + 1 < len && bytes[i + 1] == b'>' {
                self_closing = true;
                return Some((tag_lower, attrs, self_closing, i + 2));
            }
            return None;
        }

        let attr_start = i;
        while i < len && is_valid_attr_name_byte(bytes[i]) {
            i += 1;
        }
        if i == attr_start {
            return None;
        }
        if attrs.len() >= MAX_ATTRIBUTES_PER_ELEMENT {
            return None;
        }
        let attr_name = src[attr_start..i].to_ascii_lowercase();

        // Duplicate attribute on same tag -> defer to HTML5 first-wins semantics.
        // Switch from linear scan to HashSet once a tag reaches 16 attributes to avoid O(N^2) work.
        if let Some(ref mut seen) = seen_names {
            if !seen.insert(attr_name.clone()) {
                return None;
            }
        } else if attrs.iter().any(|a| a.name == attr_name) {
            return None;
        } else if attrs.len() == 16 {
            let mut seen = HashSet::with_capacity(32);
            for a in &attrs {
                seen.insert(a.name.clone());
            }
            seen.insert(attr_name.clone());
            seen_names = Some(seen);
        }

        while i < len && is_ascii_html_ws(bytes[i]) {
            i += 1;
        }

        let raw_val = if i < len && bytes[i] == b'=' {
            i += 1;
            while i < len && is_ascii_html_ws(bytes[i]) {
                i += 1;
            }
            if i >= len {
                return None;
            }
            if bytes[i] == b'"' || bytes[i] == b'\'' {
                let quote = bytes[i];
                i += 1;
                let val_start = i;
                let close = find_byte(bytes, i, quote)?;
                i = close + 1;
                &src[val_start..close]
            } else {
                let val_start = i;
                while i < len
                    && !is_ascii_html_ws(bytes[i])
                    && bytes[i] != b'>'
                    && bytes[i] != b'"'
                    && bytes[i] != b'\''
                    && bytes[i] != b'<'
                    && bytes[i] != b'='
                    && bytes[i] != b'`'
                {
                    i += 1;
                }
                if i == val_start {
                    return None;
                }
                &src[val_start..i]
            }
        } else {
            ""
        };

        // Never guess on entity-encoded security-sensitive attributes (e.g. `href="&#106;avascript:..."`).
        if raw_val.contains('&') && is_security_sensitive_attr(&attr_name) {
            return None;
        }

        let decoded_val = decode_basic_entities_strict(raw_val)?;
        attrs.push(Attr {
            name: attr_name,
            value: decoded_val.into_owned(),
        });
    }
}

#[inline]
fn is_valid_attr_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b':' | b'.')
}

#[inline]
fn is_security_sensitive_attr(name: &str) -> bool {
    matches!(
        name,
        "href" | "action" | "http-equiv" | "name" | "rel" | "target" | "loading" | "decoding"
    )
}

/// Scans until the matching `</tag>` for a rawtext (`<script>`, `<style>`) or
/// RCDATA (`<title>`, `<textarea>`) element.
fn scan_raw_element_body<'a>(
    src: &'a str,
    start: usize,
    tag_lower: &str,
) -> Option<(&'a str, usize)> {
    let bytes = src.as_bytes();
    let tag_bytes = tag_lower.as_bytes();
    let len = bytes.len();
    let mut i = start;

    while i + 2 + tag_bytes.len() < len {
        if bytes[i] == b'<' && bytes[i + 1] == b'/' && starts_with_ci(&bytes[i + 2..], tag_bytes) {
            let after_name = i + 2 + tag_bytes.len();
            let delim = bytes[after_name];
            if delim == b'>' {
                return Some((&src[start..i], after_name + 1));
            }
            if is_ascii_html_ws(delim) || delim == b'/' {
                let mut j = after_name;
                while j < len && is_ascii_html_ws(bytes[j]) {
                    j += 1;
                }
                if j < len && bytes[j] == b'>' {
                    return Some((&src[start..i], j + 1));
                }
                // Noncanonical HTML5 end tag (e.g. `</textarea/>`, `</textarea attr>`): defer.
                return None;
            }
        }
        i += 1;
    }

    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_raw_string_borrows_when_clean() {
        let s = "<p>Hello</p>";
        let cleaned = clean_raw_string(s);
        assert!(matches!(cleaned, Cow::Borrowed(_)));
        assert_eq!(cleaned, s);
    }

    #[test]
    fn clean_raw_string_strips_nul_and_leading_bom() {
        let s = "\u{FEFF}<p>He\0llo</p>\u{FEFF}";
        assert_eq!(clean_raw_string(s), "<p>Hello</p>\u{FEFF}");
    }

    #[test]
    fn unsafe_uri_scheme_detection() {
        assert!(is_unsafe_uri_scheme("javascript:alert(1)"));
        assert!(is_unsafe_uri_scheme("  \t\nJaVaScRiPt:alert(1)"));
        assert!(is_unsafe_uri_scheme("vbscript:msgbox(1)"));
        assert!(is_unsafe_uri_scheme("data:text/html,<script>"));
        assert!(is_unsafe_uri_scheme("file:///etc/passwd"));
        assert!(!is_unsafe_uri_scheme("https://example.com"));
        assert!(!is_unsafe_uri_scheme("/relative/path"));
    }

    #[test]
    fn unsafe_link_href_detection() {
        assert!(!is_unsafe_link_href("https://example.com"));
        assert!(!is_unsafe_link_href("http://example.com"));
        assert!(!is_unsafe_link_href("mailto:dev@example.com"));
        assert!(!is_unsafe_link_href("#section-2"));
        assert!(!is_unsafe_link_href("   "));
        assert!(!is_unsafe_link_href("/docs/intro"));
        assert!(is_unsafe_link_href("javascript:alert(1)"));
        assert!(is_unsafe_link_href("java\tscript:alert(1)"));
        assert!(is_unsafe_link_href("ftp://files.example.com"));
        assert!(is_unsafe_link_href("data:text/html,hi"));
    }

    #[test]
    fn preserves_ruby_attribute_whitespace() {
        assert_eq!(
            ruby_strip("\0\t\u{a0}#top\u{3000}\x0b "),
            "\u{a0}#top\u{3000}"
        );
        assert_eq!(
            merge_link_rel("author\u{a0}next \u{3000}"),
            "author\u{a0}next noopener noreferrer"
        );
    }

    #[test]
    fn validate_complexity_detects_depth_and_nodes() {
        assert_eq!(
            validate_complexity("<div><p>Hello</p></div>", 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        let deep = format!("{}deep{}", "<div>".repeat(255), "</div>".repeat(255));
        assert_eq!(
            validate_complexity(&deep, 256, 15_000),
            Some(ComplexityStatus::TooDeep)
        );
        let ok_depth = format!("{}deep{}", "<div>".repeat(254), "</div>".repeat(254));
        assert_eq!(
            validate_complexity(&ok_depth, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        let many = "<div><span>1</span><span>2</span><span>3</span></div>";
        assert_eq!(
            validate_complexity(many, 256, 5),
            Some(ComplexityStatus::TooManyNodes)
        );
    }

    #[test]
    fn validate_complexity_defers_on_ambiguous_html5() {
        assert_eq!(validate_complexity("<div><p>unclosed", 256, 15_000), None);
        assert_eq!(
            validate_complexity("<table><tr><td>x</td></tr></table>", 256, 15_000),
            None
        );
        assert_eq!(
            validate_complexity("<svg><circle/></svg>", 256, 15_000),
            None
        );
    }

    #[test]
    fn sanitize_and_wrap_fragment_and_full_doc() {
        let res = sanitize_and_wrap(
            "<div id='demo'>Hello</div><script>window.demo = 1;</script>",
            "default-src 'none'",
            "body { margin: 0; }",
            "(() => {})();",
            256,
            15_000,
        );
        let Some(WrapResult::Wrapped(html)) = res else {
            panic!("expected Wrapped");
        };
        assert!(html.starts_with(
            "<!DOCTYPE html><html data-forem-embed=\"1\" data-forem-theme=\"light\"><head>"
        ));
        assert!(html.contains(r#"<div id="demo">Hello</div><script>window.demo = 1;</script>"#));
    }

    #[test]
    fn sanitize_and_wrap_strips_dangerous_elements_and_attrs() {
        let input = r##"
            <base href="https://evil.test/">
            <meta http-equiv="refresh" content="0;url=https://evil.test/">
            <meta name="referrer" content="unsafe-url">
            <link rel="dns-prefetch" href="https://tracker.test">
            <link rel="stylesheet" href="https://cdn.example.test/style.css">
            <iframe srcdoc="<script>alert(1)</script>"></iframe>
            <a id="safe" href="https://example.com" target="_top" ping="https://t">Safe</a>
            <a id="js" href="javascript:alert(1)">JS</a>
            <a id="anc" href="#top">Top</a>
            <form action="javascript:alert(1)" target="_top"><input autofocus><button formaction="https://evil">Go</button></form>
            <img src="https://cdn.example.test/pic.png">
            <audio autoplay src="https://cdn.example.test/s.mp3"></audio>
        "##;
        let Some(WrapResult::Wrapped(html)) = sanitize_and_wrap(
            input,
            "default-src 'none'",
            "body{}",
            "init();",
            256,
            15_000,
        ) else {
            panic!("expected Wrapped");
        };
        assert!(!html.contains("<base"));
        assert!(!html.contains("http-equiv=\"refresh\""));
        assert!(!html.contains("unsafe-url"));
        assert!(!html.contains("dns-prefetch"));
        assert!(
            html.contains(r#"<link rel="stylesheet" href="https://cdn.example.test/style.css">"#)
        );
        assert!(!html.contains("<iframe"));
        assert!(html.contains(
            r#"<a id="safe" href="https://example.com" target="_blank" rel="noopener noreferrer">Safe</a>"#
        ));
        assert!(html.contains(r#"<a id="js">JS</a>"#));
        assert!(html.contains(r##"<a id="anc" href="#top">Top</a>"##));
        assert!(html.contains(r#"<form><input><button>Go</button></form>"#));
        assert!(html.contains(
            r#"<img src="https://cdn.example.test/pic.png" loading="lazy" decoding="async">"#
        ));
        assert!(html.contains(r#"<audio src="https://cdn.example.test/s.mp3"></audio>"#));
    }

    #[test]
    fn sanitize_and_wrap_defers_on_entity_in_href() {
        let res = sanitize_and_wrap(
            r#"<a href="&#106;avascript:alert(1)">X</a>"#,
            "default-src 'none'",
            "",
            "",
            256,
            15_000,
        );
        assert!(res.is_none());
    }

    #[test]
    fn defers_on_implied_list_item_closure_keeps_explicit_items_fast() {
        let unclosed_many = format!("<ul>{}</ul>", "<li>item".repeat(255));
        assert_eq!(validate_complexity(&unclosed_many, 256, 15_000), None);
        assert!(
            sanitize_and_wrap(&unclosed_many, "default-src 'none'", "", "", 256, 15_000).is_none()
        );

        let closed_many = format!("<ul>{}</ul>", "<li>item</li>".repeat(255));
        assert_eq!(
            validate_complexity(&closed_many, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        assert!(matches!(
            sanitize_and_wrap(&closed_many, "default-src 'none'", "", "", 256, 15_000),
            Some(WrapResult::Wrapped(_))
        ));

        let nested_list = "<ul><li>outer<ul><li>inner</li></ul></li></ul>";
        assert_eq!(
            validate_complexity(nested_list, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        assert!(matches!(
            sanitize_and_wrap(nested_list, "default-src 'none'", "", "", 256, 15_000),
            Some(WrapResult::Wrapped(_))
        ));
    }

    #[test]
    fn defers_on_nested_form_keeps_single_form_fast() {
        let nested = "<form><form></form></form>";
        assert_eq!(validate_complexity(nested, 256, 15_000), None);
        assert!(sanitize_and_wrap(nested, "default-src 'none'", "", "", 256, 15_000).is_none());

        let single = "<form><input type=\"text\"></form>";
        assert_eq!(
            validate_complexity(single, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        assert!(matches!(
            sanitize_and_wrap(single, "default-src 'none'", "", "", 256, 15_000),
            Some(WrapResult::Wrapped(_))
        ));
    }

    #[test]
    fn defers_on_ambiguous_html5_comments_keeps_ordinary_comments_fast() {
        for ambiguous in [
            r#"<div><!--><img src="https://cdn.example.test/x.png"><!-- --></div>"#,
            r#"<div><!---><img src="https://cdn.example.test/x.png"><!-- --></div>"#,
            r#"<div><!-- --!><img src="https://cdn.example.test/x.png"><!-- --></div>"#,
        ] {
            assert_eq!(validate_complexity(ambiguous, 256, 15_000), None);
            assert!(
                sanitize_and_wrap(ambiguous, "default-src 'none'", "", "", 256, 15_000).is_none()
            );
        }

        for ordinary in ["<div><!-- hello --><p>ok</p></div>", "<div><!----></div>"] {
            assert_eq!(
                validate_complexity(ordinary, 256, 15_000),
                Some(ComplexityStatus::Ok)
            );
            assert!(matches!(
                sanitize_and_wrap(ordinary, "default-src 'none'", "", "", 256, 15_000),
                Some(WrapResult::Wrapped(_))
            ));
        }
    }

    #[test]
    fn defers_on_frame_and_frameset() {
        for html in [
            "<div><frame><p>Keep</p></frame></div>",
            "<frameset><frame src=\"x\"></frameset>",
        ] {
            assert_eq!(validate_complexity(html, 256, 15_000), None);
            assert!(sanitize_and_wrap(html, "default-src 'none'", "", "", 256, 15_000).is_none());
        }
    }

    #[test]
    fn respects_400_attribute_limit_in_both_fast_paths() {
        let attrs_400: String = (0..400).map(|i| format!(" data-a{i}=\"1\"")).collect();
        let html_400 = format!("<div{attrs_400}>ok</div>");
        assert_eq!(
            validate_complexity(&html_400, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        assert!(matches!(
            sanitize_and_wrap(&html_400, "default-src 'none'", "", "", 256, 15_000),
            Some(WrapResult::Wrapped(_))
        ));

        let attrs_401: String = (0..401).map(|i| format!(" data-a{i}=\"1\"")).collect();
        let html_401 = format!("<div{attrs_401}>too many</div>");
        assert_eq!(validate_complexity(&html_401, 256, 15_000), None);
        assert!(sanitize_and_wrap(&html_401, "default-src 'none'", "", "", 256, 15_000).is_none());

        let attrs_dup_wide: String = (0..20)
            .map(|i| format!(" data-a{i}=\"1\""))
            .chain(std::iter::once(" data-a5=\"2\"".to_string()))
            .collect();
        let html_dup = format!("<div{attrs_dup_wide}>dup</div>");
        assert!(sanitize_and_wrap(&html_dup, "default-src 'none'", "", "", 256, 15_000).is_none());
    }

    #[test]
    fn defers_on_noncanonical_rawtext_or_rcdata_end_tag() {
        for noncanonical in [
            "<textarea>Draft</textarea/><p>Keep</p></textarea>",
            "<textarea>Draft</textarea foo><p>Keep</p></textarea>",
            "<style>body{}</style/><p>Keep</p></style>",
        ] {
            assert_eq!(validate_complexity(noncanonical, 256, 15_000), None);
            assert!(
                sanitize_and_wrap(noncanonical, "default-src 'none'", "", "", 256, 15_000)
                    .is_none()
            );
        }

        let longer_name = "<textarea>hello</textarea2>world</textarea>";
        assert_eq!(
            validate_complexity(longer_name, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        assert!(matches!(
            sanitize_and_wrap(longer_name, "default-src 'none'", "", "", 256, 15_000),
            Some(WrapResult::Wrapped(_))
        ));
    }

    #[test]
    fn defers_on_nested_headings_buttons_nobr_and_ruby_annotations() {
        let nested_h1 = format!("{}x{}", "<h1>".repeat(255), "</h1>".repeat(255));
        let nested_button = format!("{}x{}", "<button>".repeat(255), "</button>".repeat(255));
        let nested_nobr = format!("{}x{}", "<nobr>".repeat(255), "</nobr>".repeat(255));
        let nested_rt = format!(
            "<ruby>{}x{}</ruby>",
            "<rt>".repeat(255),
            "</rt>".repeat(255)
        );

        for html in [
            nested_h1.as_str(),
            nested_button.as_str(),
            nested_nobr.as_str(),
            nested_rt.as_str(),
            "<h1>a<h2>b</h2>c</h1>",
            "<button>a<button>b</button>c</button>",
            "<ruby><rb>a<rt>b</rt></rb></ruby>",
            "<p><center>x</center></p>",
            "<p><dir><li>x</li></dir></p>",
            "<p><summary>x</summary></p>",
        ] {
            assert_eq!(validate_complexity(html, 256, 15_000), None, "html={html}");
            assert!(
                sanitize_and_wrap(html, "default-src 'none'", "", "", 256, 15_000).is_none(),
                "html={html}"
            );
        }

        for well_formed in [
            "<h1>One</h1><h2>Two</h2>",
            "<button>Click</button><button>Again</button>",
            "<ruby>base<rt>ann</rt></ruby>",
        ] {
            assert_eq!(
                validate_complexity(well_formed, 256, 15_000),
                Some(ComplexityStatus::Ok)
            );
            assert!(matches!(
                sanitize_and_wrap(well_formed, "default-src 'none'", "", "", 256, 15_000),
                Some(WrapResult::Wrapped(_))
            ));
        }
    }

    #[test]
    fn defers_on_head_body_boundary_and_extended_tag_names() {
        for html in [
            r#"<p>a</p><head><img src="x"></head>"#,
            r#"<html><head><div>x</div></head><body class="c"></body></html>"#,
            "<head><div>hi</div></head>",
            "<head>hello</head>",
            "<p>a<br_x>b</p>",
            "<style_x><b>hi</b></style_x></style>",
        ] {
            assert!(
                sanitize_and_wrap(html, "default-src 'none'", "", "", 256, 15_000).is_none(),
                "html={html}"
            );
        }

        for html in [
            "<head><div>hi</div></head>",
            "<p>a<br_x>b</p>",
            "<style_x><b>hi</b></style_x></style>",
        ] {
            assert_eq!(validate_complexity(html, 256, 15_000), None, "html={html}");
        }

        let valid_head = "<html><head>\n  <title>Ok</title>\n  <style>body{}</style>\n</head><body><p>Hi</p></body></html>";
        assert_eq!(
            validate_complexity(valid_head, 256, 15_000),
            Some(ComplexityStatus::Ok)
        );
        assert!(matches!(
            sanitize_and_wrap(valid_head, "default-src 'none'", "", "", 256, 15_000),
            Some(WrapResult::Wrapped(_))
        ));
    }

    #[test]
    fn defers_on_image_bgsound_and_basefont_elements() {
        for html in [
            r#"<p><image src="https://cdn.example.test/x.png"></image></p>"#,
            r#"<bgsound src="https://cdn.example.test/a.mid"><p>x</p>"#,
            r#"<basefont size="3"><p>x</p>"#,
        ] {
            assert_eq!(validate_complexity(html, 256, 15_000), None, "html={html}");
            assert!(
                sanitize_and_wrap(html, "default-src 'none'", "", "", 256, 15_000).is_none(),
                "html={html}"
            );
        }
    }

    #[test]
    fn handles_after_head_elements_and_leading_fragment_whitespace() {
        // Head-only elements and comments immediately after </head> (before body content) defer.
        for html in [
            "<head></head><style>p{}</style><p>x</p>",
            "<head></head>  \n<style>p{}</style><p>x</p>",
            "<head></head><!-- c --><p>x</p>",
        ] {
            assert!(
                sanitize_and_wrap(html, "default-src 'none'", "", "", 256, 15_000).is_none(),
                "html={html}"
            );
        }

        // Head-only elements after body content has started stay in <body>.
        let after_body_content = sanitize_and_wrap(
            "<head></head><p>x</p><style>p{}</style>",
            "default-src 'none'",
            "",
            "",
            256,
            15_000,
        );
        match after_body_content {
            Some(WrapResult::Wrapped(out)) => {
                assert!(out.ends_with("<body><p>x</p><style>p{}</style></body></html>"));
            }
            other => panic!("unexpected result: {other:?}"),
        }

        // Leading ASCII whitespace in fragment text before any head node is dropped.
        match sanitize_and_wrap("  hello", "default-src 'none'", "", "", 256, 15_000) {
            Some(WrapResult::Wrapped(out)) => {
                assert!(out.ends_with("<body>hello</body></html>"), "out={out}");
            }
            other => panic!("unexpected result: {other:?}"),
        }

        // Leading ASCII whitespace after a fragment head node stays in <head>.
        match sanitize_and_wrap(
            "<meta name=\"description\" content=\"x\">\n hello",
            "default-src 'none'",
            "",
            "",
            256,
            15_000,
        ) {
            Some(WrapResult::Wrapped(out)) => {
                assert!(
                    out.contains("<meta name=\"description\" content=\"x\">\n </head><body>hello</body></html>"),
                    "out={out}"
                );
            }
            other => panic!("unexpected result: {other:?}"),
        }

        // Leading ASCII whitespace after </head> before body content is dropped.
        match sanitize_and_wrap(
            "<head></head> hello",
            "default-src 'none'",
            "",
            "",
            256,
            15_000,
        ) {
            Some(WrapResult::Wrapped(out)) => {
                assert!(
                    out.ends_with("</head><body>hello</body></html>"),
                    "out={out}"
                );
            }
            other => panic!("unexpected result: {other:?}"),
        }

        match sanitize_and_wrap(
            "<head></head>  \n<p>x</p>",
            "default-src 'none'",
            "",
            "",
            256,
            15_000,
        ) {
            Some(WrapResult::Wrapped(out)) => {
                assert!(
                    out.ends_with("</head><body><p>x</p></body></html>"),
                    "out={out}"
                );
            }
            other => panic!("unexpected result: {other:?}"),
        }
    }
}
