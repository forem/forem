//! Pure-Rust kernels for the `AgentPages` rendering, Markdown normalization,
//! ad insertion, and request path classification pipelines.
//!
//! Provides both **Tier 1** composable primitives (`excluded_path`,
//! `simplify_liquid_tags`, `tidy_markdown`) and **Tier 2** single-pass pipeline
//! kernels (`normalize_markdown_body`, `insert_markdown_ad`, `insert_html_ad`).

use std::borrow::Cow;

// ---------------------------------------------------------------------------
// Shared Ruby-compatible whitespace & string helpers
// ---------------------------------------------------------------------------

/// Matches Ruby `String#strip` whitespace bytes (`[\t\n\v\f\r \0]`).
/// Ruby 3.x strips NUL bytes on both leading and trailing edges.
#[inline]
fn is_ruby_strip_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C | 0x00)
}

/// Matches Ruby regex `\s` on ASCII bytes (`[\t\n\v\f\r ]`).
#[inline]
fn is_ascii_regex_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C)
}

/// Exact equivalent of Ruby's `String#strip` on UTF-8 strings.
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

/// Matches Rails' `String#blank?` (empty or only Unicode/ASCII whitespace).
#[inline]
fn is_rails_blank(s: &str) -> bool {
    s.chars().all(|c| c.is_whitespace())
}

// ---------------------------------------------------------------------------
// 1. Tier 1 Primitive: `excluded_path` (`AgentPages::Config.excluded_path?`)
// ---------------------------------------------------------------------------

const EXCLUDED_EXACT_OR_DIR_PREFIXES: &[&[u8]] = &[
    b"/api",
    b"/admin",
    b"/assets",
    b"/packs",
    b"/rails",
    b"/sidekiq",
    b"/users",
    b"/bb",
    b"/bb_tabulations",
    b"/ahoy",
    b"/search",
    b"/stories",
    b"/sidebars",
    b"/async_info",
    b"/notifications",
    b"/reactions",
    b"/comments",
    b"/follows",
    b"/internal",
    b"/sitemaps",
    b"/up",
    b"/health",
];

const EXCLUDED_RAW_PREFIXES: &[&[u8]] = &[
    b"/sitemap-",
    b"/favicon.ico",
    b"/robots.txt",
    b"/llms.txt",
    b"/manifest.json",
    b"/serviceworker.js",
];

const EXCLUDED_EXTENSIONS: &[&[u8]] = &[
    b"js", b"css", b"png", b"jpg", b"jpeg", b"gif", b"webp", b"svg", b"ico", b"woff", b"woff2",
    b"ttf", b"eot", b"xml", b"json", b"txt", b"rss", b"atom", b"map",
];

#[inline]
fn starts_with_ignore_ascii_case(haystack: &[u8], prefix: &[u8]) -> bool {
    haystack.len() >= prefix.len() && haystack[..prefix.len()].eq_ignore_ascii_case(prefix)
}

/// Zero-allocation equivalent of `AgentPages::Config.excluded_path?(path)` on ASCII paths.
/// Returns `None` on non-ASCII paths so Ruby handles Unicode case-folding (e.g. `K` -> `k`,
/// `ſ` -> `s`) and Unicode `blank?` identically.
pub fn excluded_path(path: &str) -> Option<bool> {
    if !path.is_ascii() {
        return None;
    }

    if is_rails_blank(path) {
        return Some(true);
    }

    let bytes = path.as_bytes();

    // Check file extension (matches `/\.(?:js|css|...)\z/i`).
    if let Some(dot_pos) = bytes.iter().rposition(|&b| b == b'.') {
        let ext = &bytes[dot_pos + 1..];
        if ext.len() <= 5
            && EXCLUDED_EXTENSIONS
                .iter()
                .any(|&candidate| ext.eq_ignore_ascii_case(candidate))
        {
            return Some(true);
        }
    }

    // Fast reject: all excluded prefixes start with '/'.
    if bytes[0] != b'/' {
        return Some(false);
    }

    for &prefix in EXCLUDED_RAW_PREFIXES {
        if starts_with_ignore_ascii_case(bytes, prefix) {
            return Some(true);
        }
    }

    for &prefix in EXCLUDED_EXACT_OR_DIR_PREFIXES {
        if starts_with_ignore_ascii_case(bytes, prefix)
            && (bytes.len() == prefix.len() || bytes[prefix.len()] == b'/')
        {
            return Some(true);
        }
    }

    Some(false)
}

// ---------------------------------------------------------------------------
// 2. Tier 1 Primitive: `simplify_liquid_tags` (`AgentPages::HtmlConverter`)
// ---------------------------------------------------------------------------

const EMBED_TAG_NAMES: &[&[u8]] = &[
    b"embed",
    b"link",
    b"podcast",
    b"vimeo",
    b"codepen",
    b"codesandbox",
    b"slideshare",
    b"stackblitz",
    b"twitch",
    b"twitter",
    b"tweet",
    b"bluesky",
    b"mastodon",
    b"reddit",
    b"spotify",
    b"loom",
];

/// Checks if `line` opens a fenced code block: `/\A {0,3}(`{3,}|~{3,})/`
/// (excluding backtick lines that have another backtick later on the same line).
fn parse_opening_fence(line: &[u8]) -> Option<(u8, usize)> {
    let mut i = 0;
    while i < line.len() && i < 3 && line[i] == b' ' {
        i += 1;
    }
    if i >= line.len() {
        return None;
    }
    let ch = line[i];
    if ch != b'`' && ch != b'~' {
        return None;
    }
    let start = i;
    while i < line.len() && line[i] == ch {
        i += 1;
    }
    let len = i - start;
    if len < 3 {
        return None;
    }
    if ch == b'`' && line[i..].contains(&b'`') {
        return None;
    }
    Some((ch, len))
}

/// Checks if `line` closes an active fenced code block:
/// `/\A {0,3}<fence_char>{<fence_len>,}[ \t]*\r?\n?\z/`
fn is_closing_fence(line: &[u8], fence_char: u8, fence_len: usize) -> bool {
    let mut i = 0;
    while i < line.len() && i < 3 && line[i] == b' ' {
        i += 1;
    }
    let start = i;
    while i < line.len() && line[i] == fence_char {
        i += 1;
    }
    if i - start < fence_len {
        return false;
    }
    while i < line.len() && (line[i] == b' ' || line[i] == b'\t') {
        i += 1;
    }
    if i < line.len() && line[i] == b'\r' {
        i += 1;
    }
    if i < line.len() && line[i] == b'\n' {
        i += 1;
    }
    i == line.len()
}

/// Returns `true` when byte at `index` is preceded by an odd number of backslashes.
#[inline]
fn is_escaped_delimiter(bytes: &[u8], index: usize) -> bool {
    let mut backslashes = 0usize;
    let mut pos = index;
    while pos > 0 && bytes[pos - 1] == b'\\' {
        backslashes += 1;
        pos -= 1;
    }
    backslashes % 2 == 1
}

/// Finds a matching closing run of exactly `tick_len` backticks starting at `search_from`
/// (matching `/(?<!`)`{tick_len}(?!`)/`).
fn find_closing_backticks(bytes: &[u8], search_from: usize, tick_len: usize) -> Option<usize> {
    let mut i = search_from;
    while i < bytes.len() {
        if bytes[i] == b'`' {
            let start = i;
            while i < bytes.len() && bytes[i] == b'`' {
                i += 1;
            }
            if i - start == tick_len {
                return Some(i);
            }
        } else {
            i += 1;
        }
    }
    None
}

/// Returns a cleaned copy of `s` with `"` and `'` removed (for prefix checks).
fn strip_quotes(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        if ch != '"' && ch != '\'' {
            out.push(ch);
        }
    }
    out
}

