//! Pure-Rust HTML-to-Markdown and HTML metadata extraction kernels for `AgentPages`.
//!
//! Replaces `Nokogiri::HTML` + `ReverseMarkdown` (with Forem's `CustomPre` and `CustomText`)
//! and `ReverseMarkdown::Cleaner#tidy` + `AgentPages::HtmlConverter.tidy_markdown` on well-formed
//! HTML documents and fragments:
//!
//! - **Tier 1 primitives**:
//!   - [`extract_html_metadata`]: extracts `<title>`, `<meta name="description">`, and
//!     `<link rel="canonical">` in a single pass without building a `libxml2` DOM tree.
//!   - [`html_to_markdown`]: parses HTML into a compact flat arena, selects the content root
//!     (`prefer_main_content`), strips chrome (`STRIP_SELECTORS` + `a.anchor` + `iframe` rewrite),
//!     converts to GitHub-flavored Markdown with 100% parity with Forem's `ReverseMarkdown`
//!     pipeline, and tidies the output.
//! - **Tier 2 fused pipeline kernel**:
//!   - [`extract_html_fallback`]: parses the full HTML document **once** to extract both
//!     page metadata and `prefer_main_content: true` Markdown for `AgentPages::Builders::HtmlFallbackBuilder`,
//!     eliminating two full `Nokogiri::HTML` parses per request.
//!
//! Strict fast-path domain: returns `None` on malformed/unclosed tags, implicit `<p>`/list/table
//! auto-closing, unknown HTML entities, `<title>`/`<meta>`/`<link>` outside `<head>`, or
//! ambiguous constructs so callers transparently fall back to `Nokogiri::HTML` + `ReverseMarkdown`.

use std::borrow::Cow;
use std::collections::HashSet;

use crate::agent_pages::tidy_markdown;

const MAX_NESTING_DEPTH: usize = 128;

/// HTML4/HTML5 void elements that have no closing tag and cannot contain children.
const VOID_ELEMENTS: &[&str] = &[
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source",
    "track", "wbr",
];

/// Block elements that implicitly close an open `<p>` in libxml2 HTML4 parsing.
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
    "listing",
    "main",
    "menu",
    "nav",
    "ol",
    "p",
    "pre",
    "section",
    "table",
    "ul",
    "xmp",
];

/// Tags unconditionally stripped by `AgentPages::HtmlConverter::STRIP_SELECTORS`.
const STRIP_TAGS: &[&str] = &[
    "script", "style", "noscript", "template", "svg", "nav", "aside", "form", "button",
];

/// CSS classes unconditionally stripped by `AgentPages::HtmlConverter::STRIP_SELECTORS`.
const STRIP_CLASSES: &[&str] = &[
    "highlight__panel",
    "js-actions-panel",
    "js-bb-c",
    "js-billboard-container",
    "crayons-bb",
    "skip-content-link",
    "screen-reader-only",
    "crayons-modal",
    "crayons-dropdown",
];

/// Extracted `<head>` metadata for `AgentPages::Builders::HtmlFallbackBuilder`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HtmlMetadata {
    pub title: Option<String>,
    pub description: Option<String>,
    pub canonical: Option<String>,
}

/// Fused metadata + Markdown result for `AgentPages::Builders::HtmlFallbackBuilder`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HtmlFallbackResult {
    pub title: Option<String>,
    pub description: Option<String>,
    pub canonical: Option<String>,
    pub body_markdown: String,
}

#[derive(Debug, Clone)]
struct ElementData {
    tag: String,
    id: Option<String>,
    class: Option<String>,
    href: Option<String>,
    src: Option<String>,
    alt: Option<String>,
    title_attr: Option<String>,
    name_attr: Option<String>,
    content_attr: Option<String>,
    rel_attr: Option<String>,
    aria_hidden_true: bool,
    has_data_display_unit: bool,
}

#[derive(Debug, Clone)]
enum NodeKind {
    Root,
    Element(Box<ElementData>),
    Text(String),
}

#[derive(Debug, Clone)]
struct Node {
    kind: NodeKind,
    parent: Option<usize>,
    children: Vec<usize>,
}

struct Arena {
    nodes: Vec<Node>,
    sibling_pos: Vec<usize>,
}

impl Arena {
    fn new() -> Self {
        Self {
            nodes: vec![Node {
                kind: NodeKind::Root,
                parent: None,
                children: Vec::new(),
            }],
            sibling_pos: Vec::new(),
        }
    }

    fn rebuild_sibling_positions(&mut self) {
        self.sibling_pos.clear();
        self.sibling_pos.resize(self.nodes.len(), 0);
        for node in &self.nodes {
            for (pos, &child) in node.children.iter().enumerate() {
                self.sibling_pos[child] = pos;
            }
        }
    }

    fn push_child(&mut self, parent: usize, kind: NodeKind) -> usize {
        let idx = self.nodes.len();
        self.nodes.push(Node {
            kind,
            parent: Some(parent),
            children: Vec::new(),
        });
        self.nodes[parent].children.push(idx);
        idx
    }

    fn tag_name(&self, idx: usize) -> &str {
        match &self.nodes[idx].kind {
            NodeKind::Root => "document",
            NodeKind::Element(el) => el.tag.as_str(),
            NodeKind::Text(_) => "text",
        }
    }

    fn is_element(&self, idx: usize) -> bool {
        matches!(self.nodes[idx].kind, NodeKind::Element(_))
    }

    fn collect_text(&self, idx: usize, out: &mut String) {
        match &self.nodes[idx].kind {
            NodeKind::Text(t) => out.push_str(t),
            NodeKind::Root | NodeKind::Element(_) => {
                for &child in &self.nodes[idx].children {
                    self.collect_text(child, out);
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

/// Tier 1 Primitive: Extracts `<title>`, `<meta name="description">`, and
/// `<link rel="canonical">` from an HTML document without building a `Nokogiri` DOM.
///
/// Returns `None` if the HTML falls outside the strict fast-path domain.
pub fn extract_html_metadata(html: &str) -> Option<HtmlMetadata> {
    if is_rails_blank(html) {
        return Some(HtmlMetadata {
            title: None,
            description: None,
            canonical: None,
        });
    }
    let arena = parse_html_arena(html)?;
    Some(extract_metadata_from_arena(&arena))
}

/// Tier 1 / Tier 2 Kernel: Converts an HTML fragment or full HTML document into clean
/// agent-friendly Markdown with exact parity to `AgentPages::HtmlConverter.from_html`.
///
/// Returns `None` if the HTML falls outside the strict fast-path domain so Ruby can
/// transparently fall back to `Nokogiri::HTML` + `ReverseMarkdown`.
pub fn html_to_markdown(html: &str, prefer_main_content: bool) -> Option<String> {
    if is_rails_blank(html) {
        return Some(String::new());
    }
    let mut arena = parse_html_arena(html)?;
    convert_arena_to_markdown(&mut arena, prefer_main_content)
}

/// Tier 2 Fused Kernel: Parses the HTML document **once** to extract both `<head>` metadata
/// and `prefer_main_content: true` Markdown for `AgentPages::Builders::HtmlFallbackBuilder`.
///
/// Returns `None` if the HTML falls outside the strict fast-path domain.
pub fn extract_html_fallback(html: &str) -> Option<HtmlFallbackResult> {
    if is_rails_blank(html) {
        return Some(HtmlFallbackResult {
            title: None,
            description: None,
            canonical: None,
            body_markdown: String::new(),
        });
    }
    let mut arena = parse_html_arena(html)?;
    let meta = extract_metadata_from_arena(&arena);
    let body_markdown = convert_arena_to_markdown(&mut arena, true)?;
    Some(HtmlFallbackResult {
        title: meta.title,
        description: meta.description,
        canonical: meta.canonical,
        body_markdown,
    })
}

// ---------------------------------------------------------------------------
// Whitespace & Entity Helpers
// ---------------------------------------------------------------------------

#[inline]
fn is_ruby_strip_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C | 0x00)
}

#[inline]
fn is_ascii_regex_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C)
}

#[inline]
fn ruby_strip(s: &str) -> &str {
    let bytes = s.as_bytes();
    let mut start = 0;
    while start < bytes.len() && is_ruby_strip_ws(bytes[start]) {
        start += 1;
    }
    let mut end = bytes.len();
    while end > start && is_ruby_strip_ws(bytes[end - 1]) {
        end -= 1;
    }
    &s[start..end]
}

#[inline]
fn ruby_rstrip(s: &str) -> &str {
    let bytes = s.as_bytes();
    let mut end = bytes.len();
    while end > 0 && is_ruby_strip_ws(bytes[end - 1]) {
        end -= 1;
    }
    &s[..end]
}

#[inline]
fn is_rails_blank(s: &str) -> bool {
    s.chars().all(|c| c.is_whitespace())
}

#[inline]
fn is_html_space(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0C)
}

