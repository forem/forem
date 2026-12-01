//! Spam, phishing, obfuscation, and HTML link-domain detection kernels.
//!
//! Pure-Rust Tier 1 primitives and Tier 2 fused pipelines backing:
//! - `Settings::RateLimit.trigger_spam_for?`
//! - `Ai::PhishingSignupCheck.unicode_obfuscated?`
//! - `Ai::PhishingSignupCheck.normalize_obfuscated_text`
//! - `Spam::Handler.extract_first_domain_from`
//! - `Spam::Handler.extract_all_domains_from`
//! - `Spam::Handler.text_has_phishing_or_signup_cues?`
//! - `Spam::Handler.profile_spam_trigger_term_match?`

use std::borrow::Cow;
use std::collections::HashSet;

#[inline]
fn is_ruby_ascii_whitespace(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C)
}

#[inline]
fn is_ruby_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

#[inline]
fn is_word_boundary_before(bytes: &[u8], idx: usize) -> bool {
    idx == 0 || !is_ruby_word_byte(bytes[idx - 1])
}

#[inline]
fn is_word_boundary_after(bytes: &[u8], idx: usize) -> bool {
    idx >= bytes.len() || !is_ruby_word_byte(bytes[idx])
}

#[inline]
fn is_blank(text: &str) -> bool {
    if text.is_ascii() {
        text.bytes().all(is_ruby_ascii_whitespace)
    } else {
        text.chars()
            .all(|c| c.is_whitespace() || (c.is_ascii() && is_ruby_ascii_whitespace(c as u8)))
    }
}

/// Returns `true` if `ch` can case-fold (in Ruby Onigmo `/i`) or `.downcase` into ASCII letters.
#[inline]
fn folds_to_ascii(ch: char) -> bool {
    matches!(
        ch as u32,
        0x00DF
            | 0x0130
            | 0x0149
            | 0x017F
            | 0x01F0
            | 0x1E96..=0x1E9A
            | 0x1E9E
            | 0x212A
            | 0xFB00..=0xFB06
    )
}

#[inline]
fn has_ascii_folding_unicode(text: &str) -> bool {
    !text.is_ascii() && text.chars().any(folds_to_ascii)
}

/// Returns `true` if `text` contains any non-ASCII character that Ruby's Unicode-aware
/// `\b` / `\w` treats as a word character or that Onigmo `/i` folds to ASCII.
///
/// Since `normalize_obfuscated_text` only admits Cyrillic/Greek letters plus non-word
/// typographic punctuation and emoji blocks, rejecting non-ASCII alphanumeric/folding
/// characters guarantees exact `\b` / `\w` / `/i` parity while keeping ASCII, emoji,
/// and curly-quote text on the native fast path.
#[inline]
fn has_non_ascii_word_or_folding_char(text: &str) -> bool {
    !text.is_ascii()
        && text
            .chars()
            .any(|c| !c.is_ascii() && (c.is_alphanumeric() || folds_to_ascii(c)))
}

/// Case-insensitive ASCII substring search.
fn contains_ascii_ci(haystack: &[u8], needle: &[u8]) -> bool {
    let nlen = needle.len();
    if nlen == 0 {
        return true;
    }
    if nlen > haystack.len() {
        return false;
    }
    let first_lower = needle[0].to_ascii_lowercase();
    let first_upper = needle[0].to_ascii_uppercase();
    let last_start = haystack.len() - nlen;
    let mut i = 0;
    while i <= last_start {
        let b = haystack[i];
        if (b == first_lower || b == first_upper)
            && haystack[i..i + nlen].eq_ignore_ascii_case(needle)
        {
            return true;
        }
        i += 1;
    }
    false
}

/// Tier 1 primitive backing `Settings::RateLimit.trigger_spam_for?(text:)`.
///
/// Returns `None` if any term is non-ASCII or if `text` contains non-ASCII characters
/// that Ruby Onigmo `/i` case-folds to ASCII (so the caller defers cleanly to Ruby).
pub fn text_matches_any_term_ci(text: &str, terms: &[&str]) -> Option<bool> {
    if terms.is_empty() {
        return Some(false);
    }

    let mut has_empty = false;
    for &term in terms {
        if !term.is_ascii() {
            return None;
        }
        if term.is_empty() {
            has_empty = true;
        }
    }
    if has_empty {
        return Some(true);
    }

    let hay = text.as_bytes();
    for &term in terms {
        if contains_ascii_ci(hay, term.as_bytes()) {
            return Some(true);
        }
    }

    if has_ascii_folding_unicode(text) {
        return None;
    }

    Some(false)
}

#[inline]
fn is_obfuscated_unicode_char(ch: char) -> bool {
    matches!(
        ch as u32,
        0x1D400..=0x1D7FF
            | 0xFF10..=0xFF19
            | 0xFF21..=0xFF3A
            | 0xFF41..=0xFF5A
            | 0x24B6..=0x24E9
    )
}

/// Exact `\p{Cyrillic}` and `\p{Greek}` script codepoint ranges matching Ruby 3.3 (Unicode 15.0).
#[inline]
fn is_cyrillic_or_greek(ch: char) -> bool {
    matches!(
        ch as u32,
        // \p{Cyrillic}
        0x0400..=0x0484
            | 0x0487..=0x052F
            | 0x1C80..=0x1C88
            | 0x1D2B
            | 0x1D78
            | 0x2DE0..=0x2DFF
            | 0xA640..=0xA69F
            | 0xFE2E..=0xFE2F
            | 0x1E030..=0x1E06D
            | 0x1E08F
            // \p{Greek}
            | 0x0370..=0x0373
            | 0x0375..=0x0377
            | 0x037A..=0x037D
            | 0x037F
            | 0x0384
            | 0x0386
            | 0x0388..=0x038A
            | 0x038C
            | 0x038E..=0x03A1
            | 0x03A3..=0x03E1
            | 0x03F0..=0x03FF
            | 0x1D26..=0x1D2A
            | 0x1D5D..=0x1D61
            | 0x1D66..=0x1D6A
            | 0x1DBF
            | 0x1F00..=0x1F15
            | 0x1F18..=0x1F1D
            | 0x1F20..=0x1F45
            | 0x1F48..=0x1F4D
            | 0x1F50..=0x1F57
            | 0x1F59
            | 0x1F5B
            | 0x1F5D
            | 0x1F5F..=0x1F7D
            | 0x1F80..=0x1FB4
            | 0x1FB6..=0x1FC4
            | 0x1FC6..=0x1FD3
            | 0x1FD6..=0x1FDB
            | 0x1FDD..=0x1FEF
            | 0x1FF2..=0x1FF4
            | 0x1FF6..=0x1FFE
            | 0x2126
            | 0xAB65
            | 0x10140..=0x1018E
            | 0x101A0
            | 0x1D200..=0x1D245
    )
}