/// Attempts to parse and expand a single Liquid tag starting at `bytes[pos]` (where `bytes[pos..pos+2] == b"{%"`).
///
/// Returns:
/// - `Ok(Some(end_pos))`: matched and wrote replacement into `out`; advance cursor to `end_pos`.
/// - `Ok(None)`: not one of the recognized Liquid tags; caller emits `{%` verbatim.
/// - `Err(())`: out-of-domain nested construct (e.g., `{%` or code span inside `{% cta %}` body);
///   caller must return `None` to defer to Ruby.
fn try_expand_liquid_tag(
    text: &str,
    pos: usize,
    has_following_fence: bool,
    no_more_endcta: &mut bool,
    out: &mut String,
) -> Result<Option<usize>, ()> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = pos + 2; // skip "{%"

    if i < len && bytes[i] == b'-' {
        i += 1;
    }
    while i < len && is_ascii_regex_ws(bytes[i]) {
        i += 1;
    }
    let name_start = i;
    while i < len && bytes[i].is_ascii_alphabetic() {
        i += 1;
    }
    // Defer to Ruby when a non-ASCII byte appears in a candidate tag name so
    // Ruby's Unicode case-folding (e.g. `ſ` -> `s` in `{% detailſ ... %}`) matches.
    if i < len && !bytes[i].is_ascii() {
        return Err(());
    }
    let name = &bytes[name_start..i];
    if name.is_empty() {
        return Ok(None);
    }

    // 1. {% enddetails %}
    if name.eq_ignore_ascii_case(b"enddetails") {
        let mut j = i;
        while j < len && is_ascii_regex_ws(bytes[j]) {
            j += 1;
        }
        if j < len && bytes[j] == b'-' {
            j += 1;
        }
        if j + 1 < len && bytes[j] == b'%' && bytes[j + 1] == b'}' {
            out.push('\n');
            return Ok(Some(j + 2));
        }
        return Ok(None);
    }

    // All remaining tags require at least one ASCII whitespace after the tag name.
    if i >= len || !is_ascii_regex_ws(bytes[i]) {
        return Ok(None);
    }
    while i < len && is_ascii_regex_ws(bytes[i]) {
        i += 1;
    }

    // 2. {% cta URL %} body {% endcta %}
    if name.eq_ignore_ascii_case(b"cta") {
        return expand_cta_tag(text, i, no_more_endcta, out);
    }

    // 3. {% details Summary %}
    if name.eq_ignore_ascii_case(b"details") {
        if i >= len && has_following_fence {
            return Err(());
        }
        return expand_details_tag(text, i, out);
    }

    // 4. {% youtube ID %}, {% github REPO %}, {% gist ID %}
    if name.eq_ignore_ascii_case(b"youtube")
        || name.eq_ignore_ascii_case(b"github")
        || name.eq_ignore_ascii_case(b"gist")
    {
        let arg_start = i;
        while i < len && !is_ascii_regex_ws(bytes[i]) && bytes[i] != b'%' {
            i += 1;
        }
        if i == arg_start {
            if i >= len && has_following_fence {
                return Err(());
            }
            return Ok(None);
        }
        let arg = &text[arg_start..i];
        if arg.contains('`') || arg.contains("{%") {
            return Err(());
        }
        let mut j = i;
        while j < len && is_ascii_regex_ws(bytes[j]) {
            j += 1;
        }
        if j < len && bytes[j] == b'-' {
            j += 1;
        }
        if j + 1 < len && bytes[j] == b'%' && bytes[j + 1] == b'}' {
            let clean = strip_quotes(arg);
            if name.eq_ignore_ascii_case(b"youtube") {
                out.push_str("[YouTube Video](https://www.youtube.com/watch?v=");
                out.push_str(&clean);
                out.push(')');
            } else if name.eq_ignore_ascii_case(b"github") {
                out.push_str("[GitHub: ");
                out.push_str(&clean);
                out.push_str("](");
                if !clean.starts_with("http") {
                    out.push_str("https://github.com/");
                }
                out.push_str(&clean);
                out.push(')');
            } else {
                out.push_str("[GitHub Gist](");
                if !clean.starts_with("http") {
                    out.push_str("https://gist.github.com/");
                }
                out.push_str(&clean);
                out.push(')');
            }
            return Ok(Some(j + 2));
        }
        return Ok(None);
    }

    // 5. Generic embed tags: {% embed URL ... %}
    if EMBED_TAG_NAMES
        .iter()
        .any(|&t| name.eq_ignore_ascii_case(t))
    {
        let arg_start = i;
        while i < len && !is_ascii_regex_ws(bytes[i]) && bytes[i] != b'%' {
            i += 1;
        }
        if i == arg_start {
            if i >= len && has_following_fence {
                return Err(());
            }
            return Ok(None);
        }
        let arg = &text[arg_start..i];
        let mut j = i;
        while j < len && bytes[j] != b'%' {
            j += 1;
        }
        let raw_span = &text[arg_start..j];
        // Defer when inline code spans or nested Liquid tags (e.g. `{% youtube %}` inside
        // `{% embed ... %}`) appear inside the tag, since Ruby masks code spans first and
        // expands earlier tag passes before generic embeds.
        if raw_span.contains('`')
            || (j < len && bytes[j] == b'%' && j > arg_start && bytes[j - 1] == b'{')
        {
            return Err(());
        }
        if j + 1 < len && bytes[j] == b'%' && bytes[j + 1] == b'}' {
            let target = strip_quotes(arg);
            if target.starts_with("http://")
                || target.starts_with("https://")
                || target.starts_with('/')
            {
                out.push('[');
                out.push_str(&target);
                out.push_str("](");
                out.push_str(&target);
                out.push(')');
            } else {
                out.push_str(&target);
            }
            return Ok(Some(j + 2));
        }
        if j >= len && has_following_fence {
            return Err(());
        }
        return Ok(None);
    }

    Ok(None)
}

/// Matches `/\{%-?\s*cta\s+(\S+?)\s*-?%\}(.*?)\{%-?\s*endcta\s*-?%\}/im`
/// starting right after `{%-?\s*cta\s+`.
fn expand_cta_tag(
    text: &str,
    url_start: usize,
    no_more_endcta: &mut bool,
    out: &mut String,
) -> Result<Option<usize>, ()> {
    if *no_more_endcta {
        return Ok(None);
    }

    let bytes = text.as_bytes();
    let len = bytes.len();

    // Find the shortest non-whitespace URL followed by `\s*-?%}`.
    let mut scan = url_start;
    let mut url_end = None;
    let mut open_tag_end = 0;

    while scan < len && !is_ascii_regex_ws(bytes[scan]) {
        scan += 1;
        // Check if `bytes[scan..]` matches `\s*-?%}` (non-greedy `\S+?`).
        let mut j = scan;
        while j < len && is_ascii_regex_ws(bytes[j]) {
            j += 1;
        }
        if j < len && bytes[j] == b'-' {
            j += 1;
        }
        if j + 1 < len && bytes[j] == b'%' && bytes[j + 1] == b'}' {
            url_end = Some(scan);
            open_tag_end = j + 2;
            break;
        }
        // If we hit whitespace and didn't match `-?%}`, `\S+?` cannot cross whitespace.
        if scan < len && is_ascii_regex_ws(bytes[scan]) {
            break;
        }
    }

    let url_end = match url_end {
        Some(e) => e,
        None => {
            if text[url_start..scan].contains('`') {
                return Err(());
            }
            return Ok(None);
        }
    };

    let url_raw = &text[url_start..url_end];
    if url_raw.contains('`') || url_raw.contains("{%") {
        return Err(());
    }

    // Find the first `{%-?\s*endcta\s*-?%}` (case-insensitive, lazy `.*?`).
    let body_start = open_tag_end;
    let mut k = body_start;
    while k + 1 < len {
        if bytes[k] == b'{' && bytes[k + 1] == b'%' {
            let mut m = k + 2;
            if m < len && bytes[m] == b'-' {
                m += 1;
            }
            while m < len && is_ascii_regex_ws(bytes[m]) {
                m += 1;
            }
            if m + 6 <= len && bytes[m..m + 6].eq_ignore_ascii_case(b"endcta") {
                m += 6;
                while m < len && is_ascii_regex_ws(bytes[m]) {
                    m += 1;
                }
                if m < len && bytes[m] == b'-' {
                    m += 1;
                }
                if m + 1 < len && bytes[m] == b'%' && bytes[m + 1] == b'}' {
                    let body = &text[body_start..k];
                    // If the CTA body contains another Liquid tag or code delimiter, defer to Ruby
                    // to preserve exact multi-pass and placeholder-restoration semantics.
                    if body.contains("{%") || body.contains('`') || body.contains("~~~") {
                        return Err(());
                    }
                    let url_clean = strip_quotes(url_raw);
                    let label = ruby_strip(body);
                    out.push('[');
                    if is_rails_blank(label) {
                        out.push_str(&url_clean);
                    } else {
                        out.push_str(label);
                    }
                    out.push_str("](");
                    out.push_str(&url_clean);
                    out.push(')');
                    return Ok(Some(m + 2));
                }
            }
        }
        k += 1;
    }

    *no_more_endcta = true;
    Ok(None)
}

/// Matches `/\{%-?\s*details\s+(.*?)\s*-?%\}/i` (single-line `.` does not cross `\n`,
/// while trailing `\s*` before `-?%}` may include `\n`) starting right after `{%-?\s*details\s+`.
fn expand_details_tag(
    text: &str,
    summary_start: usize,
    out: &mut String,
) -> Result<Option<usize>, ()> {
    let bytes = text.as_bytes();
    let len = bytes.len();

    // Scan the current line for either `%}` or a newline followed immediately by `\s*-?%}`.
    let mut k = summary_start;
    while k < len {
        if bytes[k] == b'\n' {
            let mut j = k + 1;
            while j < len && is_ascii_regex_ws(bytes[j]) {
                j += 1;
            }
            if j < len && bytes[j] == b'-' {
                j += 1;
            }
            if j + 1 < len && bytes[j] == b'%' && bytes[j + 1] == b'}' {
                let raw_summary = &text[summary_start..k];
                if raw_summary.contains('`') || raw_summary.contains("{%") {
                    return Err(());
                }
                let summary = ruby_strip(raw_summary);
                out.push_str("\n**");
                out.push_str(summary);
                out.push_str("**\n");
                return Ok(Some(j + 2));
            }
            return Ok(None);
        }
        if k + 1 < len && bytes[k] == b'%' && bytes[k + 1] == b'}' {
            let raw_candidate = &text[summary_start..k];
            if raw_candidate.contains('`') || raw_candidate.contains("{%") {
                return Err(());
            }
            let mut sum_end = k;
            if sum_end > summary_start && bytes[sum_end - 1] == b'-' {
                sum_end -= 1;
            }
            while sum_end > summary_start && is_ascii_regex_ws(bytes[sum_end - 1]) {
                sum_end -= 1;
            }
            let summary = ruby_strip(&text[summary_start..sum_end]);
            out.push_str("\n**");
            out.push_str(summary);
            out.push_str("**\n");
            return Ok(Some(k + 2));
        }
        k += 1;
    }

    Ok(None)
}