#[inline]
fn has_css_class(class_attr: Option<&str>, target: &str) -> bool {
    let Some(cls) = class_attr else {
        return false;
    };
    cls.split([' ', '\t', '\n', '\r', '\x0C'])
        .any(|tok| tok == target)
}

#[inline]
fn is_xml_char(code: u32) -> bool {
    matches!(
        code,
        0x09 | 0x0A | 0x0D | 0x20..=0xD7FF | 0xE000..=0xFFFD | 0x10000..=0x10FFFF
    )
}

/// Decodes HTML entities within a text or attribute slice.
/// Returns `None` on unrecognized or unterminated `&...` sequences to preserve
/// exact libxml2 entity decoding parity via fallback.
fn decode_html_entities(input: &str) -> Option<String> {
    if !input.as_bytes().contains(&b'&') {
        return Some(input.to_string());
    }
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'&' {
            let start = i;
            while i < bytes.len() && bytes[i] != b'&' {
                i += 1;
            }
            out.push_str(&input[start..i]);
            continue;
        }
        // bytes[i] == b'&'
        let next = i + 1;
        if next >= bytes.len()
            || matches!(
                bytes[next],
                b' ' | b'\t' | b'\n' | b'\r' | b'&' | b'<' | b'>' | b'"' | b'\''
            )
        {
            out.push('&');
            i += 1;
            continue;
        }

        // Scan for ';' within a reasonable entity length (max 16 bytes)
        let mut semi = None;
        let max_scan = (i + 16).min(bytes.len());
        for (offset, &b) in bytes[next..max_scan].iter().enumerate() {
            if b == b';' {
                semi = Some(next + offset);
                break;
            }
            if !(b.is_ascii_alphanumeric() || b == b'#') {
                break;
            }
        }

        let end = semi?;
        let entity = &input[next..end];
        if let Some(hex_str) = entity
            .strip_prefix("#x")
            .or_else(|| entity.strip_prefix("#X"))
        {
            if hex_str.is_empty() || hex_str.len() > 6 {
                return None;
            }
            let code = u32::from_str_radix(hex_str, 16).ok()?;
            if !is_xml_char(code) {
                return None;
            }
            let ch = char::from_u32(code)?;
            out.push(ch);
        } else if let Some(dec_str) = entity.strip_prefix('#') {
            if dec_str.is_empty() || dec_str.len() > 7 {
                return None;
            }
            let code = dec_str.parse::<u32>().ok()?;
            if !is_xml_char(code) {
                return None;
            }
            let ch = char::from_u32(code)?;
            out.push(ch);
        } else {
            let decoded = match entity {
                "amp" => "&",
                "lt" => "<",
                "gt" => ">",
                "quot" => "\"",
                "apos" => "'",
                "nbsp" => "\u{00A0}",
                "mdash" => "\u{2014}",
                "ndash" => "\u{2013}",
                "hellip" => "\u{2026}",
                "lsquo" => "\u{2018}",
                "rsquo" => "\u{2019}",
                "ldquo" => "\u{201C}",
                "rdquo" => "\u{201D}",
                "copy" => "\u{00A9}",
                "reg" => "\u{00AE}",
                "trade" => "\u{2122}",
                "bull" => "\u{2022}",
                "middot" => "\u{00B7}",
                "rarr" => "\u{2192}",
                "larr" => "\u{2190}",
                "times" => "\u{00D7}",
                "divide" => "\u{00F7}",
                "laquo" => "\u{00AB}",
                "raquo" => "\u{00BB}",
                _ => return None,
            };
            out.push_str(decoded);
        }
        i = end + 1;
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// Strict Fast-Path HTML Arena Parser
// ---------------------------------------------------------------------------

fn find_closing_tag_ci(bytes: &[u8], from: usize, tag: &[u8]) -> Option<(usize, usize)> {
    let mut i = from;
    while i + 2 + tag.len() < bytes.len() {
        if bytes[i] == b'<' && bytes[i + 1] == b'/' {
            let name_start = i + 2;
            let name_end = name_start + tag.len();
            if name_end < bytes.len() && bytes[name_start..name_end].eq_ignore_ascii_case(tag) {
                let mut j = name_end;
                while j < bytes.len() && is_html_space(bytes[j]) {
                    j += 1;
                }
                if j < bytes.len() && bytes[j] == b'>' {
                    return Some((i, j + 1));
                }
            }
        }
        i += 1;
    }
    None
}

fn contains_bytes_ci(haystack: &[u8], needle: &[u8]) -> bool {
    if needle.is_empty() || haystack.len() < needle.len() {
        return false;
    }
    haystack
        .windows(needle.len())
        .any(|w| w.eq_ignore_ascii_case(needle))
}

/// Returns true if an omitted subtree (`<svg>`, `<noscript>`, `<template>`, `<iframe>`)
/// contains an `id=...` attribute whose value includes an HTML entity (`&`), which could
/// decode to `main-content` or `page-content`.
fn has_entity_encoded_id(bytes: &[u8]) -> bool {
    if !bytes.contains(&b'&') {
        return false;
    }
    let mut i = 0;
    while i + 3 < bytes.len() {
        if (bytes[i] == b'i' || bytes[i] == b'I')
            && (bytes[i + 1] == b'd' || bytes[i + 1] == b'D')
            && (i == 0 || is_html_space(bytes[i - 1]))
        {
            let mut j = i + 2;
            while j < bytes.len() && is_html_space(bytes[j]) {
                j += 1;
            }
            if j < bytes.len() && bytes[j] == b'=' {
                j += 1;
                while j < bytes.len() && is_html_space(bytes[j]) {
                    j += 1;
                }
                if j < bytes.len() {
                    if bytes[j] == b'"' || bytes[j] == b'\'' {
                        let quote = bytes[j];
                        j += 1;
                        while j < bytes.len() && bytes[j] != quote {
                            if bytes[j] == b'&' {
                                return true;
                            }
                            j += 1;
                        }
                    } else {
                        while j < bytes.len() && !is_html_space(bytes[j]) && bytes[j] != b'>' {
                            if bytes[j] == b'&' {
                                return true;
                            }
                            j += 1;
                        }
                    }
                }
                i = j;
                continue;
            }
        }
        i += 1;
    }
    false
}

/// Returns true if raw bytes inside an opaque/skipped subtree (`<svg>`, `<noscript>`,
/// `<template>`, `<iframe>`) could contain a `MAIN_CONTENT_SELECTORS` candidate
/// (`main`, `#main-content`, `article`, `#page-content`, `body`).
fn may_contain_main_content_candidate(inner: &[u8]) -> bool {
    contains_bytes_ci(inner, b"<main")
        || contains_bytes_ci(inner, b"<article")
        || contains_bytes_ci(inner, b"<body")
        || contains_bytes_ci(inner, b"main-content")
        || contains_bytes_ci(inner, b"page-content")
        || has_entity_encoded_id(inner)
}

fn parse_html_arena(html: &str) -> Option<Arena> {
    let bytes = html.as_bytes();
    if bytes.contains(&0) {
        return None;
    }

    let mut arena = Arena::new();
    let mut stack: Vec<usize> = vec![0]; // 0 == Root
    let mut attr_names_seen: HashSet<String> = HashSet::new();
    let mut seen_any_element = false;
    let mut i = 0;

    while i < bytes.len() {
        if bytes[i] != b'<' {
            let start = i;
            while i < bytes.len() && bytes[i] != b'<' {
                i += 1;
            }
            let decoded = decode_html_entities(&html[start..i])?;
            let parent = *stack.last()?;
            // Preserve separate text nodes across skipped comments so CustomText
            // processes each text node's border newlines independently.
            arena.push_child(parent, NodeKind::Text(decoded));
            continue;
        }

        // bytes[i] == b'<'
        if i + 1 >= bytes.len() {
            return None;
        }
        let next = bytes[i + 1];

        // Comment or DOCTYPE
        if next == b'!' {
            if bytes[i..].starts_with(b"<!--") {
                let comment_start = i + 4;
                // Find closing "-->"
                let mut j = comment_start;
                let mut found = None;
                while j + 2 < bytes.len() {
                    if bytes[j] == b'-' && bytes[j + 1] == b'-' && bytes[j + 2] == b'>' {
                        found = Some(j + 3);
                        break;
                    }
                    j += 1;
                }
                i = found?;
                continue;
            }
            // <!DOCTYPE ...> only at top level before elements
            if !seen_any_element
                && bytes.len() >= i + 9
                && bytes[i..i + 9].eq_ignore_ascii_case(b"<!doctype")
            {
                let mut j = i + 9;
                while j < bytes.len() && bytes[j] != b'>' {
                    if bytes[j] == b'<' {
                        return None;
                    }
                    j += 1;
                }
                if j >= bytes.len() {
                    return None;
                }
                i = j + 1;
                continue;
            }
            return None;
        }

        // Processing instruction <?...?>
        if next == b'?' {
            return None;
        }

        // Closing tag </tag>
        if next == b'/' {
            let name_start = i + 2;
            let mut j = name_start;
            while j < bytes.len() && (bytes[j].is_ascii_alphanumeric() || bytes[j] == b'-') {
                j += 1;
            }
            if j == name_start {
                return None;
            }
            let close_tag = html[name_start..j].to_ascii_lowercase();
            while j < bytes.len() && is_html_space(bytes[j]) {
                j += 1;
            }
            if j >= bytes.len() || bytes[j] != b'>' {
                return None;
            }
            i = j + 1;

            if stack.len() <= 1 {
                return None;
            }
            let top = *stack.last()?;
            if arena.tag_name(top) != close_tag {
                return None;
            }
            stack.pop();
            continue;
        }

        // Opening tag <tag ...>
        if !next.is_ascii_alphabetic() {
            return None;
        }
        let name_start = i + 1;
        let mut j = name_start;
        while j < bytes.len() && (bytes[j].is_ascii_alphanumeric() || bytes[j] == b'-') {
            j += 1;
        }
        let tag = html[name_start..j].to_ascii_lowercase();
        seen_any_element = true;

        // Parse attributes
        attr_names_seen.clear();
        let mut id: Option<String> = None;
        let mut class: Option<String> = None;
        let mut href: Option<String> = None;
        let mut src: Option<String> = None;
        let mut alt: Option<String> = None;
        let mut title_attr: Option<String> = None;
        let mut name_attr: Option<String> = None;
        let mut content_attr: Option<String> = None;
        let mut rel_attr: Option<String> = None;
        let mut aria_hidden_true = false;
        let mut has_data_display_unit = false;
        let mut self_closing = false;

        loop {
            let had_ws = j < bytes.len() && is_html_space(bytes[j]);
            while j < bytes.len() && is_html_space(bytes[j]) {
                j += 1;
            }
            if j >= bytes.len() {
                return None;
            }
            if bytes[j] == b'>' {
                j += 1;
                break;
            }
            if bytes[j] == b'/' && j + 1 < bytes.len() && bytes[j + 1] == b'>' {
                self_closing = true;
                j += 2;
                break;
            }
            if !had_ws && !attr_names_seen.is_empty() {
                // Missing whitespace between attributes (e.g. a="1"b="2") - defer
                return None;
            }

            // Attribute name
            let attr_start = j;
            while j < bytes.len()
                && !is_html_space(bytes[j])
                && !matches!(bytes[j], b'=' | b'>' | b'/' | b'<' | b'"' | b'\'')
            {
                if !bytes[j].is_ascii() {
                    return None;
                }
                j += 1;
            }
            if j == attr_start {
                return None;
            }
            let attr_name = html[attr_start..j].to_ascii_lowercase();
            if !attr_names_seen.insert(attr_name.clone()) {
                return None;
            }

            let mut eq_pos = j;
            while eq_pos < bytes.len() && is_html_space(bytes[eq_pos]) {
                eq_pos += 1;
            }

            let attr_val = if eq_pos < bytes.len() && bytes[eq_pos] == b'=' {
                j = eq_pos + 1;
                while j < bytes.len() && is_html_space(bytes[j]) {
                    j += 1;
                }
                if j >= bytes.len() {
                    return None;
                }
                if bytes[j] == b'"' || bytes[j] == b'\'' {
                    let quote = bytes[j];
                    j += 1;
                    let val_start = j;
                    while j < bytes.len() && bytes[j] != quote {
                        j += 1;
                    }
                    if j >= bytes.len() {
                        return None;
                    }
                    let raw = &html[val_start..j];
                    j += 1;
                    decode_html_entities(raw)?
                } else {
                    let val_start = j;
                    while j < bytes.len()
                        && !is_html_space(bytes[j])
                        && !matches!(bytes[j], b'>' | b'"' | b'\'' | b'<' | b'=' | b'`')
                    {
                        j += 1;
                    }
                    if j == val_start {
                        return None;
                    }
                    decode_html_entities(&html[val_start..j])?
                }
            } else {
                String::new()
            };

            match attr_name.as_str() {
                "id" => id = Some(attr_val),
                "class" => class = Some(attr_val),
                "href" => href = Some(attr_val),
                "src" => src = Some(attr_val),
                "alt" => alt = Some(attr_val),
                "title" => title_attr = Some(attr_val),
                "name" => name_attr = Some(attr_val),
                "content" => content_attr = Some(attr_val),
                "rel" => rel_attr = Some(attr_val),
                "aria-hidden" => aria_hidden_true = attr_val == "true",
                "data-display-unit" => has_data_display_unit = true,
                _ => {}
            }
        }

        i = j;

        let parent = *stack.last()?;
        let parent_tag = arena.tag_name(parent);

        // Enforce strict nesting domain (defer on HTML4 implicit auto-closing)
        if parent_tag == "p" && P_CLOSING_ELEMENTS.contains(&tag.as_str()) {
            return None;
        }
        if parent_tag == "li" && tag == "li" {
            return None;
        }
        if matches!(parent_tag, "td" | "th") && matches!(tag.as_str(), "td" | "th") {
            return None;
        }
        if parent_tag == "tr" && tag == "tr" {
            return None;
        }
        // libxml2 HTML4 implicitly closes an open <form> or <a> when nested
        if matches!(tag.as_str(), "form" | "a")
            && stack.iter().any(|&anc| arena.tag_name(anc) == tag.as_str())
        {
            return None;
        }
        // <title>, <meta>, <link> outside <head> get hoisted into <head> by libxml2
        if matches!(tag.as_str(), "title" | "meta" | "link") && parent_tag != "head" {
            return None;
        }

        let is_void = VOID_ELEMENTS.contains(&tag.as_str());
        if self_closing && !is_void {
            // HTML4 libxml2 does not self-close non-void tags (e.g. <div/> stays open)
            return None;
        }

        // Special rawtext / opaque elements
        let make_elem = |tag,
                         id,
                         class,
                         href,
                         src,
                         alt,
                         title_attr,
                         name_attr,
                         content_attr,
                         rel_attr,
                         aria_hidden_true,
                         has_data_display_unit| {
            NodeKind::Element(Box::new(ElementData {
                tag,
                id,
                class,
                href,
                src,
                alt,
                title_attr,
                name_attr,
                content_attr,
                rel_attr,
                aria_hidden_true,
                has_data_display_unit,
            }))
        };

        if matches!(tag.as_str(), "script" | "style") {
            let (close_start, close_end) = find_closing_tag_ci(bytes, i, tag.as_bytes())?;
            let inner = &bytes[i..close_start];
            if contains_bytes_ci(inner, b"<!--") {
                return None;
            }
            arena.push_child(
                parent,
                make_elem(
                    tag,
                    id,
                    class,
                    href,
                    src,
                    alt,
                    title_attr,
                    name_attr,
                    content_attr,
                    rel_attr,
                    aria_hidden_true,
                    has_data_display_unit,
                ),
            );
            i = close_end;
            continue;
        }

        if tag == "title" {
            let (close_start, close_end) = find_closing_tag_ci(bytes, i, b"title")?;
            if bytes[i..close_start].contains(&b'<') {
                return None;
            }
            let decoded = decode_html_entities(&html[i..close_start])?;
            let elem = arena.push_child(
                parent,
                make_elem(
                    tag,
                    id,
                    class,
                    href,
                    src,
                    alt,
                    title_attr,
                    name_attr,
                    content_attr,
                    rel_attr,
                    aria_hidden_true,
                    has_data_display_unit,
                ),
            );
            if !decoded.is_empty() {
                arena.push_child(elem, NodeKind::Text(decoded));
            }
            i = close_end;
            continue;
        }

        if tag == "svg" {
            // Skip entire balanced <svg>...</svg> subtree (it is always stripped by STRIP_SELECTORS)
            let end_pos = skip_balanced_svg(bytes, i)?;
            if may_contain_main_content_candidate(&bytes[i..end_pos]) {
                return None;
            }
            arena.push_child(
                parent,
                make_elem(
                    tag,
                    id,
                    class,
                    href,
                    src,
                    alt,
                    title_attr,
                    name_attr,
                    content_attr,
                    rel_attr,
                    aria_hidden_true,
                    has_data_display_unit,
                ),
            );
            i = end_pos;
            continue;
        }

        if matches!(tag.as_str(), "noscript" | "template") {
            let (close_start, close_end) = find_closing_tag_ci(bytes, i, tag.as_bytes())?;
            let inner = &bytes[i..close_start];
            // Defer if nested same-tag or if it could contain a main content selector
            let open_needle = if tag == "noscript" {
                b"<noscript".as_slice()
            } else {
                b"<template".as_slice()
            };
            if contains_bytes_ci(inner, open_needle) || may_contain_main_content_candidate(inner) {
                return None;
            }
            arena.push_child(
                parent,
                make_elem(
                    tag,
                    id,
                    class,
                    href,
                    src,
                    alt,
                    title_attr,
                    name_attr,
                    content_attr,
                    rel_attr,
                    aria_hidden_true,
                    has_data_display_unit,
                ),
            );
            i = close_end;
            continue;
        }

        if tag == "iframe" {
            let (close_start, close_end) = find_closing_tag_ci(bytes, i, b"iframe")?;
            let inner = &bytes[i..close_start];
            if contains_bytes_ci(inner, b"<iframe") || may_contain_main_content_candidate(inner) {
                return None;
            }
            arena.push_child(
                parent,
                make_elem(
                    tag,
                    id,
                    class,
                    href,
                    src,
                    alt,
                    title_attr,
                    name_attr,
                    content_attr,
                    rel_attr,
                    aria_hidden_true,
                    has_data_display_unit,
                ),
            );
            i = close_end;
            continue;
        }

        let elem = arena.push_child(
            parent,
            make_elem(
                tag,
                id,
                class,
                href,
                src,
                alt,
                title_attr,
                name_attr,
                content_attr,
                rel_attr,
                aria_hidden_true,
                has_data_display_unit,
            ),
        );

        if !is_void {
            if stack.len() >= MAX_NESTING_DEPTH {
                return None;
            }
            stack.push(elem);
        }
    }

    // All non-void elements must be explicitly closed
    if stack.len() != 1 {
        return None;
    }

    Some(arena)
}

/// Scans past a balanced `<svg>...</svg>` subtree, supporting nested `<svg>` tags
/// and XML-style self-closing child elements (`<path .../>`). Returns the byte offset
/// immediately after the matching `</svg>`.
fn skip_balanced_svg(bytes: &[u8], mut i: usize) -> Option<usize> {
    let mut depth: usize = 1;
    while i < bytes.len() {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        if bytes[i..].starts_with(b"<!--") {
            let mut j = i + 4;
            let mut found = None;
            while j + 2 < bytes.len() {
                if bytes[j] == b'-' && bytes[j + 1] == b'-' && bytes[j + 2] == b'>' {
                    found = Some(j + 3);
                    break;
                }
                j += 1;
            }
            i = found?;
            continue;
        }
        if i + 5 < bytes.len() && bytes[i..i + 5].eq_ignore_ascii_case(b"</svg") {
            let mut j = i + 5;
            while j < bytes.len() && is_html_space(bytes[j]) {
                j += 1;
            }
            if j < bytes.len() && bytes[j] == b'>' {
                depth -= 1;
                i = j + 1;
                if depth == 0 {
                    return Some(i);
                }
                continue;
            }
        }
        if i + 4 < bytes.len()
            && bytes[i..i + 4].eq_ignore_ascii_case(b"<svg")
            && (is_html_space(bytes[i + 4]) || matches!(bytes[i + 4], b'>' | b'/'))
        {
            // Advance to end of this opening tag, respecting quotes
            let mut j = i + 4;
            let mut quote: Option<u8> = None;
            while j < bytes.len() {
                let b = bytes[j];
                if let Some(q) = quote {
                    if b == q {
                        quote = None;
                    }
                } else if b == b'"' || b == b'\'' {
                    quote = Some(b);
                } else if b == b'>' {
                    let is_self_closing = j > i + 4 && bytes[j - 1] == b'/';
                    if !is_self_closing {
                        depth += 1;
                    }
                    i = j + 1;
                    break;
                }
                j += 1;
            }
            if j >= bytes.len() {
                return None;
            }
            continue;
        }
        // Advance past any other tag respecting quoted attribute values
        let mut j = i + 1;
        let mut quote: Option<u8> = None;
        while j < bytes.len() {
            let b = bytes[j];
            if let Some(q) = quote {
                if b == q {
                    quote = None;
                }
            } else if b == b'"' || b == b'\'' {
                quote = Some(b);
            } else if b == b'>' {
                i = j + 1;
                break;
            }
            j += 1;
        }
        if j >= bytes.len() {
            return None;
        }
    }
    None
}

// ---------------------------------------------------------------------------
// Metadata Extraction
// ---------------------------------------------------------------------------

fn extract_metadata_from_arena(arena: &Arena) -> HtmlMetadata {
    let mut title_found = false;
    let mut desc_found = false;
    let mut canon_found = false;
    let mut title: Option<String> = None;
    let mut description: Option<String> = None;
    let mut canonical: Option<String> = None;

    // Nodes in the arena are already stored in exact document pre-order!
    for (idx, node) in arena.nodes.iter().enumerate() {
        if title_found && desc_found && canon_found {
            break;
        }
        if let NodeKind::Element(el) = &node.kind {
            if !title_found && el.tag == "title" {
                title_found = true;
                let mut raw = String::new();
                arena.collect_text(idx, &mut raw);
                let stripped = ruby_strip(&raw);
                if !is_rails_blank(stripped) {
                    title = Some(stripped.to_string());
                }
            } else if !desc_found
                && el.tag == "meta"
                && el.name_attr.as_deref() == Some("description")
            {
                desc_found = true;
                if let Some(content) = &el.content_attr {
                    let stripped = ruby_strip(content);
                    if !is_rails_blank(stripped) {
                        description = Some(stripped.to_string());
                    }
                }
            } else if !canon_found
                && el.tag == "link"
                && el.rel_attr.as_deref() == Some("canonical")
            {
                canon_found = true;
                if let Some(h) = &el.href {
                    let stripped = ruby_strip(h);
                    if !is_rails_blank(stripped) {
                        canonical = Some(stripped.to_string());
                    }
                }
            }
        }
    }

    HtmlMetadata {
        title,
        description,
        canonical,
    }
}

// ---------------------------------------------------------------------------
// Content Root Selection & DOM Cleaning
// ---------------------------------------------------------------------------

fn select_content_root(arena: &Arena, prefer_main_content: bool) -> usize {
    if prefer_main_content {
        // Priority: main, #main-content, article, #page-content, body
        let mut best: [Option<usize>; 5] = [None; 5];
        for (idx, node) in arena.nodes.iter().enumerate() {
            if let NodeKind::Element(el) = &node.kind {
                if best[0].is_none() && el.tag == "main" {
                    best[0] = Some(idx);
                    break; // Highest priority found
                }
                if best[1].is_none() && el.id.as_deref() == Some("main-content") {
                    best[1] = Some(idx);
                }
                if best[2].is_none() && el.tag == "article" {
                    best[2] = Some(idx);
                }
                if best[3].is_none() && el.id.as_deref() == Some("page-content") {
                    best[3] = Some(idx);
                }
                if best[4].is_none() && el.tag == "body" {
                    best[4] = Some(idx);
                }
            }
        }
        if let Some(candidate) = best.into_iter().flatten().next() {
            return candidate;
        }
        0
    } else {
        for (idx, node) in arena.nodes.iter().enumerate() {
            if let NodeKind::Element(el) = &node.kind {
                if el.tag == "body" {
                    return idx;
                }
            }
        }
        0
    }
}

fn should_strip_element(node: &Node) -> bool {
    let NodeKind::Element(el) = &node.kind else {
        return false;
    };

    if STRIP_TAGS.contains(&el.tag.as_str()) {
        return true;
    }
    if el.aria_hidden_true || el.has_data_display_unit {
        return true;
    }
    if el.tag == "header" && has_css_class(el.class.as_deref(), "crayons-header") {
        return true;
    }
    if el.tag == "footer" && has_css_class(el.class.as_deref(), "crayons-footer") {
        return true;
    }
    if el.tag == "a" && has_css_class(el.class.as_deref(), "anchor") {
        return true;
    }
    if let Some(cls) = el.class.as_deref() {
        for token in cls.split([' ', '\t', '\n', '\r', '\x0C']) {
            if STRIP_CLASSES.contains(&token) {
                return true;
            }
        }
    }
    false
}

/// Applies `AgentPages::HtmlConverter#clean_dom!(root)` in-place on descendants of `root`.
fn clean_dom_descendants(arena: &mut Arena, parent: usize) {
    let original_children = std::mem::take(&mut arena.nodes[parent].children);
    let mut kept = Vec::with_capacity(original_children.len());

    for child in original_children {
        if should_strip_element(&arena.nodes[child]) {
            continue;
        }
        let iframe_src = match &arena.nodes[child].kind {
            NodeKind::Element(el) if el.tag == "iframe" => {
                Some(el.src.as_deref().map(ruby_strip).unwrap_or("").to_string())
            }
            _ => None,
        };
        if let Some(src_str) = iframe_src {
            if src_str.starts_with("http://") || src_str.starts_with("https://") {
                // Replace <iframe> with <p><a href="src">src</a></p>
                let p_idx = arena.nodes.len();
                arena.nodes.push(Node {
                    kind: NodeKind::Element(Box::new(ElementData {
                        tag: "p".to_string(),
                        id: None,
                        class: None,
                        href: None,
                        src: None,
                        alt: None,
                        title_attr: None,
                        name_attr: None,
                        content_attr: None,
                        rel_attr: None,
                        aria_hidden_true: false,
                        has_data_display_unit: false,
                    })),
                    parent: Some(parent),
                    children: Vec::new(),
                });
                let a_idx = arena.push_child(
                    p_idx,
                    NodeKind::Element(Box::new(ElementData {
                        tag: "a".to_string(),
                        id: None,
                        class: None,
                        href: Some(src_str.clone()),
                        src: None,
                        alt: None,
                        title_attr: None,
                        name_attr: None,
                        content_attr: None,
                        rel_attr: None,
                        aria_hidden_true: false,
                        has_data_display_unit: false,
                    })),
                );
                arena.push_child(a_idx, NodeKind::Text(src_str));
                kept.push(p_idx);
            }
            // Otherwise iframe is removed
            continue;
        }

        clean_dom_descendants(arena, child);
        kept.push(child);
    }

    arena.nodes[parent].children = kept;
}

// ---------------------------------------------------------------------------
// ReverseMarkdown Conversion (github_flavored: true, unknown_tags: :bypass,
// + Forem CustomPre & CustomText)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, Default)]
struct ConvState {
    already_strong: bool,
    already_italic: bool,
    already_crossed_out: bool,
    already_processed: bool,
    ol_count: usize,
}

fn convert_arena_to_markdown(arena: &mut Arena, prefer_main_content: bool) -> Option<String> {
    let root = select_content_root(arena, prefer_main_content);
    clean_dom_descendants(arena, root);
    arena.rebuild_sibling_positions();

    let mut raw = String::new();
    convert_node(arena, root, ConvState::default(), &mut raw)?;

    let cleaned = reverse_markdown_cleaner_tidy(&raw);
    Some(tidy_markdown(&cleaned))
}

fn convert_children(arena: &Arena, idx: usize, state: ConvState, out: &mut String) -> Option<()> {
    for &child in &arena.nodes[idx].children {
        convert_node(arena, child, state, out)?;
    }
    Some(())
}

fn convert_node(arena: &Arena, idx: usize, state: ConvState, out: &mut String) -> Option<()> {
    match &arena.nodes[idx].kind {
        NodeKind::Root => {
            convert_children(arena, idx, state, out)?;
            Some(())
        }
        NodeKind::Text(text) => {
            let parent_tag = arena.nodes[idx]
                .parent
                .map(|p| arena.tag_name(p))
                .unwrap_or("document");
            convert_custom_text(text, parent_tag, out);
            Some(())
        }
        NodeKind::Element(el) => {
            let tag = &el.tag;
            let class = &el.class;
            let href = &el.href;
            let src = &el.src;
            let alt = &el.alt;
            let title_attr = &el.title_attr;
            match tag.as_str() {
                "colgroup" | "col" | "head" => Some(()),
                "br" => {
                    out.push_str("  \n");
                    Some(())
                }
                "hr" => {
                    out.push_str("\n* * *\n");
                    Some(())
                }
                "p" => {
                    let mut inner = String::new();
                    convert_children(arena, idx, state, &mut inner)?;
                    out.push_str("\n\n");
                    out.push_str(ruby_strip(&inner));
                    out.push_str("\n\n");
                    Some(())
                }
                "div" | "article" => {
                    out.push('\n');
                    convert_children(arena, idx, state, out)?;
                    out.push('\n');
                    Some(())
                }
                "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                    let level = (tag.as_bytes()[1] - b'0') as usize;
                    out.push('\n');
                    for _ in 0..level {
                        out.push('#');
                    }
                    out.push(' ');
                    convert_children(arena, idx, state, out)?;
                    out.push('\n');
                    Some(())
                }
                "strong" | "b" => {
                    let mut next_state = state;
                    next_state.already_strong = true;
                    let mut content = String::new();
                    convert_children(arena, idx, next_state, &mut content)?;
                    if ruby_strip(&content).is_empty() || state.already_strong {
                        out.push_str(&content);
                    } else {
                        if content.as_bytes().contains(&b'\n') {
                            return None;
                        }
                        let (lead, mid, trail) = split_inline_border_ws(&content);
                        out.push_str(lead);
                        out.push_str("**");
                        out.push_str(mid);
                        out.push_str("**");
                        out.push_str(trail);
                    }
                    Some(())
                }
                "em" | "i" => {
                    let mut next_state = state;
                    next_state.already_italic = true;
                    let mut content = String::new();
                    convert_children(arena, idx, next_state, &mut content)?;
                    if ruby_strip(&content).is_empty() || state.already_italic {
                        out.push_str(&content);
                    } else {
                        if content.as_bytes().contains(&b'\n') {
                            return None;
                        }
                        let (lead, mid, trail) = split_inline_border_ws(&content);
                        out.push_str(lead);
                        out.push('_');
                        out.push_str(mid);
                        out.push('_');
                        out.push_str(trail);
                    }
                    Some(())
                }
                "del" | "s" | "strike" => {
                    let mut next_state = state;
                    next_state.already_crossed_out = true;
                    let mut content = String::new();
                    convert_children(arena, idx, next_state, &mut content)?;
                    if ruby_strip(&content).is_empty() || state.already_crossed_out {
                        out.push_str(&content);
                    } else {
                        out.push_str("~~");
                        out.push_str(&content);
                        out.push_str("~~");
                    }
                    Some(())
                }
                "details" | "summary" => {
                    let mut next_state = state;
                    next_state.already_processed = true;
                    let mut content = String::new();
                    convert_children(arena, idx, next_state, &mut content)?;
                    if ruby_strip(&content).is_empty() || state.already_processed {
                        out.push_str(&content);
                    } else {
                        out.push('#');
                        out.push_str(&content);
                    }
                    Some(())
                }
                "code" => {
                    out.push('`');
                    arena.collect_text(idx, out);
                    out.push('`');
                    Some(())
                }
                "pre" => {
                    let mut content = String::new();
                    for &child in &arena.nodes[idx].children {
                        match &arena.nodes[child].kind {
                            NodeKind::Text(t) => content.push_str(t),
                            NodeKind::Element(cel) if cel.tag == "code" => {
                                arena.collect_text(child, &mut content);
                            }
                            NodeKind::Element(cel) if cel.tag == "br" => {
                                content.push('\n');
                            }
                            _ => {
                                convert_node(arena, child, state, &mut content)?;
                            }
                        }
                    }
                    let lang = custom_pre_language(arena, idx, class.as_deref());
                    out.push_str("\n```");
                    if let Some(l) = lang {
                        out.push_str(l);
                    }
                    out.push('\n');
                    out.push_str(&content);
                    out.push_str("\n```\n");
                    Some(())
                }
                "blockquote" => {
                    let mut content = String::new();
                    convert_children(arena, idx, state, &mut content)?;
                    let stripped = ruby_strip(&content);
                    let compacted = remove_newlines(stripped);
                    out.push_str("\n\n> ");
                    let mut first = true;
                    for line in ruby_lines(&compacted) {
                        if !first {
                            out.push_str("> ");
                        }
                        first = false;
                        out.push_str(line);
                    }
                    out.push_str("\n\n");
                    Some(())
                }
                "a" => {
                    let mut name = String::new();
                    convert_children(arena, idx, state, &mut name)?;
                    let href_str = href.as_deref().unwrap_or("");
                    if href_str.is_empty() || name.is_empty() {
                        out.push_str(&name);
                    } else {
                        if preceding_text_ends_with_bang(arena, idx) {
                            out.push(' ');
                        }
                        out.push('[');
                        out.push_str(&name);
                        out.push_str("](");
                        out.push_str(href_str);
                        push_extracted_title(title_attr.as_deref(), out);
                        out.push(')');
                    }
                    Some(())
                }
                "img" => {
                    out.push_str(" ![");
                    if let Some(a) = alt.as_deref() {
                        out.push_str(a);
                    }
                    out.push_str("](");
                    if let Some(s) = src.as_deref() {
                        out.push_str(s);
                    }
                    push_extracted_title(title_attr.as_deref(), out);
                    out.push(')');
                    Some(())
                }
                "ul" | "ol" => {
                    let mut next_state = state;
                    next_state.ol_count = state.ol_count + 1;
                    out.push('\n');
                    convert_children(arena, idx, next_state, out)?;
                    Some(())
                }
                "li" => {
                    let first_elem = arena.nodes[idx]
                        .children
                        .iter()
                        .copied()
                        .find(|&c| arena.is_element(c));
                    let contains_child_p = first_elem
                        .map(|c| arena.tag_name(c) == "p")
                        .unwrap_or(false);
                    let content_node = if contains_child_p {
                        first_elem.unwrap()
                    } else {
                        idx
                    };
                    let mut content = String::new();
                    convert_children(arena, content_node, state, &mut content)?;

                    let indent_levels = state.ol_count.saturating_sub(1);
                    for _ in 0..indent_levels {
                        out.push_str("  ");
                    }
                    let parent_idx = arena.nodes[idx].parent;
                    if let Some(p) = parent_idx {
                        if arena.tag_name(p) == "ol" {
                            let mut li_index = 0usize;
                            for &sib in &arena.nodes[p].children {
                                if sib == idx {
                                    break;
                                }
                                if arena.tag_name(sib) == "li" {
                                    li_index += 1;
                                }
                            }
                            out.push_str(&(li_index + 1).to_string());
                            out.push_str(". ");
                        } else {
                            out.push_str("- ");
                        }
                    } else {
                        out.push_str("- ");
                    }

                    // Ruby String#chomp removes trailing \r\n, \n, or \r
                    let chomped = ruby_chomp(&content);
                    out.push_str(chomped);
                    out.push('\n');
                    if contains_child_p {
                        out.push('\n');
                    }
                    Some(())
                }
                "figure" => {
                    let mut content = String::new();
                    convert_children(arena, idx, state, &mut content)?;
                    out.push('\n');
                    out.push_str(ruby_strip(&content));
                    out.push('\n');
                    Some(())
                }
                "figcaption" => {
                    let mut text = String::new();
                    arena.collect_text(idx, &mut text);
                    let stripped = ruby_strip(&text);
                    if !stripped.is_empty() {
                        out.push_str("\n_");
                        out.push_str(stripped);
                        out.push_str("_\n");
                    }
                    Some(())
                }
                "table" => {
                    out.push_str("\n\n");
                    convert_children(arena, idx, state, out)?;
                    out.push('\n');
                    Some(())
                }
                "tr" => {
                    let mut content = String::new();
                    convert_children(arena, idx, state, &mut content)?;
                    let trimmed = ruby_rstrip(&content);
                    out.push('|');
                    out.push_str(trimmed);
                    out.push('\n');

                    let elem_children: Vec<usize> = arena.nodes[idx]
                        .children
                        .iter()
                        .copied()
                        .filter(|&c| arena.is_element(c))
                        .collect();
                    if elem_children.iter().all(|&c| arena.tag_name(c) == "th") {
                        out.push_str("| ");
                        for (k, _) in elem_children.iter().enumerate() {
                            if k > 0 {
                                out.push_str(" | ");
                            }
                            out.push_str("---");
                        }
                        out.push_str(" |\n");
                    }
                    Some(())
                }
                "td" | "th" => {
                    out.push(' ');
                    convert_children(arena, idx, state, out)?;
                    out.push_str(" |");
                    Some(())
                }
                // All other tags (html, body, span, main, section, thead, tbody, tfoot, unknown_tags: :bypass)
                _ => convert_children(arena, idx, state, out),
            }
        }
    }
}