/// Tier 1 primitive backing `Ai::PhishingSignupCheck.unicode_obfuscated?(text)`.
pub fn unicode_obfuscated(text: &str) -> bool {
    if text.is_ascii() {
        return false;
    }

    #[derive(Copy, Clone, Eq, PartialEq)]
    enum Script {
        AsciiLatin,
        CyrillicOrGreek,
        Other,
    }

    let mut prev = Script::Other;
    for ch in text.chars() {
        if is_obfuscated_unicode_char(ch) {
            return true;
        }
        if ch.is_ascii_alphabetic() {
            if prev == Script::CyrillicOrGreek {
                return true;
            }
            prev = Script::AsciiLatin;
        } else if is_cyrillic_or_greek(ch) {
            if prev == Script::AsciiLatin {
                return true;
            }
            prev = Script::CyrillicOrGreek;
        } else {
            prev = Script::Other;
        }
    }

    false
}

#[inline]
fn is_zero_width(ch: char) -> bool {
    matches!(
        ch as u32,
        0x00AD | 0x034F | 0x200B..=0x200D | 0x2060 | 0xFEFF
    )
}

#[inline]
fn map_confusable(ch: char) -> Option<char> {
    Some(match ch {
        // Cyrillic
        'А' => 'A',
        'В' => 'B',
        'Е' => 'E',
        'Ѕ' => 'S',
        'І' => 'I',
        'Ј' => 'J',
        'К' => 'K',
        'М' => 'M',
        'Н' => 'H',
        'О' => 'O',
        'Р' => 'P',
        'С' => 'C',
        'Т' => 'T',
        'У' => 'Y',
        'Х' => 'X',
        'а' => 'a',
        'в' => 'b',
        'е' => 'e',
        'ѕ' => 's',
        'і' => 'i',
        'ј' => 'j',
        'к' => 'k',
        'м' => 'm',
        'н' => 'h',
        'о' => 'o',
        'р' => 'p',
        'с' => 'c',
        'т' => 't',
        'у' => 'y',
        'х' => 'x',
        // Greek
        'Α' => 'A',
        'Β' => 'B',
        'Ε' => 'E',
        'Ζ' => 'Z',
        'Η' => 'H',
        'Ι' => 'I',
        'Κ' => 'K',
        'Μ' => 'M',
        'Ν' => 'N',
        'Ο' => 'O',
        'Ρ' => 'P',
        'Τ' => 'T',
        'Υ' => 'Y',
        'Χ' => 'X',
        'α' => 'a',
        'ο' => 'o',
        'ρ' => 'p',
        'υ' => 'u',
        _ => return None,
    })
}

/// Conservative set of non-ASCII codepoints that are guaranteed NFKC-invariant and have
/// Canonical Combining Class 0 (so they never decompose, compose, or reorder under NFKC).
#[inline]
fn is_safe_nfkc_invariant_non_ascii(ch: char) -> bool {
    matches!(
        ch as u32,
        // Basic Cyrillic uppercase/lowercase letters (А..я)
        0x0410..=0x044F
            // Basic Greek uppercase/lowercase letters (excluding tonos/dialytika/stigma)
            | 0x0391..=0x03A1
            | 0x03A3..=0x03A9
            | 0x03B1..=0x03C9
            // Common typographic dashes, curly quotes, bullet
            | 0x2010
            | 0x2012..=0x2015
            | 0x2018..=0x201F
            | 0x2022
            // Common emoji blocks (BMP-free, ccc=0, NFKC-invariant)
            | 0x1F300..=0x1F5FF
            | 0x1F600..=0x1F64F
            | 0x1F680..=0x1F6FF
            | 0x1F900..=0x1F9FF
    )
}

/// Tier 1 primitive backing `Ai::PhishingSignupCheck.normalize_obfuscated_text(text)`.
///
/// - Returns `Some(Cow::Borrowed(""))` for blank input.
/// - Returns `Some(Cow::Borrowed(text))` with zero allocations for non-blank pure ASCII
///   (and for non-ASCII containing only safe NFKC-invariant chars without zero-width/confusables).
/// - Normalizes zero-width removals and Cyrillic/Greek confusables in a single pass.
/// - Returns `None` if any character might change under Unicode NFKC normalization,
///   deferring cleanly to Ruby's `String#unicode_normalize(:nfkc)`.
pub fn normalize_obfuscated_text(text: &str) -> Option<Cow<'_, str>> {
    if is_blank(text) {
        return Some(Cow::Borrowed(""));
    }
    if text.is_ascii() {
        return Some(Cow::Borrowed(text));
    }

    let mut needs_rewrite = false;
    for ch in text.chars() {
        if ch.is_ascii() {
            continue;
        }
        if is_zero_width(ch) || map_confusable(ch).is_some() {
            needs_rewrite = true;
        } else if !is_safe_nfkc_invariant_non_ascii(ch) {
            return None;
        }
    }

    if !needs_rewrite {
        return Some(Cow::Borrowed(text));
    }

    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        if is_zero_width(ch) {
            continue;
        }
        if let Some(mapped) = map_confusable(ch) {
            out.push(mapped);
        } else {
            out.push(ch);
        }
    }
    Some(Cow::Owned(out))
}