/// Processes a non-fenced region: skips inline code spans (`` `...` ``) and expands Liquid tags.
/// Returns `Err(())` if an out-of-domain edge case requires deferring to Ruby.
fn simplify_non_fenced_region(
    region: &str,
    has_following_fence: bool,
    out: &mut String,
) -> Result<(), ()> {
    let bytes = region.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    let mut no_more_endcta = false;

    while i < len {
        if bytes[i] == b'`' {
            if is_escaped_delimiter(bytes, i) {
                out.push('`');
                i += 1;
                continue;
            }
            let tick_start = i;
            while i < len && bytes[i] == b'`' {
                i += 1;
            }
            let tick_len = i - tick_start;
            if let Some(close_end) = find_closing_backticks(bytes, i, tick_len) {
                // Inline code span: emit verbatim.
                out.push_str(&region[tick_start..close_end]);
                i = close_end;
            } else {
                // Unclosed backtick run. If a fenced code block follows later in the document,
                // Ruby's two-pass masker could pair this with a backtick after the fence; defer.
                if has_following_fence {
                    return Err(());
                }
                out.push_str(&region[tick_start..i]);
            }
        } else if bytes[i] == b'{' && i + 1 < len && bytes[i + 1] == b'%' {
            match try_expand_liquid_tag(region, i, has_following_fence, &mut no_more_endcta, out)? {
                Some(next_pos) => i = next_pos,
                None => {
                    out.push_str("{%");
                    i += 2;
                }
            }
        } else {
            // Fast-forward to the next '`' or '{'.
            let start = i;
            i += 1;
            while i < len && bytes[i] != b'`' && bytes[i] != b'{' {
                i += 1;
            }
            out.push_str(&region[start..i]);
        }
    }

    Ok(())
}

/// Single-pass equivalent of `AgentPages::HtmlConverter.simplify_liquid_tags(markdown)`.
///
/// Returns:
/// - `Some(Cow::Borrowed(markdown))` when `markdown` contains no `{%` (zero allocations).
/// - `Some(Cow::Owned(result))` when expanded in Rust.
/// - `None` when an out-of-domain construct (e.g., nested tags inside `{% cta %}` or
///   unclosed backticks across fences) should defer to Ruby.
pub fn simplify_liquid_tags(markdown: &str) -> Option<Cow<'_, str>> {
    if !markdown.contains("{%") {
        return Some(Cow::Borrowed(markdown));
    }

    // Split into alternating non-fenced and fenced byte ranges in a single scan.
    let bytes = markdown.as_bytes();
    let len = bytes.len();
    let mut segments: Vec<(usize, usize, bool)> = Vec::new(); // (start, end, is_fenced)

    let mut pos = 0;
    let mut seg_start = 0;
    let mut in_fence = false;
    let mut fence_char = 0u8;
    let mut fence_len = 0usize;

    while pos < len {
        let line_start = pos;
        while pos < len && bytes[pos] != b'\n' {
            pos += 1;
        }
        if pos < len && bytes[pos] == b'\n' {
            pos += 1;
        }
        let line = &bytes[line_start..pos];

        if !in_fence {
            if let Some((fc, fl)) = parse_opening_fence(line) {
                if line_start > seg_start {
                    segments.push((seg_start, line_start, false));
                }
                seg_start = line_start;
                in_fence = true;
                fence_char = fc;
                fence_len = fl;
            }
        } else if is_closing_fence(line, fence_char, fence_len) {
            segments.push((seg_start, pos, true));
            seg_start = pos;
            in_fence = false;
        }
    }

    if seg_start < len {
        segments.push((seg_start, len, in_fence));
    }

    // If a `{% cta` tag opens in a non-fenced segment before a fence and has no matching
    // `endcta` in that segment, it could span across a fence; check and defer if so.
    let mut out = String::with_capacity(markdown.len() + 64);
    for (idx, &(start, end, is_fenced)) in segments.iter().enumerate() {
        let slice = &markdown[start..end];
        if is_fenced {
            out.push_str(slice);
        } else {
            let has_following_fence = idx + 1 < segments.len();
            if has_following_fence && slice.contains("{%") {
                // Check for a `{% cta` that might span across a fence.
                if contains_unclosed_cta(slice) {
                    return None;
                }
            }
            if simplify_non_fenced_region(slice, has_following_fence, &mut out).is_err() {
                return None;
            }
        }
    }

    Some(Cow::Owned(out))
}

/// Returns `true` if `slice` contains a case-insensitive `{% cta` that is NOT closed
/// by a later `{% endcta %}` within `slice` (meaning it could span across a following fence).
fn contains_unclosed_cta(slice: &str) -> bool {
    let bytes = slice.as_bytes();
    let mut i = 0;
    let mut open_cta = false;
    while i + 5 < bytes.len() {
        if bytes[i] == b'{' && bytes[i + 1] == b'%' {
            let mut j = i + 2;
            if j < bytes.len() && bytes[j] == b'-' {
                j += 1;
            }
            while j < bytes.len() && is_ascii_regex_ws(bytes[j]) {
                j += 1;
            }
            if !open_cta
                && j + 3 < bytes.len()
                && bytes[j..j + 3].eq_ignore_ascii_case(b"cta")
                && is_ascii_regex_ws(bytes[j + 3])
            {
                open_cta = true;
            } else if open_cta
                && j + 6 <= bytes.len()
                && bytes[j..j + 6].eq_ignore_ascii_case(b"endcta")
            {
                let mut k = j + 6;
                while k < bytes.len() && is_ascii_regex_ws(bytes[k]) {
                    k += 1;
                }
                if k < bytes.len() && bytes[k] == b'-' {
                    k += 1;
                }
                if k + 1 < bytes.len() && bytes[k] == b'%' && bytes[k + 1] == b'}' {
                    open_cta = false;
                }
            }
        }
        i += 1;
    }
    open_cta
}

// ---------------------------------------------------------------------------
// 3. Tier 1 Primitive: `tidy_markdown` (`AgentPages::HtmlConverter.tidy_markdown`)
// ---------------------------------------------------------------------------

/// Single-pass equivalent of `AgentPages::HtmlConverter.tidy_markdown(markdown)`:
/// ```ruby
/// markdown.to_s
///   .gsub("\r\n", "\n")
///   .tr("\u00A0", " ")
///   .gsub(/^[ \t]+$/, "")
///   .gsub(/([ \t]+)\n/) { Regexp.last_match(1).end_with?("  ") ? "  \n" : "\n" }
///   .gsub(/\n{3,}/, "\n\n")
///   .strip
/// ```
pub fn tidy_markdown(markdown: &str) -> String {
    let bytes = markdown.as_bytes();
    let len = bytes.len();
    let mut out = String::with_capacity(len);

    let mut pos = 0;
    let mut trailing_newlines = 0usize;

    while pos < len {
        // Extract one line up to '\n' (excluding trailing '\r' if '\r\n').
        let line_start = pos;
        while pos < len && bytes[pos] != b'\n' {
            pos += 1;
        }
        let has_nl = pos < len && bytes[pos] == b'\n';
        let raw_line_end = if has_nl && pos > line_start && bytes[pos - 1] == b'\r' {
            pos - 1
        } else {
            pos
        };
        if has_nl {
            pos += 1;
        }

        let line_bytes = &bytes[line_start..raw_line_end];

        // Scan the line: map `\u{00A0}` (0xC2 0xA0) -> ' ', check if line is all `[ \t]`,
        // and track trailing `[ \t]` run for two-space hard line break preservation.
        let mut all_sp_tab = true;
        let mut last_non_sp_tab_out = 0usize;
        let mut trailing_spaces_at_end = 0usize;

        let out_line_start = out.len();
        let mut k = 0;
        while k < line_bytes.len() {
            let b = line_bytes[k];
            if b == 0xC2 && k + 1 < line_bytes.len() && line_bytes[k + 1] == 0xA0 {
                // NBSP -> ASCII space
                out.push(' ');
                trailing_spaces_at_end += 1;
                k += 2;
            } else if b == b' ' {
                out.push(' ');
                trailing_spaces_at_end += 1;
                k += 1;
            } else if b == b'\t' {
                out.push('\t');
                trailing_spaces_at_end = 0;
                k += 1;
            } else {
                all_sp_tab = false;
                trailing_spaces_at_end = 0;
                // Copy a full UTF-8 character or ASCII byte sequence.
                let ch_start = k;
                k += 1;
                while k < line_bytes.len()
                    && line_bytes[k] != b' '
                    && line_bytes[k] != b'\t'
                    && line_bytes[k] != 0xC2
                {
                    k += 1;
                }
                // Ensure we don't split a UTF-8 char if 0xC2 was not followed by 0xA0.
                if k < line_bytes.len()
                    && line_bytes[k] == 0xC2
                    && (k + 1 >= line_bytes.len() || line_bytes[k + 1] != 0xA0)
                {
                    k += 1;
                    while k < line_bytes.len() && (line_bytes[k] & 0xC0) == 0x80 {
                        k += 1;
                    }
                }
                out.push_str(&markdown[line_start + ch_start..line_start + k]);
                last_non_sp_tab_out = out.len();
            }
        }

        if all_sp_tab {
            // `/^[ \t]+$/` -> ""
            out.truncate(out_line_start);
        } else if has_nl {
            // `/([ \t]+)\n/` -> ends with "  " ? "  \n" : "\n"
            if last_non_sp_tab_out < out.len() {
                out.truncate(last_non_sp_tab_out);
                if trailing_spaces_at_end >= 2 {
                    out.push_str("  ");
                }
            }
        }

        if out.len() > out_line_start {
            trailing_newlines = 0;
        }

        if has_nl && trailing_newlines < 2 {
            out.push('\n');
            trailing_newlines += 1;
        }
    }

    // Apply Ruby `String#strip` in place.
    let stripped = ruby_strip(&out);
    if stripped.len() == out.len() {
        out
    } else {
        stripped.to_string()
    }
}