/// Finds `node.at_xpath("preceding::text()[1]")` in document order and checks
/// whether its text ends with `'!'`.
fn preceding_text_ends_with_bang(arena: &Arena, target: usize) -> bool {
    let mut cur = target;
    while let Some(parent) = arena.nodes[cur].parent {
        let siblings = &arena.nodes[parent].children;
        let pos = arena.sibling_pos[cur];
        if let Some(prev_siblings) = siblings.get(..pos) {
            for &prev_sib in prev_siblings.iter().rev() {
                if let Some(last_text) = find_last_text_in_subtree(arena, prev_sib) {
                    return last_text.ends_with('!');
                }
            }
        }
        cur = parent;
    }
    false
}

fn find_last_text_in_subtree(arena: &Arena, idx: usize) -> Option<&str> {
    match &arena.nodes[idx].kind {
        NodeKind::Text(t) => Some(t.as_str()),
        NodeKind::Root | NodeKind::Element(_) => {
            for &child in arena.nodes[idx].children.iter().rev() {
                if let Some(t) = find_last_text_in_subtree(arena, child) {
                    return Some(t);
                }
            }
            None
        }
    }
}

/// Exact equivalent of `ReverseMarkdown::Converters::CustomText`.
fn convert_custom_text(text: &str, parent_tag: &str, out: &mut String) {
    if ruby_strip(text).is_empty() {
        if matches!(parent_tag, "ol" | "ul") {
            return;
        }
        if text == " " {
            out.push(' ');
        }
        return;
    }

    // 1. preserve_nbsp: \u00A0 -> &nbsp;
    let step1 = if text.contains('\u{00A0}') {
        std::borrow::Cow::Owned(text.replace('\u{00A0}', "&nbsp;"))
    } else {
        std::borrow::Cow::Borrowed(text)
    };

    // 2. remove_border_newlines: \A\n+ and \n+\z
    let step2 = step1.trim_start_matches('\n').trim_end_matches('\n');

    // 3. remove_inner_newlines: tr("\r\n\t", " ").squeeze(" ")
    let mut step3 = String::with_capacity(step2.len());
    let mut prev_space = false;
    for ch in step2.chars() {
        let mapped = if matches!(ch, '\r' | '\n' | '\t') {
            ' '
        } else {
            ch
        };
        if mapped == ' ' {
            if !prev_space {
                step3.push(' ');
                prev_space = true;
            }
        } else {
            step3.push(mapped);
            prev_space = false;
        }
    }

    // 4. escape_keychars: (?<!\\)[*_] -> \* / \_
    let mut step4 = String::with_capacity(step3.len() + 4);
    escape_keychars_into(&step3, &mut step4);

    // 5. preserve_keychars_within_backticks: /`.*?`/ -> unescape \_ and \*
    if !step4.as_bytes().contains(&b'`') {
        out.push_str(&step4);
        return;
    }

    let bytes = step4.as_bytes();
    let mut pos = 0;
    while pos < bytes.len() {
        if let Some(rel_open) = bytes[pos..].iter().position(|&b| b == b'`') {
            let open = pos + rel_open;
            if let Some(rel_close) = bytes[open + 1..].iter().position(|&b| b == b'`') {
                let close = open + 1 + rel_close;
                out.push_str(&step4[pos..open]);
                let span = &step4[open..=close];
                let unescaped = span.replace("\\_", "_").replace("\\*", "*");
                out.push_str(&unescaped);
                pos = close + 1;
                continue;
            }
        }
        out.push_str(&step4[pos..]);
        break;
    }
}