#[inline]
fn is_valid_uri_tail_bytes(bytes: &[u8]) -> bool {
    let mut seen_hash = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'%' {
            if i + 2 >= bytes.len()
                || !bytes[i + 1].is_ascii_hexdigit()
                || !bytes[i + 2].is_ascii_hexdigit()
            {
                return false;
            }
            i += 3;
            continue;
        }
        if b == b'#' {
            if seen_hash {
                return false;
            }
            seen_hash = true;
            i += 1;
            continue;
        }
        let valid = b.is_ascii_alphanumeric()
            || matches!(
                b,
                b'-' | b'.'
                    | b'_'
                    | b'~'
                    | b':'
                    | b'/'
                    | b'?'
                    | b'@'
                    | b'!'
                    | b'$'
                    | b'&'
                    | b'\''
                    | b'('
                    | b')'
                    | b'*'
                    | b'+'
                    | b','
                    | b';'
                    | b'='
            );
        if !valid {
            return false;
        }
        i += 1;
    }
    true
}

/// Validates a standard DNS-style host (no IPv4/IPv6/percent/userinfo) that `URI.parse`
/// is guaranteed to accept identically.
fn is_strict_dns_host(host: &[u8]) -> bool {
    if host.is_empty() {
        return false;
    }
    let mut last_label_start = 0usize;
    let mut label_len = 0usize;
    for (i, &b) in host.iter().enumerate() {
        if b == b'.' {
            if label_len == 0 || host[i - 1] == b'-' {
                return false;
            }
            label_len = 0;
            last_label_start = i + 1;
        } else if b.is_ascii_alphanumeric() || b == b'-' {
            if label_len == 0 && b == b'-' {
                return false;
            }
            label_len += 1;
        } else {
            return false;
        }
    }
    if label_len == 0 || host[host.len() - 1] == b'-' {
        return false;
    }
    // Require final label (TLD or single-label host like localhost) to start with an ASCII letter.
    host[last_label_start].is_ascii_alphabetic()
}

/// Strict RFC 3986 host extractor matching `URI.parse(href).host`.
///
/// - `Some(Some(host))` => definitive host string
/// - `Some(None)` => definitive `nil` host (e.g. relative `/path`, `#frag`, empty `""`)
/// - `None` => out-of-domain; defer to Ruby `URI.parse`
fn extract_uri_host(href: &str, lowercase: bool) -> Option<Option<String>> {
    if href.is_empty() {
        return Some(None);
    }
    let bytes = href.as_bytes();
    if bytes[0] == b'/' {
        if bytes.len() >= 2 && bytes[1] == b'/' {
            // Protocol-relative URL: defer to Ruby URI.parse.
            return None;
        }
        return if is_valid_uri_tail_bytes(bytes) {
            Some(None)
        } else {
            None
        };
    }
    if bytes[0] == b'#' {
        return if is_valid_uri_tail_bytes(bytes) {
            Some(None)
        } else {
            None
        };
    }

    let after_scheme = if bytes.len() >= 7 && bytes[..7].eq_ignore_ascii_case(b"http://") {
        &bytes[7..]
    } else if bytes.len() >= 8 && bytes[..8].eq_ignore_ascii_case(b"https://") {
        &bytes[8..]
    } else {
        return None;
    };

    let auth_end = after_scheme
        .iter()
        .position(|&b| matches!(b, b'/' | b'?' | b'#'))
        .unwrap_or(after_scheme.len());
    let authority = &after_scheme[..auth_end];
    let tail = &after_scheme[auth_end..];

    if !is_valid_uri_tail_bytes(tail) {
        return None;
    }

    // Split optional :port; reject multiple colons, userinfo (@), brackets, or percent-encoding.
    let mut colon_pos: Option<usize> = None;
    for (i, &b) in authority.iter().enumerate() {
        if b == b':' {
            if colon_pos.is_some() {
                return None;
            }
            colon_pos = Some(i);
        } else if matches!(b, b'@' | b'[' | b']' | b'%') {
            return None;
        }
    }

    let (host_bytes, port_bytes) = match colon_pos {
        Some(pos) => (&authority[..pos], Some(&authority[pos + 1..])),
        None => (authority, None),
    };

    if let Some(port) = port_bytes {
        if !port.iter().all(|b| b.is_ascii_digit()) {
            return None;
        }
    }

    if !is_strict_dns_host(host_bytes) {
        return None;
    }

    // SAFETY: `host_bytes` only contains ASCII alphanumeric, '-', and '.'.
    let host_str = std::str::from_utf8(host_bytes).ok()?;
    let result = if lowercase {
        host_str.to_ascii_lowercase()
    } else {
        host_str.to_string()
    };
    Some(Some(result))
}

/// Tier 1 primitive backing `Spam::Handler.extract_first_domain_from(html)`.
///
/// Matches `/<a\s+href="([^"]+)"/i` and extracts `URI.parse(href).host`.
/// - `Some(Some(host))` => found host (preserving original case)
/// - `Some(None)` => no matching link or link has `nil` host
/// - `None` => out-of-domain href; defer to Ruby `URI.parse`
pub fn extract_first_html_link_domain(html: &str) -> Option<Option<String>> {
    let bytes = html.as_bytes();
    let len = bytes.len();
    let mut i = 0;

    while i + 9 < len {
        if bytes[i] == b'<' && matches!(bytes[i + 1], b'a' | b'A') {
            let mut j = i + 2;
            if j < len && is_ruby_ascii_whitespace(bytes[j]) {
                while j < len && is_ruby_ascii_whitespace(bytes[j]) {
                    j += 1;
                }
                if j + 6 <= len && bytes[j..j + 6].eq_ignore_ascii_case(b"href=\"") {
                    let val_start = j + 6;
                    if let Some(rel_end) = bytes[val_start..].iter().position(|&b| b == b'"') {
                        if rel_end > 0 {
                            let href = &html[val_start..val_start + rel_end];
                            return extract_uri_host(href, false);
                        }
                    }
                }
            }
        }
        i += 1;
    }

    Some(None)
}