// ---------------------------------------------------------------------------
// 4. Tier 2 Fused Kernel: `normalize_markdown_body`
// ---------------------------------------------------------------------------

/// Fuses `simplify_liquid_tags` + `tidy_markdown` in a single FFI call.
/// Returns `None` if `simplify_liquid_tags` defers to Ruby.
pub fn normalize_markdown_body(markdown: &str) -> Option<String> {
    let simplified = simplify_liquid_tags(markdown)?;
    Some(tidy_markdown(simplified.as_ref()))
}

// ---------------------------------------------------------------------------
// 5. Tier 2 Kernel: `insert_markdown_ad` (`AgentPages::MarkdownInserter`)
// ---------------------------------------------------------------------------

/// Checks if `line` opens a MarkdownInserter fence: `/\A[ \t]*(`{3,}|~{3,})/`
fn parse_inserter_opening_fence(line: &[u8]) -> Option<(u8, usize)> {
    let mut i = 0;
    while i < line.len() && (line[i] == b' ' || line[i] == b'\t') {
        i += 1;
    }
    if i >= line.len() {
        return None;
    }
    let ch = line[i];
    if ch != b'`' && ch != b'~' {
        return None;
    }
    let start = i;
    while i < line.len() && line[i] == ch {
        i += 1;
    }
    let len = i - start;
    if len < 3 {
        return None;
    }
    Some((ch, len))
}

/// Checks if `line` closes a MarkdownInserter fence:
/// `/\A[ \t]*<fence_char>{<fence_len>,}[ \t]*\z/`
fn is_inserter_closing_fence(line: &[u8], fence_char: u8, fence_len: usize) -> bool {
    let mut i = 0;
    while i < line.len() && (line[i] == b' ' || line[i] == b'\t') {
        i += 1;
    }
    let start = i;
    while i < line.len() && line[i] == fence_char {
        i += 1;
    }
    if i - start < fence_len {
        return false;
    }
    while i < line.len() && (line[i] == b' ' || line[i] == b'\t') {
        i += 1;
    }
    i == line.len()
}

/// Exact equivalent of `AgentPages::MarkdownInserter#body_paragraph?`.
fn is_body_paragraph(block: &str) -> bool {
    let trimmed = ruby_strip(block);
    if trimmed.is_empty() {
        return false;
    }
    if trimmed.starts_with('#')
        || trimmed.starts_with("```")
        || trimmed.starts_with("~~~")
        || trimmed.starts_with("<!--")
    {
        return false;
    }
    let b = trimmed.as_bytes();
    if b.len() >= 3 && (b[0] == b'-' || b[0] == b'*' || b[0] == b'_') {
        let ch = b[0];
        if b.iter().all(|&x| x == ch) {
            return false;
        }
    }
    true
}

/// Single-pass equivalent of `AgentPages::MarkdownInserter#insert`.
pub fn insert_markdown_ad<'a>(
    body_markdown: &'a str,
    ad_block: &str,
    target_paragraph: i64,
) -> Cow<'a, str> {
    let ad = ruby_strip(ad_block);
    if is_rails_blank(ad) {
        return Cow::Borrowed(body_markdown);
    }
    if is_rails_blank(body_markdown) {
        return Cow::Owned(ad.to_string());
    }
    if target_paragraph <= 0 {
        let mut out = String::with_capacity(ad.len() + 2 + body_markdown.len());
        out.push_str(ad);
        out.push_str("\n\n");
        out.push_str(body_markdown);
        return Cow::Owned(out);
    }

    let mut out = String::with_capacity(body_markdown.len() + ad.len() + 4);
    let mut current_block = String::new();
    let mut block_count = 0usize;
    let mut seen_paragraphs = 0i64;
    let mut inserted = false;

    let mut fence_char: Option<u8> = None;
    let mut fence_len = 0usize;

    let bytes = body_markdown.as_bytes();
    let len = bytes.len();
    let mut pos = 0;

    let flush_block = |block: &mut String,
                       out: &mut String,
                       block_count: &mut usize,
                       seen_paragraphs: &mut i64,
                       inserted: &mut bool| {
        if block.is_empty() {
            return;
        }
        if *block_count > 0 {
            out.push_str("\n\n");
        }
        out.push_str(block);
        *block_count += 1;

        if !*inserted && is_body_paragraph(block) {
            *seen_paragraphs += 1;
            if *seen_paragraphs == target_paragraph {
                out.push_str("\n\n");
                out.push_str(ad);
                *block_count += 1;
                *inserted = true;
            }
        }
        block.clear();
    };

    while pos < len {
        let line_start = pos;
        while pos < len && bytes[pos] != b'\n' {
            pos += 1;
        }
        let has_nl = pos < len && bytes[pos] == b'\n';
        let mut line_end = pos;
        if has_nl {
            pos += 1;
        }
        // Mirror Ruby `gsub("\r\n", "\n")` followed by `each_line.map(&:chomp)`:
        // if `\n` follows `\r`, the first `\r` is consumed by `gsub`, and `chomp`
        // then strips one remaining trailing `\r` (handling `\r\r\n` -> `""` cleanly).
        if has_nl && line_end > line_start && bytes[line_end - 1] == b'\r' {
            line_end -= 1;
        }
        if line_end > line_start && bytes[line_end - 1] == b'\r' {
            line_end -= 1;
        }
        let line = &body_markdown[line_start..line_end];
        let line_bytes = line.as_bytes();

        if let Some(fc) = fence_char {
            if !current_block.is_empty() {
                current_block.push('\n');
            }
            current_block.push_str(line);
            if is_inserter_closing_fence(line_bytes, fc, fence_len) {
                fence_char = None;
                fence_len = 0;
            }
            continue;
        }

        if let Some((fc, fl)) = parse_inserter_opening_fence(line_bytes) {
            fence_char = Some(fc);
            fence_len = fl;
            if !current_block.is_empty() {
                current_block.push('\n');
            }
            current_block.push_str(line);
            continue;
        }

        if ruby_strip(line).is_empty() {
            flush_block(
                &mut current_block,
                &mut out,
                &mut block_count,
                &mut seen_paragraphs,
                &mut inserted,
            );
        } else {
            if !current_block.is_empty() {
                current_block.push('\n');
            }
            current_block.push_str(line);
        }
    }

    flush_block(
        &mut current_block,
        &mut out,
        &mut block_count,
        &mut seen_paragraphs,
        &mut inserted,
    );

    if !inserted {
        if block_count > 0 {
            out.push_str("\n\n");
        }
        out.push_str(ad);
    }

    Cow::Owned(out)
}

// ---------------------------------------------------------------------------
// 6. Tier 2 Zero-Nokogiri Kernel: `insert_html_ad` (`AgentPages::SlimHtmlRenderer`)
// ---------------------------------------------------------------------------

const HTML5_VOID_ELEMENTS: &[&[u8]] = &[b"br", b"hr", b"img", b"wbr"];

/// Whitelist of canonical HTML5 elements produced by Redcarpet / SafeListSanitizer /
/// SlimHtmlRenderer that cannot trigger implicit document stripping (`html`/`head`/`body`),
/// raw-text mode (`script`/`style`/`textarea`/`title`), or foreign-content rules (`svg`/`math`).
const CANONICAL_HTML5_TAGS: &[&[u8]] = &[
    b"a",
    b"abbr",
    b"aside",
    b"b",
    b"blockquote",
    b"br",
    b"cite",
    b"code",
    b"dd",
    b"del",
    b"div",
    b"dl",
    b"dt",
    b"em",
    b"figcaption",
    b"figure",
    b"footer",
    b"h1",
    b"h2",
    b"h3",
    b"h4",
    b"h5",
    b"h6",
    b"header",
    b"hr",
    b"i",
    b"img",
    b"kbd",
    b"li",
    b"mark",
    b"ol",
    b"p",
    b"pre",
    b"q",
    b"s",
    b"section",
    b"small",
    b"span",
    b"strong",
    b"sub",
    b"sup",
    b"table",
    b"tbody",
    b"td",
    b"tfoot",
    b"th",
    b"thead",
    b"time",
    b"tr",
    b"u",
    b"ul",
    b"wbr",
];

/// Elements that are valid phrasing children inside `<p>` without triggering HTML5's
/// implicit `</p>` auto-closing rules.
const HTML5_PHRASING_TAGS: &[&[u8]] = &[
    b"a", b"abbr", b"b", b"br", b"cite", b"code", b"del", b"em", b"i", b"img", b"kbd", b"mark",
    b"q", b"s", b"small", b"span", b"strong", b"sub", b"sup", b"time", b"u", b"wbr",
];

#[inline]
fn is_html5_void_element(tag: &[u8]) -> bool {
    HTML5_VOID_ELEMENTS.contains(&tag)
}

#[inline]
fn is_canonical_html5_tag(tag: &[u8]) -> bool {
    CANONICAL_HTML5_TAGS.contains(&tag)
}

#[inline]
fn is_html5_phrasing_tag(tag: &[u8]) -> bool {
    HTML5_PHRASING_TAGS.contains(&tag)
}