fn escape_keychars_into(s: &str, out: &mut String) {
    let bytes = s.as_bytes();
    let mut prev_backslash = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if (b == b'*' || b == b'_') && !prev_backslash {
            out.push('\\');
            out.push(b as char);
            prev_backslash = false;
            i += 1;
        } else if b < 0x80 {
            out.push(b as char);
            prev_backslash = b == b'\\';
            i += 1;
        } else {
            let ch = s[i..].chars().next().unwrap();
            out.push(ch);
            prev_backslash = false;
            i += ch.len_utf8();
        }
    }
}

fn push_extracted_title(title_attr: Option<&str>, out: &mut String) {
    let Some(raw) = title_attr else {
        return;
    };
    if raw.is_empty() {
        return;
    }
    out.push_str(" \"");
    escape_keychars_into(raw, out);
    out.push('"');
}

fn split_inline_border_ws(s: &str) -> (&str, &str, &str) {
    let bytes = s.as_bytes();
    let mut start = 0;
    while start < bytes.len() && is_ascii_regex_ws(bytes[start]) {
        start += 1;
    }
    let mut end = bytes.len();
    while end > start && is_ascii_regex_ws(bytes[end - 1]) {
        end -= 1;
    }
    (&s[..start], &s[start..end], &s[end..])
}