/// Tier 1 primitive backing `Spam::Handler.extract_all_domains_from(html, limit: 25)`.
///
/// Matches `/<a\s+[^>]*href=(['"])(.*?)\1/i`, extracts lowercased unique hosts up to `limit`.
/// Returns `None` on ambiguous tag shapes or out-of-domain URIs so the caller defers to Ruby.
pub fn extract_html_link_domains(html: &str, limit: usize) -> Option<Vec<String>> {
    if limit == 0 || is_blank(html) || !html.contains("<a") {
        return Some(Vec::new());
    }

    let bytes = html.as_bytes();
    let len = bytes.len();
    let mut domains: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut i = 0;

    while i + 3 < len {
        if bytes[i] == b'<'
            && matches!(bytes[i + 1], b'a' | b'A')
            && is_ruby_ascii_whitespace(bytes[i + 2])
        {
            let tag_start = i + 3;
            let tag_end = match bytes[tag_start..].iter().position(|&b| b == b'>') {
                Some(rel) => tag_start + rel,
                None => len,
            };

            // Search for `href=` inside `<a ...>` up to `tag_end`.
            let mut found_href: Option<(usize, u8)> = None;
            let mut k = tag_start;
            while k + 6 <= tag_end {
                if bytes[k..k + 5].eq_ignore_ascii_case(b"href=")
                    && matches!(bytes[k + 5], b'"' | b'\'')
                {
                    if found_href.is_some() {
                        // Multiple href= in the same <a> tag: defer to Ruby greedy regex.
                        return None;
                    }
                    found_href = Some((k + 6, bytes[k + 5]));
                }
                k += 1;
            }

            if let Some((val_start, quote)) = found_href {
                // Find closing quote before `\n` (since Ruby `.*?` without /m doesn't cross `\n`).
                let mut close_pos = None;
                let mut m = val_start;
                while m < tag_end {
                    let b = bytes[m];
                    if b == quote {
                        close_pos = Some(m);
                        break;
                    }
                    if b == b'\n' {
                        break;
                    }
                    m += 1;
                }

                let Some(val_end) = close_pos else {
                    // Unclosed quote before `>` or `\n`: defer to Ruby regex semantics.
                    return None;
                };

                let href = &html[val_start..val_end];
                match extract_uri_host(href, true)? {
                    Some(host) if !host.is_empty() && seen.insert(host.clone()) => {
                        domains.push(host);
                        if domains.len() >= limit {
                            break;
                        }
                    }
                    _ => {}
                }

                i = val_end + 1;
                continue;
            }

            i = tag_end.saturating_add(1);
            continue;
        }
        i += 1;
    }

    Some(domains)
}

// ---------------------------------------------------------------------------
// Regex-equivalent ASCII pattern matchers for Spam::Handler
// ---------------------------------------------------------------------------

#[inline]
fn skip_ws_required(bytes: &[u8], pos: usize) -> Option<usize> {
    let mut p = pos;
    while p < bytes.len() && is_ruby_ascii_whitespace(bytes[p]) {
        p += 1;
    }
    if p > pos {
        Some(p)
    } else {
        None
    }
}

#[inline]
fn skip_ws_optional(bytes: &[u8], mut pos: usize) -> usize {
    while pos < bytes.len() && is_ruby_ascii_whitespace(bytes[pos]) {
        pos += 1;
    }
    pos
}

#[inline]
fn match_lit_ci(bytes: &[u8], pos: usize, lit: &[u8]) -> Option<usize> {
    let end = pos + lit.len();
    if end <= bytes.len() && bytes[pos..end].eq_ignore_ascii_case(lit) {
        Some(end)
    } else {
        None
    }
}

#[inline]
fn match_word_ci(bytes: &[u8], pos: usize, lit: &[u8]) -> Option<usize> {
    let end = match_lit_ci(bytes, pos, lit)?;
    if is_word_boundary_after(bytes, end) {
        Some(end)
    } else {
        None
    }
}

#[inline]
fn consume_word_tail(bytes: &[u8], mut pos: usize) -> usize {
    while pos < bytes.len() && is_ruby_word_byte(bytes[pos]) {
        pos += 1;
    }
    pos
}

/// Matches `Spam::Handler::PLATFORM_IMPERSONATION_PATTERN`:
/// ```regex
/// /\b(?:
///   (?:dev(?:\.to)?|forem)\s+(?:
///     support|team|staff|admin(?:istrator)?s?|security|mod(?:erator)?s?|official|help\s*desk|verif\w*|bot
///   ) |
///   official\s+(?:account|support|team|staff|bot|notice|verification)\b.*?\b(?:dev|forem|platform|community) |
///   (?:support|security|verification)\s+(?:team|bot|staff|desk)\b
/// )/ix
/// ```
fn matches_platform_impersonation(bytes: &[u8]) -> bool {
    let len = bytes.len();
    let mut i = 0;
    let mut no_platform_until = 0usize;

    while i < len {
        if !is_word_boundary_before(bytes, i) {
            i += 1;
            continue;
        }

        let b = bytes[i].to_ascii_lowercase();
        match b {
            // Branch 1: (?:dev(?:\.to)?|forem)\s+(...)
            b'd' | b'f' => {
                let after_plat = if let Some(p) = match_lit_ci(bytes, i, b"dev.to") {
                    Some(p)
                } else if let Some(p) = match_lit_ci(bytes, i, b"dev") {
                    Some(p)
                } else {
                    match_lit_ci(bytes, i, b"forem")
                };

                if let Some(p) = after_plat {
                    if let Some(p2) = skip_ws_required(bytes, p) {
                        if match_lit_ci(bytes, p2, b"support").is_some()
                            || match_lit_ci(bytes, p2, b"team").is_some()
                            || match_lit_ci(bytes, p2, b"staff").is_some()
                            || match_lit_ci(bytes, p2, b"admin").is_some()
                            || match_lit_ci(bytes, p2, b"security").is_some()
                            || match_lit_ci(bytes, p2, b"mod").is_some()
                            || match_lit_ci(bytes, p2, b"official").is_some()
                            || match_lit_ci(bytes, p2, b"verif").is_some()
                            || match_lit_ci(bytes, p2, b"bot").is_some()
                            || match_lit_ci(bytes, p2, b"help")
                                .and_then(|q| {
                                    match_lit_ci(bytes, skip_ws_optional(bytes, q), b"desk")
                                })
                                .is_some()
                        {
                            return true;
                        }
                    }
                }
            }
            // Branch 2: official\s+(account|support|team|staff|bot|notice|verification)\b.*?\b(dev|forem|platform|community)
            b'o' => {
                if let Some(p) =
                    match_lit_ci(bytes, i, b"official").and_then(|q| skip_ws_required(bytes, q))
                {
                    let second_end = match_word_ci(bytes, p, b"account")
                        .or_else(|| match_word_ci(bytes, p, b"support"))
                        .or_else(|| match_word_ci(bytes, p, b"team"))
                        .or_else(|| match_word_ci(bytes, p, b"staff"))
                        .or_else(|| match_word_ci(bytes, p, b"bot"))
                        .or_else(|| match_word_ci(bytes, p, b"notice"))
                        .or_else(|| match_word_ci(bytes, p, b"verification"));

                    if let Some(mut scan) = second_end {
                        // `.*?` without /m does not cross `\n`. Memoize the end of any
                        // line already scanned without a platform term to keep this O(n).
                        if scan >= no_platform_until {
                            while scan < len && bytes[scan] != b'\n' {
                                if is_word_boundary_before(bytes, scan)
                                    && (match_lit_ci(bytes, scan, b"dev").is_some()
                                        || match_lit_ci(bytes, scan, b"forem").is_some()
                                        || match_lit_ci(bytes, scan, b"platform").is_some()
                                        || match_lit_ci(bytes, scan, b"community").is_some())
                                {
                                    return true;
                                }
                                scan += 1;
                            }
                            no_platform_until = scan;
                        }
                    }
                }
            }
            // Branch 3: (?:support|security|verification)\s+(?:team|bot|staff|desk)\b
            b's' | b'v' => {
                let first_end = match_lit_ci(bytes, i, b"support")
                    .or_else(|| match_lit_ci(bytes, i, b"security"))
                    .or_else(|| match_lit_ci(bytes, i, b"verification"));

                if let Some(p) = first_end.and_then(|q| skip_ws_required(bytes, q)) {
                    if match_word_ci(bytes, p, b"team").is_some()
                        || match_word_ci(bytes, p, b"bot").is_some()
                        || match_word_ci(bytes, p, b"staff").is_some()
                        || match_word_ci(bytes, p, b"desk").is_some()
                    {
                        return true;
                    }
                }
            }
            _ => {}
        }

        i += 1;
    }

    false
}