/// Validates and copies an HTML text slice into `out`.
///
/// When `normalize_quotes` is `true` (used for `body_html`), normalizes `&quot;` -> `"` and
/// `&#39;` -> `'` to match `Nokogiri::HTML5.fragment(html).to_html` bit-for-bit.
/// When `normalize_quotes` is `false` (used to verify `ad_html` is already canonical),
/// rejects `&quot;` and `&#39;` as well so `add_next_sibling` can never alter `ad_html`.
///
/// Rejects `\r`, `\0`, U+00A0 (`&nbsp;` in HTML5 serialization), stray `>`, and unknown
/// entities so `Nokogiri::HTML5` handles them with exact parity.
///
/// Returns `Ok(has_non_ws)` matching Rails `node.text.strip.present?` (Unicode whitespace-aware).
fn copy_normalized_html_text(
    text: &str,
    normalize_quotes: bool,
    out: Option<&mut String>,
) -> Result<bool, ()> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    let mut has_non_ws = false;
    let mut out = out;

    while i < len {
        let b = bytes[i];
        if b == b'&' {
            if bytes[i..].starts_with(b"&amp;") {
                if let Some(buf) = out.as_deref_mut() {
                    buf.push_str("&amp;");
                }
                has_non_ws = true;
                i += 5;
            } else if bytes[i..].starts_with(b"&lt;") {
                if let Some(buf) = out.as_deref_mut() {
                    buf.push_str("&lt;");
                }
                has_non_ws = true;
                i += 4;
            } else if bytes[i..].starts_with(b"&gt;") {
                if let Some(buf) = out.as_deref_mut() {
                    buf.push_str("&gt;");
                }
                has_non_ws = true;
                i += 4;
            } else if normalize_quotes && bytes[i..].starts_with(b"&quot;") {
                if let Some(buf) = out.as_deref_mut() {
                    buf.push('"');
                }
                has_non_ws = true;
                i += 6;
            } else if normalize_quotes && bytes[i..].starts_with(b"&#39;") {
                if let Some(buf) = out.as_deref_mut() {
                    buf.push('\'');
                }
                has_non_ws = true;
                i += 5;
            } else {
                // Unknown entity or raw '&': defer to Nokogiri::HTML5.
                return Err(());
            }
        } else if b == b'>' || b == b'\r' || b == 0x00 {
            // Raw '>', CR normalization, or NUL stripping: defer to Nokogiri::HTML5.
            return Err(());
        } else if b == 0xC2 && i + 1 < len && bytes[i + 1] == 0xA0 {
            // UTF-8 NBSP (U+00A0) is serialized as `&nbsp;` by Nokogiri::HTML5: defer.
            return Err(());
        } else {
            let start = i;
            i += 1;
            while i < len
                && bytes[i] != b'&'
                && bytes[i] != b'>'
                && bytes[i] != b'\r'
                && bytes[i] != 0x00
                && bytes[i] != 0xC2
            {
                i += 1;
            }
            if i < len && bytes[i] == 0xC2 && (i + 1 >= len || bytes[i + 1] != 0xA0) {
                i += 1;
                while i < len && (bytes[i] & 0xC0) == 0x80 {
                    i += 1;
                }
            }
            let chunk = &text[start..i];
            if !has_non_ws && chunk.chars().any(|c| !c.is_whitespace()) {
                has_non_ws = true;
            }
            if let Some(buf) = out.as_deref_mut() {
                buf.push_str(chunk);
            }
        }
    }

    Ok(has_non_ws)
}

/// Validates a tag's attribute section (between tag name and `>`).
/// Requires exact canonical Nokogiri::HTML5 formatting: a single ASCII `' '` before each
/// lowercase double-quoted attribute and no trailing whitespace before `>`.
/// Returns `Ok(())` if safe to emit verbatim, or `Err(())` to defer to Nokogiri::HTML5.
fn validate_tag_attributes(attrs: &[u8]) -> Result<(), ()> {
    let mut inline_seen: [&[u8]; 8] = [&[]; 8];
    let mut inline_len = 0usize;
    let mut overflow_seen: Vec<&[u8]> = Vec::new();
    let mut i = 0;
    let len = attrs.len();
    while i < len {
        // Every attribute must begin with exactly one ASCII space (no double space/tab/newline/trailing space).
        if attrs[i] != b' ' {
            return Err(());
        }
        i += 1;
        let name_start = i;
        if i >= len || !attrs[i].is_ascii_lowercase() {
            return Err(());
        }
        while i < len
            && (attrs[i].is_ascii_lowercase()
                || attrs[i].is_ascii_digit()
                || attrs[i] == b'-'
                || attrs[i] == b'_')
        {
            i += 1;
        }
        let attr_name = &attrs[name_start..i];
        // HTML5 discards duplicate attribute names on parse; defer to Nokogiri::HTML5.
        if inline_seen[..inline_len].contains(&attr_name) || overflow_seen.contains(&attr_name) {
            return Err(());
        }
        if inline_len < inline_seen.len() {
            inline_seen[inline_len] = attr_name;
            inline_len += 1;
        } else {
            overflow_seen.push(attr_name);
        }
        if i >= len || attrs[i] != b'=' {
            // Boolean attribute or spaced `=` — defer to Nokogiri::HTML5 for exact serialization.
            return Err(());
        }
        i += 1; // skip '='
        if i >= len || attrs[i] != b'"' {
            return Err(());
        }
        i += 1; // skip opening '"'
        while i < len && attrs[i] != b'"' {
            if attrs[i] == b'&' {
                // Only allow standard entities that Nokogiri::HTML5 preserves verbatim in attributes.
                if attrs[i..].starts_with(b"&amp;") {
                    i += 5;
                } else if attrs[i..].starts_with(b"&quot;") {
                    i += 6;
                } else {
                    return Err(());
                }
            } else if attrs[i] == b'<'
                || attrs[i] == b'>'
                || attrs[i] == b'\r'
                || attrs[i] == 0x00
                || (attrs[i] == 0xC2 && i + 1 < len && attrs[i + 1] == 0xA0)
            {
                return Err(());
            } else {
                i += 1;
            }
        }
        if i >= len || attrs[i] != b'"' {
            return Err(());
        }
        i += 1; // skip closing '"'
    }
    Ok(())
}

/// Returns `true` if `tag` is an HTML5 table-structure container whose unexpected
/// child elements or non-whitespace text nodes trigger foster parenting or implicit wrappers.
#[inline]
fn is_html5_table_structure_tag(tag: &[u8]) -> bool {
    matches!(
        tag,
        b"table" | b"thead" | b"tbody" | b"tfoot" | b"tr" | b"colgroup"
    )
}

/// Enforces HTML5 tree-builder nesting invariants so a fast-path scan never diverges from
/// Nokogiri::HTML5's implicit closing or foster-parenting rules.
fn validate_html5_nesting(stack: &[&[u8]], tag_name: &[u8]) -> bool {
    // Inside `<p>`, only phrasing elements are valid (block tags implicitly close `<p>`).
    if stack.contains(&b"p".as_slice()) && !is_html5_phrasing_tag(tag_name) {
        return false;
    }
    // Nested `<a>` elements trigger HTML5 adoption agency splitting.
    if tag_name == b"a" && stack.contains(&b"a".as_slice()) {
        return false;
    }
    // `<li>` directly inside `<li>` implicitly closes the outer `<li>`.
    if tag_name == b"li"
        && stack.last().copied() != Some(b"ul".as_slice())
        && stack.last().copied() != Some(b"ol".as_slice())
    {
        return false;
    }
    // Table structure parent contexts: only valid table children are allowed without
    // foster parenting or implicit wrapper insertion.
    match stack.last().copied() {
        Some(b"table")
            if !matches!(
                tag_name,
                b"caption" | b"colgroup" | b"thead" | b"tbody" | b"tfoot"
            ) =>
        {
            return false;
        }
        Some(b"thead" | b"tbody" | b"tfoot") if tag_name != b"tr" => return false,
        Some(b"tr") if !matches!(tag_name, b"td" | b"th") => return false,
        Some(b"colgroup") if tag_name != b"col" => return false,
        _ => {}
    }
    // Table section/caption/colgroup tags are only valid directly inside `<table>`.
    if matches!(
        tag_name,
        b"caption" | b"colgroup" | b"thead" | b"tbody" | b"tfoot"
    ) && stack.last().copied() != Some(b"table".as_slice())
    {
        return false;
    }
    // `<col>` must be directly inside `<colgroup>`.
    if tag_name == b"col" && stack.last().copied() != Some(b"colgroup".as_slice()) {
        return false;
    }
    // `<tr>` directly inside `<table>` inserts an implicit `<tbody>`.
    if tag_name == b"tr" && !matches!(stack.last().copied(), Some(b"thead" | b"tbody" | b"tfoot")) {
        return false;
    }
    // `<td>`/`<th>` must be directly inside `<tr>`.
    if (tag_name == b"td" || tag_name == b"th") && stack.last().copied() != Some(b"tr".as_slice()) {
        return false;
    }
    // `<dt>`/`<dd>` must be directly inside `<dl>`.
    if (tag_name == b"dt" || tag_name == b"dd") && stack.last().copied() != Some(b"dl".as_slice()) {
        return false;
    }
    true
}