fn ruby_chomp(s: &str) -> &str {
    if let Some(stripped) = s.strip_suffix("\r\n") {
        stripped
    } else if let Some(stripped) = s.strip_suffix('\n') {
        stripped
    } else if let Some(stripped) = s.strip_suffix('\r') {
        stripped
    } else {
        s
    }
}

/// Splits a string like Ruby's `String#lines` (each chunk keeps its trailing `\n`).
fn ruby_lines(s: &str) -> Vec<&str> {
    if s.is_empty() {
        return Vec::new();
    }
    let bytes = s.as_bytes();
    let mut lines = Vec::new();
    let mut start = 0;
    for (idx, &b) in bytes.iter().enumerate() {
        if b == b'\n' {
            lines.push(&s[start..=idx]);
            start = idx + 1;
        }
    }
    if start < bytes.len() {
        lines.push(&s[start..]);
    }
    lines
}

/// Matches `ReverseMarkdown::Converters::CustomPre#language`.
fn custom_pre_language<'a>(
    arena: &'a Arena,
    pre_idx: usize,
    pre_class: Option<&'a str>,
) -> Option<&'a str> {
    if let Some(parent_idx) = arena.nodes[pre_idx].parent {
        if let NodeKind::Element(pel) = &arena.nodes[parent_idx].kind {
            if let Some(ref parent_class) = pel.class {
                if let Some(lang) = extract_alnum_after_prefix(parent_class, "highlight-") {
                    return Some(lang);
                }
            }
        }
    }
    if let Some(cls) = pre_class {
        if let Some(lang) = extract_alnum_after_prefix(cls, "language-") {
            return Some(lang);
        }
        if let Some(pos) = cls.find("brush:") {
            let after_colon = &cls[pos + 6..];
            // Matches Ruby's `class[/brush:\s?(.+);/, 1]` (greedy same-line capture)
            if let Some(&first) = after_colon.as_bytes().first() {
                if is_ascii_regex_ws(first) {
                    let rest = &after_colon[1..];
                    let line = rest.split('\n').next().unwrap_or(rest);
                    if let Some(semi) = line.rfind(';') {
                        if semi > 0 {
                            return Some(&line[..semi]);
                        }
                    }
                }
            }
            let line = after_colon.split('\n').next().unwrap_or(after_colon);
            if let Some(semi) = line.rfind(';') {
                if semi > 0 {
                    return Some(&line[..semi]);
                }
            }
        }
    }
    None
}