/// Matches `Spam::Handler::PHISHING_OR_SIGNUP_PATTERN`.
fn matches_phishing_or_signup(bytes: &[u8]) -> bool {
    let len = bytes.len();
    let mut i = 0;

    while i < len {
        if !is_word_boundary_before(bytes, i) {
            i += 1;
            continue;
        }

        let b = bytes[i].to_ascii_lowercase();
        match b {
            // mandatory\s+(?:user\s+|account\s+)?verif\w*
            b'm' => {
                if let Some(p) =
                    match_lit_ci(bytes, i, b"mandatory").and_then(|q| skip_ws_required(bytes, q))
                {
                    let p2 = match_lit_ci(bytes, p, b"user")
                        .or_else(|| match_lit_ci(bytes, p, b"account"))
                        .and_then(|q| skip_ws_required(bytes, q))
                        .unwrap_or(p);
                    if match_lit_ci(bytes, p2, b"verif").is_some() {
                        return true;
                    }
                }
            }
            // require\s+verif\w*\s+of\s+your\s+account
            // restricted\s+access
            // register\s+(?:now|here|today|via|at|below|your\s+account|to\s+(?:claim|get|receive|unlock|verify))
            b'r' => {
                if let Some(p) = match_lit_ci(bytes, i, b"require")
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_lit_ci(bytes, q, b"verif"))
                {
                    let p = consume_word_tail(bytes, p);
                    if skip_ws_required(bytes, p)
                        .and_then(|q| match_lit_ci(bytes, q, b"of"))
                        .and_then(|q| skip_ws_required(bytes, q))
                        .and_then(|q| match_lit_ci(bytes, q, b"your"))
                        .and_then(|q| skip_ws_required(bytes, q))
                        .and_then(|q| match_lit_ci(bytes, q, b"account"))
                        .is_some()
                    {
                        return true;
                    }
                }
                if match_lit_ci(bytes, i, b"restricted")
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_lit_ci(bytes, q, b"access"))
                    .is_some()
                {
                    return true;
                }
                if let Some(p) =
                    match_lit_ci(bytes, i, b"register").and_then(|q| skip_ws_required(bytes, q))
                {
                    if match_lit_ci(bytes, p, b"now").is_some()
                        || match_lit_ci(bytes, p, b"here").is_some()
                        || match_lit_ci(bytes, p, b"today").is_some()
                        || match_lit_ci(bytes, p, b"via").is_some()
                        || match_lit_ci(bytes, p, b"at").is_some()
                        || match_lit_ci(bytes, p, b"below").is_some()
                        || match_lit_ci(bytes, p, b"your")
                            .and_then(|q| skip_ws_required(bytes, q))
                            .and_then(|q| match_lit_ci(bytes, q, b"account"))
                            .is_some()
                        || match_lit_ci(bytes, p, b"to")
                            .and_then(|q| skip_ws_required(bytes, q))
                            .is_some_and(|q| {
                                match_lit_ci(bytes, q, b"claim").is_some()
                                    || match_lit_ci(bytes, q, b"get").is_some()
                                    || match_lit_ci(bytes, q, b"receive").is_some()
                                    || match_lit_ci(bytes, q, b"unlock").is_some()
                                    || match_lit_ci(bytes, q, b"verify").is_some()
                            })
                    {
                        return true;
                    }
                }
            }
            // verif\w*\s+(?:your\s+account|deadline|required|immediately)
            b'v' => {
                if let Some(p) = match_lit_ci(bytes, i, b"verif") {
                    let p = consume_word_tail(bytes, p);
                    if let Some(p2) = skip_ws_required(bytes, p) {
                        if match_lit_ci(bytes, p2, b"deadline").is_some()
                            || match_lit_ci(bytes, p2, b"required").is_some()
                            || match_lit_ci(bytes, p2, b"immediately").is_some()
                            || match_lit_ci(bytes, p2, b"your")
                                .and_then(|q| skip_ws_required(bytes, q))
                                .and_then(|q| match_lit_ci(bytes, q, b"account"))
                                .is_some()
                        {
                            return true;
                        }
                    }
                }
            }
            // failure\s+to\s+verif\w*
            b'f' => {
                if match_lit_ci(bytes, i, b"failure")
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_lit_ci(bytes, q, b"to"))
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_lit_ci(bytes, q, b"verif"))
                    .is_some()
                {
                    return true;
                }
            }
            // log\s*in\s+via\s+(?:the\s+)?link
            b'l' => {
                if let Some(p) = match_lit_ci(bytes, i, b"log")
                    .and_then(|q| match_lit_ci(bytes, skip_ws_optional(bytes, q), b"in"))
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_lit_ci(bytes, q, b"via"))
                    .and_then(|q| skip_ws_required(bytes, q))
                {
                    let p2 = match_lit_ci(bytes, p, b"the")
                        .and_then(|q| skip_ws_required(bytes, q))
                        .unwrap_or(p);
                    if match_lit_ci(bytes, p2, b"link").is_some() {
                        return true;
                    }
                }
            }
            // confirm\s+your\s+(?:account|identity|credentials)
            // create\s+(?:an?\s+)?(?:free\s+)?account\s+(?:now|here|today|via|at|below)
            b'c' => {
                if let Some(p) = match_lit_ci(bytes, i, b"confirm")
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_lit_ci(bytes, q, b"your"))
                    .and_then(|q| skip_ws_required(bytes, q))
                {
                    if match_lit_ci(bytes, p, b"account").is_some()
                        || match_lit_ci(bytes, p, b"identity").is_some()
                        || match_lit_ci(bytes, p, b"credentials").is_some()
                    {
                        return true;
                    }
                }
                if let Some(mut p) =
                    match_lit_ci(bytes, i, b"create").and_then(|q| skip_ws_required(bytes, q))
                {
                    if let Some(q) = match_lit_ci(bytes, p, b"an")
                        .or_else(|| match_lit_ci(bytes, p, b"a"))
                        .and_then(|r| skip_ws_required(bytes, r))
                    {
                        p = q;
                    }
                    if let Some(q) =
                        match_lit_ci(bytes, p, b"free").and_then(|r| skip_ws_required(bytes, r))
                    {
                        p = q;
                    }
                    if let Some(p2) =
                        match_lit_ci(bytes, p, b"account").and_then(|q| skip_ws_required(bytes, q))
                    {
                        if match_lit_ci(bytes, p2, b"now").is_some()
                            || match_lit_ci(bytes, p2, b"here").is_some()
                            || match_lit_ci(bytes, p2, b"today").is_some()
                            || match_lit_ci(bytes, p2, b"via").is_some()
                            || match_lit_ci(bytes, p2, b"at").is_some()
                            || match_lit_ci(bytes, p2, b"below").is_some()
                        {
                            return true;
                        }
                    }
                }
            }
            // sign\s*up\s+(?:now|here|today|via|at|below|link|for\s+free|to\s+(?:claim|get|receive|unlock|verify|continue|access))
            b's' => {
                if let Some(p) = match_lit_ci(bytes, i, b"sign")
                    .and_then(|q| match_lit_ci(bytes, skip_ws_optional(bytes, q), b"up"))
                    .and_then(|q| skip_ws_required(bytes, q))
                {
                    if match_lit_ci(bytes, p, b"now").is_some()
                        || match_lit_ci(bytes, p, b"here").is_some()
                        || match_lit_ci(bytes, p, b"today").is_some()
                        || match_lit_ci(bytes, p, b"via").is_some()
                        || match_lit_ci(bytes, p, b"at").is_some()
                        || match_lit_ci(bytes, p, b"below").is_some()
                        || match_lit_ci(bytes, p, b"link").is_some()
                        || match_lit_ci(bytes, p, b"for")
                            .and_then(|q| skip_ws_required(bytes, q))
                            .and_then(|q| match_lit_ci(bytes, q, b"free"))
                            .is_some()
                        || match_lit_ci(bytes, p, b"to")
                            .and_then(|q| skip_ws_required(bytes, q))
                            .is_some_and(|q| {
                                match_lit_ci(bytes, q, b"claim").is_some()
                                    || match_lit_ci(bytes, q, b"get").is_some()
                                    || match_lit_ci(bytes, q, b"receive").is_some()
                                    || match_lit_ci(bytes, q, b"unlock").is_some()
                                    || match_lit_ci(bytes, q, b"verify").is_some()
                                    || match_lit_ci(bytes, q, b"continue").is_some()
                                    || match_lit_ci(bytes, q, b"access").is_some()
                            })
                    {
                        return true;
                    }
                }
            }
            _ => {}
        }

        i += 1;
    }

    false
}