/// Verifies that `html` is already a canonical HTML5 fragment whose `Nokogiri::HTML5`
/// parse+re-serialization is guaranteed bit-for-bit identical (used to validate `ad_html`).
fn is_canonical_html5_fragment(html: &str) -> bool {
    let bytes = html.as_bytes();
    let len = bytes.len();
    let mut stack: Vec<&[u8]> = Vec::with_capacity(8);
    let mut i = 0;

    while i < len {
        if bytes[i] == b'<' {
            if i + 1 >= len {
                return false;
            }
            let next = bytes[i + 1];
            if next == b'!' || next == b'?' {
                return false;
            }
            let is_closing = next == b'/';
            let name_start = if is_closing { i + 2 } else { i + 1 };
            let mut j = name_start;
            while j < len && (bytes[j].is_ascii_lowercase() || bytes[j].is_ascii_digit()) {
                j += 1;
            }
            if j == name_start || !bytes[name_start].is_ascii_lowercase() {
                return false;
            }
            let tag_name = &bytes[name_start..j];
            if !is_canonical_html5_tag(tag_name) {
                return false;
            }
            let mut k = j;
            let mut in_quote = false;
            while k < len {
                let b = bytes[k];
                if b == b'"' {
                    in_quote = !in_quote;
                } else if b == b'>' && !in_quote {
                    break;
                }
                k += 1;
            }
            if k >= len || bytes[k] != b'>' {
                return false;
            }
            let tag_end = k + 1;

            if is_closing {
                if j != k {
                    return false;
                }
                if stack.pop() != Some(tag_name) {
                    return false;
                }
            } else {
                let attrs = &bytes[j..k];
                if !attrs.is_empty() && validate_tag_attributes(attrs).is_err() {
                    return false;
                }
                if !validate_html5_nesting(&stack, tag_name) {
                    return false;
                }
                // HTML5 strips a single leading `\n` immediately after `<pre>`.
                if tag_name == b"pre" && bytes.get(tag_end) == Some(&b'\n') {
                    return false;
                }
                if !is_html5_void_element(tag_name) {
                    stack.push(tag_name);
                }
            }
            i = tag_end;
        } else {
            let text_start = i;
            while i < len && bytes[i] != b'<' {
                i += 1;
            }
            let text_slice = &html[text_start..i];
            if stack
                .last()
                .is_some_and(|&parent| is_html5_table_structure_tag(parent))
                && !text_slice
                    .bytes()
                    .all(|b| matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0C))
            {
                return false;
            }
            if copy_normalized_html_text(text_slice, false, None).is_err() {
                return false;
            }
        }
    }

    stack.is_empty()
}

/// Zero-Nokogiri equivalent of `AgentPages::SlimHtmlRenderer#insert_ad_html`.
///
/// Splices `\n{ad_html}\n` after the `target_paragraph`-th top-level non-empty `<p>...</p>`
/// element (or appends `\n{ad_html}` at the end if fewer than `target_paragraph` exist),
/// returning `None` for any ambiguous or out-of-domain HTML so the caller falls back to
/// `Nokogiri::HTML5.fragment`.
pub fn insert_html_ad(body_html: &str, ad_html: &str, target_paragraph: i64) -> Option<String> {
    if target_paragraph <= 0 || is_rails_blank(body_html) {
        return None;
    }
    // Ensure `ad_html` won't be altered by Nokogiri::HTML5's `add_next_sibling` re-parse.
    if !is_canonical_html5_fragment(ad_html) {
        return None;
    }

    let bytes = body_html.as_bytes();
    let len = bytes.len();
    let mut out = String::with_capacity(len + ad_html.len() + 4);

    let mut stack: Vec<&[u8]> = Vec::with_capacity(8);
    let mut in_top_p = false;
    let mut top_p_has_text = false;
    let mut seen_paragraphs = 0i64;
    let mut inserted = false;

    let mut i = 0;
    while i < len {
        if bytes[i] == b'<' {
            let tag_start = i;
            if i + 1 >= len {
                return None;
            }
            let next = bytes[i + 1];
            if next == b'!' || next == b'?' {
                return None;
            }

            let is_closing = next == b'/';
            let name_start = if is_closing { i + 2 } else { i + 1 };
            let mut j = name_start;
            while j < len && (bytes[j].is_ascii_lowercase() || bytes[j].is_ascii_digit()) {
                j += 1;
            }
            if j == name_start || !bytes[name_start].is_ascii_lowercase() {
                return None;
            }
            let tag_name = &bytes[name_start..j];
            if !is_canonical_html5_tag(tag_name) {
                return None;
            }

            // Find closing '>' (respecting double-quoted attribute values).
            let mut k = j;
            let mut in_quote = false;
            while k < len {
                let b = bytes[k];
                if b == b'"' {
                    in_quote = !in_quote;
                } else if b == b'>' && !in_quote {
                    break;
                }
                k += 1;
            }
            if k >= len || bytes[k] != b'>' {
                return None;
            }
            let tag_end = k + 1;

            if is_closing {
                // Closing tag must have no attributes or extra content.
                if j != k {
                    return None;
                }
                let expected = stack.pop()?;
                if expected != tag_name {
                    return None;
                }
                out.push_str(&body_html[tag_start..tag_end]);

                if stack.is_empty() && in_top_p {
                    in_top_p = false;
                    if top_p_has_text && !inserted {
                        seen_paragraphs += 1;
                        if seen_paragraphs == target_paragraph {
                            out.push('\n');
                            out.push_str(ad_html);
                            out.push('\n');
                            inserted = true;
                        }
                    }
                    top_p_has_text = false;
                }
            } else {
                // Opening tag: validate canonical attributes and HTML5 nesting invariants.
                let attrs = &bytes[j..k];
                if !attrs.is_empty() {
                    validate_tag_attributes(attrs).ok()?;
                }
                if !validate_html5_nesting(&stack, tag_name) {
                    return None;
                }
                // HTML5 strips a single leading `\n` immediately after `<pre>`.
                if tag_name == b"pre" && bytes.get(tag_end) == Some(&b'\n') {
                    return None;
                }
                out.push_str(&body_html[tag_start..tag_end]);

                if !is_html5_void_element(tag_name) {
                    if stack.is_empty() && tag_name == b"p" {
                        in_top_p = true;
                        top_p_has_text = false;
                    }
                    stack.push(tag_name);
                }
            }

            i = tag_end;
        } else {
            let text_start = i;
            while i < len && bytes[i] != b'<' {
                i += 1;
            }
            let text_slice = &body_html[text_start..i];
            if stack
                .last()
                .is_some_and(|&parent| is_html5_table_structure_tag(parent))
                && !text_slice
                    .bytes()
                    .all(|b| matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0C))
            {
                return None;
            }
            let has_non_ws = copy_normalized_html_text(text_slice, true, Some(&mut out)).ok()?;
            if in_top_p && has_non_ws {
                top_p_has_text = true;
            }
        }
    }

    // Any unclosed tags mean Nokogiri::HTML5 would auto-close them; defer.
    if !stack.is_empty() {
        return None;
    }

    if !inserted {
        out.push('\n');
        out.push_str(ad_html);
    }

    let stripped = ruby_strip(&out);
    if stripped.len() == out.len() {
        Some(out)
    } else {
        Some(stripped.to_string())
    }
}

// ---------------------------------------------------------------------------
// 7. Tier 1 Primitive: `match_user_agent` (`AgentPages::AgentRegistry.match_user_agent`)
// ---------------------------------------------------------------------------

/// Zero-allocation leftmost-longest-first matcher for all 62 built-in AI agents in
/// `AgentPages::AgentRegistry`.
///
/// Semantics match `AgentPages::AgentRegistry.match_user_agent(user_agent)` identically:
/// - Returns `None` on non-ASCII strings so Ruby's `Regexp::IGNORECASE` handles Unicode
///   case-folding (e.g. `K` -> `k`, `ſ` -> `s`).
/// - Returns `Some(None)` on blank strings or when no built-in agent matches.
/// - Checks exact match `"google"` (case-insensitive) first -> `Some(Some("google-gemini-app"))`.
/// - Otherwise scans left-to-right; at each starting byte, tests candidate tokens sorted
///   longest-first (matching Onigmo's `(tok1|tok2|...)` alternation semantics identically).
pub fn match_user_agent(user_agent: &str) -> Option<Option<&'static str>> {
    if !user_agent.is_ascii() {
        return None;
    }

    let bytes = user_agent.as_bytes();
    if bytes.is_empty() || bytes.iter().all(|b| b.is_ascii_whitespace()) {
        return Some(None);
    }

    // Exact match: `google-gemini-app` (`exact_match_value: "Google"`).
    if bytes.eq_ignore_ascii_case(b"google") {
        return Some(Some("google-gemini-app"));
    }

    let len = bytes.len();
    for pos in 0..len {
        let candidates: &[&str] = match bytes[pos].to_ascii_lowercase() {
            b'a' => &[
                "azureai-searchbot",
                "aranet-searchbot",
                "amzn-searchbot",
                "anthropic-ai",
                "amazonbot",
                "ai2bot",
            ],
            b'b' => &["bytespider", "brightbot"],
            b'c' => &[
                "cohere-training-data-crawler",
                "claude-searchbot",
                "chatgpt-user",
                "claude-code",
                "claude-user",
                "claude-web",
                "claudebot",
                "cohere-ai",
                "crawl4ai",
                "ccbot",
            ],
            b'd' => &["duckassistbot", "duckduckbot", "diffbot"],
            b'e' => &["exasearchbot", "exauser", "exabot"],
            b'g' => &[
                "googleagent-urlcontext",
                "google-cloudvertexbot",
                "google-gemininotebook",
                "gemini-deep-research",
                "google-notebooklm",
                "google-read-aloud",
                "google-agent",
                "gptbot",
            ],
            b'h' => &["hanaleibot"],
            b'i' => &["isonai-user", "iaskspider"],
            b'k' => &["keenable-user", "kunatocrawler", "kangaroo bot"],
            b'l' => &["linkupbot"],
            b'm' => &[
                "meta-externalagent",
                "meta-externalads",
                "meta-webindexer",
                "mistralai-user",
                "manus-user",
            ],
            b'o' => &["oai-searchbot", "oai-adsbot"],
            b'p' => &["perplexity-user", "perplexitybot", "petalbot"],
            b'q' => &["qwantbot"],
            b'r' => &["rednote-websearch-bot"],
            b's' => &["shap-user", "shapbot"],
            b't' => &["tiktokspider", "timpibot"],
            b'y' => &[
                "yandexaccessibilitybot",
                "yandexadditional",
                "yandexmetrika",
                "yahoo! slurp",
                "yandexbot",
                "youbot",
            ],
            _ => continue,
        };

        let rem = &bytes[pos..];
        for &tok in candidates {
            let tbytes = tok.as_bytes();
            if rem.len() >= tbytes.len() && rem[..tbytes.len()].eq_ignore_ascii_case(tbytes) {
                return Some(Some(tok));
            }
        }
    }

    Some(None)
}