fn extract_alnum_after_prefix<'a>(haystack: &'a str, prefix: &str) -> Option<&'a str> {
    let mut search = haystack;
    while let Some(pos) = search.find(prefix) {
        let after = &search[pos + prefix.len()..];
        let len = after
            .bytes()
            .take_while(|b| b.is_ascii_alphanumeric())
            .count();
        if len > 0 {
            return Some(&after[..len]);
        }
        search = after;
    }
    None
}

// ---------------------------------------------------------------------------
// ReverseMarkdown::Cleaner#tidy (exact port)
// ---------------------------------------------------------------------------

fn reverse_markdown_cleaner_tidy(input: &str) -> String {
    let step1 = remove_inner_whitespaces(input);
    let step2 = remove_newlines(&step1);
    let step3 = step2.trim_start_matches('\n');
    let step4 = clean_tag_borders(step3);
    clean_punctuation_characters(&step4)
}

fn remove_newlines(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut nl_run = 0usize;
    for ch in s.chars() {
        if ch == '\n' {
            nl_run += 1;
            if nl_run <= 2 {
                out.push('\n');
            }
        } else {
            nl_run = 0;
            out.push(ch);
        }
    }
    out
}

fn remove_inner_whitespaces(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for line in ruby_lines(s) {
        if line.bytes().all(is_ascii_regex_ws) {
            out.push_str(line);
            continue;
        }
        let (lead, _, trail) = split_inline_border_ws(line);
        let stripped = ruby_strip(line);
        out.push_str(lead);
        // gsub(/[ \t]{2,}/, ' ')
        let bytes = stripped.as_bytes();
        let mut i = 0;
        while i < bytes.len() {
            if bytes[i] == b' ' || bytes[i] == b'\t' {
                let start = i;
                while i < bytes.len() && (bytes[i] == b' ' || bytes[i] == b'\t') {
                    i += 1;
                }
                if i - start >= 2 {
                    out.push(' ');
                } else {
                    out.push(bytes[start] as char);
                }
            } else if bytes[i] < 0x80 {
                out.push(bytes[i] as char);
                i += 1;
            } else {
                let ch = stripped[i..].chars().next().unwrap();
                out.push(ch);
                i += ch.len_utf8();
            }
        }
        out.push_str(trail);
    }
    out
}