const SHORTENER_DOMAINS: &[&[u8]] = &[
    b"tr.ee/",
    b"bit.ly/",
    b"tinyurl.com/",
    b"t.co/",
    b"rb.gy/",
    b"is.gd/",
    b"cutt.ly/",
    b"rebrand.ly/",
    b"shorturl.at/",
];

/// Matches `Spam::Handler::SHORTENER_LINK_PATTERN`.
fn matches_shortener_link(bytes: &[u8]) -> bool {
    let len = bytes.len();
    let mut i = 0;

    while i < len {
        if !is_word_boundary_before(bytes, i) {
            i += 1;
            continue;
        }
        let b = bytes[i].to_ascii_lowercase();
        if matches!(b, b't' | b'b' | b'r' | b'i' | b'c' | b's') {
            for &dom in SHORTENER_DOMAINS {
                if let Some(after_slash) = match_lit_ci(bytes, i, dom) {
                    if after_slash < len {
                        let next = bytes[after_slash];
                        if next.is_ascii_alphanumeric() || next == b'_' || next == b'-' {
                            return true;
                        }
                    }
                }
            }
        }
        i += 1;
    }

    false
}

fn contains_http_scheme_ci(bytes: &[u8]) -> bool {
    contains_ascii_ci(bytes, b"http://") || contains_ascii_ci(bytes, b"https://")
}