// ---------------------------------------------------------------------------
// 8. Tier 2 Pipeline Kernel: `render_slim_html_document`
// ---------------------------------------------------------------------------

/// Input payload for [`render_slim_html_document`], matching `AgentPages::SlimHtmlRenderer#render`.
pub struct SlimHtmlDocInput<'a> {
    pub locale: &'a str,
    pub title: &'a str,
    pub canonical_url: Option<&'a str>,
    pub description: Option<&'a str>,
    pub preview: bool,
    pub tags: &'a [&'a str],
    pub author: Option<&'a str>,
    pub published_at_iso: Option<&'a str>,
    pub published_at_date: Option<&'a str>,
    pub body_html: &'a str,
    pub ad_html_fragment: Option<&'a str>,
    pub target_paragraph: i64,
    pub comments_html: &'a str,
    pub footer_html: &'a str,
}

/// Exact equivalent of `ERB::Util.html_escape`: escapes `&`, `<`, `>`, `"`, and `'`.
#[inline]
fn push_erb_escaped(out: &mut String, s: &str) {
    let bytes = s.as_bytes();
    let mut last = 0;
    for (i, &b) in bytes.iter().enumerate() {
        let esc = match b {
            b'&' => "&amp;",
            b'<' => "&lt;",
            b'>' => "&gt;",
            b'"' => "&quot;",
            b'\'' => "&#39;",
            _ => continue,
        };
        if i > last {
            out.push_str(&s[last..i]);
        }
        out.push_str(esc);
        last = i + 1;
    }
    if last < bytes.len() {
        out.push_str(&s[last..]);
    }
}