fn preserve_border_whitespaces(matched: &str, default_border: &str, inner: &str) -> String {
    if matched.bytes().all(is_ascii_regex_ws) {
        return matched.to_string();
    }
    let effective_default = if matched
        .bytes()
        .any(|b| matches!(b, b'[' | b'(' | b']' | b')'))
    {
        ""
    } else {
        default_border
    };
    let (lead, _, trail) = split_inline_border_ws(matched);
    let start_ws = if lead.is_empty() {
        effective_default
    } else {
        lead
    };
    let end_ws = if trail.is_empty() {
        effective_default
    } else {
        trail
    };
    let mut out = String::with_capacity(start_ws.len() + inner.len() + end_ws.len());
    out.push_str(start_ws);
    out.push_str(inner);
    out.push_str(end_ws);
    out
}

fn clean_tag_borders(s: &str) -> String {
    let r1 = clean_delim_border(s, b'*', "** ", "**", " **", " ");
    let r2 = clean_delim_border(&r1, b'_', "__ ", "__", " __", " ");
    let r3 = clean_delim_border(&r2, b'~', "~~ ", "~~", " ~~", " ");
    clean_bracket_border(&r3).into_owned()
}

/// Exact port of:
/// `string.gsub(/\s?<ch>{2,}.*?<ch>{2,}\s?/) { |m| preserve_border_whitespaces(m, default_border: " ") { m.strip.sub(open_sp, delim).sub(close_sp, delim) } }`
fn clean_delim_border<'a>(
    s: &'a str,
    ch: u8,
    open_with_space: &str,
    delim: &str,
    close_with_space: &str,
    default_border: &str,
) -> Cow<'a, str> {
    let bytes = s.as_bytes();
    if !bytes.contains(&ch) {
        return Cow::Borrowed(s);
    }
    let mut out = String::with_capacity(s.len());
    let mut i = 0;

    while i < bytes.len() {
        // Try matching \s?<ch>{2,}.*?<ch>{2,}\s? starting at i
        let mut cur = i;
        if is_ascii_regex_ws(bytes[cur]) {
            cur += 1;
        }
        // Check <ch>{2,}
        if cur + 1 < bytes.len() && bytes[cur] == ch && bytes[cur + 1] == ch {
            let open_end = {
                let mut k = cur;
                while k < bytes.len() && bytes[k] == ch {
                    k += 1;
                }
                k
            };
            // Find earliest <ch>{2,} on the SAME line (`.` does not match `\n`)
            let mut search = open_end;
            let mut close_span: Option<(usize, usize)> = None;
            while search < bytes.len() && bytes[search] != b'\n' {
                if search + 1 < bytes.len() && bytes[search] == ch && bytes[search + 1] == ch {
                    let mut ce = search + 2;
                    while ce < bytes.len() && bytes[ce] == ch {
                        ce += 1;
                    }
                    close_span = Some((search, ce));
                    break;
                }
                search += 1;
            }
            // Backtrack within a single uninterrupted run of 4+ delimiters (e.g. `~~~~`)
            if close_span.is_none() && open_end - cur >= 4 {
                close_span = Some((open_end - 2, open_end));
            }
            if let Some((_, ce)) = close_span {
                let mut match_end = ce;
                if match_end < bytes.len() && is_ascii_regex_ws(bytes[match_end]) {
                    match_end += 1;
                }
                let matched = &s[i..match_end];
                let stripped = ruby_strip(matched);
                let step1 = stripped.replacen(open_with_space, delim, 1);
                let step2 = step1.replacen(close_with_space, delim, 1);
                out.push_str(&preserve_border_whitespaces(
                    matched,
                    default_border,
                    &step2,
                ));
                i = match_end;
                continue;
            }
            // No closing delimiter anywhere on the rest of this line; copy through `search`
            // without rescanning this line suffix.
            out.push_str(&s[i..search]);
            i = search;
            continue;
        }

        if bytes[i] < 0x80 {
            out.push(bytes[i] as char);
            i += 1;
        } else {
            let c = s[i..].chars().next().unwrap();
            out.push(c);
            i += c.len_utf8();
        }
    }
    Cow::Owned(out)
}