/// Matches `Spam::Handler::LINKED_SIGNUP_CUE_PATTERN`:
/// `/\b(?:sign\s*up|signup|register|log\s*in|verif\w*|official|support|claim\s+your|free\s+account)\b/ix`
fn matches_linked_signup_cue(bytes: &[u8]) -> bool {
    let len = bytes.len();
    let mut i = 0;

    while i < len {
        if !is_word_boundary_before(bytes, i) {
            i += 1;
            continue;
        }
        let b = bytes[i].to_ascii_lowercase();
        match b {
            b's' => {
                if match_word_ci(bytes, i, b"support").is_some()
                    || match_lit_ci(bytes, i, b"sign")
                        .and_then(|q| match_word_ci(bytes, skip_ws_optional(bytes, q), b"up"))
                        .is_some()
                {
                    return true;
                }
            }
            b'r' => {
                if match_word_ci(bytes, i, b"register").is_some() {
                    return true;
                }
            }
            b'l' => {
                if match_lit_ci(bytes, i, b"log")
                    .and_then(|q| match_word_ci(bytes, skip_ws_optional(bytes, q), b"in"))
                    .is_some()
                {
                    return true;
                }
            }
            b'v' => {
                if match_lit_ci(bytes, i, b"verif").is_some() {
                    return true;
                }
            }
            b'o' => {
                if match_word_ci(bytes, i, b"official").is_some() {
                    return true;
                }
            }
            b'c' => {
                if match_lit_ci(bytes, i, b"claim")
                    .and_then(|q| skip_ws_required(bytes, q))
                    .and_then(|q| match_word_ci(bytes, q, b"your"))
                    .is_some()
                {
                    return true;
                }
            }
            b'f' if match_lit_ci(bytes, i, b"free")
                .and_then(|q| skip_ws_required(bytes, q))
                .and_then(|q| match_word_ci(bytes, q, b"account"))
                .is_some() =>
            {
                return true;
            }
            _ => {}
        }
        i += 1;
    }

    false
}

const PROFILE_TRIGGER_TERMS_PLURAL: &[&[u8]] = &[
    b"buy links",
    b"buying links",
    b"backlinks",
    b"link building",
    b"seo services",
    b"casino",
    b"gambling",
    b"betting",
    b"escort",
    b"porn",
    b"onlyfans",
    b"crypto pump",
    b"forex signals",
    b"loan shark",
];

fn matches_profile_trigger_terms(bytes: &[u8]) -> bool {
    let len = bytes.len();
    let mut i = 0;

    while i < len {
        if !is_word_boundary_before(bytes, i) {
            i += 1;
            continue;
        }
        let b = bytes[i].to_ascii_lowercase();
        if matches!(
            b,
            b'b' | b'l' | b's' | b'c' | b'g' | b'e' | b'p' | b'o' | b'f'
        ) {
            // Special case: `"prostitut"` => /\bprostitut\w*\b/
            if b == b'p' && match_lit_ci(bytes, i, b"prostitut").is_some() {
                return true;
            }
            for &term in PROFILE_TRIGGER_TERMS_PLURAL {
                if term[0] != b {
                    continue;
                }
                if let Some(end) = match_lit_ci(bytes, i, term) {
                    if is_word_boundary_after(bytes, end) {
                        return true;
                    }
                    if end < len
                        && matches!(bytes[end], b's' | b'S')
                        && is_word_boundary_after(bytes, end + 1)
                    {
                        return true;
                    }
                }
            }
        }
        i += 1;
    }

    false
}

/// Tier 2 single-pass fused pipeline backing `Spam::Handler.text_has_phishing_or_signup_cues?(text, html: nil)`.
///
/// Executes blank check, Unicode obfuscation check, in-memory normalization, and all four
/// phishing/impersonation/shortener/linked-signup matchers in a single FFI crossing with
/// zero intermediate Ruby `String` allocations.
pub fn text_has_phishing_or_signup_cues(text: &str, html: Option<&str>) -> Option<bool> {
    if is_blank(text) {
        return Some(false);
    }
    if unicode_obfuscated(text) {
        return Some(true);
    }

    let normalized = normalize_obfuscated_text(text)?;
    if has_non_ascii_word_or_folding_char(&normalized) {
        return None;
    }

    let bytes = normalized.as_bytes();
    if matches_platform_impersonation(bytes)
        || matches_phishing_or_signup(bytes)
        || matches_shortener_link(bytes)
    {
        return Some(true);
    }

    let has_link = html.is_some_and(|h| h.contains("<a")) || contains_http_scheme_ci(bytes);
    Some(has_link && matches_linked_signup_cue(bytes))
}