/// Tier 2 single-pass pipeline kernel matching `AgentPages::SlimHtmlRenderer#render`.
///
/// Fuses optional ad insertion (`insert_html_ad`) with full HTML5 document assembly and
/// `ERB::Util.html_escape` into a single pre-sized buffer. Returns `None` if ad insertion
/// requires the `Nokogiri::HTML5` fallback.
pub fn render_slim_html_document(input: &SlimHtmlDocInput<'_>) -> Option<String> {
    let body_with_ad: Option<Cow<'_, str>> = match input.ad_html_fragment {
        Some(ad) if !is_rails_blank(ad) => {
            if is_rails_blank(input.body_html) || input.target_paragraph <= 0 {
                None
            } else {
                Some(Cow::Owned(insert_html_ad(
                    input.body_html,
                    ad,
                    input.target_paragraph,
                )?))
            }
        }
        _ => Some(Cow::Borrowed(input.body_html)),
    };

    let ad_len = input.ad_html_fragment.map_or(0, str::len);
    let cap = 512
        + input.title.len() * 2
        + input.body_html.len()
        + ad_len
        + input.comments_html.len()
        + input.footer_html.len();
    let mut out = String::with_capacity(cap);

    out.push_str("<!DOCTYPE html>\n<html lang=\"");
    push_erb_escaped(&mut out, input.locale);
    out.push_str("\">\n<head>\n<meta charset=\"utf-8\">\n<title>");
    push_erb_escaped(&mut out, input.title);
    out.push_str("</title>\n");

    if let Some(canonical) = input.canonical_url.filter(|s| !is_rails_blank(s)) {
        out.push_str("<link rel=\"canonical\" href=\"");
        push_erb_escaped(&mut out, canonical);
        out.push_str("\">\n");
    }

    if let Some(desc) = input.description.filter(|s| !is_rails_blank(s)) {
        out.push_str("<meta name=\"description\" content=\"");
        push_erb_escaped(&mut out, desc);
        out.push_str("\">\n");
    }

    if input.preview {
        out.push_str("<meta name=\"robots\" content=\"noindex, nofollow\">\n");
    }

    if !input.tags.is_empty() {
        out.push_str("<meta name=\"keywords\" content=\"");
        for (idx, tag) in input.tags.iter().enumerate() {
            if idx > 0 {
                out.push_str(", ");
            }
            push_erb_escaped(&mut out, tag);
        }
        out.push_str("\">\n");
    }

    out.push_str("</head>\n<body>\n<main>\n<article>\n<header>\n<h1>");
    push_erb_escaped(&mut out, input.title);
    out.push_str("</h1>\n");

    let author = input.author.filter(|s| !is_rails_blank(s));
    let pub_iso = input.published_at_iso.filter(|s| !is_rails_blank(s));
    let pub_date = input.published_at_date.unwrap_or("");
    let has_tags = !input.tags.is_empty();

    if author.is_some() || pub_iso.is_some() || has_tags {
        out.push_str("<p>");
        let mut need_sep = false;
        if let Some(a) = author {
            out.push_str("By ");
            push_erb_escaped(&mut out, a);
            need_sep = true;
        }
        if let Some(iso) = pub_iso {
            if need_sep {
                out.push_str(" \u{00B7} ");
            }
            out.push_str("<time datetime=\"");
            push_erb_escaped(&mut out, iso);
            out.push_str("\">");
            push_erb_escaped(&mut out, pub_date);
            out.push_str("</time>");
            need_sep = true;
        }
        if has_tags {
            if need_sep {
                out.push_str(" \u{00B7} ");
            }
            out.push_str("Tags: ");
            for (idx, tag) in input.tags.iter().enumerate() {
                if idx > 0 {
                    out.push_str(", ");
                }
                out.push('#');
                push_erb_escaped(&mut out, tag);
            }
        }
        out.push_str("</p>\n");
    }

    out.push_str("</header>\n");

    match body_with_ad {
        Some(body) => out.push_str(&body),
        None => {
            if let Some(ad) = input.ad_html_fragment {
                out.push_str(ad);
                out.push('\n');
            }
            out.push_str(input.body_html);
        }
    }

    out.push_str("\n</article>\n");

    if !is_rails_blank(input.comments_html) {
        out.push_str("<section aria-label=\"Discussion\">\n");
        out.push_str(input.comments_html);
        out.push_str("\n</section>\n");
    }

    if !is_rails_blank(input.footer_html) {
        out.push_str("<footer>\n");
        out.push_str(input.footer_html);
        out.push_str("\n</footer>\n");
    }

    out.push_str("</main>\n</body>\n</html>\n");
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_excluded_path() {
        assert_eq!(excluded_path(""), Some(true));
        assert_eq!(excluded_path("   "), Some(true));
        assert_eq!(excluded_path("/api/articles"), Some(true));
        assert_eq!(excluded_path("/API/Articles"), Some(true));
        assert_eq!(excluded_path("/admin"), Some(true));
        assert_eq!(excluded_path("/sitemap-0.xml"), Some(true));
        assert_eq!(excluded_path("/robots.txt"), Some(true));
        assert_eq!(excluded_path("/foo/bar/image.PNG"), Some(true));
        assert_eq!(excluded_path("/assets/app.js"), Some(true));
        assert_eq!(excluded_path("/"), Some(false));
        assert_eq!(excluded_path("/ben/hello-world"), Some(false));
        assert_eq!(excluded_path("/apiary/my-post"), Some(false));
        assert_eq!(excluded_path("/usersguide/intro"), Some(false));
        assert_eq!(excluded_path("/t/rust"), Some(false));
        // Non-ASCII paths defer to Ruby for Unicode case-folding (`K`, `ſ`)
        assert_eq!(excluded_path("/pac\u{212A}s/app"), None);
        assert_eq!(excluded_path("/foo.j\u{017F}"), None);
    }

    #[test]
    fn test_simplify_liquid_tags_zero_alloc_when_no_tags() {
        let input = "Hello world\n\nJust plain markdown.";
        let res = simplify_liquid_tags(input).unwrap();
        assert!(matches!(res, Cow::Borrowed(_)));
        assert_eq!(res, input);
    }

    #[test]
    fn test_simplify_liquid_tags_respects_code_fences_and_inline_code() {
        let input = concat!(
            "Watch {% youtube abc123 %}\n\n",
            "Inline `{% youtube inline_id %}` and escaped \\` {% github forem/forem %}\n\n",
            "```markdown\n",
            "{% youtube fenced_id %}\n",
            "{% cta https://example.com %} Literal {% endcta %}\n",
            "```\n\n",
            "~~~liquid\n",
            "{% gist 12345 %}\n",
            "~~~\n\n",
            "{% cta https://dev.to/challenges %} Join Now {% endcta %}\n",
            "{% details Click me %}\nHidden\n{% enddetails %}\n",
            "{% embed https://example.com/post %}\n"
        );
        let res = simplify_liquid_tags(input).unwrap();
        assert!(res.contains("[YouTube Video](https://www.youtube.com/watch?v=abc123)"));
        assert!(res.contains("`{% youtube inline_id %}`"));
        assert!(res.contains("[GitHub: forem/forem](https://github.com/forem/forem)"));
        assert!(res.contains("{% youtube fenced_id %}"));
        assert!(res.contains("{% cta https://example.com %} Literal {% endcta %}"));
        assert!(res.contains("{% gist 12345 %}"));
        assert!(res.contains("[Join Now](https://dev.to/challenges)"));
        assert!(res.contains("\n**Click me**\n"));
        assert!(res.contains("[https://example.com/post](https://example.com/post)"));
    }

    #[test]
    fn test_simplify_liquid_tags_details_and_embed_edge_cases() {
        // Trailing newline before `%}` in details matches Ruby `\s*-?%}`
        assert_eq!(
            simplify_liquid_tags("{% details Summary\n%}Body{% enddetails %}").unwrap(),
            "\n**Summary**\nBody\n"
        );
        assert_eq!(
            simplify_liquid_tags("{% details Summary  \n  -%}Body{% enddetails %}").unwrap(),
            "\n**Summary**\nBody\n"
        );
        // Inline code inside details summary defers to Ruby
        assert!(simplify_liquid_tags("{% details Use `%}` here %}Body{% enddetails %}").is_none());
        // Nested Liquid tag inside embed defers to Ruby multi-pass order
        assert!(
            simplify_liquid_tags("{% embed https://example.test {% youtube abc %} %}").is_none()
        );
        // Non-ASCII byte in candidate tag name defers to Ruby Unicode case-folding
        assert!(simplify_liquid_tags("{% detail\u{017F} Summary %}Body{% enddetails %}").is_none());
        // ASCII tag name with Unicode argument stays on the native path
        assert_eq!(
            simplify_liquid_tags("{% details 日本語 %}Body{% enddetails %}").unwrap(),
            "\n**日本語**\nBody\n"
        );
        // Embed whose argument scan reaches a following fence defers to Ruby
        assert!(simplify_liquid_tags("{% embed\n```\ncode\n```\n%}").is_none());
        // Complete embed before a fence stays on the native path
        assert_eq!(
            simplify_liquid_tags("{% embed https://example.com/a %}\n```\ncode\n```").unwrap(),
            "[https://example.com/a](https://example.com/a)\n```\ncode\n```"
        );
        // Repeated unclosed CTA stays linear O(n) and returns verbatim
        let repeated = "{% cta https://example.com %} ".repeat(500);
        assert_eq!(simplify_liquid_tags(&repeated).unwrap(), repeated);
    }

    #[test]
    fn test_tidy_markdown_preserves_two_space_breaks_and_strips_nul() {
        let input = "First line  \nSecond line \nThird line\t\n   \n\n\nFourth\u{00A0}line  ";
        assert_eq!(
            tidy_markdown(input),
            "First line  \nSecond line\nThird line\n\nFourth line"
        );
        assert_eq!(tidy_markdown("\0Hello\0"), "Hello");
    }

    #[test]
    fn test_insert_markdown_ad_respects_fences_and_double_cr() {
        let body = "## Heading\n\nFirst.\n\n```rb\ndef a\n\nend\n```\n\nSecond.\n\nThird.";
        let ad = "Sponsored!";
        let res = insert_markdown_ad(body, ad, 2);
        assert_eq!(
            res,
            "## Heading\n\nFirst.\n\n```rb\ndef a\n\nend\n```\n\nSecond.\n\nSponsored!\n\nThird."
        );
        // Double CR (`\r\r\n`) on closing fence matches Ruby `gsub("\r\n", "\n")` + `chomp`
        let cr_body = "```rb\nx\r\n```\r\r\n\r\nFirst.\r\n\r\nSecond.";
        assert_eq!(
            insert_markdown_ad(cr_body, "AD", 1),
            "```rb\nx\n```\n\nFirst.\n\nAD\n\nSecond."
        );
    }

    #[test]
    fn test_insert_html_ad_splices_after_nth_non_empty_paragraph() {
        let body = "<p><img src=\"https://example.com/a.png\" alt=\"a\"></p>\n\n<p>\u{2003}</p>\n\n<p>First &quot;quoted&quot; &#39;p&#39;.</p>\n\n<p>Second para.</p>";
        let ad = "<aside data-forem-agent-ad=\"true\">\n<p>Ad</p>\n</aside>";
        let res = insert_html_ad(body, ad, 1).unwrap();
        assert_eq!(
            res,
            "<p><img src=\"https://example.com/a.png\" alt=\"a\"></p>\n\n<p>\u{2003}</p>\n\n<p>First \"quoted\" 'p'.</p>\n<aside data-forem-agent-ad=\"true\">\n<p>Ad</p>\n</aside>\n\n\n<p>Second para.</p>"
        );
    }

    #[test]
    fn test_insert_html_ad_defers_on_html5_normalization_and_implicit_closing_cases() {
        let ad = "<aside data-forem-agent-ad=\"true\"><p>Ad</p></aside>";
        assert!(insert_html_ad("<p>Unclosed", ad, 1).is_none());
        assert!(insert_html_ad("<!-- comment --><p>Hi</p>", ad, 1).is_none());
        assert!(insert_html_ad("<p>Hello &nbsp; world</p>", ad, 1).is_none());
        assert!(insert_html_ad("<p>Hello\u{00A0}world</p>", ad, 1).is_none());
        assert!(insert_html_ad("<p><div>hi</div></p>", ad, 1).is_none());
        assert!(insert_html_ad("<table><tr><td>1</td></tr></table>", ad, 1).is_none());
        assert!(insert_html_ad("<pre>\ncode</pre><p>Hi</p>", ad, 1).is_none());
        assert!(insert_html_ad("<p  class=\"x\">Hi</p>", ad, 1).is_none());
        assert!(insert_html_ad("<p class=\"a\" class=\"b\">First</p>", ad, 1).is_none());
        assert!(insert_html_ad(
            "<table><p>Moved</p><tbody><tr><td>Cell</td></tr></tbody></table><p>First</p>",
            ad,
            1
        )
        .is_none());
        assert!(insert_html_ad(
            "<table>Moved<tbody><tr><td>Cell</td></tr></tbody></table><p>First</p>",
            ad,
            1
        )
        .is_none());
        assert!(insert_html_ad("<body><p>Hi</p></body>", ad, 1).is_none());
        assert!(insert_html_ad("<p>Hi\r\n</p>", ad, 1).is_none());
        assert!(insert_html_ad("<p>Hi</p>", "<aside><br/></aside>", 1).is_none());
        // Valid canonical single-attribute tag and valid table structure stay on the native path
        assert_eq!(
            insert_html_ad(
                "<table><tbody><tr><td>Cell</td></tr></tbody></table><p class=\"a\">First</p>",
                ad,
                1
            )
            .unwrap(),
            format!(
                "<table><tbody><tr><td>Cell</td></tr></tbody></table><p class=\"a\">First</p>\n{ad}"
            )
        );
    }

    #[test]
    fn test_match_user_agent() {
        assert_eq!(match_user_agent(""), Some(None));
        assert_eq!(match_user_agent("   \t\n "), Some(None));
        assert_eq!(match_user_agent("Google"), Some(Some("google-gemini-app")));
        assert_eq!(match_user_agent("gOoGlE"), Some(Some("google-gemini-app")));
        assert_eq!(
            match_user_agent("Mozilla/5.0 (compatible; Googlebot/2.1)"),
            Some(None)
        );
        assert_eq!(
            match_user_agent(
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/130.0 Safari/537.36"
            ),
            Some(None)
        );
        assert_eq!(
            match_user_agent("Mozilla/5.0 AppleWebKit/537.36; compatible; ChatGPT-User/1.0"),
            Some(Some("chatgpt-user"))
        );
        // Leftmost match wins over longer later match (matches Onigmo regex semantics)
        assert_eq!(
            match_user_agent("GPTBot/1.0 Google-GeminiNotebook"),
            Some(Some("gptbot"))
        );
        // Non-ASCII defers to Ruby
        assert_eq!(match_user_agent("Mozilla/5.0 Kangaroo"), None);
    }

    #[test]
    fn test_render_slim_html_document() {
        let input = SlimHtmlDocInput {
            locale: "en",
            title: "A & B <Test>",
            canonical_url: Some("https://dev.to/a/b?x=1&y=2"),
            description: Some("Desc \"quoted\""),
            preview: true,
            tags: &["rust", "web"],
            author: Some("O'Connor"),
            published_at_iso: Some("2026-01-02T03:04:05Z"),
            published_at_date: Some("2026-01-02"),
            body_html: "<p>First</p>\n<p>Second</p>",
            ad_html_fragment: Some("<aside data-forem-agent-ad=\"true\">\n<p>Ad</p>\n</aside>"),
            target_paragraph: 1,
            comments_html: "<p>Nice!</p>",
            footer_html: "<p>Foot</p>",
        };
        let html = render_slim_html_document(&input).unwrap();
        assert!(html.contains("<title>A &amp; B &lt;Test&gt;</title>\n"));
        assert!(html.contains("<link rel=\"canonical\" href=\"https://dev.to/a/b?x=1&amp;y=2\">\n"));
        assert!(html.contains("<meta name=\"description\" content=\"Desc &quot;quoted&quot;\">\n"));
        assert!(html.contains("<meta name=\"robots\" content=\"noindex, nofollow\">\n"));
        assert!(html.contains("<meta name=\"keywords\" content=\"rust, web\">\n"));
        assert!(html.contains("<p>By O&#39;Connor \u{00B7} <time datetime=\"2026-01-02T03:04:05Z\">2026-01-02</time> \u{00B7} Tags: #rust, #web</p>\n"));
        assert!(html.contains("<p>First</p>\n<aside data-forem-agent-ad=\"true\">\n<p>Ad</p>\n</aside>\n\n<p>Second</p>"));
        assert!(html.contains("<section aria-label=\"Discussion\">\n<p>Nice!</p>\n</section>\n"));
        assert!(html.contains("<footer>\n<p>Foot</p>\n</footer>\n"));
    }
}