/// Exact port of:
/// `result.gsub(/\s?\[.*?\]\s?/) { |m| preserve_border_whitespaces(m) { m.strip.sub('[ ', '[').sub(' ]', ']') } }`
fn clean_bracket_border(s: &str) -> Cow<'_, str> {
    let bytes = s.as_bytes();
    if !bytes.contains(&b'[') {
        return Cow::Borrowed(s);
    }
    let mut out = String::with_capacity(s.len());
    let mut i = 0;

    while i < bytes.len() {
        let mut cur = i;
        if is_ascii_regex_ws(bytes[cur]) {
            cur += 1;
        }
        if cur < bytes.len() && bytes[cur] == b'[' {
            let mut search = cur + 1;
            let mut close_pos = None;
            while search < bytes.len() && bytes[search] != b'\n' {
                if bytes[search] == b']' {
                    close_pos = Some(search);
                    break;
                }
                search += 1;
            }
            if let Some(cp) = close_pos {
                let mut match_end = cp + 1;
                if match_end < bytes.len() && is_ascii_regex_ws(bytes[match_end]) {
                    match_end += 1;
                }
                let matched = &s[i..match_end];
                let stripped = ruby_strip(matched);
                let step1 = stripped.replacen("[ ", "[", 1);
                let step2 = step1.replacen(" ]", "]", 1);
                out.push_str(&preserve_border_whitespaces(matched, "", &step2));
                i = match_end;
                continue;
            }
            // Unmatched `[` reached end of line/input; copy the remaining line suffix directly
            // to avoid quadratic rescanning on lines with many opening brackets.
            out.push_str(&s[i..search]);
            i = search;
            continue;
        }

        if bytes[i] < 0x80 {
            out.push(bytes[i] as char);
            i += 1;
        } else {
            let c = s[i..].chars().next().unwrap();
            out.push(c);
            i += c.len_utf8();
        }
    }
    Cow::Owned(out)
}

/// Exact port of `string.gsub(/(\*\*|~~|__)\s([\.!\?'"])/, "\\1\\2")`.
fn clean_punctuation_characters(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < bytes.len() {
        if i + 3 < bytes.len()
            && ((bytes[i] == b'*' && bytes[i + 1] == b'*')
                || (bytes[i] == b'~' && bytes[i + 1] == b'~')
                || (bytes[i] == b'_' && bytes[i + 1] == b'_'))
            && is_ascii_regex_ws(bytes[i + 2])
            && matches!(bytes[i + 3], b'.' | b'!' | b'?' | b'\'' | b'"')
        {
            out.push(bytes[i] as char);
            out.push(bytes[i + 1] as char);
            out.push(bytes[i + 3] as char);
            i += 4;
            continue;
        }
        if bytes[i] < 0x80 {
            out.push(bytes[i] as char);
            i += 1;
        } else {
            let c = s[i..].chars().next().unwrap();
            out.push(c);
            i += c.len_utf8();
        }
    }
    out
}

// ---------------------------------------------------------------------------
// Unit Tests
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_metadata_from_full_html_document() {
        let html = r#"<!DOCTYPE html>
<html>
  <head>
    <title>  Hello &amp; Welcome  </title>
    <meta name="description" content="  A concise summary.  ">
    <link rel="canonical" href=" https://dev.to/about ">
  </head>
  <body><p>Body</p></body>
</html>"#;
        let meta = extract_html_metadata(html).unwrap();
        assert_eq!(meta.title.as_deref(), Some("Hello & Welcome"));
        assert_eq!(meta.description.as_deref(), Some("A concise summary."));
        assert_eq!(meta.canonical.as_deref(), Some("https://dev.to/about"));
    }

    #[test]
    fn converts_main_content_and_strips_chrome() {
        let html = r#"<html><body>
          <nav>Top Nav</nav>
          <main>
            <h1>About Us</h1>
            <p>Clean <strong>body</strong> content.</p>
            <div data-display-unit="true">Ad chrome</div>
            <svg viewBox="0 0 24 24"><path d="M0 0"/></svg>
            <script>console.log("x")</script>
          </main>
        </body></html>"#;

        let md = html_to_markdown(html, true).unwrap();
        assert_eq!(md, "# About Us\n\nClean **body** content.");
    }

    #[test]
    fn rewrites_http_iframe_to_link_and_drops_non_http_iframe() {
        let html = r#"<div>
          <iframe src="https://example.com/embed_1">fallback</iframe>
          <iframe src="javascript:alert(1)">bad</iframe>
          <p>After</p>
        </div>"#;
        let md = html_to_markdown(html, false).unwrap();
        assert_eq!(
            md,
            "[https://example.com/embed\\_1](https://example.com/embed_1)\n\nAfter"
        );
    }

    #[test]
    fn fused_fallback_extracts_metadata_and_markdown_in_one_pass() {
        let html = r#"<!DOCTYPE html>
<html>
  <head>
    <title>Events Calendar</title>
    <meta name="description" content="Upcoming community events">
    <link rel="canonical" href="https://dev.to/events">
  </head>
  <body>
    <header class="crayons-header">Header</header>
    <main>
      <h1>Events</h1>
      <ul><li><p>First event</p></li><li><p>Second event</p></li></ul>
    </main>
    <footer class="crayons-footer">Footer</footer>
  </body>
</html>"#;

        let res = extract_html_fallback(html).unwrap();
        assert_eq!(res.title.as_deref(), Some("Events Calendar"));
        assert_eq!(
            res.description.as_deref(),
            Some("Upcoming community events")
        );
        assert_eq!(res.canonical.as_deref(), Some("https://dev.to/events"));
        assert_eq!(
            res.body_markdown,
            "# Events\n\n- First event\n\n- Second event"
        );
    }

    #[test]
    fn defers_on_malformed_unclosed_or_unknown_entity() {
        assert!(html_to_markdown("<p>Unclosed paragraph", false).is_none());
        assert!(html_to_markdown("<p>Block <div>inside p</div></p>", false).is_none());
        assert!(html_to_markdown("<p>Unknown &foobar; entity</p>", false).is_none());
        assert!(html_to_markdown("<div/>", false).is_none());
    }

    #[test]
    fn handles_code_blocks_tables_and_blockquotes() {
        let html = r#"<div class="highlight-ruby"><pre><code>puts "hi"</code></pre></div>
        <blockquote><p>Quoted line</p></blockquote>
        <table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table>"#;
        let md = html_to_markdown(html, false).unwrap();
        assert!(md.contains("```ruby\nputs \"hi\"\n```"));
        assert!(md.contains("> Quoted line"));
        assert!(md.contains("| A | B |\n| --- | --- |\n| 1 | 2 |"));
    }

    #[test]
    fn defers_xml_invalid_numeric_entities_and_allows_valid_ones() {
        assert!(html_to_markdown("<p>A&#1;B</p>", false).is_none());
        assert!(html_to_markdown("<p>A&#x08;B</p>", false).is_none());
        assert!(html_to_markdown("<p>A&#xFFFF;B</p>", false).is_none());
        assert_eq!(
            html_to_markdown("<p>A&#65;&#x42;C</p>", false).as_deref(),
            Some("AABC")
        );
    }

    #[test]
    fn preserves_text_node_boundaries_across_comments() {
        assert_eq!(
            html_to_markdown("<p>one<!--note-->\ntwo</p>", false).as_deref(),
            Some("onetwo")
        );
    }

    #[test]
    fn keeps_valueless_attributes_on_fast_path() {
        assert_eq!(
            html_to_markdown(
                r#"<details open id="faq"><summary>FAQ</summary></details>"#,
                false
            )
            .as_deref(),
            Some("#FAQ")
        );
    }

    #[test]
    fn defers_nested_forms_anchors_and_title_markup() {
        assert!(html_to_markdown(
            "<main><form>Outer<form>Inner</form>Keep me</form></main>",
            true
        )
        .is_none());
        assert!(
            html_to_markdown(r#"<p><a href="/1">One<a href="/2">Two</a></a></p>"#, false).is_none()
        );
        assert!(extract_html_metadata(
            "<html><head><title>News<!--note--> Today</title></head><body></body></html>"
        )
        .is_none());
    }

    #[test]
    fn defers_main_content_candidates_inside_opaque_subtrees() {
        assert!(html_to_markdown(
            r#"<svg><g id="main-content"><text>Map key</text></g></svg><article>Page text</article>"#,
            true
        )
        .is_none());
        assert!(html_to_markdown(
            r#"<template><div id="main&#45;content">Template body</div></template><article>Article body</article>"#,
            true
        )
        .is_none());
        assert!(html_to_markdown(
            r#"<iframe src="https://example.com"><main><p>Fallback copy</p></main></iframe><article>Article</article>"#,
            true
        )
        .is_none());
    }

    #[test]
    fn preserves_confluence_brush_label_and_single_run_delimiters() {
        assert_eq!(
            html_to_markdown(
                r#"<pre class="brush: ruby; gutter: false;">puts 1</pre>"#,
                false
            )
            .as_deref(),
            Some("```ruby; gutter: false\nputs 1\n```")
        );
        assert_eq!(
            html_to_markdown("<p>x~~~~y</p>", false).as_deref(),
            Some("x ~~~~ y")
        );
    }
}