/// Tier 2 single-pass fused pipeline backing `Spam::Handler.profile_spam_trigger_term_match?(text)`.
///
/// Executes blank check, Unicode obfuscation check, in-memory normalization, platform
/// impersonation check, and all 15 profile spam trigger term checks in a single FFI crossing
/// with zero intermediate Ruby `String` allocations and zero dynamic `Regexp` compilations.
pub fn profile_spam_trigger_term_match(text: &str) -> Option<bool> {
    if is_blank(text) {
        return Some(false);
    }
    if unicode_obfuscated(text) {
        return Some(true);
    }

    let normalized = normalize_obfuscated_text(text)?;
    if has_non_ascii_word_or_folding_char(&normalized) {
        return None;
    }

    let bytes = normalized.as_bytes();
    Some(matches_platform_impersonation(bytes) || matches_profile_trigger_terms(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_text_matches_any_term_ci() {
        assert_eq!(text_matches_any_term_ci("hello world", &[]), Some(false));
        assert_eq!(
            text_matches_any_term_ci("text to test", &["TO TEST"]),
            Some(true)
        );
        assert_eq!(
            text_matches_any_term_ci("text to test", &["in a hole"]),
            Some(false)
        );
        assert_eq!(
            text_matches_any_term_ci("hello 🚀 world", &["rocket"]),
            Some(false)
        );
        assert_eq!(text_matches_any_term_ci("hello", &[""]), Some(true));
        // Non-ASCII term defers to Ruby
        assert_eq!(text_matches_any_term_ci("café", &["café"]), None);
        // Kelvin sign U+212A defers when no ASCII match found
        assert_eq!(text_matches_any_term_ci("\u{212A}ey", &["key"]), None);
    }

    #[test]
    fn test_unicode_obfuscated() {
        assert!(unicode_obfuscated("𝘿𝙚𝙫 𝙎𝙪𝙥𝙥𝙤𝙧𝙩 𝙏𝙚𝙖𝙢"));
        assert!(unicode_obfuscated("Dеar User"));
        assert!(unicode_obfuscated("Suрроrt Воt"));
        assert!(!unicode_obfuscated("Normal Developer Text"));
        assert!(!unicode_obfuscated("Docker-контейнер"));
        assert!(!unicode_obfuscated("こんにちは，世界"));
        assert!(!unicode_obfuscated(""));
    }

    #[test]
    fn test_normalize_obfuscated_text() {
        assert_eq!(
            normalize_obfuscated_text("   \t\n "),
            Some(Cow::Borrowed(""))
        );
        assert_eq!(
            normalize_obfuscated_text("Plain ASCII"),
            Some(Cow::Borrowed("Plain ASCII"))
        );
        assert_eq!(
            normalize_obfuscated_text("Dеar User, Dev Suppоrt, Suрроrt Воt"),
            Some(Cow::Owned(
                "Dear User, Dev Support, Support Bot".to_string()
            ))
        );
        assert_eq!(
            normalize_obfuscated_text("Hel\u{200B}lo\u{FEFF}!"),
            Some(Cow::Owned("Hello!".to_string()))
        );
        // Math bold italic requires NFKC -> defers to Ruby
        assert_eq!(
            normalize_obfuscated_text("𝙈𝙖𝙣𝙙𝙖𝙩𝙤𝙧𝙮 𝙪𝙨𝙚𝙧 𝙫𝙚𝙧𝙞𝙛𝙞𝙘𝙖𝙩𝙞𝙤𝙣"),
            None
        );
    }

    #[test]
    fn test_extract_first_html_link_domain() {
        assert_eq!(
            extract_first_html_link_domain("<p>No links here</p>"),
            Some(None)
        );
        assert_eq!(
            extract_first_html_link_domain(r#"<p><a href="https://Example.COM/foo">hi</a></p>"#),
            Some(Some("Example.COM".to_string()))
        );
        assert_eq!(
            extract_first_html_link_domain(r#"<a href="/relative/path">hi</a>"#),
            Some(None)
        );
        // Non-http scheme defers to Ruby URI.parse
        assert_eq!(
            extract_first_html_link_domain(r#"<a href="mailto:test@example.com">hi</a>"#),
            None
        );
        // Double raw '#' is invalid in Ruby URI.parse -> defer; percent-encoded %23 is valid
        assert_eq!(
            extract_first_html_link_domain(r#"<a href="https://example.com/#one#two">hi</a>"#),
            None
        );
        assert_eq!(
            extract_first_html_link_domain(r##"<a href="#one#two">hi</a>"##),
            None
        );
        assert_eq!(
            extract_first_html_link_domain(r#"<a href="https://example.com/#one%23two">hi</a>"#),
            Some(Some("example.com".to_string()))
        );
    }

    #[test]
    fn test_extract_html_link_domains() {
        let html = r#"
            <a class="x" href="https://Example.COM/a">1</a>
            <a href='http://sub.dev.to:8080/b?x=1%202'>2</a>
            <a href="https://example.com/c">3</a>
            <a href="/local">4</a>
        "#;
        assert_eq!(
            extract_html_link_domains(html, 25),
            Some(vec!["example.com".to_string(), "sub.dev.to".to_string()])
        );
        assert_eq!(
            extract_html_link_domains(html, 1),
            Some(vec!["example.com".to_string()])
        );
        assert_eq!(
            extract_html_link_domains("<A href=\"https://example.com\">up</A>", 25),
            Some(vec![])
        );
    }

    #[test]
    fn test_text_has_phishing_or_signup_cues() {
        assert_eq!(
            text_has_phishing_or_signup_cues("Normal Rust tutorial", None),
            Some(false)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("Dev Support Team", None),
            Some(true)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("Official notice for the community", None),
            Some(true)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("Official notice\nfor the community", None),
            Some(false)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("Visit tr.ee/dev-to now", None),
            Some(true)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("Sign up now!", None),
            Some(true)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues(
                "Please register here",
                Some("<a href=\"https://evil.com\">click</a>")
            ),
            Some(true)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("Please register", None),
            Some(false)
        );
    }

    #[test]
    fn test_profile_spam_trigger_term_match() {
        assert_eq!(
            profile_spam_trigger_term_match("Best Casino Deals"),
            Some(true)
        );
        assert_eq!(
            profile_spam_trigger_term_match("Looking for backlinks and SEO services"),
            Some(true)
        );
        assert_eq!(
            profile_spam_trigger_term_match("prostitution ring"),
            Some(true)
        );
        assert_eq!(profile_spam_trigger_term_match("Suрроrt Воt"), Some(true));
        assert_eq!(
            profile_spam_trigger_term_match("Abetting a friend with debugging"),
            Some(false)
        );
        assert_eq!(
            profile_spam_trigger_term_match("Escorted deployments to production"),
            Some(false)
        );
        assert_eq!(
            profile_spam_trigger_term_match("Mentor at Girls Who Code and adult educator"),
            Some(false)
        );
        // Surviving non-ASCII word chars defer to Ruby's Unicode-aware `\b`
        assert_eq!(profile_spam_trigger_term_match("ж\u{200B}casino"), None);
        assert_eq!(profile_spam_trigger_term_match("casino\u{200B}ж"), None);
        assert_eq!(
            text_has_phishing_or_signup_cues(
                "ж\u{200B}register",
                Some("<a href=\"https://example.com\">x</a>")
            ),
            None
        );
        assert_eq!(
            text_has_phishing_or_signup_cues("ж\u{200B}dev support", None),
            None
        );
        // Repeated qualifiers on one line remain O(n) and still match on later lines
        let repeated = format!(
            "{} \nOfficial account for the dev",
            "official account ".repeat(200)
        );
        assert_eq!(
            text_has_phishing_or_signup_cues(&repeated, None),
            Some(true)
        );
        let repeated_miss = "official account ".repeat(500);
        assert_eq!(
            text_has_phishing_or_signup_cues(&repeated_miss, None),
            Some(false)
        );
    }
}
