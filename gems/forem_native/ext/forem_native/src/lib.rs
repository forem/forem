use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use magnus::{
    encoding::EncodingCapable,
    function, method,
    prelude::*,
    r_hash::ForEach,
    rb_sys::{protect, AsRawId, AsRawValue, FromRawValue},
    value::{Qfalse, Qtrue, QUNDEF},
    Error, Fixnum, Float, Integer, RArray, RHash, RString, RStruct, Ruby, Symbol, Value,
};

mod ssr;

static RNG_COUNTER: AtomicU64 = AtomicU64::new(1);

fn split_word_count(text: RString) -> usize {
    // SAFETY: `text.as_slice()` borrows the Ruby String's underlying byte buffer in-place
    // without copying or allocating. `forem_core::markdown::split_word_count_bytes` is a
    // pure Rust function that does not interact with the Ruby VM or trigger GC, and the
    // slice borrow ends before returning.
    let bytes = unsafe { text.as_slice() };
    forem_core::markdown::split_word_count_bytes(bytes)
}

fn calculate_reading_time(text: RString) -> usize {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby.
    let bytes = unsafe { text.as_slice() };
    forem_core::markdown::calculate_reading_time_bytes(bytes)
}

fn color_brightness(hex: RString, amount: f64, only_values: bool) -> Option<String> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby.
    // Returns `nil` for inputs outside the strict `#rrggbb` domain so Ruby can fall back.
    let bytes = unsafe { hex.as_slice() };
    forem_core::color::brightness(bytes, amount, only_values)
}

fn color_accent(hex: RString, amount: f64) -> Option<String> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby.
    // Returns `nil` for malformed hexes or unsupported channel values so Ruby can fall back.
    let bytes = unsafe { hex.as_slice() };
    forem_core::color::accent(bytes, amount)
}

fn color_opacity(hex: RString, alpha: f64) -> Option<String> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby.
    // Returns `nil` for malformed hexes and alphas needing rounding so Ruby can fall back.
    let bytes = unsafe { hex.as_slice() };
    forem_core::color::opacity(bytes, alpha)
}

fn convert_deeply_nested_links_to_html(ruby: &Ruby, content: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby,
    // and the borrow ends before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let converted = {
        let text = std::str::from_utf8(unsafe { content.as_slice() }).ok()?;
        match forem_core::markdown::convert_deeply_nested_links_to_html(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(converted) => Some(converted),
        }
    };
    // Like `gsub` without matches, hand back a cheap copy-on-write copy of the input.
    Some(converted.map_or_else(|| RString::new_shared(content), |s| ruby.str_new(&s)))
}

fn escape_liquid_tags_in_codeblock(ruby: &Ruby, content: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby,
    // and the borrow ends before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let escaped = {
        let text = std::str::from_utf8(unsafe { content.as_slice() }).ok()?;
        match forem_core::markdown::escape_liquid_tags_in_codeblock(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(escaped) => Some(escaped),
        }
    };
    Some(escaped.map_or_else(|| RString::new_shared(content), |s| ruby.str_new(&s)))
}

fn convert_escaped_pipes_outside_codeblocks(ruby: &Ruby, content: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby,
    // and the borrow ends before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let converted = {
        let text = std::str::from_utf8(unsafe { content.as_slice() }).ok()?;
        match forem_core::markdown::convert_escaped_pipes_outside_codeblocks(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(converted) => Some(converted),
        }
    };
    Some(converted.map_or_else(|| RString::new_shared(content), |s| ruby.str_new(&s)))
}

fn fixer_add_quotes_to_section(
    ruby: &Ruby,
    markdown: RString,
    section: RString,
) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrows; `forem_core` never calls into Ruby,
    // and the borrows end before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 and non-word sections so Ruby keeps its semantics.
    let quoted = {
        let text = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        let section = std::str::from_utf8(unsafe { section.as_slice() }).ok()?;
        match forem_core::fixer::add_quotes_to_section(text, section)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(quoted) => Some(quoted),
        }
    };
    // Like `sub` without changes, hand back a cheap copy-on-write copy of the input.
    Some(quoted.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn fixer_convert_new_lines(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: The borrowed bytes are inspected only by pure forem_core code, and the borrow
    // ends before any Ruby object is allocated. Invalid UTF-8 is left to the Ruby caller.
    let converted = {
        let text = unsafe { markdown.test_as_str() }?;
        match forem_core::fixer::convert_new_lines(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(converted) => Some(converted),
        }
    };
    Some(converted.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn fixer_split_tags(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby,
    // and the borrow ends before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let split = {
        let text = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        match forem_core::fixer::split_tags(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(split) => Some(split),
        }
    };
    Some(split.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn fixer_lowercase_published(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby,
    // and the borrow ends before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let lowercased = {
        let text = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        match forem_core::fixer::lowercase_published(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(lowercased) => Some(lowercased),
        }
    };
    Some(lowercased.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn fixer_underscores_in_usernames(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby,
    // and the borrow ends before we allocate any Ruby objects.
    // Returns `nil` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let escaped = {
        let text = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        match forem_core::fixer::underscores_in_usernames(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(escaped) => Some(escaped),
        }
    };
    // Like the legacy `match?` early return, hand back the input itself when nothing changes.
    Some(escaped.map_or(markdown, |s| ruby.str_new(&s)))
}

fn fixer_fix_all(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. `test_as_str` reuses Ruby's cached
    // coderange and returns `None` for invalid UTF-8 so `FixAll.call` falls back to Ruby.
    let fixed = {
        let text = unsafe { markdown.test_as_str() }?;
        match forem_core::fixer::fix_all(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(fixed) => Some(fixed),
        }
    };
    Some(fixed.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn fixer_fix_for_preview(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let fixed = {
        let text = unsafe { markdown.test_as_str() }?;
        match forem_core::fixer::fix_for_preview(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(fixed) => Some(fixed),
        }
    };
    Some(fixed.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn fixer_fix_for_comment(ruby: &Ruby, markdown: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let fixed = {
        let text = unsafe { markdown.test_as_str() }?;
        match forem_core::fixer::fix_for_comment(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(fixed) => Some(fixed),
        }
    };
    Some(fixed.map_or(markdown, |s| ruby.str_new(&s)))
}

fn preprocess_markdown_for_finalize(ruby: &Ruby, content: RString) -> Value {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we touch the Ruby VM or allocate Ruby objects.
    let outcome = {
        let Some(text) = (unsafe { content.test_as_str() }) else {
            return ruby.qnil().as_value();
        };
        match forem_core::markdown::preprocess_for_finalize(text) {
            forem_core::markdown::FinalizePreprocessOutcome::XssAttempt => Err(()),
            forem_core::markdown::FinalizePreprocessOutcome::Ready(Cow::Borrowed(_)) => Ok(None),
            forem_core::markdown::FinalizePreprocessOutcome::Ready(Cow::Owned(s)) => Ok(Some(s)),
        }
    };
    match outcome {
        Err(()) => ruby.to_symbol("xss_attempt").as_value(),
        Ok(None) => RString::new_shared(content).as_value(),
        Ok(Some(s)) => ruby.str_new(&s).as_value(),
    }
}

fn contains_unlabeled_code_blocks(markdown: RString) -> Option<bool> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let text = unsafe { markdown.test_as_str() }?;
    Some(forem_core::markdown::contains_unlabeled_code_blocks(text))
}

fn extract_unlabeled_code_blocks(ruby: &Ruby, markdown: RString) -> Option<RArray> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and all
    // slices are copied into owned Rust Strings before allocating the Ruby Array.
    let blocks: Vec<String> = {
        let text = unsafe { markdown.test_as_str() }?;
        forem_core::markdown::extract_unlabeled_code_blocks(text)
            .into_iter()
            .map(str::to_owned)
            .collect()
    };
    let ary = ruby.ary_new_capa(blocks.len());
    for block in blocks {
        ary.push(ruby.str_new(&block)).ok()?;
    }
    Some(ary)
}

fn apply_code_block_languages(
    ruby: &Ruby,
    markdown: RString,
    languages: RArray,
) -> Option<RString> {
    // SAFETY: Borrow `languages` and `markdown` in-place without calling into the Ruby VM.
    let lang_vec: Vec<String> = {
        let slice = unsafe { languages.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            let rstr = RString::from_value(val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            out.push(unsafe { rstr.test_as_str() }?.to_owned());
        }
        out
    };
    let updated = {
        let text = unsafe { markdown.test_as_str() }?;
        match forem_core::markdown::apply_code_block_languages(text, &lang_vec) {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(markdown), |s| ruby.str_new(&s)))
}

fn convert_code_tags_to_triple_backticks(ruby: &Ruby, content: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. `test_as_str` reuses Ruby's cached
    // coderange instead of re-validating the whole body, and returns `None` for invalid
    // UTF-8 so Ruby raises its usual `ArgumentError`.
    let converted = {
        let text = unsafe { content.test_as_str() }?;
        match forem_core::markdown::convert_code_tags_to_triple_backticks(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(converted) => Some(converted),
        }
    };
    // Like the legacy early returns, hand back the input itself when nothing changes.
    Some(converted.map_or(content, |s| ruby.str_new(&s)))
}

fn markdown_xss_attempt(content: RString) -> Option<bool> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `test_as_str` reuses Ruby's cached coderange and returns
    // `None` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let text = unsafe { content.test_as_str() }?;
    Some(forem_core::markdown::contains_xss_attempt(text))
}

fn strip_default_image_alt_text(ruby: &Ruby, content: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. `test_as_str` reuses Ruby's cached
    // coderange and returns `None` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let stripped = {
        let text = unsafe { content.test_as_str() }?;
        match forem_core::markdown::strip_default_image_alt_text(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(stripped) => Some(stripped),
        }
    };
    // Like `gsub` without matches, hand back a cheap copy-on-write copy of the input.
    Some(stripped.map_or_else(|| RString::new_shared(content), |s| ruby.str_new(&s)))
}

/// Converts an `Addressable::Template` value the way `Images::Optimizer.cloudflare` sees it:
/// `nil` expands like `""` and Integers like `to_s`. Strings must be UTF-8 (or US-ASCII) and
/// valid; everything else returns `None` so Ruby keeps Addressable's semantics.
fn template_value(value: Value) -> Option<String> {
    if value.is_nil() {
        return Some(String::new());
    }
    if let Some(integer) = Integer::from_value(value) {
        return integer.to_i64().ok().map(|integer| integer.to_string());
    }
    let string = RString::from_value(value)?;
    if !string.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow, copied out before returning. `test_as_str`
    // reuses Ruby's cached coderange and returns `None` for invalid UTF-8.
    unsafe { string.test_as_str() }.map(str::to_owned)
}

fn cloudflare_image_url(
    domain: Value,
    directory: Value,
    width: Value,
    height: Value,
    fit: Value,
    img_src: Value,
    src: Value,
) -> Option<String> {
    forem_core::image::cloudflare_image_url(
        &template_value(domain)?,
        &template_value(directory)?,
        &template_value(width)?,
        &template_value(height)?,
        &template_value(fit)?,
        &template_value(img_src)?,
        &template_value(src)?,
    )
}

fn normalize_url(url: RString) -> Option<String> {
    if !url.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before the result is converted. `test_as_str` returns `None` for invalid
    // UTF-8, which `forem_core` would decline anyway (it only accepts printable ASCII).
    forem_core::url::normalize_url(unsafe { url.test_as_str() }?)
}

fn join_url(base: RString, reference: RString) -> Option<String> {
    if !base.is_utf8_compatible_encoding() || !reference.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrows; `forem_core` never calls into Ruby, and the
    // borrows end before the result is converted. Invalid UTF-8 returns `None`.
    unsafe { forem_core::url::join_url(base.test_as_str()?, reference.test_as_str()?) }
}

fn host_without_www(url: RString) -> Option<String> {
    if !url.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before the result is converted. Invalid UTF-8 returns `None`.
    forem_core::url::host_without_www(unsafe { url.test_as_str() }?)
}

fn quickie_title_html(title: RString, truncate_for_feed: bool) -> Option<String> {
    // Binary (and other non-UTF-8) titles count URL lengths in bytes, so leave them to Ruby.
    if !title.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `test_as_str` reuses Ruby's cached coderange and returns
    // `None` for invalid UTF-8 so `Article` can use its legacy `gsub` pipeline.
    let text = unsafe { title.test_as_str() }?;
    Some(forem_core::title::quickie_title_html(
        text,
        truncate_for_feed,
    ))
}

fn title_for_metadata(ruby: &Ruby, title: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. `test_as_str` reuses Ruby's cached
    // coderange and returns `None` for invalid UTF-8 so `Article#title_for_metadata` can
    // fall back to `legacy_title_for_metadata`.
    let normalized = {
        let text = unsafe { title.test_as_str() }?;
        match forem_core::title::title_for_metadata(text) {
            Cow::Borrowed(slice) if slice.len() == text.len() => None,
            Cow::Borrowed(slice) => Some(slice.to_owned()),
            Cow::Owned(owned) => Some(owned),
        }
    };
    Some(normalized.map_or_else(|| RString::new_shared(title), |s| ruby.str_new(&s)))
}

fn content_includes_title(content: RString, title: RString) -> Option<bool> {
    // SAFETY: Same zero-copy `RString` borrows; `forem_core` never calls into Ruby, and the
    // borrows end before returning. `test_as_str` reuses Ruby's cached coderange and returns
    // `None` for invalid UTF-8 so Ruby raises its usual `ArgumentError`.
    let content = unsafe { content.test_as_str() }?;
    let title = unsafe { title.test_as_str() }?;
    Some(forem_core::text::content_includes_title(content, title))
}

/// Hosts arrive as binary (Puma headers) or UTF-8 (query params); both are ASCII-compatible,
/// which is all the hostname byte checks rely on.
fn is_ascii_compatible_host(ruby: &Ruby, s: RString) -> bool {
    s.is_utf8_compatible_encoding() || s.enc_get() == ruby.ascii8bit_encindex()
}

fn subforem_request_domain(ruby: &Ruby, raw: RString) -> Option<RString> {
    if !is_ascii_compatible_host(ruby, raw) {
        return None;
    }
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby, and
    // the borrow ends before we allocate any Ruby objects.
    let bytes = unsafe { raw.as_slice() };
    let len = forem_core::url::subforem_request_domain_len(bytes)?;
    if len == bytes.len() {
        // Without a port the domain is the host itself, so skip the copy.
        return Some(raw);
    }
    let domain = bytes[..len].to_vec();
    Some(ruby.enc_str_new(domain, raw.enc_get()))
}

fn subforem_subdomain_host(ruby: &Ruby, host: RString, sld: RString, tld: RString) -> Option<bool> {
    if ![host, sld, tld]
        .into_iter()
        .all(|s| is_ascii_compatible_host(ruby, s))
    {
        return None;
    }
    // SAFETY: Same zero-copy `RString` slice borrows; `forem_core` never calls into Ruby, and
    // the borrows end before returning.
    unsafe {
        forem_core::url::subforem_subdomain_host(host.as_slice(), sld.as_slice(), tld.as_slice())
    }
}

fn public_suffix_domain(ruby: &Ruby, host: RString) -> Value {
    if !is_ascii_compatible_host(ruby, host) {
        return ruby.qnil().as_value();
    }
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby, and
    // the borrow ends before we allocate any Ruby objects.
    let domain = {
        let bytes = unsafe { host.as_slice() };
        match forem_core::url::public_suffix_domain(bytes) {
            None => return ruby.qnil().as_value(),
            Some(Err(())) => return ruby.qfalse().as_value(),
            Some(Ok(domain)) => {
                if domain.as_bytes() == bytes {
                    None
                } else {
                    Some(domain.into_owned().into_bytes())
                }
            }
        }
    };
    match domain {
        None => host.as_value(),
        Some(bytes) => ruby.enc_str_new(bytes, host.enc_get()).as_value(),
    }
}

fn public_suffix_subdomain_host(ruby: &Ruby, host: RString) -> Value {
    if !is_ascii_compatible_host(ruby, host) {
        return ruby.qnil().as_value();
    }
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby, and
    // the borrow ends before we touch the Ruby VM.
    let outcome = forem_core::url::public_suffix_subdomain_host(unsafe { host.as_slice() });
    match outcome {
        None => ruby.qnil().as_value(),
        Some(forem_core::url::SubforemSubdomain::InvalidDomain) => {
            ruby.to_symbol("invalid").as_value()
        }
        Some(forem_core::url::SubforemSubdomain::Subdomain(true)) => ruby.qtrue().as_value(),
        Some(forem_core::url::SubforemSubdomain::Subdomain(false)) => ruby.qfalse().as_value(),
    }
}

fn original_host_valid(ruby: &Ruby, host: RString) -> Option<bool> {
    if !is_ascii_compatible_host(ruby, host) {
        return None;
    }
    // SAFETY: Same zero-copy `RString` slice borrow; `forem_core` never calls into Ruby, and
    // the borrow ends before returning.
    forem_core::url::original_host_valid(unsafe { host.as_slice() })
}

fn inline_svg_icon(
    svg: RString,
    class: RString,
    width: RString,
    height: RString,
    aria_hidden: Option<RString>,
    title: Option<RString>,
    title_id: Option<RString>,
) -> Option<String> {
    let strings = [
        Some(svg),
        Some(class),
        Some(width),
        Some(height),
        aria_hidden,
        title,
        title_id,
    ];
    if !strings
        .iter()
        .flatten()
        .all(|s| s.is_utf8_compatible_encoding())
    {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrows; `forem_core` never calls into Ruby, and the
    // borrows end before the result is converted. Invalid UTF-8 returns `None`.
    unsafe {
        let title = match (title.as_ref(), title_id.as_ref()) {
            (Some(text), Some(id)) => Some((text.test_as_str()?, id.test_as_str()?)),
            (None, None) => None,
            _ => return None,
        };
        let options = forem_core::svg::IconOptions {
            class: class.test_as_str()?,
            width: width.test_as_str()?,
            height: height.test_as_str()?,
            aria_hidden: match aria_hidden.as_ref() {
                Some(value) => Some(value.test_as_str()?),
                None => None,
            },
            title,
        };
        forem_core::svg::inline_svg_icon(svg.test_as_str()?, &options)
    }
}

/// `haystack.gsub(needle, replacement)` for literal Strings (`ProcessedHtmlFinalizable`).
/// Returns `haystack` itself when nothing matches (no copy), a new UTF-8 String when something
/// does, and `nil` outside the fast-path domain (non-UTF-8 `haystack`, invalid UTF-8, empty
/// `needle`, or a backslash in `replacement`) so the caller falls back to `String#gsub`.
fn gsub_literal(ruby: &Ruby, haystack: RString, needle: RString, replacement: RString) -> Value {
    if haystack.enc_get() != ruby.utf8_encindex()
        || !needle.is_utf8_compatible_encoding()
        || !replacement.is_utf8_compatible_encoding()
    {
        return ruby.qnil().as_value();
    }
    // SAFETY: Zero-copy `RString` borrows; `forem_core` never calls into Ruby, and the borrows
    // end before we allocate the result. `test_as_str` reuses Ruby's cached coderange and
    // returns `None` for invalid UTF-8, which we defer to `String#gsub` (and its errors).
    let outcome = unsafe {
        match (
            haystack.test_as_str(),
            needle.test_as_str(),
            replacement.test_as_str(),
        ) {
            (Some(h), Some(n), Some(r)) => forem_core::processed_html::gsub_literal(h, n, r),
            _ => None,
        }
    };
    match outcome {
        None => ruby.qnil().as_value(),
        Some(forem_core::processed_html::LiteralGsub::Unchanged) => haystack.as_value(),
        Some(forem_core::processed_html::LiteralGsub::Replaced(out)) => {
            ruby.str_new(&out).as_value()
        }
    }
}

fn full_sanitize(html: RString) -> Option<String> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `test_as_str` reuses Ruby's cached coderange and returns
    // `None` for invalid UTF-8 so callers can fall back to `ActionView::Base.full_sanitizer`.
    forem_core::sanitize::full_sanitize(unsafe { html.test_as_str() }?)
}

fn sanitize_strip_all_tags(html: RString) -> Option<String> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `None` (invalid UTF-8 or HTML5 edge cases) lets callers fall
    // back to `sanitize(html, tags: [])`.
    forem_core::sanitize::sanitize_strip_all_tags(unsafe { html.test_as_str() }?)
}

fn sanitized_text_preview(html: RString, length: usize) -> Option<String> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `None` lets callers fall back to
    // `truncate(sanitize(html, tags: []), length: length)`.
    forem_core::sanitize::sanitized_text_preview(unsafe { html.test_as_str() }?, length)
}

fn comment_title(html: RString, length: usize) -> Option<String> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `None` lets `Comment#title` fall back to its
    // `strip_tags` + `truncate` + `Nokogiri::HTML.fragment(...).text` pipeline.
    forem_core::sanitize::comment_title(unsafe { html.test_as_str() }?, length)
}

fn slugify_heading_anchor(heading_html: RString) -> Option<String> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before returning. `test_as_str` reuses Ruby's cached coderange and returns
    // `None` for invalid UTF-8 so `HeadingAnchors.slugify` can fall back to `legacy_slugify`.
    let text = unsafe { heading_html.test_as_str() }?;
    forem_core::text::slugify_heading_anchor(text)
}

fn beautified_url(ruby: &Ruby, url: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. `test_as_str` reuses Ruby's cached
    // coderange and returns `None` for invalid UTF-8 so `ApplicationHelper#beautified_url`
    // can fall back to `legacy_beautified_url`.
    let beautified = {
        let text = unsafe { url.test_as_str() }?;
        match forem_core::text::beautified_url(text) {
            Cow::Borrowed(slice) if slice.len() == text.len() => None,
            Cow::Borrowed(slice) => Some(slice.to_owned()),
            Cow::Owned(owned) => Some(owned),
        }
    };
    Some(beautified.map_or_else(|| RString::new_shared(url), |s| ruby.str_new(&s)))
}

fn parse_emojis(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. `test_as_str` reuses Ruby's cached
    // coderange and returns `None` for invalid UTF-8 so `Html::Parser` keeps Ruby's semantics.
    let parsed = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::emoji::parse_emojis(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(parsed) => Some(parsed),
        }
    };
    Some(parsed.map_or(html, |s| ruby.str_new(&s)))
}

fn escape_colon_emojis_in_codeblock(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects. Returns `None` for invalid UTF-8 or
    // HTML fragments needing Nokogiri normalization so `Html::Parser` falls back to Nokogiri.
    let escaped = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::emoji::escape_colon_emojis_in_codeblock(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(escaped) => Some(escaped),
        }
    };
    Some(escaped.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn emoji_by_alias(alias_name: RString) -> Option<&'static str> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // returned `&'static str` lives in `.rodata`.
    let text = unsafe { alias_name.test_as_str() }?;
    forem_core::emoji::lookup_emoji(text)
}

fn strip_rgi_emoji(ruby: &Ruby, text: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let stripped = {
        let s = unsafe { text.test_as_str() }?;
        match forem_core::emoji::strip_rgi_emoji(s) {
            Cow::Borrowed(_) => None,
            Cow::Owned(stripped) => Some(stripped),
        }
    };
    Some(stripped.map_or(text, |s| ruby.str_new(&s)))
}

fn wcag_contrast_ratio(rgb1: RString, rgb2: RString) -> Option<f64> {
    // SAFETY: Same zero-copy `RString` slice borrows; `forem_core` never calls into Ruby.
    let bytes1 = unsafe { rgb1.as_slice() };
    let bytes2 = unsafe { rgb2.as_slice() };
    forem_core::color::wcag_contrast_ratio(bytes1, bytes2)
}

#[derive(Clone, Copy)]
enum TimestampEntryOutcome {
    Parsed(forem_core::feed::ParsedTimestamp),
    Skip,
    DeferToRuby,
}

fn classify_timestamp_value(value: Value) -> TimestampEntryOutcome {
    if value.is_nil() {
        return TimestampEntryOutcome::Skip;
    }
    if let Some(rstr) = RString::from_value(value) {
        if !rstr.is_utf8_compatible_encoding() {
            return TimestampEntryOutcome::DeferToRuby;
        }
        // SAFETY: `rstr.as_slice()` borrows the Ruby String's byte buffer in-place.
        // `forem_core::feed::parse_timestamp` is pure Rust and never touches the Ruby VM.
        let bytes = unsafe { rstr.as_slice() };
        if let Some(ts) = forem_core::feed::parse_timestamp(bytes) {
            return TimestampEntryOutcome::Parsed(ts);
        }
        // If there are no ASCII digits (e.g. `"not-a-timestamp"`, `"invalid"`, `""`),
        // `String#to_datetime` is guaranteed to raise `Date::Error`, which callers rescue as nil.
        if !bytes.iter().any(|b| b.is_ascii_digit()) {
            return TimestampEntryOutcome::Skip;
        }
        return TimestampEntryOutcome::DeferToRuby;
    }
    if value.respond_to("tv_sec", false).unwrap_or(false) {
        let Ok(tv_sec) = value.funcall::<_, _, i64>("tv_sec", ()) else {
            return TimestampEntryOutcome::DeferToRuby;
        };
        let tv_nsec: u32 = value.funcall("tv_nsec", ()).unwrap_or(0);
        let utc_offset: i64 = value.funcall("utc_offset", ()).unwrap_or(0);
        return TimestampEntryOutcome::Parsed(
            forem_core::feed::ParsedTimestamp::from_epoch_and_offset(tv_sec, tv_nsec, utc_offset),
        );
    }
    if value.respond_to("to_time", false).unwrap_or(false) {
        let Ok(time_val) = value.funcall::<_, _, Value>("to_time", ()) else {
            return TimestampEntryOutcome::DeferToRuby;
        };
        if time_val.respond_to("tv_sec", false).unwrap_or(false) {
            let Ok(tv_sec) = time_val.funcall::<_, _, i64>("tv_sec", ()) else {
                return TimestampEntryOutcome::DeferToRuby;
            };
            let tv_nsec: u32 = time_val.funcall("tv_nsec", ()).unwrap_or(0);
            let utc_offset: i64 = time_val.funcall("utc_offset", ()).unwrap_or(0);
            return TimestampEntryOutcome::Parsed(
                forem_core::feed::ParsedTimestamp::from_epoch_and_offset(
                    tv_sec, tv_nsec, utc_offset,
                ),
            );
        }
    }
    TimestampEntryOutcome::DeferToRuby
}

fn extract_activity_timestamps(entries: RArray) -> Option<Vec<forem_core::feed::ParsedTimestamp>> {
    // Copy the top-level Value handles so we never hold an `as_slice()` reference across a
    // fallback `funcall` when an RSpec double stores in-memory `TimeWithZone` objects.
    let items: Vec<Value> = unsafe { entries.as_slice() }.to_vec();
    let mut parsed = Vec::with_capacity(items.len());
    for entry in items {
        let Some(tuple) = RArray::from_value(entry) else {
            // Non-Array entries in `recently_viewed_articles` are ignored by `active_user?`.
            continue;
        };
        let ts_val = {
            let slice = unsafe { tuple.as_slice() };
            let Some(&val) = slice.get(1) else {
                continue;
            };
            val
        };
        match classify_timestamp_value(ts_val) {
            TimestampEntryOutcome::Parsed(ts) => parsed.push(ts),
            TimestampEntryOutcome::Skip => continue,
            TimestampEntryOutcome::DeferToRuby => return None,
        }
    }
    Some(parsed)
}

fn activity_distinct_days_since(
    entries: RArray,
    cutoff_sec: i64,
    cutoff_nanos: u32,
) -> Option<usize> {
    let parsed = extract_activity_timestamps(entries)?;
    Some(forem_core::feed::count_distinct_activity_days(
        &parsed,
        cutoff_sec,
        cutoff_nanos,
    ))
}

fn activity_pageviews_since(entries: RArray, cutoff_sec: i64, cutoff_nanos: u32) -> Option<usize> {
    let parsed = extract_activity_timestamps(entries)?;
    Some(forem_core::feed::count_pageviews_since(
        &parsed,
        cutoff_sec,
        cutoff_nanos,
    ))
}

fn dynamic_shuffle_count(
    most_recent: Value,
    now_sec: i64,
    now_nanos: u32,
    shuffle_weight: f64,
) -> Option<usize> {
    match classify_timestamp_value(most_recent) {
        TimestampEntryOutcome::Parsed(ts) => {
            Some(forem_core::feed::calculate_dynamic_shuffle_count(
                ts,
                now_sec,
                now_nanos,
                shuffle_weight,
            ))
        }
        TimestampEntryOutcome::Skip => Some(5),
        TimestampEntryOutcome::DeferToRuby => None,
    }
}

#[inline]
fn extract_f64_value(value: Value) -> Option<f64> {
    if let Some(fl) = Float::from_value(value) {
        return Some(fl.to_f64());
    }
    if let Some(int) = Integer::from_value(value) {
        return int.to_i64().ok().map(|v| v as f64);
    }
    None
}

fn weighted_shuffle(
    ruby: &Ruby,
    items: RArray,
    shuffle_weight: f64,
    randoms: Option<RArray>,
) -> Option<RArray> {
    let len = items.len();
    if len <= 1 || shuffle_weight <= 0.0 || !shuffle_weight.is_finite() {
        return Some(items);
    }

    let rand_vec: Vec<f64> = if let Some(r_arr) = randoms {
        let slice = unsafe { r_arr.as_slice() };
        if slice.len() < len {
            return None;
        }
        let mut v = Vec::with_capacity(len);
        for &val in &slice[..len] {
            v.push(extract_f64_value(val)?);
        }
        v
    } else {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos() as u64)
            .unwrap_or(0x5DEECE66D);
        let seq = RNG_COUNTER.fetch_add(0x9E37_79B9_7F4A_7C15, Ordering::Relaxed);
        forem_core::feed::xorshift64_star_unit_floats(nanos ^ seq, len)
    };

    let indices = forem_core::feed::weighted_shuffle_indices(len, shuffle_weight, &rand_vec)?;
    let source_items: Vec<Value> = unsafe { items.as_slice() }.to_vec();
    let out = ruby.ary_new_capa(len);
    for idx in indices {
        out.push(source_items[idx]).ok()?;
    }
    Some(out)
}

fn format_video_duration(seconds: i64) -> Option<String> {
    forem_core::feed::format_video_duration(seconds)
}

fn append_compact_blank_ids(arr: RArray, cap: usize, out: &mut Vec<i64>) -> Option<()> {
    // SAFETY: `arr.as_slice()` borrows the Ruby Array buffer in-place and we only inspect
    // immediate Integers, nil/false, or RString byte slices without calling into Ruby.
    let slice = unsafe { arr.as_slice() };
    let limit = if cap == 0 {
        slice.len()
    } else {
        cap.min(slice.len())
    };
    for &val in &slice[..limit] {
        if !val.to_bool() {
            continue;
        }
        if let Some(int) = Integer::from_value(val) {
            out.push(int.to_i64().ok()?);
            continue;
        }
        if let Some(rstr) = RString::from_value(val) {
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            let bytes = unsafe { rstr.as_slice() };
            if bytes.iter().all(|b| b.is_ascii_whitespace()) {
                continue;
            }
            let text = std::str::from_utf8(bytes).ok()?.trim();
            let parsed = text.parse::<i64>().ok()?;
            out.push(parsed);
            continue;
        }
        return None;
    }
    Some(())
}

fn extract_string_vec(arr: RArray, max_items: usize) -> Option<Vec<String>> {
    // SAFETY: `arr.as_slice()` borrows the Ruby Array buffer in-place and copies UTF-8 strings
    // out before returning.
    let slice = unsafe { arr.as_slice() };
    let limit = if max_items == 0 {
        slice.len()
    } else {
        max_items.min(slice.len())
    };
    let mut out = Vec::with_capacity(limit);
    for &val in &slice[..limit] {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        let s = unsafe { rstr.test_as_str() }?;
        if s.contains('\0') {
            return None;
        }
        out.push(s.to_owned());
    }
    Some(out)
}

fn sql_int_list(ids: RArray, empty_fallback: RString) -> Option<String> {
    if !empty_fallback.is_utf8_compatible_encoding() {
        return None;
    }
    let mut int_ids = Vec::with_capacity(ids.len());
    append_compact_blank_ids(ids, 0, &mut int_ids)?;
    let fallback = unsafe { empty_fallback.test_as_str() }?;
    Some(forem_core::feed::sql_int_list(&int_ids, fallback))
}

fn sql_string_array_literal(items: RArray, pg_type: RString) -> Option<String> {
    if !pg_type.is_utf8_compatible_encoding() {
        return None;
    }
    let strings = extract_string_vec(items, 0)?;
    let pg_type_str = unsafe { pg_type.test_as_str() }?;
    Some(forem_core::feed::sql_string_array_literal(
        &strings,
        pg_type_str,
    ))
}

fn sql_vector_literal(values: RArray) -> Option<String> {
    let slice = unsafe { values.as_slice() };
    let mut floats = Vec::with_capacity(slice.len());
    for &val in slice {
        floats.push(extract_f64_value(val)?);
    }
    forem_core::feed::sql_vector_literal(&floats)
}

fn sql_squish(sql: RString) -> Option<String> {
    if !sql.is_utf8_compatible_encoding() {
        return None;
    }
    let text = unsafe { sql.test_as_str() }?;
    Some(forem_core::feed::sql_squish(text))
}

fn feed_config_score_sql(weights_arr: RArray, ctx_arr: RArray) -> Option<String> {
    let w = {
        let ws = unsafe { weights_arr.as_slice() };
        if ws.len() < 29 {
            return None;
        }
        forem_core::feed::FeedScoreWeights {
            feed_success_weight: extract_f64_value(ws[0])?,
            comment_score_weight: extract_f64_value(ws[1])?,
            score_weight: extract_f64_value(ws[2])?,
            organization_follow_weight: extract_f64_value(ws[3])?,
            user_follow_weight: extract_f64_value(ws[4])?,
            follow_status_weight: extract_f64_value(ws[5])?,
            tag_follow_weight: extract_f64_value(ws[6])?,
            subforem_follow_weight: extract_f64_value(ws[7])?,
            label_match_weight: extract_f64_value(ws[8])?,
            recency_weight: extract_f64_value(ws[9])?,
            comment_recency_weight: extract_f64_value(ws[10])?,
            lookback_window_weight: extract_f64_value(ws[11])?,
            precomputed_selections_weight: extract_f64_value(ws[12])?,
            recent_article_suppression_rate: extract_f64_value(ws[13])?,
            published_today_weight: extract_f64_value(ws[14])?,
            general_past_day_bonus_weight: extract_f64_value(ws[15])?,
            recently_active_past_day_bonus_weight: extract_f64_value(ws[16])?,
            recent_subforem_weight: extract_f64_value(ws[17])?,
            semantic_similarity_weight: extract_f64_value(ws[18])?,
            ai_disclosure_matching_weight: extract_f64_value(ws[19])?,
            autonomous_ai_penalty_weight: extract_f64_value(ws[20])?,
            featured_weight: extract_f64_value(ws[21])?,
            favorited_weight: extract_f64_value(ws[22])?,
            status_weight: extract_f64_value(ws[23])?,
            clickbait_score_weight: extract_f64_value(ws[24])?,
            compellingness_score_weight: extract_f64_value(ws[25])?,
            language_match_weight: extract_f64_value(ws[26])?,
            randomness_weight: extract_f64_value(ws[27])?,
            published_at_diversity_weight: extract_f64_value(ws[28])?,
        }
    };

    let cs: Vec<Value> = unsafe { ctx_arr.as_slice() }.to_vec();
    if cs.len() < 25 {
        return None;
    }

    let has_activity_store = cs[0].to_bool();
    let optimized_tags_query = cs[10].to_bool();
    let optimized_tags_limit = Integer::from_value(cs[11])?.to_usize().ok()?;
    let is_root_subforem = cs[12].to_bool();
    let ai_pref_code = Integer::from_value(cs[17])?.to_i64().ok()?;
    let random_seed = Integer::from_value(cs[19])?.to_u32().ok()?;
    let cutoff_24h_sec = Integer::from_value(cs[20])?.to_i64().ok()?;
    let cutoff_24h_nanos = Integer::from_value(cs[21])?.to_u32().ok()?;
    let default_second_pageview_sec = Integer::from_value(cs[22])?.to_i64().ok()?;
    let cutoff_30d_sec = Integer::from_value(cs[23])?.to_i64().ok()?;
    let published_at_diversity_half_lookback_hours = extract_f64_value(cs[24])?;

    // Analyze `recently_viewed_articles` in a single pass across all three consumers:
    // 1. `recent_pageviews_count` (for `recently_active_past_day_bonus_weight`)
    // 2. `second_latest_pageview_utc_sec` (for `lookback_window_weight`)
    // 3. `recent_article_ids` (for `recent_article_suppression_rate`)
    let mut recent_pageviews_count = 0_usize;
    let mut second_latest_pageview_utc_sec = default_second_pageview_sec;
    let mut recent_article_ids: Vec<i64> = Vec::new();

    let need_recent_views = w.recently_active_past_day_bonus_weight > 0.0
        || w.lookback_window_weight > 0.0
        || (w.recent_article_suppression_rate > 0.0 && has_activity_store);

    if need_recent_views && !cs[1].is_nil() {
        let views_arr = RArray::from_value(cs[1])?;
        let view_entries: Vec<Value> = unsafe { views_arr.as_slice() }.to_vec();
        if w.recent_article_suppression_rate > 0.0 && has_activity_store {
            recent_article_ids.reserve(view_entries.len());
        }

        for (idx, entry_val) in view_entries.into_iter().enumerate() {
            let tuple = RArray::from_value(entry_val)?;
            let (first_val, second_val) = {
                let slice = unsafe { tuple.as_slice() };
                (slice.first().copied(), slice.get(1).copied())
            };

            if w.recent_article_suppression_rate > 0.0 && has_activity_store {
                if let Some(id_val) = first_val {
                    if !id_val.is_nil() {
                        let int_id = Integer::from_value(id_val)?;
                        recent_article_ids.push(int_id.to_i64().ok()?);
                    }
                }
            }

            if w.recently_active_past_day_bonus_weight > 0.0
                || (w.lookback_window_weight > 0.0 && idx == 1)
            {
                let ts_val = second_val?;
                let parsed_ts = match classify_timestamp_value(ts_val) {
                    TimestampEntryOutcome::Parsed(ts) => ts,
                    _ => return None,
                };
                if w.recently_active_past_day_bonus_weight > 0.0
                    && parsed_ts.gt_instant(cutoff_24h_sec, cutoff_24h_nanos)
                {
                    recent_pageviews_count += 1;
                }
                if w.lookback_window_weight > 0.0 && idx == 1 {
                    second_latest_pageview_utc_sec = parsed_ts.utc_sec;
                }
            }
        }
    }

    let lookback_window_utc_sec = second_latest_pageview_utc_sec - 18 * 3600;

    let mut organization_follow_ids: Vec<i64> = Vec::new();
    if w.organization_follow_weight > 0.0 {
        let cap = Integer::from_value(cs[6])?.to_usize().ok()?;
        if !cs[5].is_nil() {
            append_compact_blank_ids(
                RArray::from_value(cs[5])?,
                cap,
                &mut organization_follow_ids,
            )?;
        }
        if !cs[7].is_nil() {
            append_compact_blank_ids(RArray::from_value(cs[7])?, 0, &mut organization_follow_ids)?;
        }
    }

    let mut user_follow_ids: Vec<i64> = Vec::new();
    if w.user_follow_weight > 0.0 || w.follow_status_weight > 0.0 {
        let cap = Integer::from_value(cs[3])?.to_usize().ok()?;
        if !cs[2].is_nil() {
            append_compact_blank_ids(RArray::from_value(cs[2])?, cap, &mut user_follow_ids)?;
        }
        if !cs[4].is_nil() {
            append_compact_blank_ids(RArray::from_value(cs[4])?, 0, &mut user_follow_ids)?;
        }
    }

    let mut subforem_follow_ids: Vec<i64> = Vec::new();
    if w.subforem_follow_weight > 0.0 && is_root_subforem && !cs[8].is_nil() {
        append_compact_blank_ids(RArray::from_value(cs[8])?, 0, &mut subforem_follow_ids)?;
    }

    let tag_names: Vec<String> = if w.tag_follow_weight > 0.0 && !cs[9].is_nil() {
        let max_tags = if optimized_tags_query {
            optimized_tags_limit
        } else {
            24
        };
        extract_string_vec(RArray::from_value(cs[9])?, max_tags)?
    } else {
        Vec::new()
    };

    let label_names: Vec<String> = if w.label_match_weight > 0.0 && !cs[13].is_nil() {
        extract_string_vec(RArray::from_value(cs[13])?, 0)?
    } else {
        Vec::new()
    };

    let mut precomputed_selection_ids: Vec<i64> = Vec::new();
    if w.precomputed_selections_weight > 0.0 && !cs[14].is_nil() {
        append_compact_blank_ids(
            RArray::from_value(cs[14])?,
            0,
            &mut precomputed_selection_ids,
        )?;
    }

    let mut recent_subforem_ids: Vec<i64> = Vec::new();
    if w.recent_subforem_weight > 0.0 && is_root_subforem && !cs[15].is_nil() {
        append_compact_blank_ids(RArray::from_value(cs[15])?, 0, &mut recent_subforem_ids)?;
    }

    let mut interest_embedding: Vec<f64> = Vec::new();
    if w.semantic_similarity_weight > 0.0 && !cs[16].is_nil() {
        let emb_arr = RArray::from_value(cs[16])?;
        let slice = unsafe { emb_arr.as_slice() };
        interest_embedding.reserve(slice.len());
        for &val in slice {
            interest_embedding.push(extract_f64_value(val)?);
        }
    }

    let languages: Vec<String> =
        if w.language_match_weight > 0.0 && w.score_weight > 0.0 && !cs[18].is_nil() {
            extract_string_vec(RArray::from_value(cs[18])?, 0)?
        } else {
            Vec::new()
        };

    let ai_preference = match ai_pref_code {
        1 => forem_core::feed::AiPreference::MinimizeAi,
        2 => forem_core::feed::AiPreference::HideFullyAutonomous,
        _ => forem_core::feed::AiPreference::ShowAll,
    };

    let ctx = forem_core::feed::FeedScoreContext {
        recent_pageviews_count,
        organization_follow_ids: &organization_follow_ids,
        user_follow_ids: &user_follow_ids,
        tag_names: &tag_names,
        optimized_tags_query,
        optimized_tags_limit,
        is_root_subforem,
        subforem_follow_ids: &subforem_follow_ids,
        label_names: &label_names,
        lookback_window_utc_sec,
        second_latest_pageview_utc_sec,
        precomputed_selection_ids: &precomputed_selection_ids,
        has_activity_store,
        recent_article_ids: &recent_article_ids,
        published_since_24h_utc_sec: cutoff_24h_sec,
        recent_subforem_ids: &recent_subforem_ids,
        interest_embedding: &interest_embedding,
        published_since_30d_utc_sec: cutoff_30d_sec,
        ai_preference,
        languages: &languages,
        random_seed,
        published_at_diversity_half_lookback_hours,
    };

    forem_core::feed::build_feed_config_score_sql(&w, &ctx)
}

fn extract_utf8_string_vec(arr: RArray) -> Option<Vec<String>> {
    let slice = unsafe { arr.as_slice() };
    let mut out = Vec::with_capacity(slice.len());
    for &val in slice {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        out.push(unsafe { rstr.test_as_str() }?.to_owned());
    }
    Some(out)
}

fn extract_strict_i64_vec(arr: RArray) -> Option<Vec<i64>> {
    let slice = unsafe { arr.as_slice() };
    let mut out = Vec::with_capacity(slice.len());
    for &val in slice {
        out.push(Integer::from_value(val)?.to_i64().ok()?);
    }
    Some(out)
}

fn extract_f64_vec(arr: RArray) -> Option<Vec<f64>> {
    let slice = unsafe { arr.as_slice() };
    let mut out = Vec::with_capacity(slice.len());
    for &val in slice {
        out.push(extract_f64_value(val)?);
    }
    Some(out)
}

fn extract_optional_utf8_string(val: Value) -> Option<Option<String>> {
    if val.is_nil() {
        return Some(None);
    }
    let rstr = RString::from_value(val)?;
    rstr.is_utf8_compatible_encoding()
        .then(|| unsafe { rstr.test_as_str() }.map(str::to_owned))?
        .map(Some)
}

fn extract_optional_i64(val: Value) -> Option<Option<i64>> {
    if val.is_nil() {
        Some(None)
    } else {
        Some(Some(Integer::from_value(val)?.to_i64().ok()?))
    }
}

fn extract_experience_rating(val: Value) -> Option<(f64, bool, i64)> {
    if let Some(int) = Integer::from_value(val) {
        let i = int.to_i64().ok()?;
        return Some((i as f64, true, i));
    }
    Float::from_value(val).map(|fl| (fl.to_f64(), false, 0))
}

fn score_followed_tags(tags: RString, names: RArray, pts: RArray, w: f64, nf: f64) -> Option<f64> {
    if !tags.is_utf8_compatible_encoding() {
        return None;
    }
    let (n, p, s) = (
        extract_utf8_string_vec(names)?,
        extract_f64_vec(pts)?,
        unsafe { tags.test_as_str() }?,
    );
    forem_core::feed::score_followed_tags(s, &n, &p, w, nf)
}

fn score_experience_level(article_xp: Value, user_xp: Value, w: f64) -> Option<f64> {
    if let (Some(ai), Some(ui)) = (
        Integer::from_value(article_xp),
        Integer::from_value(user_xp),
    ) {
        return forem_core::feed::score_experience_level_int(
            ai.to_i64().ok()?,
            ui.to_i64().ok()?,
            w,
        );
    }
    forem_core::feed::score_experience_level(
        extract_f64_value(article_xp)?,
        extract_f64_value(user_xp)?,
        w,
    )
}

fn score_ai_disclosure(pref: Value, level: Value, some_p: f64, auto_p: f64) -> Option<f64> {
    let (p, l) = (
        extract_optional_utf8_string(pref)?,
        extract_optional_utf8_string(level)?,
    );
    forem_core::feed::score_ai_disclosure(p.as_deref(), l.as_deref(), some_p, auto_p)
}

struct OwnedUserArticleScoreContext {
    has_user: bool,
    following_user_ids: Vec<i64>,
    following_org_ids: Vec<i64>,
    followed_tag_names: Vec<String>,
    followed_tag_points: Vec<f64>,
    user_xp: (f64, bool, i64),
    ai_preference: Option<String>,
    weights: [f64; 11],
}

impl OwnedUserArticleScoreContext {
    fn from_rarray(user_ctx: RArray) -> Option<Self> {
        let cs = unsafe { user_ctx.as_slice() };
        if cs.len() < 18 {
            return None;
        }
        let mut weights = [0.0_f64; 11];
        for (idx, slot) in weights.iter_mut().enumerate() {
            *slot = extract_f64_value(cs[idx + 7])?;
        }
        let opt_i64 = |v: Value| {
            if v.is_nil() {
                Some(Vec::new())
            } else {
                extract_strict_i64_vec(RArray::from_value(v)?)
            }
        };
        Some(Self {
            has_user: cs[0].to_bool(),
            following_user_ids: opt_i64(cs[1])?,
            following_org_ids: opt_i64(cs[2])?,
            followed_tag_names: if cs[3].is_nil() {
                Vec::new()
            } else {
                extract_utf8_string_vec(RArray::from_value(cs[3])?)?
            },
            followed_tag_points: if cs[4].is_nil() {
                Vec::new()
            } else {
                extract_f64_vec(RArray::from_value(cs[4])?)?
            },
            user_xp: extract_experience_rating(cs[5])?,
            ai_preference: extract_optional_utf8_string(cs[6])?,
            weights,
        })
    }

    fn as_core(&self) -> forem_core::feed::UserArticleScoreContext<'_, String> {
        forem_core::feed::UserArticleScoreContext {
            has_user: self.has_user,
            following_user_ids: &self.following_user_ids,
            following_org_ids: &self.following_org_ids,
            followed_tag_names: &self.followed_tag_names,
            followed_tag_points: &self.followed_tag_points,
            user_xp: self.user_xp,
            ai_preference: self.ai_preference.as_deref(),
            weights: self.weights,
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn score_article_for_user(
    user_ctx: RArray,
    user_id: Value,
    org_id: Value,
    tags_val: Value,
    xp_val: Value,
    comments_val: Value,
    ai_val: Value,
    base_pts: Value,
) -> Option<f64> {
    let owned_ctx = OwnedUserArticleScoreContext::from_rarray(user_ctx)?;
    let tags = extract_optional_utf8_string(tags_val)?.unwrap_or_default();
    let ai_level = extract_optional_utf8_string(ai_val)?;
    let article = forem_core::feed::ArticleScoreInput {
        user_id: extract_optional_i64(user_id)?,
        organization_id: extract_optional_i64(org_id)?,
        cached_tag_list: &tags,
        xp: extract_experience_rating(xp_val)?,
        comments_count: Integer::from_value(comments_val)?.to_i64().ok()?,
        ai_disclosure_level: ai_level.as_deref(),
        base_article_points: extract_f64_value(base_pts)?,
    };
    forem_core::feed::score_article_for_user(&owned_ctx.as_core(), &article)
}

fn rank_articles_for_basic_feed(
    ruby: &Ruby,
    articles: RArray,
    user_ctx: RArray,
    article_tuples: RArray,
) -> Option<RArray> {
    if articles.len() != article_tuples.len() {
        return None;
    }
    let owned_ctx = OwnedUserArticleScoreContext::from_rarray(user_ctx)?;
    let owned = {
        let slice = unsafe { article_tuples.as_slice() };
        let mut v = Vec::with_capacity(slice.len());
        for &val in slice {
            let tuple = RArray::from_value(val)?;
            let ts = unsafe { tuple.as_slice() };
            if ts.len() < 6 {
                return None;
            }
            v.push((
                extract_optional_i64(ts[0])?,
                extract_optional_i64(ts[1])?,
                extract_optional_utf8_string(ts[2])?.unwrap_or_default(),
                extract_optional_utf8_string(ts[5])?,
            ));
        }
        v
    };
    let core: Vec<forem_core::feed::ArticleScoreInput<'_>> = owned
        .iter()
        .map(|a| forem_core::feed::ArticleScoreInput {
            user_id: a.0,
            organization_id: a.1,
            cached_tag_list: &a.2,
            xp: (5.0, true, 5),
            comments_count: 0,
            ai_disclosure_level: a.3.as_deref(),
            base_article_points: 0.0,
        })
        .collect();
    let indices = forem_core::feed::rank_basic_feed_indices(&owned_ctx.as_core(), &core)?;
    let items: Vec<Value> = unsafe { articles.as_slice() }.to_vec();
    let out = ruby.ary_new_capa(items.len());
    for idx in indices {
        out.push(items[idx]).ok()?;
    }
    Some(out)
}

fn filter_tracked_article_ids(ruby: &Ruby, entries: RArray, min_sec: f64) -> Option<RArray> {
    let pairs: Vec<(i64, f64)> = {
        let slice = unsafe { entries.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &v in slice {
            let tuple = RArray::from_value(v)?;
            let ts = unsafe { tuple.as_slice() };
            if ts.len() < 2 {
                return None;
            }
            out.push((
                Integer::from_value(ts[0])?.to_i64().ok()?,
                extract_f64_value(if ts.len() >= 3 { ts[2] } else { ts[1] })?,
            ));
        }
        out
    };
    Some(
        ruby.ary_from_iter(forem_core::feed::filter_tracked_article_ids(
            &pairs, min_sec,
        )?),
    )
}

enum OwnedTagSource {
    CommaSeparated(String),
    PreSplit(Vec<String>),
}

fn aggregate_recent_activity_metadata(
    ruby: &Ruby,
    tag_lists: RArray,
    label_lists: RArray,
    org_ids: RArray,
    user_ids: RArray,
    subforem_ids: RArray,
    max_labels: usize,
) -> Option<RArray> {
    let owned_tags: Vec<OwnedTagSource> = {
        let slice = unsafe { tag_lists.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            if val.is_nil() {
                out.push(OwnedTagSource::CommaSeparated(String::new()));
            } else if let Some(s) = extract_optional_utf8_string(val).flatten() {
                out.push(OwnedTagSource::CommaSeparated(s));
            } else {
                out.push(OwnedTagSource::PreSplit(extract_utf8_string_vec(
                    RArray::from_value(val)?,
                )?));
            }
        }
        out
    };
    let parsed_labels: Vec<Vec<String>> = {
        let slice = unsafe { label_lists.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &v in slice {
            out.push(if v.is_nil() {
                Vec::new()
            } else {
                extract_utf8_string_vec(RArray::from_value(v)?)?
            });
        }
        out
    };
    let opt_i64_vec = |arr: RArray| -> Option<Vec<Option<i64>>> {
        unsafe { arr.as_slice() }
            .iter()
            .map(|&v| extract_optional_i64(v))
            .collect()
    };
    let (orgs, users, subs) = (
        opt_i64_vec(org_ids)?,
        opt_i64_vec(user_ids)?,
        opt_i64_vec(subforem_ids)?,
    );
    let core_tags: Vec<forem_core::feed::ArticleTagSource<'_>> = owned_tags
        .iter()
        .map(|s| match s {
            OwnedTagSource::CommaSeparated(t) => {
                forem_core::feed::ArticleTagSource::CommaSeparated(t.as_str())
            }
            OwnedTagSource::PreSplit(l) => {
                forem_core::feed::ArticleTagSource::PreSplit(l.as_slice())
            }
        })
        .collect();
    let agg = forem_core::feed::aggregate_recent_activity_metadata(
        &core_tags,
        &parsed_labels,
        &orgs,
        &users,
        &subs,
        max_labels,
    );
    let out = ruby.ary_new_capa(5);
    out.push(ruby.ary_from_iter(agg.0)).ok()?;
    out.push(ruby.ary_from_iter(agg.1)).ok()?;
    out.push(ruby.ary_from_iter(agg.2)).ok()?;
    out.push(ruby.ary_from_iter(agg.3)).ok()?;
    out.push(ruby.ary_from_iter(agg.4)).ok()?;
    Some(out)
}

fn order_subforem_ids(ruby: &Ruby, r: RArray, f: RArray, d: RArray) -> Option<RArray> {
    let ordered = forem_core::feed::order_subforem_ids(
        &extract_strict_i64_vec(r)?,
        &extract_strict_i64_vec(f)?,
        &extract_strict_i64_vec(d)?,
    );
    Some(ruby.ary_from_iter(ordered))
}

fn parse_heatmap_date_key(key: Value) -> Option<i64> {
    if let Some(rstr) = RString::from_value(key) {
        return rstr
            .is_utf8_compatible_encoding()
            .then(|| forem_core::feed::parse_iso_date_days(unsafe { rstr.as_slice() }))?;
    }
    if key.respond_to("jd", false).unwrap_or(false)
        && !key.respond_to("hour", false).unwrap_or(true)
    {
        let jd: i64 = key.funcall("jd", ()).ok()?;
        return (jd >= 2_299_161).then_some(jd - 2_440_588);
    }
    None
}

fn extract_heatmap_counts(hash: RHash) -> Option<Vec<(i64, i64)>> {
    let mut raw: Vec<(Value, Value)> = Vec::with_capacity(hash.len());
    hash.foreach(|k: Value, v: Value| {
        raw.push((k, v));
        Ok(ForEach::Continue)
    })
    .ok()?;
    raw.into_iter()
        .map(|(k, v)| {
            Some((
                parse_heatmap_date_key(k)?,
                Integer::from_value(v)?.to_i64().ok()?,
            ))
        })
        .collect()
}

fn build_activity_heatmap_payload(
    ruby: &Ruby,
    start_iso: RString,
    end_iso: RString,
    articles_by_day: RHash,
    comments_by_day: RHash,
    reactions_by_day: RHash,
) -> Option<RHash> {
    if !start_iso.is_utf8_compatible_encoding() || !end_iso.is_utf8_compatible_encoding() {
        return None;
    }
    let start_days = forem_core::feed::parse_iso_date_days(unsafe { start_iso.as_slice() })?;
    let end_days = forem_core::feed::parse_iso_date_days(unsafe { end_iso.as_slice() })?;
    let (a, c, r) = (
        extract_heatmap_counts(articles_by_day)?,
        extract_heatmap_counts(comments_by_day)?,
        extract_heatmap_counts(reactions_by_day)?,
    );
    let p = forem_core::feed::build_activity_heatmap(start_days, end_days, &a, &c, &r)?;
    let (s_date, s_art, s_com, s_rea, s_tot) = (
        ruby.to_symbol("date"),
        ruby.to_symbol("articles"),
        ruby.to_symbol("comments"),
        ruby.to_symbol("reactions"),
        ruby.to_symbol("total"),
    );
    let days_ary = ruby.ary_new_capa(p.days.len());
    for (dt, da, dc, dr, dtot) in p.days {
        let h = ruby.hash_new_capa(5);
        h.aset(s_date, ruby.str_new(&dt)).ok()?;
        h.aset(s_art, da).ok()?;
        h.aset(s_com, dc).ok()?;
        h.aset(s_rea, dr).ok()?;
        h.aset(s_tot, dtot).ok()?;
        days_ary.push(h).ok()?;
    }
    let totals = ruby.hash_new_capa(4);
    for (sym, val) in [
        (s_art, p.totals[0]),
        (s_com, p.totals[1]),
        (s_rea, p.totals[2]),
        (s_tot, p.totals[3]),
    ] {
        totals.aset(sym, val).ok()?;
    }
    let root = ruby.hash_new_capa(5);
    root.aset(ruby.to_symbol("start_date"), ruby.str_new(&p.start_date))
        .ok()?;
    root.aset(ruby.to_symbol("end_date"), ruby.str_new(&p.end_date))
        .ok()?;
    root.aset(ruby.to_symbol("days"), days_ary).ok()?;
    root.aset(ruby.to_symbol("totals"), totals).ok()?;
    root.aset(ruby.to_symbol("max"), p.max).ok()?;
    Some(root)
}

fn link_heading_anchor_fragments(
    ruby: &Ruby,
    html: RString,
    ids_by_slug: RHash,
) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    if ids_by_slug.is_empty() {
        return Some(RString::new_shared(html));
    }
    let has_fragment_href = {
        let text = unsafe { html.test_as_str() }?;
        text.contains("href=\"#")
    };
    if !has_fragment_href {
        return Some(RString::new_shared(html));
    }

    let mut raw_pairs: Vec<(Value, Value)> = Vec::with_capacity(ids_by_slug.len());
    ids_by_slug
        .foreach(|k: Value, v: Value| {
            raw_pairs.push((k, v));
            Ok(ForEach::Continue)
        })
        .ok()?;

    let mut pairs: Vec<(String, String)> = Vec::with_capacity(raw_pairs.len());
    for (k, v) in raw_pairs {
        let ks = RString::from_value(k)?;
        let vs = RString::from_value(v)?;
        if !ks.is_utf8_compatible_encoding() || !vs.is_utf8_compatible_encoding() {
            return None;
        }
        let k_str = unsafe { ks.test_as_str() }?.to_owned();
        let v_str = unsafe { vs.test_as_str() }?.to_owned();
        pairs.push((k_str, v_str));
    }

    let linked = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::text::link_heading_anchor_fragments(text, &pairs)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(s) => Some(s),
        }
    };
    Some(linked.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn scrub_sensitive_text(ruby: &Ruby, text: RString, tool_output: bool) -> Option<RString> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    let scrubbed = {
        let s = unsafe { text.test_as_str() }?;
        match forem_core::scrubber::scrub_sensitive_text(s, tool_output)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(owned) => Some(owned),
        }
    };
    Some(scrubbed.map_or_else(|| RString::new_shared(text), |s| ruby.str_new(&s)))
}

fn scrub_sensitive_text_with_counts(
    ruby: &Ruby,
    text: RString,
    tool_output: bool,
) -> Option<RArray> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    let (scrubbed_opt, counts) = {
        let s = unsafe { text.test_as_str() }?;
        let (scrubbed, counts) =
            forem_core::scrubber::scrub_sensitive_text_with_counts(s, tool_output)?;
        let owned = match scrubbed {
            Cow::Borrowed(_) => None,
            Cow::Owned(o) => Some(o),
        };
        (owned, counts)
    };
    let r_str = scrubbed_opt.map_or_else(|| RString::new_shared(text), |s| ruby.str_new(&s));
    let r_counts = ruby.ary_new_capa(counts.len());
    for (name, count) in counts {
        let pair = ruby.ary_new_capa(2);
        pair.push(ruby.str_new(name)).ok()?;
        pair.push(count).ok()?;
        r_counts.push(pair).ok()?;
    }
    let out = ruby.ary_new_capa(2);
    out.push(r_str).ok()?;
    out.push(r_counts).ok()?;
    Some(out)
}

fn scrub_agent_session_messages(ruby: &Ruby, messages: RArray) -> Option<RArray> {
    let msg_vals: Vec<Value> = unsafe { messages.as_slice() }.to_vec();
    let k_content = ruby.str_new("content");
    let k_type = ruby.str_new("type");
    let k_text = ruby.str_new("text");
    let k_input = ruby.str_new("input");
    let k_output = ruby.str_new("output");

    let mut acc = forem_core::scrubber::RedactionAccumulator::new();
    let mut mutations: Vec<(RHash, RString, String)> = Vec::new();

    for msg_val in msg_vals {
        let msg_hash = RHash::from_value(msg_val)?;
        let Some(content_val) = msg_hash.lookup::<_, Option<Value>>(k_content).ok()? else {
            continue;
        };
        if !content_val.to_bool() {
            continue;
        }
        let content_ary = RArray::from_value(content_val)?;
        let block_vals: Vec<Value> = unsafe { content_ary.as_slice() }.to_vec();

        for block_val in block_vals {
            let block_hash = RHash::from_value(block_val)?;
            let type_val = block_hash.lookup::<_, Option<Value>>(k_type).ok()?;
            let is_tool_output = type_val
                .and_then(RString::from_value)
                .is_some_and(|rs| unsafe { rs.as_slice() } == b"tool_call");

            for (key_rstr, tool_out) in
                [(k_text, false), (k_input, is_tool_output), (k_output, true)]
            {
                let Some(field_val) = block_hash.lookup::<_, Option<Value>>(key_rstr).ok()? else {
                    continue;
                };
                if !field_val.to_bool() {
                    continue;
                }
                let field_rstr = RString::from_value(field_val)?;
                if !field_rstr.is_utf8_compatible_encoding() {
                    return None;
                }
                let scrubbed_opt = {
                    let s = unsafe { field_rstr.test_as_str() }?;
                    match forem_core::scrubber::scrub_sensitive_text_into_accumulator(
                        s, tool_out, &mut acc,
                    )? {
                        Cow::Borrowed(_) => None,
                        Cow::Owned(owned) => Some(owned),
                    }
                };
                if let Some(new_str) = scrubbed_opt {
                    mutations.push((block_hash, key_rstr, new_str));
                }
            }
        }
    }

    for (block_hash, key_rstr, new_str) in mutations {
        block_hash.aset(key_rstr, ruby.str_new(&new_str)).ok()?;
    }

    let counts = acc.into_counts();
    let result_ary = ruby.ary_new_capa(counts.len());
    for (name, count) in counts {
        let pair = ruby.ary_new_capa(2);
        pair.push(ruby.str_new(name)).ok()?;
        pair.push(count).ok()?;
        result_ary.push(pair).ok()?;
    }
    Some(result_ary)
}

#[derive(Clone, Copy)]
struct RedactionLookupCtx {
    metadata_key: rb_sys::VALUE,
    redactions_key: rb_sys::VALUE,
    name_key: rb_sys::VALUE,
    pattern_key: rb_sys::VALUE,
    count_key: rb_sys::VALUE,
    match_key: rb_sys::VALUE,
    c_hash: rb_sys::VALUE,
    c_array: rb_sys::VALUE,
    c_string: rb_sys::VALUE,
    utf8_enc: magnus::encoding::Index,
    id_default: rb_sys::ID,
    id_default_proc: rb_sys::ID,
    id_compare_by_identity: rb_sys::ID,
    qnil: rb_sys::VALUE,
    qfalse: rb_sys::VALUE,
    qtrue: rb_sys::VALUE,
    qundef: rb_sys::VALUE,
}

#[inline]
unsafe fn check_plain_hash_missing(hash_raw: rb_sys::VALUE, ctx: &RedactionLookupCtx) -> bool {
    if rb_sys::rb_funcallv(hash_raw, ctx.id_default, 0, std::ptr::null()) != ctx.qnil {
        return false;
    }
    if rb_sys::rb_funcallv(hash_raw, ctx.id_default_proc, 0, std::ptr::null()) != ctx.qnil {
        return false;
    }
    if rb_sys::rb_hash_size_num(hash_raw) > 0 {
        let cbi = rb_sys::rb_funcallv(hash_raw, ctx.id_compare_by_identity, 0, std::ptr::null());
        if cbi != ctx.qfalse && cbi != ctx.qnil {
            return false;
        }
    }
    true
}

// A lookup without running defaults. A missing key on an unusual Hash must
// defer so Ruby can apply Hash#dig and Hash#[] exactly as before.
#[inline]
unsafe fn redaction_field_raw(
    hash_raw: rb_sys::VALUE,
    key_raw: rb_sys::VALUE,
    plain_checked: &mut bool,
    ctx: &RedactionLookupCtx,
) -> Option<rb_sys::VALUE> {
    // SAFETY: rb_hash_lookup2 accepts Qundef as its missing value, and we never return it to Ruby.
    let value = rb_sys::rb_hash_lookup2(hash_raw, key_raw, ctx.qundef);
    if value != ctx.qundef {
        return Some(value);
    }

    if !*plain_checked {
        if !check_plain_hash_missing(hash_raw, ctx) {
            return None;
        }
        *plain_checked = true;
    }
    Some(ctx.qnil)
}

#[inline]
unsafe fn redaction_field_with_alias_raw(
    hash_raw: rb_sys::VALUE,
    key_raw: rb_sys::VALUE,
    alias_key_raw: rb_sys::VALUE,
    plain_checked: &mut bool,
    ctx: &RedactionLookupCtx,
) -> Option<rb_sys::VALUE> {
    let value = redaction_field_raw(hash_raw, key_raw, plain_checked, ctx)?;
    if value != ctx.qnil && value != ctx.qfalse {
        Some(value)
    } else {
        redaction_field_raw(hash_raw, alias_key_raw, plain_checked, ctx)
    }
}

unsafe fn aggregate_transcript_redactions_inner(
    messages_raw: rb_sys::VALUE,
    messages_len: usize,
    ctx: &RedactionLookupCtx,
    counts: &mut forem_core::redaction_metadata::RedactionCounts,
) -> bool {
    for i in 0..messages_len {
        let msg_raw = rb_sys::rb_ary_entry(messages_raw, i as std::os::raw::c_long);
        if Value::from_raw(msg_raw).class().as_raw() != ctx.c_hash {
            return false;
        }
        let mut msg_plain_checked = false;
        let Some(meta_raw) =
            redaction_field_raw(msg_raw, ctx.metadata_key, &mut msg_plain_checked, ctx)
        else {
            return false;
        };
        if meta_raw == ctx.qnil {
            continue;
        }
        if Value::from_raw(meta_raw).class().as_raw() != ctx.c_hash {
            return false;
        }
        let mut meta_plain_checked = false;
        let Some(reds_raw) =
            redaction_field_raw(meta_raw, ctx.redactions_key, &mut meta_plain_checked, ctx)
        else {
            return false;
        };
        if reds_raw == ctx.qnil {
            continue;
        }
        let reds_val = Value::from_raw(reds_raw);
        if reds_val.class().as_raw() != ctx.c_array {
            return false;
        }
        let Some(reds_ary) = RArray::from_value(reds_val) else {
            return false;
        };
        let reds_len = reds_ary.len();
        for j in 0..reds_len {
            let red_raw = rb_sys::rb_ary_entry(reds_raw, j as std::os::raw::c_long);
            if Value::from_raw(red_raw).class().as_raw() != ctx.c_hash {
                return false;
            }
            let mut red_plain_checked = false;
            let Some(name_raw) = redaction_field_with_alias_raw(
                red_raw,
                ctx.name_key,
                ctx.pattern_key,
                &mut red_plain_checked,
                ctx,
            ) else {
                return false;
            };
            let Some(count_raw) = redaction_field_with_alias_raw(
                red_raw,
                ctx.count_key,
                ctx.match_key,
                &mut red_plain_checked,
                ctx,
            ) else {
                return false;
            };
            let count_val = Value::from_raw(count_raw);
            let count = if let Some(fix) = Fixnum::from_value(count_val) {
                fix.to_i64()
            } else if let Some(int) = Integer::from_value(count_val) {
                let Ok(v) = int.to_i64() else {
                    return false;
                };
                v
            } else {
                return false;
            };
            let name_val = Value::from_raw(name_raw);
            if name_val.class().as_raw() != ctx.c_string {
                return false;
            }
            let Some(name_rstr) = RString::from_value(name_val) else {
                return false;
            };
            if name_rstr.enc_get() != ctx.utf8_enc {
                return false;
            }
            // The borrowed name is consumed by the pure Rust accumulator before the next lookup.
            let Some(name_str) = json_str(&name_rstr) else {
                return false;
            };
            if counts.add(name_str, count).is_none() {
                return false;
            }
        }
    }
    true
}

fn aggregate_transcript_redactions(ruby: &Ruby, messages: RArray) -> Option<RHash> {
    if !is_instance_of(messages.as_value(), ruby.class_array()) {
        return None;
    }

    let keys = [
        ruby.str_new("metadata"),
        ruby.str_new("redactions"),
        ruby.str_new("name"),
        ruby.str_new("pattern_name"),
        ruby.str_new("count"),
        ruby.str_new("match_count"),
    ];
    let ctx = RedactionLookupCtx {
        metadata_key: keys[0].as_raw(),
        redactions_key: keys[1].as_raw(),
        name_key: keys[2].as_raw(),
        pattern_key: keys[3].as_raw(),
        count_key: keys[4].as_raw(),
        match_key: keys[5].as_raw(),
        c_hash: ruby.class_hash().as_raw(),
        c_array: ruby.class_array().as_raw(),
        c_string: ruby.class_string().as_raw(),
        utf8_enc: ruby.utf8_encindex(),
        id_default: ruby.intern("default").as_raw(),
        id_default_proc: ruby.intern("default_proc").as_raw(),
        id_compare_by_identity: ruby.intern("compare_by_identity?").as_raw(),
        qnil: ruby.qnil().as_raw(),
        qfalse: ruby.qfalse().as_raw(),
        qtrue: ruby.qtrue().as_raw(),
        // SAFETY: QUNDEF is only passed as the rb_hash_lookup2 sentinel and never returned to Ruby.
        qundef: unsafe { QUNDEF.as_value().as_raw() },
    };

    let mut counts = forem_core::redaction_metadata::RedactionCounts::default();
    let messages_raw = messages.as_raw();
    let messages_len = messages.len();

    // SAFETY: All local state inside `protect` is `Copy`; `counts` is owned outside `protect`
    // and is only mutated during pure-Rust `counts.add` calls that cannot raise/longjmp.
    let ok = protect(|| unsafe {
        if aggregate_transcript_redactions_inner(messages_raw, messages_len, &ctx, &mut counts) {
            ctx.qtrue
        } else {
            ctx.qfalse
        }
    });
    // Keep Ruby key strings and `messages` rooted on the C stack across the protected loop.
    std::hint::black_box(&keys);
    std::hint::black_box(messages);

    if ok.ok()? != ctx.qtrue {
        return None;
    }

    let result = ruby.hash_new_capa(counts.len());
    for (name, count) in counts.into_insertion_order() {
        result.aset(ruby.str_new(&name), count).ok()?;
    }
    Some(result)
}

fn add_control_class_to_codeblock(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::add_control_class_to_codeblock(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn add_control_panel_to_codeblock(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::add_control_panel_to_codeblock(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

/// Wraps untagged `<pre><code>` blocks in `<pre class="highlight"><code>`, returning `None`
/// when `html` is not valid UTF-8 or contains an unclosed code block.
fn wrap_untagged_codeblocks(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Only pure Rust inspects the borrowed string, and the borrow ends
    // before any Ruby allocation. Incomplete code blocks defer to the caller.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::transcript::wrap_untagged_codeblocks(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

/// Replaces literal `[REDACTED]` markers with `<span class="agent-session-redacted">[REDACTED]</span>`.
fn style_redaction_markers(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: The borrow is confined to pure Rust computation, before Ruby allocation.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::transcript::style_redaction_markers(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

/// Fuses untagged `<pre><code>` wrapping and optional `[REDACTED]` marker styling in a single pass.
fn postprocess_transcript_html(ruby: &Ruby, html: RString, redact: bool) -> Option<RString> {
    // SAFETY: The borrow is confined to pure Rust computation, before Ruby allocation.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::transcript::postprocess_transcript_html(text, redact)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn wrap_all_tables(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let wrapped = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::wrap_all_tables(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(wrapped) => Some(wrapped),
        }
    };
    Some(wrapped.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn remove_empty_paragraphs(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let cleaned = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::remove_empty_paragraphs(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(cleaned) => Some(cleaned),
        }
    };
    Some(cleaned.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn wrap_all_images_in_links(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let wrapped = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::wrap_all_images_in_links(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(wrapped) => Some(wrapped),
        }
    };
    Some(wrapped.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn unescape_raw_tag_in_codeblocks(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let unescaped = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::unescape_raw_tag_in_codeblocks(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(unescaped) => Some(unescaped),
        }
    };
    Some(unescaped.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn extract_mention_usernames(ruby: &Ruby, html: RString) -> Option<RArray> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and all
    // Strings are owned before allocating the Ruby Array.
    let usernames = {
        let text = unsafe { html.test_as_str() }?;
        forem_core::html::extract_mention_usernames(text)?
    };
    let ary = ruby.ary_new_capa(usernames.len());
    for username in usernames {
        ary.push(ruby.str_new(&username)).ok()?;
    }
    Some(ary)
}

fn wrap_mentions_with_links(
    ruby: &Ruby,
    html: RString,
    existing_usernames: RArray,
    base_url: RString,
) -> Option<RString> {
    if !base_url.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Borrow `existing_usernames`, `html`, and `base_url` in-place without calling into
    // the Ruby VM, and drop all borrows before allocating Ruby objects.
    let usernames_vec: Vec<String> = {
        let slice = unsafe { existing_usernames.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            let rstr = RString::from_value(val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            out.push(unsafe { rstr.test_as_str() }?.to_ascii_lowercase());
        }
        out
    };
    let wrapped = {
        let text = unsafe { html.test_as_str() }?;
        let url_str = unsafe { base_url.test_as_str() }?;
        match forem_core::html::wrap_mentions_with_links(text, &usernames_vec, url_str)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(wrapped) => Some(wrapped),
        }
    };
    Some(wrapped.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn add_target_blank_to_outbound_links(
    ruby: &Ruby,
    html: RString,
    app_domain: RString,
) -> Option<RString> {
    if !app_domain.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Borrow `html` and `app_domain` without calling into Ruby; drop borrows before
    // allocating any Ruby String.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        let domain = unsafe { app_domain.test_as_str() }?;
        match forem_core::html::add_target_blank_to_outbound_links(text, domain)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn remove_nested_linebreak_in_list_fragment(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::remove_nested_linebreak_in_list_fragment(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn enforce_gif_like_videos(ruby: &Ruby, html: RString) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::enforce_gif_like_videos(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn add_fullscreen_button_to_panel(
    ruby: &Ruby,
    html: RString,
    action_html: RString,
) -> Option<RString> {
    if !action_html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Zero-copy borrows confined to pure Rust before Ruby allocation.
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        let action = unsafe { action_html.test_as_str() }?;
        match forem_core::html::add_fullscreen_button_to_panel(text, action)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

#[allow(clippy::too_many_arguments)]
fn postprocess_rendered_html(
    ruby: &Ruby,
    html: RString,
    app_domain: RString,
    fullscreen_action_html: RString,
    existing_usernames: RArray,
    base_url: RString,
    run_target_blank: bool,
    normalize_document: bool,
) -> Option<RString> {
    if !app_domain.is_utf8_compatible_encoding()
        || !fullscreen_action_html.is_utf8_compatible_encoding()
        || !base_url.is_utf8_compatible_encoding()
    {
        return None;
    }
    // SAFETY: Copy owned username Strings and borrow `RString` slices only during pure-Rust
    // computation before allocating the returned Ruby String.
    let usernames_vec: Vec<String> = {
        let slice = unsafe { existing_usernames.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            let rstr = RString::from_value(val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            out.push(unsafe { rstr.test_as_str() }?.to_ascii_lowercase());
        }
        out
    };
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        let domain = unsafe { app_domain.test_as_str() }?;
        let action = unsafe { fullscreen_action_html.test_as_str() }?;
        let url_str = unsafe { base_url.test_as_str() }?;
        match forem_core::html::postprocess_rendered_html(
            text,
            domain,
            action,
            &usernames_vec,
            url_str,
            run_target_blank,
            normalize_document,
        )? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn prefix_all_images(
    ruby: &Ruby,
    html: RString,
    width: RString,
    app_host: Option<RString>,
    asset_host: Option<RString>,
    cloudflare_domain: Option<RString>,
    cloudflare_directory: RString,
) -> Option<RString> {
    if !width.is_utf8_compatible_encoding()
        || !cloudflare_directory.is_utf8_compatible_encoding()
        || app_host
            .as_ref()
            .is_some_and(|s| !s.is_utf8_compatible_encoding())
        || asset_host
            .as_ref()
            .is_some_and(|s| !s.is_utf8_compatible_encoding())
        || cloudflare_domain
            .as_ref()
            .is_some_and(|s| !s.is_utf8_compatible_encoding())
    {
        return None;
    }
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        let width_str = unsafe { width.test_as_str() }?;
        let app_h = match app_host.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        let asset_h = match asset_host.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        let cf_dom = match cloudflare_domain.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        let cf_dir = unsafe { cloudflare_directory.test_as_str() }?;
        let config = forem_core::html::PrefixImagesConfig {
            width: width_str,
            app_host: app_h,
            asset_host: asset_h,
            cloudflare_domain: cf_dom,
            cloudflare_directory: cf_dir,
        };
        match forem_core::html::prefix_all_images(text, &config)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn extract_alert_labels(alert_labels: RArray) -> Option<[String; 5]> {
    let slice = unsafe { alert_labels.as_slice() };
    if slice.len() != 5 {
        return None;
    }
    let mut out = Vec::with_capacity(5);
    for &val in slice {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        out.push(unsafe { rstr.test_as_str() }?.to_string());
    }
    out.try_into().ok()
}

fn transform_markdown_alerts(ruby: &Ruby, html: RString, alert_labels: RArray) -> Option<RString> {
    let labels_owned = extract_alert_labels(alert_labels)?;
    let labels_ref: [&str; 5] = [
        &labels_owned[0],
        &labels_owned[1],
        &labels_owned[2],
        &labels_owned[3],
        &labels_owned[4],
    ];
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::transform_markdown_alerts(text, &labels_ref)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn wrap_all_figures_with_tags(ruby: &Ruby, html: RString) -> Option<RString> {
    let updated = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::wrap_all_figures_with_tags(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn billboard_prepare_shadow_inner_html(
    ruby: &Ruby,
    raw_html: RString,
    script_mime_type: RString,
) -> Option<RString> {
    if !raw_html.is_utf8_compatible_encoding() || !script_mime_type.is_utf8_compatible_encoding() {
        return None;
    }
    let result = {
        let html = unsafe { raw_html.test_as_str() }?;
        let mime = unsafe { script_mime_type.test_as_str() }?;
        forem_core::billboard_html::billboard_prepare_shadow_inner_html(html, mime)?
    };
    Some(ruby.str_new(&result))
}

#[allow(clippy::too_many_arguments)]
fn billboard_wrap_shadow_dom(
    ruby: &Ruby,
    raw_html: RString,
    billboard_id: RString,
    template: RString,
    base_styles: RString,
    bootstrap_script: RString,
    script_mime_type: RString,
) -> Option<RString> {
    if !raw_html.is_utf8_compatible_encoding()
        || !billboard_id.is_utf8_compatible_encoding()
        || !template.is_utf8_compatible_encoding()
        || !base_styles.is_utf8_compatible_encoding()
        || !bootstrap_script.is_utf8_compatible_encoding()
        || !script_mime_type.is_utf8_compatible_encoding()
    {
        return None;
    }
    let result = {
        let html = unsafe { raw_html.test_as_str() }?;
        let id = unsafe { billboard_id.test_as_str() }?;
        let tmpl = unsafe { template.test_as_str() }?;
        let styles = unsafe { base_styles.test_as_str() }?;
        let boot = unsafe { bootstrap_script.test_as_str() }?;
        let mime = unsafe { script_mime_type.test_as_str() }?;
        forem_core::billboard_html::billboard_wrap_shadow_dom(html, id, tmpl, styles, boot, mime)?
    };
    Some(ruby.str_new(&result))
}

fn billboard_append_bb_param(ruby: &Ruby, html: RString, billboard_id: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() || !billboard_id.is_utf8_compatible_encoding() {
        return None;
    }
    let result = {
        let text = unsafe { html.test_as_str() }?;
        let id = unsafe { billboard_id.test_as_str() }?;
        forem_core::billboard_html::billboard_append_bb_param(text, id)?
    };
    Some(ruby.str_new(&result))
}

fn billboard_extract_internal_article_paths(
    ruby: &Ruby,
    html: RString,
    internal_hosts: RArray,
) -> Option<RArray> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    let hosts_owned: Vec<String> = {
        let slice = unsafe { internal_hosts.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            let rstr = RString::from_value(val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            out.push(unsafe { rstr.test_as_str() }?.to_string());
        }
        out
    };
    let paths = {
        let text = unsafe { html.test_as_str() }?;
        let host_refs: Vec<&str> = hosts_owned.iter().map(String::as_str).collect();
        forem_core::billboard_html::billboard_extract_internal_article_paths(text, &host_refs)?
    };
    let out = ruby.ary_new_capa(paths.len());
    for path in paths {
        out.push(ruby.str_new(&path)).ok()?;
    }
    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn postprocess_rendered_html_full(
    ruby: &Ruby,
    html: RString,
    app_domain: RString,
    fullscreen_action_html: RString,
    existing_usernames: RArray,
    base_url: RString,
    run_target_blank: bool,
    normalize_document: bool,
    prefix_images_config: Option<RArray>,
    alert_labels: Option<RArray>,
) -> Option<RString> {
    if !app_domain.is_utf8_compatible_encoding()
        || !fullscreen_action_html.is_utf8_compatible_encoding()
        || !base_url.is_utf8_compatible_encoding()
    {
        return None;
    }
    let usernames_vec: Vec<String> = {
        let slice = unsafe { existing_usernames.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            let rstr = RString::from_value(val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            out.push(unsafe { rstr.test_as_str() }?.to_ascii_lowercase());
        }
        out
    };
    let prefix_owned = match prefix_images_config {
        Some(arr) => {
            let slice = unsafe { arr.as_slice() };
            if slice.len() != 5 {
                return None;
            }
            let width_rstr = RString::from_value(slice[0])?;
            if !width_rstr.is_utf8_compatible_encoding() {
                return None;
            }
            let width = unsafe { width_rstr.test_as_str() }?.to_string();
            let app_host = extract_optional_utf8_string(slice[1])?;
            let asset_host = extract_optional_utf8_string(slice[2])?;
            let cloudflare_domain = extract_optional_utf8_string(slice[3])?;
            let cf_dir_rstr = RString::from_value(slice[4])?;
            if !cf_dir_rstr.is_utf8_compatible_encoding() {
                return None;
            }
            let cloudflare_directory = unsafe { cf_dir_rstr.test_as_str() }?.to_string();
            Some((
                width,
                app_host,
                asset_host,
                cloudflare_domain,
                cloudflare_directory,
            ))
        }
        None => None,
    };
    let labels_owned = match alert_labels {
        Some(arr) => Some(extract_alert_labels(arr)?),
        None => None,
    };

    let updated = {
        let text = unsafe { html.test_as_str() }?;
        let domain = unsafe { app_domain.test_as_str() }?;
        let action = unsafe { fullscreen_action_html.test_as_str() }?;
        let url_str = unsafe { base_url.test_as_str() }?;
        let prefix_cfg = prefix_owned
            .as_ref()
            .map(
                |(w, app_h, asset_h, cf_d, cf_dir)| forem_core::html::PrefixImagesConfig {
                    width: w.as_str(),
                    app_host: app_h.as_deref(),
                    asset_host: asset_h.as_deref(),
                    cloudflare_domain: cf_d.as_deref(),
                    cloudflare_directory: cf_dir.as_str(),
                },
            );
        let labels_ref = labels_owned.as_ref().map(|l| {
            [
                l[0].as_str(),
                l[1].as_str(),
                l[2].as_str(),
                l[3].as_str(),
                l[4].as_str(),
            ]
        });
        match forem_core::html::postprocess_rendered_html_full(
            text,
            domain,
            action,
            &usernames_vec,
            url_str,
            run_target_blank,
            normalize_document,
            prefix_cfg.as_ref(),
            labels_ref.as_ref(),
        )? {
            Cow::Borrowed(_) => None,
            Cow::Owned(updated) => Some(updated),
        }
    };
    Some(updated.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

#[allow(clippy::too_many_arguments)]
fn calendar_grid_days_html(
    grid_start_jd: Integer,
    grid_end_jd: Integer,
    display_month: Integer,
    event_day_jds: RArray,
    selected: bool,
    range_start_jd: Integer,
    range_end_jd: Integer,
    today_jd: Integer,
    base_path: RString,
    type_of: Option<RString>,
) -> Option<String> {
    let event_day_jds = extract_strict_i64_vec(event_day_jds)?;
    let selected_range = if selected {
        Some((range_start_jd.to_i64().ok()?, range_end_jd.to_i64().ok()?))
    } else {
        None
    };
    let (grid_start_jd, grid_end_jd) = (grid_start_jd.to_i64().ok()?, grid_end_jd.to_i64().ok()?);
    let display_month = u32::try_from(display_month.to_i64().ok()?).ok()?;
    let today_jd = today_jd.to_i64().ok()?;
    if !base_path.is_utf8_compatible_encoding()
        || type_of.is_some_and(|value| !value.is_utf8_compatible_encoding())
    {
        return None;
    }
    // SAFETY: Zero-copy `RString` borrows; `forem_core` never calls into Ruby, and the
    // borrows end before the owned `String` is returned.
    let grid = forem_core::calendar::CalendarGrid {
        grid_start_jd,
        grid_end_jd,
        display_month,
        event_day_jds: &event_day_jds,
        selected_range,
        today_jd,
        base_path: unsafe { base_path.as_slice() },
        type_of: type_of.as_ref().map(|value| unsafe { value.as_slice() }),
    };
    forem_core::calendar::build_calendar_grid_days_html(&grid)
}

fn extract_mentioned_usernames(ruby: &Ruby, html: RString) -> Option<RArray> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and all
    // Strings are owned before allocating the Ruby Array.
    let usernames = {
        let text = unsafe { html.test_as_str() }?;
        forem_core::html::extract_mentioned_usernames(text)?
    };
    let ary = ruby.ary_new_capa(usernames.len());
    for username in usernames {
        ary.push(ruby.str_new(&username)).ok()?;
    }
    Some(ary)
}

fn extract_enrichable_image_srcs(ruby: &Ruby, html: RString) -> Option<RArray> {
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby, and all
    // owned Strings are collected before allocating Ruby values.
    let srcs = {
        let text = unsafe { html.test_as_str() }?;
        forem_core::html::extract_enrichable_image_srcs(text)?
    };
    let ary = ruby.ary_new_capa(srcs.len());
    for src in srcs {
        match src {
            Some(s) => ary.push(ruby.str_new(&s)).ok()?,
            None => ary.push(ruby.qnil()).ok()?,
        }
    }
    Some(ary)
}

fn extract_dimension_value(val: Value) -> Option<String> {
    if val.is_nil() {
        return Some(String::new());
    }
    if let Some(rstr) = RString::from_value(val) {
        // SAFETY: `test_as_str()` borrows bytes only for the immediate `.to_owned()` copy.
        return unsafe { rstr.test_as_str() }.map(str::to_owned);
    }
    if let Ok(int_val) = i64::try_convert(val) {
        return Some(int_val.to_string());
    }
    None
}

fn enrich_html_image_attributes(
    ruby: &Ruby,
    html: RString,
    enrichments_ary: RArray,
) -> Option<RString> {
    // Read each handle from the live (GC-rooted) Ruby arrays by index instead of copying
    // `Value`s into Rust-heap vectors, so a compaction triggered by a conversion callback
    // can never leave a stale handle in use.
    let len = enrichments_ary.len();
    let mut enrichments: Vec<Option<forem_core::html::ImageEnrichment>> = Vec::with_capacity(len);
    let qtrue = ruby.qtrue().as_raw();
    let qfalse = ruby.qfalse().as_raw();

    for idx in 0..len {
        let item: Value = enrichments_ary.entry(isize::try_from(idx).ok()?).ok()?;
        if item.is_nil() {
            enrichments.push(None);
            continue;
        }
        let tuple = RArray::from_value(item)?;
        if tuple.len() != 3 {
            return None;
        }
        let width = extract_dimension_value(tuple.entry(0).ok()?)?;
        let height = extract_dimension_value(tuple.entry(1).ok()?)?;
        // Identity comparison against the `true`/`false` immediates (no Ruby `==` dispatch).
        let animated_raw = tuple.entry::<Value>(2).ok()?.as_raw();
        let animated = if animated_raw == qtrue {
            true
        } else if animated_raw == qfalse {
            false
        } else {
            return None;
        };
        enrichments.push(Some(forem_core::html::ImageEnrichment {
            width,
            height,
            animated,
        }));
    }

    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let owned_result: Option<String> = {
        let text = unsafe { html.test_as_str() }?;
        match forem_core::html::enrich_html_image_attributes(text, &enrichments)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(s) => Some(s),
        }
    };

    match owned_result {
        None => Some(html),
        Some(s) => Some(ruby.str_new(&s)),
    }
}

// Containers nested deeper than this are left to ActiveSupport (which recurses without limit).
const JSON_MAX_DEPTH: usize = 100;

fn json_quote(ruby: &Ruby, value: RString, escape_html: bool) -> Option<RString> {
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before the result String is allocated.
    let quoted = {
        let text = json_str(&value)?;
        forem_core::json::json_quote(text, escape_html)
    };
    Some(ruby.str_new(&quoted))
}

// Valid UTF-8 (or US-ASCII) contents of a `String`; anything else is left to Ruby.
fn json_str(value: &RString) -> Option<&str> {
    if !value.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Callers only use the borrow while walking the value, without calling back into
    // Ruby code or allocating Ruby objects, so the String cannot be mutated or moved.
    std::str::from_utf8(unsafe { value.as_slice() }).ok()
}

// Exact class identity check (`rb_class_of(value) == class`), rejecting subclasses and singleton classes.
fn is_instance_of(value: Value, class: magnus::RClass) -> bool {
    value.class().as_raw() == class.as_raw()
}

/// Writes a supported Ruby hash key into `w`, rejecting non-string keys when `string_keys_only` is true.
fn write_json_key<W: forem_core::json::JsonOutput>(
    ruby: &Ruby,
    w: &mut forem_core::json::JsonWriter<W>,
    key: Value,
    string_keys_only: bool,
) -> Option<()> {
    if let Some(symbol) = Symbol::from_value(key) {
        // ActiveSupport can collapse symbol/string key collisions during as_json.
        // The counting fast path accepts JSON object keys only.
        if string_keys_only {
            return None;
        }
        w.key(&symbol.name().ok()?);
    } else if is_instance_of(key, ruby.class_string()) {
        w.key(json_str(&RString::from_value(key)?)?);
    } else {
        // Integer, nil, and object keys are stringified by ActiveSupport via `to_s`.
        return None;
    }
    Some(())
}

const SMALL_INLINE_CAP: usize = 8;

/// Stack-first buffer for copying `(key, value)` handles out of a Ruby `Hash` without
/// heap-allocating a `Vec` for small hashes (<= 8 entries, e.g. message/block hashes).
enum SmallPairs {
    Inline {
        buf: [(Value, Value); SMALL_INLINE_CAP],
        len: usize,
    },
    Heap(Vec<(Value, Value)>),
}

impl SmallPairs {
    fn as_slice(&self) -> &[(Value, Value)] {
        match self {
            Self::Inline { buf, len } => &buf[..*len],
            Self::Heap(vec) => vec.as_slice(),
        }
    }
}

/// Stack-first buffer for copying `Value` handles out of a Ruby `Array` so no `as_slice()`
/// borrow is held across recursion or Ruby VM calls.
enum SmallValues {
    Inline {
        buf: [Value; SMALL_INLINE_CAP],
        len: usize,
    },
    Heap(Vec<Value>),
}

impl SmallValues {
    fn as_slice(&self) -> &[Value] {
        match self {
            Self::Inline { buf, len } => &buf[..*len],
            Self::Heap(vec) => vec.as_slice(),
        }
    }
}

fn collect_hash_pairs(ruby: &Ruby, hash: RHash) -> Option<SmallPairs> {
    let expected = hash.len();
    if expected <= SMALL_INLINE_CAP {
        let nil = ruby.qnil().as_value();
        let mut pairs = SmallPairs::Inline {
            buf: [(nil, nil); SMALL_INLINE_CAP],
            len: 0,
        };
        hash.foreach(|k: Value, v: Value| {
            match &mut pairs {
                SmallPairs::Inline { buf, len } if *len < SMALL_INLINE_CAP => {
                    buf[*len] = (k, v);
                    *len += 1;
                }
                SmallPairs::Inline { buf, len } => {
                    let mut vec = Vec::with_capacity(*len + 1);
                    vec.extend_from_slice(&buf[..*len]);
                    vec.push((k, v));
                    pairs = SmallPairs::Heap(vec);
                }
                SmallPairs::Heap(vec) => vec.push((k, v)),
            }
            Ok(ForEach::Continue)
        })
        .ok()?;
        Some(pairs)
    } else {
        let mut vec = Vec::with_capacity(expected);
        hash.foreach(|k: Value, v: Value| {
            vec.push((k, v));
            Ok(ForEach::Continue)
        })
        .ok()?;
        Some(SmallPairs::Heap(vec))
    }
}

fn collect_array_values(ruby: &Ruby, arr: RArray) -> SmallValues {
    // SAFETY: Copy handles into stack/heap buffer before releasing the slice borrow.
    let slice = unsafe { arr.as_slice() };
    if slice.len() <= SMALL_INLINE_CAP {
        let nil = ruby.qnil().as_value();
        let mut buf = [nil; SMALL_INLINE_CAP];
        buf[..slice.len()].copy_from_slice(slice);
        SmallValues::Inline {
            buf,
            len: slice.len(),
        }
    } else {
        SmallValues::Heap(slice.to_vec())
    }
}

/// Recursively traverses a supported Ruby value and writes or counts its JSON representation in `w`.
fn write_json_value<W: forem_core::json::JsonOutput>(
    ruby: &Ruby,
    w: &mut forem_core::json::JsonWriter<W>,
    value: Value,
    string_keys_only: bool,
) -> Option<()> {
    if value.is_nil() {
        w.null();
    } else if Qtrue::from_value(value).is_some() {
        w.bool(true);
    } else if Qfalse::from_value(value).is_some() {
        w.bool(false);
    } else if let Some(integer) = Integer::from_value(value) {
        w.int(integer.to_i64().ok()?);
    } else if let Some(symbol) = Symbol::from_value(value) {
        w.string(&symbol.name().ok()?);
    } else {
        if w.depth() >= JSON_MAX_DEPTH {
            return None;
        }
        if is_instance_of(value, ruby.class_string()) {
            w.string(json_str(&RString::from_value(value)?)?);
        } else if is_instance_of(value, ruby.class_hash()) {
            let hash = RHash::from_value(value)?;
            let pairs = collect_hash_pairs(ruby, hash)?;
            w.begin_object();
            for &(k, v) in pairs.as_slice() {
                write_json_key(ruby, w, k, string_keys_only)?;
                write_json_value(ruby, w, v, string_keys_only)?;
            }
            w.end_object();
        } else if is_instance_of(value, ruby.class_array()) {
            let items = collect_array_values(ruby, RArray::from_value(value)?);
            w.begin_array();
            for &item in items.as_slice() {
                write_json_value(ruby, w, item, string_keys_only)?;
            }
            w.end_array();
        } else {
            // Floats, Times, String/Hash subclasses, and other objects use Ruby's `as_json`.
            return None;
        }
    }
    Some(())
}

/// Encodes a supported Ruby value into a JSON `RString` matching ActiveSupport's `JSONGemEncoder`.
fn encode_json(ruby: &Ruby, value: Value, escape_html: bool) -> Option<RString> {
    // The walk only reads Strings, Symbols, and Integers in place (no Ruby allocations), so
    // nothing can run GC or mutate the tree until the finished buffer is copied out.
    let json = {
        let mut w = forem_core::json::JsonWriter::new(escape_html, 8192);
        write_json_value(ruby, &mut w, value, false)?;
        w.finish()
    };
    Some(ruby.str_new(&json))
}

/// Computes the exact encoded JSON byte size for a supported Ruby value without allocating a JSON buffer.
fn json_encoded_size(ruby: &Ruby, value: Value, escape_html: bool) -> Option<usize> {
    let mut w = forem_core::json::JsonWriter::counting(escape_html);
    write_json_value(ruby, &mut w, value, true)?;
    Some(w.finish().0)
}

/// Returns `true` when `hash` has `compare_by_identity` enabled (or if the check fails).
#[inline]
fn hash_is_compare_by_identity(hash: RHash, id_compare_by_identity: magnus::value::Id) -> bool {
    hash.funcall::<_, _, bool>(id_compare_by_identity, ())
        .unwrap_or(true)
}

/// Returns `true` when `hash` has a non-nil `default` value or `default_proc`.
/// Only called on missing-key paths so valid transcripts incur zero Ruby VM calls.
fn hash_has_default(hash: RHash) -> Option<bool> {
    let default_val: Value = hash.funcall("default", ()).ok()?;
    if !default_val.is_nil() {
        return Some(true);
    }
    let default_proc: Value = hash.funcall("default_proc", ()).ok()?;
    Some(!default_proc.is_nil())
}

/// Formats simple Ruby scalar values identically to Ruby string interpolation `"#{val}"`.
/// Returns `None` for complex types (Hash, Array, Float, custom objects, non-UTF-8 strings)
/// so the caller defers to Ruby.
fn format_simple_ruby_value(ruby: &Ruby, value: Value) -> Option<String> {
    if value.is_nil() {
        Some(String::new())
    } else if Qtrue::from_value(value).is_some() {
        Some("true".to_string())
    } else if Qfalse::from_value(value).is_some() {
        Some("false".to_string())
    } else if let Some(integer) = Integer::from_value(value) {
        Some(integer.to_i64().ok()?.to_string())
    } else if let Some(symbol) = Symbol::from_value(value) {
        Some(symbol.name().ok()?.to_string())
    } else if is_instance_of(value, ruby.class_string()) {
        Some(json_str(&RString::from_value(value)?)?.to_string())
    } else {
        None
    }
}

/// Checks whether a Ruby hash key is a plain UTF-8 String matching one of the known keys.
/// Returns `None` if the key is a String subclass or non-UTF-8 String (e.g. `ASCII-8BIT`)
/// so the caller defers to Ruby.
#[derive(Copy, Clone, Eq, PartialEq)]
enum SessionKey {
    Messages,
    Metadata,
    Role,
    Content,
    Type,
    Other,
}

fn classify_utf8_key(ruby: &Ruby, key: Value) -> Option<SessionKey> {
    if let Some(rstr) = RString::from_value(key) {
        if !is_instance_of(key, ruby.class_string()) || !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        // SAFETY: Slice is only inspected within this function before returning an enum.
        let s = std::str::from_utf8(unsafe { rstr.as_slice() }).ok()?;
        Some(match s {
            "messages" => SessionKey::Messages,
            "metadata" => SessionKey::Metadata,
            "role" => SessionKey::Role,
            "content" => SessionKey::Content,
            "type" => SessionKey::Type,
            _ => SessionKey::Other,
        })
    } else {
        Some(SessionKey::Other)
    }
}

/// Validates content blocks for message `msg_index` and, when `count_size` is active,
/// simultaneously counts their encoded JSON bytes into `w`.
/// Returns `None` to defer the whole validation to Ruby, or `Some(size_still_supported)`.
fn validate_and_count_content_blocks<W: forem_core::json::JsonOutput>(
    ruby: &Ruby,
    id_compare_by_identity: magnus::value::Id,
    msg_index: usize,
    content_arr: RArray,
    errors: &mut Vec<String>,
    w: &mut forem_core::json::JsonWriter<W>,
    mut count_size: bool,
) -> Option<bool> {
    let blocks = collect_array_values(ruby, content_arr);
    if count_size {
        if w.depth() >= JSON_MAX_DEPTH {
            count_size = false;
        } else {
            w.begin_array();
        }
    }

    for (bi, &block_val) in blocks.as_slice().iter().enumerate() {
        if errors.len() >= forem_core::transcript::MAX_VALIDATION_ERRORS {
            break;
        }

        if RHash::from_value(block_val).is_none() {
            errors.push(forem_core::transcript::format_invalid_block_type_error(
                msg_index,
                bi,
                "non-object",
            ));
            count_size = false;
            continue;
        }
        if !is_instance_of(block_val, ruby.class_hash()) {
            return None;
        }

        let block_hash = RHash::from_value(block_val)?;
        if hash_is_compare_by_identity(block_hash, id_compare_by_identity) {
            return None;
        }
        let block_pairs = collect_hash_pairs(ruby, block_hash)?;

        let mut found_type: Option<Value> = None;
        for &(bk, bv) in block_pairs.as_slice() {
            if classify_utf8_key(ruby, bk)? == SessionKey::Type {
                found_type = Some(bv);
                break;
            }
        }
        let type_val = match found_type {
            Some(v) => v,
            None => {
                if hash_has_default(block_hash)? {
                    return None;
                }
                ruby.qnil().as_value()
            }
        };

        let type_valid = if let Some(rstr) = RString::from_value(type_val) {
            if !is_instance_of(type_val, ruby.class_string()) || !rstr.is_utf8_compatible_encoding()
            {
                return None;
            }
            let s = std::str::from_utf8(unsafe { rstr.as_slice() }).ok()?;
            forem_core::transcript::is_valid_block_type(s)
        } else {
            false
        };

        if !type_valid {
            let formatted = format_simple_ruby_value(ruby, type_val)?;
            errors.push(forem_core::transcript::format_invalid_block_type_error(
                msg_index, bi, &formatted,
            ));
            count_size = false;
            continue;
        }

        if count_size {
            if w.depth() >= JSON_MAX_DEPTH {
                count_size = false;
            } else {
                w.begin_object();
                for &(bk, bv) in block_pairs.as_slice() {
                    if write_json_key(ruby, w, bk, true).is_none()
                        || write_json_value(ruby, w, bv, true).is_none()
                    {
                        count_size = false;
                        break;
                    }
                }
                if count_size {
                    w.end_object();
                }
            }
        }
    }

    if count_size {
        w.end_array();
    }
    Some(count_size)
}

/// Single-pass validator + streaming JSON byte-size counter for
/// `AgentSessionParsers::NormalizedDataValidator`.
///
/// Returns:
/// - `RArray` of error strings (`[]` when valid and within `max_json_size`),
/// - `:needs_legacy_size` when structure and messages are valid but JSON byte-size
///   counting encountered an out-of-domain value (Float, Time, Symbol key, invalid UTF-8, etc.),
/// - `nil` to defer full validation to Ruby (Hash/Array subclasses, singleton classes such as
///   RSpec stubs, hashes with `default`/`default_proc` on missing keys, or complex error values).
fn validate_agent_session_data(
    ruby: &Ruby,
    data: Value,
    max_messages: usize,
    max_json_size: usize,
    escape_html: bool,
    check_size: bool,
) -> Value {
    // 1. Top-level Hash check.
    if RHash::from_value(data).is_none() {
        return ruby
            .ary_from_vec(vec![forem_core::transcript::ERR_NON_OBJECT])
            .as_value();
    }
    if !is_instance_of(data, ruby.class_hash()) {
        return ruby.qnil().as_value();
    }

    let Some(top_hash) = RHash::from_value(data) else {
        return ruby.qnil().as_value();
    };
    let id_compare_by_identity = ruby.intern("compare_by_identity?");
    if hash_is_compare_by_identity(top_hash, id_compare_by_identity) {
        return ruby.qnil().as_value();
    }
    let Some(top_pairs) = collect_hash_pairs(ruby, top_hash) else {
        return ruby.qnil().as_value();
    };

    // 2. Structure validation (exact precedence: missing messages -> messages not array -> metadata not hash).
    let mut messages_val: Option<Value> = None;
    let mut metadata_val: Option<Value> = None;
    for &(k, v) in top_pairs.as_slice() {
        let Some(key_kind) = classify_utf8_key(ruby, k) else {
            return ruby.qnil().as_value();
        };
        match key_kind {
            SessionKey::Messages => messages_val = Some(v),
            SessionKey::Metadata => metadata_val = Some(v),
            _ => {}
        }
    }

    let Some(messages_val) = messages_val else {
        return ruby
            .ary_from_vec(vec![forem_core::transcript::ERR_MISSING_MESSAGES])
            .as_value();
    };

    if RArray::from_value(messages_val).is_none() {
        return ruby
            .ary_from_vec(vec![forem_core::transcript::ERR_MESSAGES_NOT_ARRAY])
            .as_value();
    }
    if !is_instance_of(messages_val, ruby.class_array()) {
        return ruby.qnil().as_value();
    }

    match metadata_val {
        Some(mv) if !mv.is_nil() => {
            if RHash::from_value(mv).is_none() {
                return ruby
                    .ary_from_vec(vec![forem_core::transcript::ERR_METADATA_NOT_OBJECT])
                    .as_value();
            }
            if !is_instance_of(mv, ruby.class_hash()) {
                return ruby.qnil().as_value();
            }
        }
        Some(_) => {}
        None => match hash_has_default(top_hash) {
            Some(false) => {}
            _ => return ruby.qnil().as_value(),
        },
    }

    let Some(messages_arr) = RArray::from_value(messages_val) else {
        return ruby.qnil().as_value();
    };
    if messages_arr.len() > max_messages {
        return ruby
            .ary_from_vec(vec![
                forem_core::transcript::format_too_many_messages_error(max_messages),
            ])
            .as_value();
    }

    // 3. Single fused pass over top-level entries: validate messages/blocks + count JSON bytes.
    let mut errors: Vec<String> = Vec::new();
    let mut size_supported = check_size;
    let mut w = forem_core::json::JsonWriter::counting(escape_html);
    if size_supported {
        w.begin_object();
    }

    for &(k, v) in top_pairs.as_slice() {
        let Some(key_kind) = classify_utf8_key(ruby, k) else {
            return ruby.qnil().as_value();
        };
        let is_messages_key = key_kind == SessionKey::Messages;

        if size_supported && errors.is_empty() && write_json_key(ruby, &mut w, k, true).is_none() {
            size_supported = false;
        }

        if is_messages_key {
            let messages = collect_array_values(ruby, messages_arr);
            if size_supported && errors.is_empty() {
                w.begin_array();
            }

            for (i, &msg_val) in messages.as_slice().iter().enumerate() {
                if errors.len() >= forem_core::transcript::MAX_VALIDATION_ERRORS {
                    break;
                }

                if RHash::from_value(msg_val).is_none() {
                    errors.push(forem_core::transcript::format_message_not_object_error(i));
                    size_supported = false;
                    continue;
                }
                if !is_instance_of(msg_val, ruby.class_hash()) {
                    return ruby.qnil().as_value();
                }

                let Some(msg_hash) = RHash::from_value(msg_val) else {
                    return ruby.qnil().as_value();
                };
                if hash_is_compare_by_identity(msg_hash, id_compare_by_identity) {
                    return ruby.qnil().as_value();
                }
                let Some(msg_pairs) = collect_hash_pairs(ruby, msg_hash) else {
                    return ruby.qnil().as_value();
                };

                let mut found_role: Option<Value> = None;
                let mut found_content: Option<Value> = None;
                for &(mk, mv) in msg_pairs.as_slice() {
                    let Some(mkey) = classify_utf8_key(ruby, mk) else {
                        return ruby.qnil().as_value();
                    };
                    match mkey {
                        SessionKey::Role => found_role = Some(mv),
                        SessionKey::Content => found_content = Some(mv),
                        _ => {}
                    }
                }

                let role_val = match found_role {
                    Some(rv) => rv,
                    None => match hash_has_default(msg_hash) {
                        Some(false) => ruby.qnil().as_value(),
                        _ => return ruby.qnil().as_value(),
                    },
                };

                let role_valid = if let Some(rstr) = RString::from_value(role_val) {
                    if !is_instance_of(role_val, ruby.class_string())
                        || !rstr.is_utf8_compatible_encoding()
                    {
                        return ruby.qnil().as_value();
                    }
                    let Ok(s) = std::str::from_utf8(unsafe { rstr.as_slice() }) else {
                        return ruby.qnil().as_value();
                    };
                    forem_core::transcript::is_valid_message_role(s)
                } else {
                    false
                };

                if !role_valid {
                    let Some(formatted) = format_simple_ruby_value(ruby, role_val) else {
                        return ruby.qnil().as_value();
                    };
                    errors.push(forem_core::transcript::format_invalid_role_error(
                        i, &formatted,
                    ));
                    size_supported = false;
                }

                let content_val = match found_content {
                    Some(cv) => cv,
                    None => match hash_has_default(msg_hash) {
                        Some(false) => ruby.qnil().as_value(),
                        _ => return ruby.qnil().as_value(),
                    },
                };

                if RArray::from_value(content_val).is_none() {
                    errors.push(forem_core::transcript::format_missing_content_array_error(
                        i,
                    ));
                    size_supported = false;
                    continue;
                }
                if !is_instance_of(content_val, ruby.class_array()) {
                    return ruby.qnil().as_value();
                }
                let Some(content_arr) = RArray::from_value(content_val) else {
                    return ruby.qnil().as_value();
                };

                if size_supported && errors.is_empty() {
                    if w.depth() >= JSON_MAX_DEPTH {
                        size_supported = false;
                        let Some(_) = validate_and_count_content_blocks(
                            ruby,
                            id_compare_by_identity,
                            i,
                            content_arr,
                            &mut errors,
                            &mut w,
                            false,
                        ) else {
                            return ruby.qnil().as_value();
                        };
                    } else {
                        w.begin_object();
                        for &(mk, mv) in msg_pairs.as_slice() {
                            let Some(mkey) = classify_utf8_key(ruby, mk) else {
                                return ruby.qnil().as_value();
                            };
                            if size_supported
                                && errors.is_empty()
                                && write_json_key(ruby, &mut w, mk, true).is_none()
                            {
                                size_supported = false;
                            }
                            if mkey == SessionKey::Content {
                                let count_now = size_supported && errors.is_empty();
                                let Some(still_ok) = validate_and_count_content_blocks(
                                    ruby,
                                    id_compare_by_identity,
                                    i,
                                    content_arr,
                                    &mut errors,
                                    &mut w,
                                    count_now,
                                ) else {
                                    return ruby.qnil().as_value();
                                };
                                if !still_ok {
                                    size_supported = false;
                                }
                            } else if size_supported
                                && errors.is_empty()
                                && write_json_value(ruby, &mut w, mv, true).is_none()
                            {
                                size_supported = false;
                            }
                        }
                        if size_supported && errors.is_empty() {
                            w.end_object();
                        }
                    }
                } else {
                    let Some(_) = validate_and_count_content_blocks(
                        ruby,
                        id_compare_by_identity,
                        i,
                        content_arr,
                        &mut errors,
                        &mut w,
                        false,
                    ) else {
                        return ruby.qnil().as_value();
                    };
                }
            }

            if size_supported && errors.is_empty() {
                w.end_array();
            }
        } else if size_supported
            && errors.is_empty()
            && write_json_value(ruby, &mut w, v, true).is_none()
        {
            size_supported = false;
        }
    }

    if size_supported && errors.is_empty() {
        w.end_object();
    }

    if !errors.is_empty() {
        return ruby.ary_from_vec(errors).as_value();
    }
    if !check_size {
        return ruby.ary_new().as_value();
    }
    if !size_supported {
        return ruby.sym_new("needs_legacy_size").as_value();
    }

    let json_size = w.finish().0;
    if json_size > max_json_size {
        ruby.ary_from_vec(vec![forem_core::transcript::format_too_large_error(
            json_size,
            max_json_size,
        )])
        .as_value()
    } else {
        ruby.ary_new().as_value()
    }
}

fn truncate_feed_xml_items(ruby: &Ruby, xml: RString, max_items: usize) -> Option<RString> {
    if !xml.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let truncated = {
        let text = unsafe { xml.test_as_str() }?;
        match forem_core::feed::truncate_feed_xml_items(text, max_items) {
            Cow::Borrowed(_) => None,
            Cow::Owned(truncated) => Some(truncated),
        }
    };
    Some(truncated.map_or(xml, |s| ruby.str_new(&s)))
}

fn feed_html_content(content: RString) -> Option<bool> {
    if !content.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let text = unsafe { content.test_as_str() }?;
    Some(forem_core::feed::feed_html_content(text))
}

fn postprocess_feed_markdown(ruby: &Ruby, content: RString) -> Option<RString> {
    if !content.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before we allocate any Ruby objects.
    let processed = {
        let text = unsafe { content.test_as_str() }?;
        match forem_core::feed::postprocess_feed_markdown(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(processed) => Some(processed),
        }
    };
    Some(processed.map_or_else(|| RString::new_shared(content), |s| ruby.str_new(&s)))
}

fn resolve_feed_markdown_images(
    ruby: &Ruby,
    content: RString,
    base_url: RString,
    feed_source_url: RString,
) -> Option<RString> {
    if !content.is_utf8_compatible_encoding()
        || !base_url.is_utf8_compatible_encoding()
        || !feed_source_url.is_utf8_compatible_encoding()
    {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrows; `forem_core` never calls into Ruby, and all
    // borrows end before we allocate any Ruby objects.
    let resolved = {
        let text = unsafe { content.test_as_str() }?;
        let base = unsafe { base_url.test_as_str() }?;
        let source = unsafe { feed_source_url.test_as_str() }?;
        match forem_core::feed::resolve_feed_markdown_images(text, base, source)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(resolved) => Some(resolved),
        }
    };
    Some(resolved.map_or_else(|| RString::new_shared(content), |s| ruby.str_new(&s)))
}

fn format_feed_tags(categories: RArray) -> Option<String> {
    // SAFETY: Borrow `categories` slice in-place without calling into Ruby.
    let cats: Vec<String> = {
        let slice = unsafe { categories.as_slice() };
        let take = slice.len().min(4);
        let mut out = Vec::with_capacity(take);
        for &val in &slice[..take] {
            let rstr = RString::from_value(val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            out.push(unsafe { rstr.test_as_str() }?.to_owned());
        }
        out
    };
    forem_core::feed::format_feed_tags(&cats)
}

fn extract_feed_author(ruby: &Ruby, author_string: RString) -> Option<RArray> {
    if !author_string.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before allocating the Ruby Array.
    let (email, name) = {
        let text = unsafe { author_string.test_as_str() }?;
        forem_core::feed::extract_feed_author(text)?
    };
    let ary = ruby.ary_new_capa(2);
    match email {
        Some(e) => ary.push(ruby.str_new(&e)).ok()?,
        None => ary.push(ruby.qnil()).ok()?,
    }
    ary.push(ruby.str_new(&name)).ok()?;
    Some(ary)
}

fn sanitize_feed_error(message: RString) -> Option<String> {
    if !message.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Same zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let text = unsafe { message.test_as_str() }?;
    Some(forem_core::feed::sanitize_feed_error(text))
}

fn verify_authenticity_token(
    ruby: &Ruby,
    encoded_masked: RString,
    encoded_real: RString,
    action_path: Option<RString>,
    request_method: Option<RString>,
) -> Option<bool> {
    if !is_ascii_compatible_host(ruby, encoded_masked)
        || !is_ascii_compatible_host(ruby, encoded_real)
    {
        return None;
    }
    if let Some(p) = action_path {
        if !is_ascii_compatible_host(ruby, p) {
            return None;
        }
    }
    if let Some(m) = request_method {
        if !is_ascii_compatible_host(ruby, m) {
            return None;
        }
    }
    // SAFETY: Zero-copy `RString` slice borrows; `forem_core` never calls into Ruby.
    unsafe {
        forem_core::metal::verify_authenticity_token(
            encoded_masked.as_slice(),
            encoded_real.as_slice(),
            action_path.as_ref().map(|p| p.as_slice()),
            request_method.as_ref().map(|m| m.as_slice()),
        )
    }
}

fn verify_hs256_jwt(ruby: &Ruby, token: RString, secret: RString, now_sec: i64) -> Value {
    if !is_ascii_compatible_host(ruby, token) || !is_ascii_compatible_host(ruby, secret) {
        return ruby.qnil().as_value();
    }
    // SAFETY: Zero-copy `RString` slice borrows; `forem_core` never calls into Ruby, and
    // the borrows end before allocating the Ruby Hash.
    let outcome = unsafe {
        forem_core::metal::verify_hs256_jwt(token.as_slice(), secret.as_slice(), now_sec)
    };
    match outcome {
        forem_core::metal::JwtVerifyOutcome::Invalid => ruby.qfalse().as_value(),
        forem_core::metal::JwtVerifyOutcome::DeferToRuby => ruby.qnil().as_value(),
        forem_core::metal::JwtVerifyOutcome::Valid(claims) => {
            let hash = ruby.hash_new_capa(claims.len());
            for (k, v) in claims {
                let key_val = ruby.str_new(&k);
                let val_obj = match v {
                    forem_core::metal::JwtClaimValue::Int(n) => ruby.integer_from_i64(n).as_value(),
                    forem_core::metal::JwtClaimValue::Str(s) => ruby.str_new(&s).as_value(),
                    forem_core::metal::JwtClaimValue::Bool(true) => ruby.qtrue().as_value(),
                    forem_core::metal::JwtClaimValue::Bool(false) => ruby.qfalse().as_value(),
                    forem_core::metal::JwtClaimValue::Null => ruby.qnil().as_value(),
                };
                if hash.aset(key_val, val_obj).is_err() {
                    return ruby.qnil().as_value();
                }
            }
            hash.as_value()
        }
    }
}

fn cast_ar_bigint_value(ruby: &Ruby, val: Value) -> forem_core::metal::ActiveRecordIntCast {
    use forem_core::metal::ActiveRecordIntCast;
    if val.is_nil() {
        return ActiveRecordIntCast::Null;
    }
    if let Some(int) = Integer::from_value(val) {
        return match int.to_i64() {
            Ok(n) => ActiveRecordIntCast::Value(n),
            Err(_) => ActiveRecordIntCast::DeferToRuby,
        };
    }
    if let Some(rstr) = RString::from_value(val) {
        if !is_ascii_compatible_host(ruby, rstr) {
            return ActiveRecordIntCast::DeferToRuby;
        }
        // SAFETY: Zero-copy `RString` slice borrow; `forem_core` never touches the Ruby VM.
        return forem_core::metal::cast_active_record_bigint_bytes(unsafe { rstr.as_slice() });
    }
    if let Some(fl) = Float::from_value(val) {
        let f = fl.to_f64();
        if f.is_finite() && f >= (i64::MIN as f64) && f < (i64::MAX as f64) {
            return ActiveRecordIntCast::Value(f as i64);
        }
        return ActiveRecordIntCast::DeferToRuby;
    }
    if Qtrue::from_value(val).is_some() {
        return ActiveRecordIntCast::Value(1);
    }
    if Qfalse::from_value(val).is_some() {
        return ActiveRecordIntCast::Value(0);
    }
    if RArray::from_value(val).is_some()
        || RHash::from_value(val).is_some()
        || Symbol::from_value(val).is_some()
    {
        return ActiveRecordIntCast::Null;
    }
    ActiveRecordIntCast::DeferToRuby
}

#[allow(clippy::too_many_arguments)]
fn billboard_event_update_sql(
    ruby: &Ruby,
    id: Value,
    user_id: Value,
    seconds: i64,
    now_sec: i64,
    now_usec: u32,
    cutoff_sec: i64,
    cutoff_usec: u32,
) -> Value {
    use forem_core::metal::ActiveRecordIntCast;
    let event_id = match cast_ar_bigint_value(ruby, id) {
        ActiveRecordIntCast::Null => return ruby.to_symbol("invalid").as_value(),
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => v,
    };
    let uid = match cast_ar_bigint_value(ruby, user_id) {
        ActiveRecordIntCast::Null => None,
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => Some(v),
    };
    match forem_core::metal::billboard_event_update_sql(
        event_id,
        uid,
        seconds,
        now_sec,
        now_usec,
        cutoff_sec,
        cutoff_usec,
    ) {
        Some(sql) => ruby.str_new(&sql).as_value(),
        None => ruby.qnil().as_value(),
    }
}

fn extract_optional_header_utf8_string(ruby: &Ruby, val: Value) -> Option<Option<String>> {
    if val.is_nil() {
        return Some(None);
    }
    let s = RString::from_value(val)?;
    if !is_ascii_compatible_host(ruby, s) {
        return None;
    }
    // SAFETY: Copy out short header bytes before any Ruby allocation.
    std::str::from_utf8(unsafe { s.as_slice() })
        .ok()
        .map(|t| Some(t.to_owned()))
}

fn billboard_event_insert_sql(ruby: &Ruby, args: RArray) -> Value {
    use forem_core::metal::{
        ActiveRecordIntCast, BillboardEventInsert, BillboardEventInsertOutcome,
    };
    let items: Vec<Value> = unsafe { args.as_slice() }.to_vec();
    if items.len() != 12 {
        return ruby.qnil().as_value();
    }

    let display_ad_id = match cast_ar_bigint_value(ruby, items[0]) {
        ActiveRecordIntCast::Null => return ruby.to_symbol("invalid").as_value(),
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => v,
    };

    let category = match extract_optional_utf8_string(items[1]) {
        Some(Some(s)) => s,
        Some(None) => return ruby.to_symbol("invalid").as_value(),
        None => return ruby.qnil().as_value(),
    };
    let context_type = match extract_optional_utf8_string(items[2]) {
        Some(Some(s)) => s,
        Some(None) => return ruby.to_symbol("invalid").as_value(),
        None => return ruby.qnil().as_value(),
    };

    let user_id = match cast_ar_bigint_value(ruby, items[3]) {
        ActiveRecordIntCast::Null => None,
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => Some(v),
    };
    let article_id = match cast_ar_bigint_value(ruby, items[4]) {
        ActiveRecordIntCast::Null => None,
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => match i32::try_from(v) {
            Ok(i) => Some(i),
            Err(_) => return ruby.qnil().as_value(),
        },
    };

    let Some(geolocation) = extract_optional_header_utf8_string(ruby, items[5]) else {
        return ruby.qnil().as_value();
    };
    let Some(user_agent) = extract_optional_header_utf8_string(ruby, items[6]) else {
        return ruby.qnil().as_value();
    };

    let counts_for = match cast_ar_bigint_value(ruby, items[7]) {
        ActiveRecordIntCast::Null => 1,
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => match i32::try_from(v) {
            Ok(i) => i,
            Err(_) => return ruby.qnil().as_value(),
        },
    };
    let seconds_visible = match cast_ar_bigint_value(ruby, items[8]) {
        ActiveRecordIntCast::Null => 10,
        ActiveRecordIntCast::DeferToRuby => return ruby.qnil().as_value(),
        ActiveRecordIntCast::Value(v) => match i32::try_from(v) {
            Ok(i) => i,
            Err(_) => return ruby.qnil().as_value(),
        },
    };

    let Some(now_sec) = Integer::from_value(items[9]).and_then(|i| i.to_i64().ok()) else {
        return ruby.qnil().as_value();
    };
    let Some(now_usec) = Integer::from_value(items[10]).and_then(|i| i.to_u32().ok()) else {
        return ruby.qnil().as_value();
    };
    let verify_billboard_exists = Qtrue::from_value(items[11]).is_some();

    let outcome = forem_core::metal::billboard_event_insert_sql(&BillboardEventInsert {
        display_ad_id,
        category: &category,
        context_type: &context_type,
        user_id,
        article_id,
        geolocation: geolocation.as_deref(),
        user_agent: user_agent.as_deref(),
        counts_for,
        seconds_visible,
        now_sec,
        now_usec,
        verify_billboard_exists,
    });

    match outcome {
        BillboardEventInsertOutcome::Sql(sql) => ruby.str_new(&sql).as_value(),
        BillboardEventInsertOutcome::Invalid => ruby.to_symbol("invalid").as_value(),
        BillboardEventInsertOutcome::DeferToRuby => ruby.qnil().as_value(),
    }
}

fn origin_in_comma_list(ruby: &Ruby, origin: RString, raw_list: RString) -> Option<bool> {
    if !is_ascii_compatible_host(ruby, origin) || !is_ascii_compatible_host(ruby, raw_list) {
        return None;
    }
    // SAFETY: Zero-copy `RString` slice borrows; `forem_core` never calls into Ruby.
    unsafe {
        Some(forem_core::metal::origin_in_comma_list(
            origin.as_slice(),
            raw_list.as_slice(),
        ))
    }
}

fn valid_uuid(ruby: &Ruby, value: RString) -> Option<bool> {
    if !is_ascii_compatible_host(ruby, value) {
        return None;
    }
    // SAFETY: Zero-copy `RString` slice borrow; `forem_core` never calls into Ruby.
    unsafe { Some(forem_core::metal::is_valid_uuid(value.as_slice())) }
}

fn feed_events_advisory_lock_key(user_id: i64) -> i64 {
    forem_core::metal::feed_events_advisory_lock_key(user_id)
}

fn valid_request_origin(
    ruby: &Ruby,
    referer: Value,
    origin: Value,
    base_url: Value,
    request_host: Value,
    request_port: Value,
) -> Value {
    use forem_core::metal::OriginValidation;

    let extract_ascii_bytes = |v: Value| -> Result<Option<Vec<u8>>, ()> {
        if v.is_nil() {
            return Ok(None);
        }
        let s = RString::from_value(v).ok_or(())?;
        if !is_ascii_compatible_host(ruby, s) {
            return Err(());
        }
        // SAFETY: Copy out short header bytes so no borrow spans across Ruby calls.
        Ok(Some(unsafe { s.as_slice().to_vec() }))
    };

    let ref_bytes = match extract_ascii_bytes(referer) {
        Ok(v) => v,
        Err(()) => return ruby.qnil().as_value(),
    };
    let orig_bytes = match extract_ascii_bytes(origin) {
        Ok(v) => v,
        Err(()) => return ruby.qnil().as_value(),
    };
    let base_bytes = match extract_ascii_bytes(base_url) {
        Ok(v) => v,
        Err(()) => return ruby.qnil().as_value(),
    };
    let host_bytes = match extract_ascii_bytes(request_host) {
        Ok(v) => v,
        Err(()) => return ruby.qnil().as_value(),
    };
    let Some(port_val) = extract_optional_i64(request_port) else {
        return ruby.qnil().as_value();
    };

    match forem_core::metal::valid_request_origin(
        ref_bytes.as_deref(),
        orig_bytes.as_deref(),
        base_bytes.as_deref(),
        host_bytes.as_deref(),
        port_val,
    ) {
        Some(OriginValidation::Valid) => ruby.qtrue().as_value(),
        Some(OriginValidation::Invalid) => ruby.qfalse().as_value(),
        Some(OriginValidation::NullOrigin) => ruby.to_symbol("null_origin").as_value(),
        None => ruby.qnil().as_value(),
    }
}

fn extract_referrer_domain_and_path(ruby: &Ruby, referrer: RString) -> Value {
    if !is_ascii_compatible_host(ruby, referrer) {
        return ruby.qnil().as_value();
    }
    // SAFETY: `referrer` is not mutated during `extract_referrer_domain_and_path`.
    let outcome =
        unsafe { forem_core::metal::extract_referrer_domain_and_path(referrer.as_slice()) };
    match outcome {
        Some((domain, path)) => {
            let arr = ruby.ary_new_capa(2);
            let dom_val = match domain {
                Some(d) => ruby.str_new(&d).as_value(),
                None => ruby.qnil().as_value(),
            };
            let _ = arr.push(dom_val);
            let _ = arr.push(ruby.str_new(&path));
            arr.as_value()
        }
        None => ruby.qnil().as_value(),
    }
}

fn match_metal_telemetry_route(ruby: &Ruby, method: RString, path: RString) -> Value {
    use forem_core::metal::MetalTelemetryRoute;

    if !is_ascii_compatible_host(ruby, method) || !is_ascii_compatible_host(ruby, path) {
        return ruby.qnil().as_value();
    }
    // SAFETY: Copy result before allocating Ruby symbols/strings.
    let matched = unsafe {
        forem_core::metal::match_metal_telemetry_route(method.as_slice(), path.as_slice()).map(
            |route| match route {
                MetalTelemetryRoute::BillboardUpdate(id) => (0u8, Some(id.to_owned())),
                MetalTelemetryRoute::BillboardCreate => (1u8, None),
                MetalTelemetryRoute::PageViewUpdate(id) => (2u8, Some(id.to_owned())),
                MetalTelemetryRoute::PageViewCreate => (3u8, None),
                MetalTelemetryRoute::GaEventCreate => (4u8, None),
                MetalTelemetryRoute::FeedEventsCreate => (5u8, None),
                MetalTelemetryRoute::FeedConfigVisitsCreate => (6u8, None),
            },
        )
    };
    match matched {
        Some((kind, id_opt)) => {
            let sym_name = match kind {
                0 => "billboard_update",
                1 => "billboard_create",
                2 => "page_view_update",
                3 => "page_view_create",
                4 => "ga_event_create",
                5 => "feed_events_create",
                _ => "feed_config_visits_create",
            };
            let arr = ruby.ary_new_capa(2);
            let _ = arr.push(ruby.to_symbol(sym_name));
            match id_opt {
                Some(id) => {
                    let _ = arr.push(ruby.str_new(&id));
                }
                None => {
                    let _ = arr.push(ruby.qnil());
                }
            }
            arr.as_value()
        }
        None => ruby.qnil().as_value(),
    }
}

fn extract_ga_event_params(
    ruby: &Ruby,
    json_body: RString,
    app_url_val: Value,
    user_id_val: Value,
) -> Value {
    use forem_core::metal::GaEventParseOutcome;

    if !is_ascii_compatible_host(ruby, json_body) {
        return ruby.qnil().as_value();
    }
    let Some(user_id) = extract_optional_i64(user_id_val) else {
        return ruby.qnil().as_value();
    };
    let Some(app_url) = extract_optional_header_utf8_string(ruby, app_url_val) else {
        return ruby.qnil().as_value();
    };

    // SAFETY: `json_body` is not mutated during `parse_ga_event_json`.
    let outcome =
        unsafe { forem_core::metal::parse_ga_event_json(json_body.as_slice(), app_url.as_deref()) };

    match outcome {
        GaEventParseOutcome::Parsed(fields) => {
            let hash = ruby.hash_new_capa(11);
            let set_opt_str = |k: &str, opt: Option<String>| {
                let v = match opt {
                    Some(s) => ruby.str_new(&s).as_value(),
                    None => ruby.qnil().as_value(),
                };
                let _ = hash.aset(ruby.str_new(k), v);
            };
            set_opt_str("page_title", fields.page_title);
            set_opt_str("page_location", fields.page_location);
            set_opt_str("page_path", fields.page_path);
            let uid_val = match user_id {
                Some(id) => ruby.into_value(id),
                None => ruby.qnil().as_value(),
            };
            let _ = hash.aset(ruby.str_new("user_id"), uid_val);
            set_opt_str("user_language", fields.user_language);
            set_opt_str("referrer", fields.referrer);
            set_opt_str("user_agent", fields.user_agent);
            set_opt_str("viewport_size", fields.viewport_size);
            set_opt_str("screen_resolution", fields.screen_resolution);
            set_opt_str("document_encoding", fields.document_encoding);
            let _ = hash.aset(ruby.str_new("data_source"), ruby.str_new("web"));
            hash.as_value()
        }
        GaEventParseOutcome::InvalidJson => ruby.to_symbol("invalid").as_value(),
        GaEventParseOutcome::DeferToRuby => ruby.qnil().as_value(),
    }
}

#[derive(Default)]
struct RawFeedEventEntry {
    article_id: Option<i64>,
    user_id: Option<i64>,
    article_position: Option<i64>,
    category: Option<Vec<u8>>,
    context_type: Option<Vec<u8>>,
    feed_config_id: Option<i64>,
    event_id: Option<Vec<u8>>,
    invalid: bool,
    defer: bool,
}

fn extract_hash_key_name(ruby: &Ruby, key: Value) -> Option<Vec<u8>> {
    if let Some(rstr) = RString::from_value(key) {
        if !is_ascii_compatible_host(ruby, rstr) {
            return None;
        }
        return Some(unsafe { rstr.as_slice().to_vec() });
    }
    if let Some(sym) = Symbol::from_value(key) {
        let name = sym.name().ok()?;
        return Some(name.as_bytes().to_vec());
    }
    None
}

fn extract_strict_i64_field(ruby: &Ruby, val: Value) -> Result<Option<i64>, bool> {
    if val.is_nil() {
        return Ok(None);
    }
    if let Some(int) = Integer::from_value(val) {
        return int.to_i64().map(Some).map_err(|_| true);
    }
    if let Some(rstr) = RString::from_value(val) {
        if !is_ascii_compatible_host(ruby, rstr) {
            return Err(true);
        }
        let parsed = unsafe { forem_core::metal::parse_strict_integer_i64(rstr.as_slice()) };
        return parsed.map(Some).ok_or(false);
    }
    Err(Float::from_value(val).is_none())
}

fn extract_name_bytes(ruby: &Ruby, val: Value, allow_symbol: bool) -> Result<Option<Vec<u8>>, ()> {
    if val.is_nil() {
        return Ok(None);
    }
    if let Some(rstr) = RString::from_value(val) {
        if !is_ascii_compatible_host(ruby, rstr) {
            return Err(());
        }
        return Ok(Some(unsafe { rstr.as_slice().to_vec() }));
    }
    if allow_symbol {
        if let Some(sym) = Symbol::from_value(val) {
            let name = sym.name().map_err(|_| ())?;
            return Ok(Some(name.as_bytes().to_vec()));
        }
    }
    Err(())
}

fn validate_and_normalize_feed_events(ruby: &Ruby, events_arr: RArray) -> Option<RArray> {
    use forem_core::metal::{validate_feed_event_fields, ValidatedFeedEvent};
    use magnus::r_hash::ForEach;

    let items: Vec<Value> = unsafe { events_arr.as_slice() }.to_vec();
    let mut validated: Vec<ValidatedFeedEvent> = Vec::with_capacity(items.len());

    for item in items {
        let hash = RHash::from_value(item)?;
        let mut entry = RawFeedEventEntry::default();
        hash.foreach(|k: Value, v: Value| -> Result<ForEach, Error> {
            let Some(key_bytes) = extract_hash_key_name(ruby, k) else {
                entry.defer = true;
                return Ok(ForEach::Stop);
            };
            match key_bytes.as_slice() {
                b"article" | b"user" | b"feed_config" => {
                    entry.defer = true;
                    return Ok(ForEach::Stop);
                }
                b"article_id" => match extract_strict_i64_field(ruby, v) {
                    Ok(Some(n)) => entry.article_id = Some(n),
                    Ok(None) | Err(false) => {
                        entry.article_id = None;
                        entry.invalid = true;
                    }
                    Err(true) => {
                        entry.defer = true;
                        return Ok(ForEach::Stop);
                    }
                },
                b"user_id" => match extract_strict_i64_field(ruby, v) {
                    Ok(opt) => entry.user_id = opt,
                    Err(false) => entry.invalid = true,
                    Err(true) => {
                        entry.defer = true;
                        return Ok(ForEach::Stop);
                    }
                },
                b"article_position" => match extract_strict_i64_field(ruby, v) {
                    Ok(Some(n)) => entry.article_position = Some(n),
                    Ok(None) | Err(false) => {
                        entry.article_position = None;
                        entry.invalid = true;
                    }
                    Err(true) => {
                        entry.defer = true;
                        return Ok(ForEach::Stop);
                    }
                },
                b"feed_config_id" => match extract_strict_i64_field(ruby, v) {
                    Ok(opt) => entry.feed_config_id = opt,
                    Err(_) => {
                        entry.defer = true;
                        return Ok(ForEach::Stop);
                    }
                },
                b"category" => {
                    if let Some(int) = Integer::from_value(v) {
                        match int.to_i64() {
                            Ok(0) => entry.category = Some(b"impression".to_vec()),
                            Ok(1) => entry.category = Some(b"click".to_vec()),
                            Ok(2) => entry.category = Some(b"reaction".to_vec()),
                            Ok(3) => entry.category = Some(b"comment".to_vec()),
                            Ok(4) => entry.category = Some(b"extended_pageview".to_vec()),
                            _ => {
                                entry.category = None;
                                entry.invalid = true;
                            }
                        }
                    } else {
                        match extract_name_bytes(ruby, v, true) {
                            Ok(b) => entry.category = b,
                            Err(()) => {
                                entry.defer = true;
                                return Ok(ForEach::Stop);
                            }
                        }
                    }
                }
                b"context_type" => match extract_name_bytes(ruby, v, true) {
                    Ok(b) => entry.context_type = b,
                    Err(()) => {
                        entry.defer = true;
                        return Ok(ForEach::Stop);
                    }
                },
                b"event_id" => match extract_name_bytes(ruby, v, false) {
                    Ok(b) => entry.event_id = b,
                    Err(()) => {
                        entry.defer = true;
                        return Ok(ForEach::Stop);
                    }
                },
                _ => {}
            }
            Ok(ForEach::Continue)
        })
        .ok()?;

        if entry.defer {
            return None;
        }
        if entry.invalid {
            continue;
        }
        if let Some(v) = validate_feed_event_fields(
            entry.article_id,
            entry.user_id,
            entry.article_position,
            entry.category.as_deref(),
            entry.context_type.as_deref(),
            entry.feed_config_id,
            entry.event_id.as_deref(),
        ) {
            validated.push(v);
        }
    }

    let sym_article_id = ruby.to_symbol("article_id");
    let sym_user_id = ruby.to_symbol("user_id");
    let sym_article_position = ruby.to_symbol("article_position");
    let sym_category = ruby.to_symbol("category");
    let sym_context_type = ruby.to_symbol("context_type");
    let sym_feed_config_id = ruby.to_symbol("feed_config_id");
    let sym_event_id = ruby.to_symbol("event_id");

    let out = ruby.ary_new_capa(validated.len());
    for ev in validated {
        let h = ruby.hash_new_capa(7);
        h.aset(sym_article_id, ev.article_id).ok()?;
        match ev.user_id {
            Some(uid) => h.aset(sym_user_id, uid).ok()?,
            None => h.aset(sym_user_id, ruby.qnil()).ok()?,
        }
        h.aset(sym_article_position, ev.article_position).ok()?;
        h.aset(sym_category, ruby.str_new(ev.category)).ok()?;
        h.aset(sym_context_type, ruby.str_new(ev.context_type))
            .ok()?;
        match ev.feed_config_id {
            Some(fcid) => h.aset(sym_feed_config_id, fcid).ok()?,
            None => h.aset(sym_feed_config_id, ruby.qnil()).ok()?,
        }
        match ev.event_id {
            Some(ref eid) => h.aset(sym_event_id, ruby.str_new(eid)).ok()?,
            None => h.aset(sym_event_id, ruby.qnil()).ok()?,
        }
        out.push(h).ok()?;
    }
    Some(out)
}

#[inline]
fn extract_feed_event_category_code(ruby: &Ruby, val: Value) -> Option<u8> {
    if let Some(int) = Integer::from_value(val) {
        let n = int.to_i64().ok()?;
        return u8::try_from(n).ok().filter(|&c| c <= 4);
    }
    if let Some(rstr) = RString::from_value(val) {
        let bytes = unsafe { rstr.as_slice() };
        return forem_core::feed_events::feed_event_category_code(bytes);
    }
    if let Some(sym) = Symbol::from_value(val) {
        if let Ok(name) = sym.name() {
            return forem_core::feed_events::feed_event_category_code(name.as_bytes());
        }
    }
    let _ = ruby;
    None
}

#[inline]
fn extract_feed_event_context_code(val: Value) -> Option<u8> {
    if let Some(rstr) = RString::from_value(val) {
        let bytes = unsafe { rstr.as_slice() };
        return forem_core::feed_events::feed_event_context_code(bytes);
    }
    if let Some(sym) = Symbol::from_value(val) {
        if let Ok(name) = sym.name() {
            return forem_core::feed_events::feed_event_context_code(name.as_bytes());
        }
    }
    None
}

#[inline]
fn extract_required_i64(val: Value) -> Option<i64> {
    Integer::from_value(val)?.to_i64().ok()
}

#[inline]
fn hash_get_sym_or_str(hash: RHash, sym: Symbol, str_key: RString) -> Option<Value> {
    if let Some(v) = hash.get(sym) {
        return Some(v);
    }
    hash.get(str_key)
}

fn feed_events_timebox_lookup_sql(ruby: &Ruby, events_arr: RArray) -> Option<String> {
    let items: Vec<Value> = unsafe { events_arr.as_slice() }.to_vec();
    if items.is_empty() {
        return None;
    }

    let sym_article_id = ruby.to_symbol("article_id");
    let sym_user_id = ruby.to_symbol("user_id");
    let sym_category = ruby.to_symbol("category");
    let str_article_id = ruby.str_new("article_id");
    let str_user_id = ruby.str_new("user_id");
    let str_category = ruby.str_new("category");

    let mut triples: Vec<(i64, i64, u8)> = Vec::with_capacity(items.len());
    for item in items {
        let hash = RHash::from_value(item)?;
        let article_id =
            extract_required_i64(hash_get_sym_or_str(hash, sym_article_id, str_article_id)?)?;
        let user_id = match hash_get_sym_or_str(hash, sym_user_id, str_user_id) {
            Some(v) => extract_optional_i64(v)?.unwrap_or(0),
            None => 0,
        };
        let category = extract_feed_event_category_code(
            ruby,
            hash_get_sym_or_str(hash, sym_category, str_category)?,
        )?;
        triples.push((article_id, user_id, category));
    }

    forem_core::feed_events::feed_events_timebox_lookup_sql(&triples)
}

fn deduplicate_feed_events(
    ruby: &Ruby,
    events_arr: RArray,
    existing_arr: RArray,
) -> Option<RArray> {
    use forem_core::feed_events::{deduplicate_feed_event_indices, FeedEventDedupeKey};

    let events: Vec<Value> = unsafe { events_arr.as_slice() }.to_vec();
    let existing: Vec<Value> = unsafe { existing_arr.as_slice() }.to_vec();

    let mut existing_keys: Vec<FeedEventDedupeKey> = Vec::with_capacity(existing.len());
    for row in existing {
        let row_arr = RArray::from_value(row)?;
        let cols: Vec<Value> = unsafe { row_arr.as_slice() }.to_vec();
        if cols.len() != 5 {
            return None;
        }
        let user_id = extract_optional_i64(cols[0])?;
        let category = extract_feed_event_category_code(ruby, cols[1])?;
        let article_id = extract_required_i64(cols[2])?;
        let context_type = extract_feed_event_context_code(cols[3])?;
        let feed_config_id = extract_optional_i64(cols[4])?;
        existing_keys.push(FeedEventDedupeKey {
            user_id,
            category,
            article_id,
            context_type,
            feed_config_id,
        });
    }

    let sym_user_id = ruby.to_symbol("user_id");
    let sym_category = ruby.to_symbol("category");
    let sym_article_id = ruby.to_symbol("article_id");
    let sym_context_type = ruby.to_symbol("context_type");
    let sym_feed_config_id = ruby.to_symbol("feed_config_id");
    let str_user_id = ruby.str_new("user_id");
    let str_category = ruby.str_new("category");
    let str_article_id = ruby.str_new("article_id");
    let str_context_type = ruby.str_new("context_type");
    let str_feed_config_id = ruby.str_new("feed_config_id");

    let mut candidate_keys: Vec<FeedEventDedupeKey> = Vec::with_capacity(events.len());
    for &item in &events {
        let hash = RHash::from_value(item)?;
        let user_id = match hash_get_sym_or_str(hash, sym_user_id, str_user_id) {
            Some(v) => extract_optional_i64(v)?,
            None => None,
        };
        let category = extract_feed_event_category_code(
            ruby,
            hash_get_sym_or_str(hash, sym_category, str_category)?,
        )?;
        let article_id =
            extract_required_i64(hash_get_sym_or_str(hash, sym_article_id, str_article_id)?)?;
        let context_type = extract_feed_event_context_code(hash_get_sym_or_str(
            hash,
            sym_context_type,
            str_context_type,
        )?)?;
        let feed_config_id = match hash_get_sym_or_str(hash, sym_feed_config_id, str_feed_config_id)
        {
            Some(v) => extract_optional_i64(v)?,
            None => None,
        };
        candidate_keys.push(FeedEventDedupeKey {
            user_id,
            category,
            article_id,
            context_type,
            feed_config_id,
        });
    }

    let kept_indices = deduplicate_feed_event_indices(&candidate_keys, &existing_keys);
    let out = ruby.ary_new_capa(kept_indices.len());
    for idx in kept_indices {
        out.push(events[idx]).ok()?;
    }
    Some(out)
}

fn article_freshness_multiplier(
    published_at_epoch: Option<f64>,
    event_time_epoch: Option<f64>,
    lookback_days: i64,
) -> f64 {
    forem_core::feed_events::article_freshness_multiplier(
        published_at_epoch,
        event_time_epoch,
        lookback_days,
    )
}

#[inline]
fn extract_epoch_f64(ruby: &Ruby, val: Value) -> Option<Option<f64>> {
    if val.is_nil() {
        return Some(None);
    }
    if let Some(fl) = Float::from_value(val) {
        return Some(Some(fl.to_f64()));
    }
    if let Some(int) = Integer::from_value(val) {
        return Some(Some(int.to_i64().ok()? as f64));
    }
    // Reject strings/booleans (e.g. blank strings) so Ruby handles `.blank?`.
    if RString::from_value(val).is_some()
        || val.is_kind_of(ruby.class_false_class())
        || val.is_kind_of(ruby.class_true_class())
    {
        return None;
    }
    let f: f64 = val.funcall("to_f", ()).ok()?;
    Some(Some(f))
}

fn aggregate_feed_config_counters(
    ruby: &Ruby,
    rows_arr: RArray,
    lookback_days: i64,
) -> Option<RArray> {
    use forem_core::feed_events::{aggregate_feed_config_counters, FeedConfigCounterRow};

    let raw_rows: Vec<Value> = unsafe { rows_arr.as_slice() }.to_vec();
    let mut rows: Vec<FeedConfigCounterRow> = Vec::with_capacity(raw_rows.len());

    for raw_row in raw_rows {
        let row_arr = RArray::from_value(raw_row)?;
        let cols: Vec<Value> = unsafe { row_arr.as_slice() }.to_vec();
        if cols.len() != 5 {
            return None;
        }
        let category = if let Some(c) = extract_feed_event_category_code(ruby, cols[0]) {
            c
        } else if cols[0].is_nil()
            || RString::from_value(cols[0]).is_some()
            || Symbol::from_value(cols[0]).is_some()
            || Integer::from_value(cols[0]).is_some()
        {
            // Unknown category is ignored in Ruby `case category`.
            255
        } else {
            return None;
        };
        let user_id = extract_optional_i64(cols[1])?;
        let article_position = if cols[2].is_nil() {
            0
        } else {
            extract_required_i64(cols[2])?
        };
        let event_time_epoch = extract_epoch_f64(ruby, cols[3])?;
        let published_at_epoch = extract_epoch_f64(ruby, cols[4])?;

        rows.push(FeedConfigCounterRow {
            category,
            user_id,
            article_position,
            event_time_epoch,
            published_at_epoch,
        });
    }

    let counters = aggregate_feed_config_counters(&rows, lookback_days);
    let out = match counters.impression_users {
        Some(users) => {
            let ary = ruby.ary_new_capa(3);
            ary.push(counters.impressions_total).ok()?;
            ary.push(counters.score).ok()?;
            ary.push(users).ok()?;
            ary
        }
        None => {
            let ary = ruby.ary_new_capa(2);
            ary.push(counters.impressions_total).ok()?;
            ary.push(counters.score).ok()?;
            ary
        }
    };
    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn billboard_event_create_from_json_sql(
    ruby: &Ruby,
    json_body: RString,
    user_id_val: Value,
    geolocation_val: Value,
    header_ua_val: Value,
    is_embed: bool,
    now_sec: i64,
    now_usec: u32,
) -> Value {
    use forem_core::metal::BillboardJsonCreateOutcome;

    if !is_ascii_compatible_host(ruby, json_body) {
        return ruby.qnil().as_value();
    }
    let Some(user_id) = extract_optional_i64(user_id_val) else {
        return ruby.qnil().as_value();
    };
    let Some(geolocation) = extract_optional_header_utf8_string(ruby, geolocation_val) else {
        return ruby.qnil().as_value();
    };
    let Some(header_ua) = extract_optional_header_utf8_string(ruby, header_ua_val) else {
        return ruby.qnil().as_value();
    };

    // SAFETY: `json_body` is not mutated during `billboard_event_create_from_json_sql`.
    let outcome = unsafe {
        forem_core::metal::billboard_event_create_from_json_sql(
            json_body.as_slice(),
            user_id,
            geolocation.as_deref(),
            header_ua.as_deref(),
            is_embed,
            now_sec,
            now_usec,
        )
    };

    match outcome {
        Some(BillboardJsonCreateOutcome::BlankId) => ruby.to_symbol("blank_id").as_value(),
        Some(BillboardJsonCreateOutcome::Parsed {
            sql,
            raw_billboard_id,
        }) => {
            let arr = ruby.ary_new_capa(2);
            match sql {
                Some(s) => {
                    let _ = arr.push(ruby.str_new(&s));
                }
                None => {
                    let _ = arr.push(ruby.to_symbol("invalid"));
                }
            }
            let _ = arr.push(ruby.str_new(&raw_billboard_id));
            arr.as_value()
        }
        None => ruby.qnil().as_value(),
    }
}

fn encode_hs256_jwt(ruby: &Ruby, user_id: i64, exp: i64, secret: RString) -> Option<String> {
    if !is_ascii_compatible_host(ruby, secret) {
        return None;
    }
    // SAFETY: `secret` is not mutated during `encode_hs256_jwt`.
    Some(unsafe { forem_core::metal::encode_hs256_jwt(user_id, exp, secret.as_slice()) })
}

fn mask_authenticity_token(
    ruby: &Ruby,
    encoded_real_token: RString,
    one_time_pad: RString,
) -> Option<String> {
    if !is_ascii_compatible_host(ruby, encoded_real_token) {
        return None;
    }
    // SAFETY: Both Ruby Strings are borrowed read-only during pure Rust calculation.
    unsafe {
        forem_core::metal::mask_authenticity_token(
            encoded_real_token.as_slice(),
            one_time_pad.as_slice(),
        )
    }
}

fn parse_auth_pass_origin(ruby: &Ruby, raw_origin: RString) -> Option<RArray> {
    if !is_ascii_compatible_host(ruby, raw_origin) {
        return None;
    }
    // SAFETY: `raw_origin` is borrowed read-only and owned Strings are returned before Ruby allocations.
    let (host, csp_origin) =
        unsafe { forem_core::metal::parse_auth_pass_origin(raw_origin.as_slice()) }?;
    let ary = ruby.ary_new_capa(2);
    ary.push(ruby.str_new(&host)).ok()?;
    ary.push(ruby.str_new(&csp_origin)).ok()?;
    Some(ary)
}

#[allow(clippy::too_many_arguments)]
fn build_base_data_json(
    ruby: &Ruby,
    broadcast_val: Value,
    param: RString,
    token: RString,
    user_val: Value,
    geo_val: Value,
    optin_allowed: bool,
    creator: bool,
) -> Option<String> {
    if !param.is_utf8_compatible_encoding() || !token.is_utf8_compatible_encoding() {
        return None;
    }
    let broadcast = extract_optional_header_utf8_string(ruby, broadcast_val)?;
    let user_json = extract_optional_header_utf8_string(ruby, user_val)?;
    let client_geo = extract_optional_header_utf8_string(ruby, geo_val)?;

    // SAFETY: `param` and `token` are borrowed read-only during pure Rust formatting.
    let param_str = unsafe { param.test_as_str() }?;
    let token_str = unsafe { token.test_as_str() }?;

    let signed_in = user_json
        .as_deref()
        .map(|u| (u, client_geo.as_deref(), optin_allowed, creator));

    Some(forem_core::metal::build_base_data_json(
        broadcast.as_deref(),
        param_str,
        token_str,
        signed_in,
    ))
}

fn resolve_bulk_follow_json(
    viewer_id: i64,
    is_user_type: bool,
    ids_arr: RArray,
    forward_arr: RArray,
    reverse_arr: RArray,
) -> Option<String> {
    // SAFETY: Only immediate integers and booleans are inspected before calling pure Rust.
    let (ids, fwd, rev) = unsafe {
        let id_slice = ids_arr.as_slice();
        let fwd_slice = forward_arr.as_slice();
        let rev_slice = reverse_arr.as_slice();
        let mut ids_vec = Vec::with_capacity(id_slice.len());
        for &v in id_slice {
            ids_vec.push(Integer::from_value(v)?.to_i64().ok()?);
        }
        let fwd_vec: Vec<bool> = fwd_slice.iter().map(|v| v.to_bool()).collect();
        let rev_vec: Vec<bool> = rev_slice.iter().map(|v| v.to_bool()).collect();
        (ids_vec, fwd_vec, rev_vec)
    };
    forem_core::metal::resolve_bulk_follow_json(viewer_id, is_user_type, &ids, &fwd, &rev)
}

fn extract_liquid_embed_tags(ruby: &Ruby, content: RString) -> Option<RArray> {
    if !content.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before allocating the Ruby Arrays.
    let tags = {
        let text = unsafe { content.test_as_str() }?;
        forem_core::markdown::extract_liquid_embed_tags(text)
    };
    let ary = ruby.ary_new_capa(tags.len());
    for (tag_name, url, options) in tags {
        let tuple = ruby.ary_new_capa(3);
        tuple.push(ruby.str_new(&tag_name)).ok()?;
        tuple.push(ruby.str_new(&url)).ok()?;
        tuple.push(ruby.str_new(&options)).ok()?;
        ary.push(tuple).ok()?;
    }
    Some(ary)
}

fn extract_markdown_webpage_urls(ruby: &Ruby, content: RString) -> Option<RArray> {
    if !content.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before allocating the Ruby Array.
    let urls = {
        let text = unsafe { content.test_as_str() }?;
        forem_core::markdown::extract_markdown_webpage_urls(text)
    };
    let ary = ruby.ary_new_capa(urls.len());
    for url in urls {
        ary.push(ruby.str_new(&url)).ok()?;
    }
    Some(ary)
}

fn extract_markdown_and_html_image_urls(
    ruby: &Ruby,
    markdown: RString,
    excluded_substring: RString,
) -> Option<RArray> {
    if !markdown.is_utf8_compatible_encoding() || !excluded_substring.is_utf8_compatible_encoding()
    {
        return None;
    }
    // SAFETY: Zero-copy `RString` borrows; `forem_core` never calls into Ruby, and the
    // borrows end before allocating the Ruby Array.
    let urls = {
        let md = unsafe { markdown.test_as_str() }?;
        let excl = unsafe { excluded_substring.test_as_str() }?;
        forem_core::markdown::extract_markdown_and_html_image_urls(md, excl)
    };
    let ary = ruby.ary_new_capa(urls.len());
    for url in urls {
        ary.push(ruby.str_new(&url)).ok()?;
    }
    Some(ary)
}

fn clean_tag_list(ruby: &Ruby, input: RString) -> Option<RArray> {
    if !input.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the
    // borrow ends before allocating the Ruby Array.
    let tags = {
        let text = unsafe { input.test_as_str() }?;
        forem_core::text::clean_tag_list(text)?
    };
    let ary = ruby.ary_new_capa(tags.len());
    for tag in tags {
        ary.push(ruby.str_new(&tag)).ok()?;
    }
    Some(ary)
}

fn extract_flare_allowed_tags(allowed_tags: Value) -> Option<Option<Vec<String>>> {
    if allowed_tags.is_nil() {
        return Some(None);
    }
    let arr = RArray::from_value(allowed_tags)?;
    // SAFETY: `arr.as_slice()` borrows the Ruby Array buffer in-place and copies UTF-8 strings
    // out before returning.
    let slice = unsafe { arr.as_slice() };
    let mut out = Vec::with_capacity(slice.len());
    for &val in slice {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        let s = unsafe { rstr.test_as_str() }?;
        out.push(s.to_owned());
    }
    Some(Some(out))
}

fn match_first_flare_tag(ruby: &Ruby, cached_tag_list: Value, allowed_tags: Value) -> Value {
    let Some(allowed) = extract_flare_allowed_tags(allowed_tags) else {
        return ruby.qnil().as_value();
    };
    if cached_tag_list.is_nil() {
        return ruby.qfalse().as_value();
    }
    let Some(rstr) = RString::from_value(cached_tag_list) else {
        return ruby.qnil().as_value();
    };
    if !rstr.is_utf8_compatible_encoding() {
        return ruby.qnil().as_value();
    }
    // SAFETY: `test_as_str()` borrows the Ruby String buffer in-place during pure Rust scanning
    // and copies the matched tag slice before any Ruby allocation.
    let matched = {
        let Some(text) = (unsafe { rstr.test_as_str() }) else {
            return ruby.qnil().as_value();
        };
        forem_core::feed::match_first_flare_tag(text, allowed.as_deref()).map(str::to_owned)
    };
    match matched {
        Some(tag) => ruby.str_new(&tag).as_value(),
        None => ruby.qfalse().as_value(),
    }
}

fn match_articles_flare_tags(ruby: &Ruby, pairs: RArray, allowed_tags: Value) -> Option<RHash> {
    let allowed = extract_flare_allowed_tags(allowed_tags)?;
    // SAFETY: We only inspect immediate Integers, nil, and RString byte slices inside this scope,
    // copying owned group results before allocating the output Ruby Hash/Arrays.
    let groups: Vec<(String, Vec<i64>)> = {
        let outer_slice = unsafe { pairs.as_slice() };
        let mut group_vec: Vec<(String, Vec<i64>)> = Vec::new();
        for &pair_val in outer_slice {
            let pair_arr = RArray::from_value(pair_val)?;
            let pair_slice = unsafe { pair_arr.as_slice() };
            if pair_slice.len() != 2 {
                return None;
            }
            let article_id = Integer::from_value(pair_slice[0])?.to_i64().ok()?;
            let tags_val = pair_slice[1];
            if tags_val.is_nil() {
                continue;
            }
            let rstr = RString::from_value(tags_val)?;
            if !rstr.is_utf8_compatible_encoding() {
                return None;
            }
            let text = unsafe { rstr.test_as_str() }?;
            if let Some(flare_tag) =
                forem_core::feed::match_first_flare_tag(text, allowed.as_deref())
            {
                if let Some(entry) = group_vec.iter_mut().find(|(name, _)| name == flare_tag) {
                    entry.1.push(article_id);
                } else {
                    group_vec.push((flare_tag.to_owned(), vec![article_id]));
                }
            }
        }
        group_vec
    };

    let out = ruby.hash_new_capa(groups.len());
    for (tag_name, ids) in groups {
        let id_ary = ruby.ary_new_capa(ids.len());
        for id in ids {
            id_ary.push(id).ok()?;
        }
        out.aset(ruby.str_new(&tag_name), id_ary).ok()?;
    }
    Some(out)
}

#[inline]
fn extract_lever_case_i64(val: Value) -> Option<i64> {
    if let Some(int) = Integer::from_value(val) {
        return int.to_i64().ok();
    }
    if let Some(fl) = Float::from_value(val) {
        let f = fl.to_f64();
        if f.is_finite() && f.abs() < ((1_i64 << 53) as f64) {
            return Some(f as i64);
        }
    }
    None
}

#[inline]
fn extract_lever_exact_f64(val: Value) -> Option<f64> {
    if let Some(fl) = Float::from_value(val) {
        let f = fl.to_f64();
        return f.is_finite().then_some(f);
    }
    if let Some(int) = Integer::from_value(val) {
        let i = int.to_i64().ok()?;
        if i.abs() < (1_i64 << 53) {
            return Some(i as f64);
        }
    }
    None
}

fn extract_lever_cases(cases_arr: RArray) -> Option<Vec<(i64, f64)>> {
    // SAFETY: `cases_arr.as_slice()` and each inner `pair_arr.as_slice()` only inspect
    // immediate Integer/Float values without calling into the Ruby VM.
    let slice = unsafe { cases_arr.as_slice() };
    let mut out = Vec::with_capacity(slice.len());
    for &item in slice {
        let pair_arr = RArray::from_value(item)?;
        let pair_slice = unsafe { pair_arr.as_slice() };
        if pair_slice.len() != 2 {
            return None;
        }
        let v = extract_lever_case_i64(pair_slice[0])?;
        let factor = extract_lever_exact_f64(pair_slice[1])?;
        out.push((v, factor));
    }
    Some(out)
}

fn build_relevancy_lever_sql(
    select_fragment: RString,
    cases: RArray,
    fallback: Value,
) -> Option<String> {
    if !select_fragment.is_utf8_compatible_encoding() {
        return None;
    }
    let parsed_cases = extract_lever_cases(cases)?;
    let fallback_f64 = extract_lever_exact_f64(fallback)?;
    // SAFETY: Zero-copy `RString` borrow; `forem_core` is pure Rust.
    let frag_str = unsafe { select_fragment.test_as_str() }?;
    forem_core::feed::build_relevancy_lever_sql(frag_str, &parsed_cases, fallback_f64)
}

type ParsedLeverTuple = (bool, String, Vec<(i64, f64)>, f64);

fn build_variant_relevancy_score_sql(
    levers: RArray,
    has_user: bool,
    minimize_ai: bool,
) -> Option<String> {
    // Copy Value handles first so `levers.as_slice()` is dropped before any `RStruct::aref` call.
    let items: Vec<Value> = unsafe { levers.as_slice() }.to_vec();
    let mut parsed_levers: Vec<ParsedLeverTuple> = Vec::with_capacity(items.len());

    for item in items {
        let (user_required, frag_val, cases_val, fallback_val) =
            if let Some(rstruct) = RStruct::from_value(item) {
                if rstruct.size() != 8 {
                    return None;
                }
                let ur = rstruct.aref::<usize, Value>(1).ok()?.to_bool();
                if ur && !has_user {
                    continue;
                }
                let fv = rstruct.aref::<usize, Value>(2).ok()?;
                let cv = rstruct.aref::<usize, Value>(5).ok()?;
                let fbv = rstruct.aref::<usize, Value>(6).ok()?;
                (ur, fv, cv, fbv)
            } else {
                let arr = RArray::from_value(item)?;
                let slice = unsafe { arr.as_slice() };
                match slice.len() {
                    3 => (false, slice[0], slice[1], slice[2]),
                    4 => {
                        let ur = slice[0].to_bool();
                        if ur && !has_user {
                            continue;
                        }
                        (ur, slice[1], slice[2], slice[3])
                    }
                    _ => return None,
                }
            };

        let frag_rstr = RString::from_value(frag_val)?;
        if !frag_rstr.is_utf8_compatible_encoding() {
            return None;
        }
        let frag_owned = unsafe { frag_rstr.test_as_str() }?.to_owned();
        let cases_arr = RArray::from_value(cases_val)?;
        let parsed_cases = extract_lever_cases(cases_arr)?;
        let fallback_f64 = extract_lever_exact_f64(fallback_val)?;
        parsed_levers.push((user_required, frag_owned, parsed_cases, fallback_f64));
    }

    let core_inputs: Vec<forem_core::feed::RelevancyLeverInput<'_>> = parsed_levers
        .iter()
        .map(
            |(ur, frag, cases, fb)| forem_core::feed::RelevancyLeverInput {
                user_required: *ur,
                select_fragment: frag.as_str(),
                cases: cases.clone(),
                fallback: *fb,
            },
        )
        .collect();

    forem_core::feed::build_variant_relevancy_score_sql(&core_inputs, has_user, minimize_ai)
}

fn classify_billboard_browser_context(ruby: &Ruby, user_agent: RString) -> Option<Symbol> {
    if !user_agent.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: `user_agent.as_slice()` is only read within pure-Rust `classify_billboard_browser_context`.
    let ctx =
        forem_core::metal::classify_billboard_browser_context(unsafe { user_agent.as_slice() })
            .unwrap_or("unknown");
    Some(ruby.to_symbol(ctx))
}

fn geolocation_code_covered_by(code: Value, geo_codes: RArray) -> Option<bool> {
    let code_rstr = if code.is_nil() {
        None
    } else {
        let s = RString::from_value(code)?;
        if !s.is_utf8_compatible_encoding() {
            return None;
        }
        Some(s)
    };

    let items: Vec<Option<RString>> = {
        // SAFETY: Only inspects immediate `Value` handles and `RString` headers without Ruby VM calls.
        let slice = unsafe { geo_codes.as_slice() };
        let mut out = Vec::with_capacity(slice.len());
        for &val in slice {
            if val.is_nil() {
                out.push(None);
            } else {
                let s = RString::from_value(val)?;
                if !s.is_utf8_compatible_encoding() {
                    return None;
                }
                out.push(Some(s));
            }
        }
        out
    };

    // SAFETY: `code_rstr` and `items` are borrowed in-place while pure-Rust `geolocation_code_covered_by` runs.
    let code_bytes: &[u8] = match &code_rstr {
        Some(s) => unsafe { s.as_slice() },
        None => b"",
    };
    let entry_slices: Vec<Option<&[u8]>> = items
        .iter()
        .map(|opt| opt.as_ref().map(|s| unsafe { s.as_slice() }))
        .collect();

    forem_core::metal::geolocation_code_covered_by(code_bytes, &entry_slices)
}

fn extract_viewer_country(ruby: &Ruby, geo: Value) -> Option<Value> {
    if geo.is_nil() {
        return Some(ruby.qfalse().as_value());
    }
    let rstr = RString::from_value(geo)?;
    if !rstr.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: `rstr.as_slice()` is only read inside pure-Rust `extract_viewer_country`.
    let matched = forem_core::metal::extract_viewer_country(unsafe { rstr.as_slice() })
        .map(|s| s.as_bytes().to_vec());
    match matched {
        Some(bytes) => {
            let s = std::str::from_utf8(&bytes).ok()?;
            Some(ruby.str_new(s).as_value())
        }
        None => Some(ruby.qfalse().as_value()),
    }
}

fn build_billboard_tag_clause_sql(
    tags: RArray,
    include_untagged: bool,
    optimized_taggable: bool,
) -> Option<String> {
    let owned_tags = extract_utf8_string_vec(tags)?;
    let refs: Vec<&str> = owned_tags.iter().map(String::as_str).collect();
    forem_core::metal::build_billboard_tag_clause_sql(&refs, include_untagged, optimized_taggable)
}

fn build_billboard_role_filter_sql(role_names: RArray) -> Option<String> {
    let owned_roles = extract_utf8_string_vec(role_names)?;
    let refs: Vec<&str> = owned_roles.iter().map(String::as_str).collect();
    forem_core::metal::build_billboard_role_filter_sql(&refs)
}

fn build_billboard_weighted_random_sql(
    base_query: RString,
    target_article_id: Value,
    low_impressions: Value,
    random_val: f64,
) -> Option<String> {
    if !base_query.is_utf8_compatible_encoding() {
        return None;
    }
    let aid = extract_optional_i64(target_article_id)?;
    let low_imp = extract_optional_i64(low_impressions)?;
    // SAFETY: Zero-copy `RString` borrow; `forem_core` is pure Rust.
    let base_str = unsafe { base_query.test_as_str() }?;
    forem_core::metal::build_billboard_weighted_random_sql(base_str, aid, low_imp, random_val)
}

fn build_billboard_new_only_sql(
    base_query: RString,
    low_impressions: i64,
    fallback_limit: i64,
) -> Option<String> {
    if !base_query.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Zero-copy `RString` borrow; `forem_core` is pure Rust.
    let base_str = unsafe { base_query.test_as_str() }?;
    forem_core::metal::build_billboard_new_only_sql(base_str, low_impressions, fallback_limit)
}

fn build_filtered_ads_where_sql(params_arr: RArray) -> Option<String> {
    // SAFETY: `params_arr.as_slice()` is copied into local handles/primitives without calling into Ruby.
    let ps: Vec<Value> = unsafe { params_arr.as_slice() }.to_vec();
    if ps.len() < 23 {
        return None;
    }

    let area_rstr = RString::from_value(ps[0])?;
    if !area_rstr.is_utf8_compatible_encoding() {
        return None;
    }
    let area = unsafe { area_rstr.test_as_str() }?.to_owned();
    let now_sec = Integer::from_value(ps[1])?.to_i64().ok()?;
    let now_usec = Integer::from_value(ps[2])?.to_u32().ok()?;
    let verified_event_ids = if ps[3].is_nil() {
        Vec::new()
    } else {
        extract_strict_i64_vec(RArray::from_value(ps[3])?)?
    };
    let subforem_id = extract_optional_i64(ps[4])?;
    let fully_cached = ps[5].to_bool();
    let user_agent_rstr = if ps[6].is_nil() {
        None
    } else {
        let s = RString::from_value(ps[6])?;
        if !s.is_utf8_compatible_encoding() {
            return None;
        }
        Some(unsafe { s.as_slice() }.to_vec())
    };
    let page_id = extract_optional_i64(ps[7])?;
    let cookies_allowed = ps[8].to_bool();
    let article_id = extract_optional_i64(ps[9])?;
    let article_tags = if ps[10].is_nil() {
        Vec::new()
    } else {
        extract_utf8_string_vec(RArray::from_value(ps[10])?)?
    };
    let user_tags = if ps[11].is_nil() {
        Vec::new()
    } else {
        extract_utf8_string_vec(RArray::from_value(ps[11])?)?
    };
    let has_user_tags = ps[12].to_bool();
    let optimized_taggable = ps[13].to_bool();
    let user_signed_in = ps[14].to_bool();
    let user_id = extract_optional_i64(ps[15])?;
    let role_names = if ps[16].is_nil() {
        Vec::new()
    } else {
        extract_utf8_string_vec(RArray::from_value(ps[16])?)?
    };
    let location_targeting_enabled = ps[17].to_bool();
    let location_sql_clause = extract_optional_utf8_string(ps[18])?;
    let include_post_type_of = ps[19].to_bool();
    let permit_adjacent_sponsors = ps[20].to_bool();
    let paused_org_ids = if ps[21].is_nil() {
        Vec::new()
    } else {
        extract_strict_i64_vec(RArray::from_value(ps[21])?)?
    };
    let skip_survey_filtering = ps[22].to_bool();

    let article_tag_refs: Vec<&str> = article_tags.iter().map(String::as_str).collect();
    let user_tag_refs: Vec<&str> = user_tags.iter().map(String::as_str).collect();
    let role_refs: Vec<&str> = role_names.iter().map(String::as_str).collect();

    let core_params = forem_core::metal::FilteredAdsWhereParams {
        area: &area,
        now_sec,
        now_usec,
        verified_event_ids: &verified_event_ids,
        subforem_id,
        fully_cached,
        user_agent: user_agent_rstr.as_deref(),
        page_id,
        cookies_allowed,
        article_id,
        article_tags: &article_tag_refs,
        user_tags: &user_tag_refs,
        has_user_tags,
        optimized_taggable,
        user_signed_in,
        user_id,
        role_names: &role_refs,
        location_targeting_enabled,
        location_sql_clause: location_sql_clause.as_deref(),
        include_post_type_of,
        permit_adjacent_sponsors,
        paused_org_ids: &paused_org_ids,
        skip_survey_filtering,
    };

    forem_core::metal::build_filtered_ads_where_sql(&core_params)
}

fn syntax_supported_language_tags(ruby: &Ruby) -> Option<RArray> {
    let tags = forem_core::syntax::supported_language_tags();
    let ary = ruby.ary_new_capa(tags.len());
    for &tag in tags {
        ary.push(ruby.str_new(tag)).ok()?;
    }
    Some(ary)
}

fn syntax_language_criteria(ruby: &Ruby) -> Option<RHash> {
    let hash = ruby.hash_new_capa(forem_core::syntax::supported_language_tags().len());
    for (tag, desc) in forem_core::syntax::language_criteria_entries() {
        hash.aset(ruby.str_new(tag), ruby.str_new(desc)).ok()?;
    }
    Some(hash)
}

fn syntax_lexer_tag(name: RString) -> Option<&'static str> {
    if !name.is_utf8_compatible_encoding() {
        return None;
    }
    let s = unsafe { name.test_as_str() }?;
    forem_core::syntax::find_lexer_tag(s)
}

fn syntax_normalize_language(language: RString) -> Option<&'static str> {
    if !language.is_utf8_compatible_encoding() {
        return None;
    }
    let s = unsafe { language.test_as_str() }?;
    Some(forem_core::syntax::normalize_language_tag(s))
}

fn syntax_find_fancy_tag(lang: Value, code: Value, rescue_ambiguous: bool) -> Option<&'static str> {
    let lang_str = extract_optional_utf8_string(lang)?;
    let code_str = extract_optional_utf8_string(code)?;
    forem_core::syntax::find_fancy_tag(lang_str.as_deref(), code_str.as_deref(), rescue_ambiguous)
}

fn syntax_language_from_path(path: RString) -> Option<&'static str> {
    if !path.is_utf8_compatible_encoding() {
        return None;
    }
    let s = unsafe { path.test_as_str() }?;
    forem_core::syntax::language_from_path(s)
}

fn syntax_highlight_html(code: RString, lang: Value) -> Option<String> {
    if !code.is_utf8_compatible_encoding() {
        return None;
    }
    let code_str = unsafe { code.test_as_str() }?;
    let lang_str = extract_optional_utf8_string(lang)?;
    Some(forem_core::syntax::highlight_html(
        code_str,
        lang_str.as_deref(),
    ))
}

fn syntax_highlight_code_block(code: RString, lang: Value) -> Option<String> {
    if !code.is_utf8_compatible_encoding() {
        return None;
    }
    let code_str = unsafe { code.test_as_str() }?;
    let lang_str = extract_optional_utf8_string(lang)?;
    Some(forem_core::syntax::highlight_code_block(
        code_str,
        lang_str.as_deref(),
    ))
}

static SOCIAL_FONT_CACHE: OnceLock<Mutex<HashMap<String, Arc<Vec<u8>>>>> = OnceLock::new();
static SOCIAL_MASK_CACHE: OnceLock<Mutex<HashMap<String, Arc<forem_core::social_image::Canvas>>>> =
    OnceLock::new();

fn load_cached_font_bytes(ruby: &Ruby, path: &str) -> Result<Arc<Vec<u8>>, Error> {
    let cache = SOCIAL_FONT_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    if let Ok(guard) = cache.lock() {
        if let Some(bytes) = guard.get(path) {
            return Ok(Arc::clone(bytes));
        }
    }
    let data = std::fs::read(path).map_err(|e| {
        Error::new(
            ruby.exception_arg_error(),
            format!("failed to read font '{path}': {e}"),
        )
    })?;
    forem_core::social_image::Font::from_bytes(&data)
        .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?;
    let arc = Arc::new(data);
    if let Ok(mut guard) = cache.lock() {
        if guard.len() < 32 {
            guard.insert(path.to_owned(), Arc::clone(&arc));
        }
    }
    Ok(arc)
}

#[derive(magnus::TypedData)]
#[magnus(class = "ForemNative::SocialCanvas", free_immediately, size)]
struct RubySocialCanvas(RefCell<Option<forem_core::social_image::Canvas>>);

impl magnus::DataTypeFunctions for RubySocialCanvas {
    fn size(&self) -> usize {
        std::mem::size_of::<Self>()
            + self.0.borrow().as_ref().map_or(0, |c| {
                c.pixels.capacity() * std::mem::size_of::<forem_core::social_image::Rgba>()
            })
    }
}

impl RubySocialCanvas {
    fn new(canvas: forem_core::social_image::Canvas) -> Self {
        RubySocialCanvas(RefCell::new(Some(canvas)))
    }

    fn width(&self) -> usize {
        self.0.borrow().as_ref().map_or(0, |c| c.width)
    }

    fn height(&self) -> usize {
        self.0.borrow().as_ref().map_or(0, |c| c.height)
    }

    fn is_destroyed(&self) -> bool {
        self.0.borrow().is_none()
    }

    fn destroy(&self) {
        *self.0.borrow_mut() = None;
    }

    fn to_png(ruby: &Ruby, rb_self: &Self) -> Result<RString, Error> {
        let borrow = rb_self.0.borrow();
        let canvas = borrow.as_ref().ok_or_else(|| {
            Error::new(
                ruby.exception_runtime_error(),
                "SocialCanvas has been destroyed",
            )
        })?;
        let png_bytes = forem_core::social_image::encode_png(canvas)
            .map_err(|e| Error::new(ruby.exception_runtime_error(), e.to_string()))?;
        Ok(ruby.str_from_slice(&png_bytes))
    }

    fn to_rgb8(ruby: &Ruby, rb_self: &Self) -> Result<RString, Error> {
        let borrow = rb_self.0.borrow();
        let canvas = borrow.as_ref().ok_or_else(|| {
            Error::new(
                ruby.exception_runtime_error(),
                "SocialCanvas has been destroyed",
            )
        })?;
        let rgb = canvas.to_rgb8();
        Ok(ruby.str_from_slice(&rgb))
    }

    fn write(ruby: &Ruby, rb_self: &Self, path: RString) -> Result<(), Error> {
        let path_str = {
            if !path.is_utf8_compatible_encoding() {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    "invalid path encoding",
                ));
            }
            unsafe { path.test_as_str() }
                .ok_or_else(|| Error::new(ruby.exception_arg_error(), "invalid UTF-8 path"))?
                .to_owned()
        };
        let borrow = rb_self.0.borrow();
        let canvas = borrow.as_ref().ok_or_else(|| {
            Error::new(
                ruby.exception_runtime_error(),
                "SocialCanvas has been destroyed",
            )
        })?;
        let png_bytes = forem_core::social_image::encode_png(canvas)
            .map_err(|e| Error::new(ruby.exception_runtime_error(), e.to_string()))?;
        std::fs::write(&path_str, &png_bytes).map_err(|e| {
            Error::new(
                ruby.exception_runtime_error(),
                format!("failed to write PNG '{path_str}': {e}"),
            )
        })?;
        Ok(())
    }

    fn pixel_rgba8(
        ruby: &Ruby,
        rb_self: &Self,
        x: usize,
        y: usize,
    ) -> Result<(u8, u8, u8, u8), Error> {
        let borrow = rb_self.0.borrow();
        let canvas = borrow.as_ref().ok_or_else(|| {
            Error::new(
                ruby.exception_runtime_error(),
                "SocialCanvas has been destroyed",
            )
        })?;
        if x >= canvas.width || y >= canvas.height {
            return Err(Error::new(
                ruby.exception_index_error(),
                format!(
                    "pixel ({x}, {y}) out of bounds for {}x{}",
                    canvas.width, canvas.height
                ),
            ));
        }
        let p = canvas.get(x, y);
        use forem_core::social_image::canvas::quantize8;
        Ok((
            quantize8(p.r),
            quantize8(p.g),
            quantize8(p.b),
            quantize8(p.a),
        ))
    }
}

fn parse_rgba_arg(ruby: &Ruby, color: RString) -> Result<forem_core::social_image::Rgba, Error> {
    let s = std::str::from_utf8(unsafe { color.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid color encoding"))?;
    forem_core::social_image::Rgba::parse(s)
        .ok_or_else(|| Error::new(ruby.exception_arg_error(), format!("invalid color: {s}")))
}

fn social_image_decode(ruby: &Ruby, bytes: RString) -> Result<RubySocialCanvas, Error> {
    let input = unsafe { bytes.as_slice() }.to_vec();
    let canvas = without_gvl(ruby, move || {
        forem_core::social_image::decode_image(&input).map_err(|e| e.to_string())
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok(RubySocialCanvas::new(canvas))
}

fn social_image_open_cached_mask(ruby: &Ruby, path: RString) -> Result<RubySocialCanvas, Error> {
    let path_str = std::str::from_utf8(unsafe { path.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid path encoding"))?
        .to_owned();
    let cache = SOCIAL_MASK_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    if let Ok(guard) = cache.lock() {
        if let Some(cached) = guard.get(&path_str) {
            return Ok(RubySocialCanvas::new((**cached).clone()));
        }
    }
    let bytes = std::fs::read(&path_str).map_err(|e| {
        Error::new(
            ruby.exception_arg_error(),
            format!("failed to read mask '{path_str}': {e}"),
        )
    })?;
    let decoded = forem_core::social_image::decode_image(&bytes)
        .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?;
    let arc = Arc::new(decoded.clone());
    if let Ok(mut guard) = cache.lock() {
        guard.insert(path_str, arc);
    }
    Ok(RubySocialCanvas::new(decoded))
}

fn social_image_draw_background(
    ruby: &Ruby,
    base_color: RString,
    blobs: RArray,
) -> Result<RubySocialCanvas, Error> {
    let base_rgba = parse_rgba_arg(ruby, base_color)?;
    let items: Vec<Value> = unsafe { blobs.as_slice() }.to_vec();
    let mut blob_vec = Vec::with_capacity(items.len());
    for item in items {
        let tuple = RArray::from_value(item)
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "blob must be an Array"))?;
        let elems: Vec<Value> = unsafe { tuple.as_slice() }.to_vec();
        if elems.len() < 5 {
            return Err(Error::new(
                ruby.exception_arg_error(),
                "blob tuple must have 5 elements [x, y, rx, ry, color]",
            ));
        }
        let x = Integer::from_value(elems[0])
            .and_then(|v| v.to_i64().ok())
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "blob x must be Integer"))?;
        let y = Integer::from_value(elems[1])
            .and_then(|v| v.to_i64().ok())
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "blob y must be Integer"))?;
        let rx = Integer::from_value(elems[2])
            .and_then(|v| v.to_i64().ok())
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "blob rx must be Integer"))?;
        let ry = Integer::from_value(elems[3])
            .and_then(|v| v.to_i64().ok())
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "blob ry must be Integer"))?;
        let color_str = RString::from_value(elems[4])
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "blob color must be String"))?;
        let color = parse_rgba_arg(ruby, color_str)?;
        blob_vec.push(forem_core::social_image::card::BackgroundBlob {
            x,
            y,
            rx,
            ry,
            color,
        });
    }
    let canvas = forem_core::social_image::card::draw_background(base_rgba, &blob_vec);
    Ok(RubySocialCanvas::new(canvas))
}

fn social_image_draw_window(ruby: &Ruby, canvas: &RubySocialCanvas) -> Result<(), Error> {
    let mut borrow = canvas.0.borrow_mut();
    let dst = borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::draw_window(dst);
    Ok(())
}

fn social_image_draw_profile_window(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    brand_color: RString,
) -> Result<(), Error> {
    let brand = parse_rgba_arg(ruby, brand_color)?;
    let mut borrow = canvas.0.borrow_mut();
    let dst = borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::draw_profile_window(dst, brand);
    Ok(())
}

fn social_image_render_text(
    ruby: &Ruby,
    kind: RString,
    text: RString,
    font_path: RString,
    pointsize: f64,
    color: RString,
    width: Option<usize>,
) -> Result<RubySocialCanvas, Error> {
    let kind_str = std::str::from_utf8(unsafe { kind.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid kind encoding"))?
        .to_owned();
    let text_str = std::str::from_utf8(unsafe { text.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid text encoding"))?
        .to_owned();
    let font_path_str = std::str::from_utf8(unsafe { font_path.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid font path encoding"))?
        .to_owned();
    let rgba = parse_rgba_arg(ruby, color)?;
    let font_bytes = load_cached_font_bytes(ruby, &font_path_str)?;
    let font = forem_core::social_image::Font::from_bytes(&font_bytes)
        .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?;

    let canvas = match (kind_str.as_str(), width) {
        ("caption", Some(w)) => forem_core::social_image::text::render_caption(
            &font, &text_str, pointsize, rgba, w, -4.0,
        ),
        _ => forem_core::social_image::text::render_label(&font, &text_str, pointsize, rgba),
    };
    Ok(RubySocialCanvas::new(canvas))
}

fn social_image_add_logo(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    logo: &RubySocialCanvas,
) -> Result<(), Error> {
    let logo_borrow = logo.0.borrow();
    let logo_c = logo_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "logo SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_logo(dst_c, logo_c);
    Ok(())
}

fn social_image_add_quote(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    quote_image: &RubySocialCanvas,
    font_path: RString,
    accent_color: RString,
) -> Result<(), Error> {
    let font_path_str = std::str::from_utf8(unsafe { font_path.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid font path encoding"))?
        .to_owned();
    let accent = parse_rgba_arg(ruby, accent_color)?;
    let font_bytes = load_cached_font_bytes(ruby, &font_path_str)?;
    let font = forem_core::social_image::Font::from_bytes(&font_bytes)
        .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?;
    let quote_borrow = quote_image.0.borrow();
    let quote_c = quote_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "quote SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_quote(dst_c, quote_c, &font, accent);
    Ok(())
}

fn social_image_add_profile_image(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    author_image: &RubySocialCanvas,
    rounded_mask: &RubySocialCanvas,
) -> Result<(), Error> {
    let author_borrow = author_image.0.borrow();
    let author_c = author_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "author SocialCanvas has been destroyed",
        )
    })?;
    let mask_borrow = rounded_mask.0.borrow();
    let mask_c = mask_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "mask SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_profile_image(dst_c, author_c, mask_c);
    Ok(())
}

fn social_image_add_profile_card_avatar(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    author_image: &RubySocialCanvas,
    rounded_mask: &RubySocialCanvas,
) -> Result<(), Error> {
    let author_borrow = author_image.0.borrow();
    let author_c = author_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "author SocialCanvas has been destroyed",
        )
    })?;
    let mask_borrow = rounded_mask.0.borrow();
    let mask_c = mask_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "mask SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_profile_card_avatar(dst_c, author_c, mask_c);
    Ok(())
}

fn social_image_add_profile_header(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    name_image: &RubySocialCanvas,
    handle_image: &RubySocialCanvas,
    follow_image: &RubySocialCanvas,
) -> Result<(), Error> {
    let name_borrow = name_image.0.borrow();
    let name_c = name_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "name SocialCanvas has been destroyed",
        )
    })?;
    let handle_borrow = handle_image.0.borrow();
    let handle_c = handle_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "handle SocialCanvas has been destroyed",
        )
    })?;
    let follow_borrow = follow_image.0.borrow();
    let follow_c = follow_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "follow SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_profile_header(dst_c, name_c, handle_c, follow_c);
    Ok(())
}

fn social_image_add_profile_bio(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    bio_image: &RubySocialCanvas,
) -> Result<(), Error> {
    let bio_borrow = bio_image.0.borrow();
    let bio_c = bio_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "bio SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_profile_bio(dst_c, bio_c);
    Ok(())
}

fn social_image_add_profile_meta(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    meta_image: &RubySocialCanvas,
) -> Result<(), Error> {
    let meta_borrow = meta_image.0.borrow();
    let meta_c = meta_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "meta SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_profile_meta(dst_c, meta_c);
    Ok(())
}

fn social_image_add_byline(
    ruby: &Ruby,
    canvas: &RubySocialCanvas,
    name_image: &RubySocialCanvas,
    meta_image: &RubySocialCanvas,
) -> Result<(), Error> {
    let name_borrow = name_image.0.borrow();
    let name_c = name_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "name SocialCanvas has been destroyed",
        )
    })?;
    let meta_borrow = meta_image.0.borrow();
    let meta_c = meta_borrow.as_ref().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "meta SocialCanvas has been destroyed",
        )
    })?;
    let mut dst_borrow = canvas.0.borrow_mut();
    let dst_c = dst_borrow.as_mut().ok_or_else(|| {
        Error::new(
            ruby.exception_runtime_error(),
            "SocialCanvas has been destroyed",
        )
    })?;
    forem_core::social_image::card::add_byline(dst_c, name_c, meta_c);
    Ok(())
}

const COMMENT_STATIC_CTX_LEN: usize = 59;
const COMMENT_VIEW_CTX_LEN: usize = 18;
const COMMENT_AUTHOR_STRIDE: usize = 19;
const COMMENT_NODE_STRIDE: usize = 19;

#[inline]
pub(crate) unsafe fn borrow_utf8_rstr<'a>(val: Value) -> Option<&'a str> {
    let rstr = RString::from_value(val)?;
    if !rstr.is_utf8_compatible_encoding() {
        return None;
    }
    let s = rstr.test_as_str()?;
    Some(std::str::from_utf8_unchecked(std::slice::from_raw_parts(
        s.as_ptr(),
        s.len(),
    )))
}

#[inline]
pub(crate) unsafe fn borrow_opt_utf8_rstr<'a>(val: Value) -> Option<Option<&'a str>> {
    if val.is_nil() {
        return Some(None);
    }
    borrow_utf8_rstr(val).map(Some)
}

#[inline]
pub(crate) fn extract_i64_val(val: Value) -> Option<i64> {
    Integer::from_value(val)?.to_i64().ok()
}

#[inline]
pub(crate) fn extract_opt_i64_val(val: Value) -> Option<Option<i64>> {
    if val.is_nil() {
        return Some(None);
    }
    extract_i64_val(val).map(Some)
}

#[inline]
pub(crate) fn exact_stride_chunks<T>(
    slice: &[T],
    stride: usize,
) -> Option<std::slice::ChunksExact<'_, T>> {
    let chunks = slice.chunks_exact(stride);
    if chunks.remainder().is_empty() {
        Some(chunks)
    } else {
        None
    }
}

fn render_comment_tree(
    ruby: &Ruby,
    static_ctx_arr: RArray,
    view_ctx_arr: RArray,
    authors_arr: RArray,
    nodes_flat_arr: RArray,
    root_count: usize,
) -> Option<RArray> {
    // SAFETY: All `RArray::as_slice` and `RString::test_as_str` borrows below are held only
    // within this inner block while pure-Rust `forem_core::comment_tree::render_comment_tree`
    // runs. No Ruby VM calls or object allocations occur until the block ends and all borrows
    // are dropped.
    let output = unsafe {
        let s = static_ctx_arr.as_slice();
        if s.len() != COMMENT_STATIC_CTX_LEN {
            return None;
        }
        let months_arr = RArray::from_value(s[56])?;
        let months_slice = months_arr.as_slice();
        if months_slice.len() != 12 {
            return None;
        }
        let mut abbr_month_names = [""; 12];
        for (idx, &m_val) in months_slice.iter().enumerate() {
            abbr_month_names[idx] = borrow_utf8_rstr(m_val)?;
        }

        let static_ctx = forem_core::comment_tree::CommentStaticContext {
            icon_collapse: borrow_utf8_rstr(s[0])?,
            icon_expand: borrow_utf8_rstr(s[1])?,
            icon_info: borrow_utf8_rstr(s[2])?,
            icon_small_medal: borrow_utf8_rstr(s[3])?,
            icon_small_overflow_horizontal: borrow_utf8_rstr(s[4])?,
            icon_small_heart: borrow_utf8_rstr(s[5])?,
            icon_small_heart_filled: borrow_utf8_rstr(s[6])?,
            icon_small_comment: borrow_utf8_rstr(s[7])?,
            icon_small_thread: borrow_utf8_rstr(s[8])?,
            subscription_icon_html: borrow_utf8_rstr(s[9])?,
            subscription_icon_no_link_html: borrow_utf8_rstr(s[10])?,
            community_leader_icon_html: borrow_utf8_rstr(s[11])?,
            favorites_enabled: s[12].to_bool(),
            favorite_static_data_attrs: borrow_utf8_rstr(s[13])?,
            favorite_favorited_inner_html: borrow_utf8_rstr(s[14])?,
            t_comment_deleted: borrow_utf8_rstr(s[15])?,
            t_comment_hidden: borrow_utf8_rstr(s[16])?,
            t_quality_low: borrow_utf8_rstr(s[17])?,
            t_quality_conduct: borrow_utf8_rstr(s[18])?,
            t_quality_superlow: borrow_utf8_rstr(s[19])?,
            t_quality_hidden_visible: borrow_utf8_rstr(s[20])?,
            t_quality_hidden_accessible: borrow_utf8_rstr(s[21])?,
            t_users_details_template: borrow_utf8_rstr(s[22])?,
            t_edited_text_html_template: borrow_utf8_rstr(s[23])?,
            t_edited_short_html: borrow_utf8_rstr(s[24])?,
            t_ai_some_description: borrow_utf8_rstr(s[25])?,
            t_ai_some_label: borrow_utf8_rstr(s[26])?,
            t_ai_auto_description: borrow_utf8_rstr(s[27])?,
            t_ai_auto_label: borrow_utf8_rstr(s[28])?,
            t_menu_aria_label: borrow_utf8_rstr(s[29])?,
            t_menu_copy_aria_template: borrow_utf8_rstr(s[30])?,
            t_menu_copy_text: borrow_utf8_rstr(s[31])?,
            t_menu_settings_aria_template: borrow_utf8_rstr(s[32])?,
            t_menu_unhide_aria_template: borrow_utf8_rstr(s[33])?,
            t_menu_unhide_text: borrow_utf8_rstr(s[34])?,
            t_menu_hide_aria_template: borrow_utf8_rstr(s[35])?,
            t_menu_hide_text: borrow_utf8_rstr(s[36])?,
            t_menu_admin_profile_text: borrow_utf8_rstr(s[37])?,
            t_menu_admin_profile_aria_template: borrow_utf8_rstr(s[38])?,
            t_menu_moderate_aria_template: borrow_utf8_rstr(s[39])?,
            t_menu_report_aria_template: borrow_utf8_rstr(s[40])?,
            t_heart_aria_label: borrow_utf8_rstr(s[41])?,
            t_heart_count_html_template: borrow_utf8_rstr(s[42])?,
            t_nbsp_likes_one_template: borrow_utf8_rstr(s[43])?,
            t_nbsp_likes_other_template: borrow_utf8_rstr(s[44])?,
            t_heart_title: borrow_utf8_rstr(s[45])?,
            t_reply_text: borrow_utf8_rstr(s[46])?,
            t_thread_text: borrow_utf8_rstr(s[47])?,
            t_follow_user_text: borrow_utf8_rstr(s[48])?,
            t_follow_user_aria_template: borrow_utf8_rstr(s[49])?,
            t_sticky_email: borrow_utf8_rstr(s[50])?,
            t_sticky_location: borrow_utf8_rstr(s[51])?,
            t_sticky_joined: borrow_utf8_rstr(s[52])?,
            time_format_short: borrow_utf8_rstr(s[53])?,
            time_format_short_with_yy: borrow_utf8_rstr(s[54])?,
            time_format_short_with_year: borrow_utf8_rstr(s[55])?,
            abbr_month_names,
            prior_cloudflare_domain: borrow_opt_utf8_rstr(s[57])?,
            current_cloudflare_domain: borrow_opt_utf8_rstr(s[58])?,
        };

        let v = view_ctx_arr.as_slice();
        if v.len() != COMMENT_VIEW_CTX_LEN {
            return None;
        }
        let view_ctx = forem_core::comment_tree::CommentViewContext {
            has_commentable: v[0].to_bool(),
            commentable_path: borrow_utf8_rstr(v[1])?,
            commentable_user_id_str: borrow_utf8_rstr(v[2])?,
            ama_or_op_banner: borrow_utf8_rstr(v[3])?,
            app_base_url: borrow_utf8_rstr(v[4])?,
            comment_base_url: borrow_utf8_rstr(v[5])?,
            contextual_use_permalink: v[6].to_bool(),
            article_path: borrow_opt_utf8_rstr(v[7])?,
            mascot_image_tag_html: borrow_utf8_rstr(v[8])?,
            billboard_async_url: borrow_utf8_rstr(v[9])?,
            has_root_comment: v[10].to_bool(),
            root_comment_hidden: v[11].to_bool(),
            discussion_lock: v[12].to_bool(),
            is_admin: v[13].to_bool(),
            is_view_root: v[14].to_bool(),
            current_year: i32::try_from(extract_i64_val(v[15])?).ok()?,
            current_comment_index: extract_opt_i64_val(v[16])?,
            shown_billboard: v[17].to_bool(),
        };

        let a_chunks = exact_stride_chunks(authors_arr.as_slice(), COMMENT_AUTHOR_STRIDE)?;
        let mut authors = Vec::with_capacity(a_chunks.len());
        for chunk in a_chunks {
            let mut header_fields = Vec::new();
            if !chunk[16].is_nil() {
                let hf_arr = RArray::from_value(chunk[16])?;
                let hf_chunks = exact_stride_chunks(hf_arr.as_slice(), 2)?;
                header_fields.reserve(hf_chunks.len());
                for pair in hf_chunks {
                    header_fields.push((borrow_utf8_rstr(pair[0])?, borrow_utf8_rstr(pair[1])?));
                }
            }
            let created_at = match extract_opt_i64_val(chunk[17])? {
                Some(tv_sec) => Some((tv_sec, extract_i64_val(chunk[18])?)),
                None => None,
            };
            authors.push(forem_core::comment_tree::CommentAuthorInput {
                user_id: extract_i64_val(chunk[0])?,
                name: borrow_utf8_rstr(chunk[1])?,
                username: borrow_utf8_rstr(chunk[2])?,
                user_url: borrow_utf8_rstr(chunk[3])?,
                profile_image_50: borrow_utf8_rstr(chunk[4])?,
                profile_image_90: borrow_utf8_rstr(chunk[5])?,
                org_name: borrow_opt_utf8_rstr(chunk[6])?,
                is_op: chunk[7].to_bool(),
                by_staff_account: chunk[8].to_bool(),
                is_subscriber: chunk[9].to_bool(),
                is_community_leader: chunk[10].to_bool(),
                smallest_color_hex: borrow_utf8_rstr(chunk[11])?,
                card_color_fallback: borrow_opt_utf8_rstr(chunk[12])?,
                tag_line: borrow_opt_utf8_rstr(chunk[13])?,
                displayed_email: borrow_opt_utf8_rstr(chunk[14])?,
                location: borrow_opt_utf8_rstr(chunk[15])?,
                header_fields,
                created_at,
            });
        }

        let n_chunks = exact_stride_chunks(nodes_flat_arr.as_slice(), COMMENT_NODE_STRIDE)?;
        let mut nodes = Vec::with_capacity(n_chunks.len());
        for chunk in n_chunks {
            let ancestry = borrow_opt_utf8_rstr(chunk[2])?;
            let (depth, is_root) = match extract_opt_i64_val(chunk[3])? {
                Some(explicit_depth) => (usize::try_from(explicit_depth).ok()?, chunk[4].to_bool()),
                None => forem_core::comment_tree::depth_and_root_from_ancestry(ancestry),
            };
            let created_at = match extract_opt_i64_val(chunk[14])? {
                Some(tv_sec) => Some((tv_sec, extract_i64_val(chunk[15])?)),
                None => None,
            };
            let edited_at = match extract_opt_i64_val(chunk[16])? {
                Some(tv_sec) => Some((tv_sec, extract_i64_val(chunk[17])?)),
                None => None,
            };
            nodes.push(forem_core::comment_tree::CommentNodeInput {
                id: extract_i64_val(chunk[0])?,
                author_idx: usize::try_from(extract_i64_val(chunk[1])?).ok()?,
                depth,
                is_root,
                score: extract_i64_val(chunk[5])?,
                deleted: chunk[6].to_bool(),
                hidden_by_commentable_user: chunk[7].to_bool(),
                is_root_comment: chunk[8].to_bool(),
                public_reactions_count: extract_i64_val(chunk[9])?,
                favorited_by_user_id: extract_opt_i64_val(chunk[10])?,
                id_code: borrow_utf8_rstr(chunk[11])?,
                processed_html: borrow_utf8_rstr(chunk[12])?,
                ai_disclosure_level: u8::try_from(extract_i64_val(chunk[13])?).ok()?,
                created_at,
                edited_at,
                child_count: usize::try_from(extract_i64_val(chunk[18])?).ok()?,
            });
        }

        forem_core::comment_tree::render_comment_tree(
            &static_ctx,
            &view_ctx,
            &authors,
            &nodes,
            root_count,
        )
    }?;

    let out_ary = ruby.ary_new_capa(3);
    out_ary.push(ruby.str_new(&output.html)).ok()?;
    match output.current_comment_index {
        Some(idx) => out_ary.push(ruby.integer_from_i64(idx)).ok()?,
        None => out_ary.push(ruby.qnil()).ok()?,
    }
    if output.shown_billboard {
        out_ary.push(ruby.qtrue()).ok()?;
    } else {
        out_ary.push(ruby.qfalse()).ok()?;
    }
    Some(out_ary)
}

const STORY_CARD_STATIC_CTX_LEN: usize = 38;
const STORY_CARD_VIEW_CTX_LEN: usize = 16;
const STORY_AUTHOR_STRIDE: usize = 6;
const STORY_ORG_STRIDE: usize = 3;
const STORY_CARD_STRIDE: usize = 31;

#[allow(clippy::too_many_arguments)]
fn render_tag_link(
    ruby: &Ruby,
    tag_name: RString,
    tag_route: RString,
    bg_color_hex: RString,
    filled: bool,
    monochrome: bool,
    classes: RString,
    path_suffix: RString,
) -> Option<RString> {
    // SAFETY: All `RString` byte borrows live strictly inside this block while pure-Rust
    // `forem_core::story_card::render_tag_link` runs; no Ruby VM calls occur until all
    // borrows are dropped.
    let html = unsafe {
        if !tag_name.is_utf8_compatible_encoding()
            || !tag_route.is_utf8_compatible_encoding()
            || !bg_color_hex.is_utf8_compatible_encoding()
            || !classes.is_utf8_compatible_encoding()
            || !path_suffix.is_utf8_compatible_encoding()
        {
            return None;
        }
        forem_core::story_card::render_tag_link(
            tag_name.test_as_str()?,
            tag_route.test_as_str()?,
            bg_color_hex.test_as_str()?,
            filled,
            monochrome,
            classes.test_as_str()?,
            path_suffix.test_as_str()?,
        )
    }?;
    Some(ruby.str_new(&html))
}

fn render_story_cards(
    ruby: &Ruby,
    static_ctx_arr: RArray,
    view_ctx_arr: RArray,
    authors_arr: RArray,
    orgs_arr: RArray,
    cards_flat_arr: RArray,
) -> Option<RString> {
    // SAFETY: All `RArray::as_slice` and `RString` borrows live strictly inside this block
    // while pure-Rust `forem_core::story_card::render_story_cards` runs. Zero Ruby VM calls
    // or allocations happen until the block ends and every borrow has been dropped.
    let html = unsafe {
        let s = static_ctx_arr.as_slice();
        if s.len() != STORY_CARD_STATIC_CTX_LEN {
            return None;
        }
        let months_arr = RArray::from_value(s[35])?;
        let months_slice = months_arr.as_slice();
        if months_slice.len() != 12 {
            return None;
        }
        let mut abbr_month_names = [""; 12];
        for (idx, &m_val) in months_slice.iter().enumerate() {
            abbr_month_names[idx] = borrow_utf8_rstr(m_val)?;
        }

        let static_ctx = forem_core::story_card::StoryCardStaticContext {
            subscription_icon_html: borrow_utf8_rstr(s[0])?,
            community_leader_icon_html: borrow_utf8_rstr(s[1])?,
            favorites_enabled: s[2].to_bool(),
            icon_favorite_checked_curation: borrow_utf8_rstr(s[3])?,
            icon_pin_svg: borrow_utf8_rstr(s[4])?,
            icon_small_favorite_filled: borrow_utf8_rstr(s[5])?,
            icon_small_favorite_checked: borrow_utf8_rstr(s[6])?,
            icon_small_comment: borrow_utf8_rstr(s[7])?,
            icon_small_save_svg: borrow_utf8_rstr(s[8])?,
            icon_small_save_filled_svg: borrow_utf8_rstr(s[9])?,
            primary_brand_color_hex: borrow_utf8_rstr(s[10])?,
            escape_html_entities_in_json: s[11].to_bool(),
            t_users_details_template: borrow_utf8_rstr(s[12])?,
            t_users_follow: borrow_utf8_rstr(s[13])?,
            t_for_org_html_template: borrow_utf8_rstr(s[14])?,
            t_picked_by_you: borrow_utf8_rstr(s[15])?,
            t_picked_by_user_template: borrow_utf8_rstr(s[16])?,
            t_favorited: borrow_utf8_rstr(s[17])?,
            t_pinned_article: borrow_utf8_rstr(s[18])?,
            t_comments_aria_template: borrow_utf8_rstr(s[19])?,
            t_reactions_count_one_html: borrow_utf8_rstr(s[20])?,
            t_reactions_count_other_html_template: borrow_utf8_rstr(s[21])?,
            t_start_discussion: borrow_utf8_rstr(s[22])?,
            t_further_discussion: borrow_utf8_rstr(s[23])?,
            t_curation_comments_one: borrow_utf8_rstr(s[24])?,
            t_curation_comments_other_template: borrow_utf8_rstr(s[25])?,
            t_comments_count_one_html: borrow_utf8_rstr(s[26])?,
            t_comments_count_other_html_template: borrow_utf8_rstr(s[27])?,
            t_comments_add: borrow_utf8_rstr(s[28])?,
            t_reading_time_one: borrow_utf8_rstr(s[29])?,
            t_reading_time_other_template: borrow_utf8_rstr(s[30])?,
            t_save_aria_template: borrow_utf8_rstr(s[31])?,
            t_save_title_template: borrow_utf8_rstr(s[32])?,
            time_format_short: borrow_utf8_rstr(s[33])?,
            time_format_short_with_yy: borrow_utf8_rstr(s[34])?,
            abbr_month_names,
            prior_cloudflare_domain: borrow_opt_utf8_rstr(s[36])?,
            current_cloudflare_domain: borrow_opt_utf8_rstr(s[37])?,
        };

        let v = view_ctx_arr.as_slice();
        if v.len() != STORY_CARD_VIEW_CTX_LEN {
            return None;
        }
        let cover_mode = match extract_i64_val(v[6])? {
            0 => forem_core::story_card::CoverImageMode::Passthrough,
            1 => forem_core::story_card::CoverImageMode::Cloudflare {
                domain: borrow_utf8_rstr(v[7])?,
                directory: borrow_utf8_rstr(v[8])?,
                default_height: borrow_utf8_rstr(v[9])?,
                default_fit: borrow_utf8_rstr(v[10])?,
            },
            2 => forem_core::story_card::CoverImageMode::ExplicitOnly,
            _ => return None,
        };

        let allowed_arr = RArray::from_value(v[12])?;
        let allowed_slice = allowed_arr.as_slice();
        let mut allowed_flare_tags = Vec::with_capacity(allowed_slice.len());
        for &val in allowed_slice {
            allowed_flare_tags.push(borrow_utf8_rstr(val)?);
        }

        let valid_arr = RArray::from_value(v[13])?;
        let valid_slice = valid_arr.as_slice();
        let mut valid_flare_tags = Vec::with_capacity(valid_slice.len());
        for &val in valid_slice {
            valid_flare_tags.push(borrow_utf8_rstr(val)?);
        }

        let icons_arr = RArray::from_value(v[14])?;
        let icons_slice = icons_arr.as_slice();
        let mut reaction_icon_htmls = Vec::with_capacity(icons_slice.len());
        for &val in icons_slice {
            reaction_icon_htmls.push(borrow_utf8_rstr(val)?);
        }

        let tag_colors_arr = RArray::from_value(v[15])?;
        let tag_color_chunks = exact_stride_chunks(tag_colors_arr.as_slice(), 2)?;
        let mut tag_bg_colors = Vec::with_capacity(tag_color_chunks.len());
        for pair in tag_color_chunks {
            tag_bg_colors.push((borrow_utf8_rstr(pair[0])?, borrow_utf8_rstr(pair[1])?));
        }

        let view_ctx = forem_core::story_card::StoryCardViewContext {
            feed_style_rich: v[0].to_bool(),
            curation_view: v[1].to_bool(),
            show_bookmark_buttons: v[2].to_bool(),
            assigned_user_id: extract_opt_i64_val(v[3])?,
            current_year: i32::try_from(extract_i64_val(v[4])?).ok()?,
            default_base_url: borrow_utf8_rstr(v[5])?,
            cover_mode,
            except_flare_tag: borrow_opt_utf8_rstr(v[11])?,
            allowed_flare_tags,
            valid_flare_tags,
            reaction_icon_htmls,
            tag_bg_colors,
        };

        let a_chunks = exact_stride_chunks(authors_arr.as_slice(), STORY_AUTHOR_STRIDE)?;
        let mut authors = Vec::with_capacity(a_chunks.len());
        for chunk in a_chunks {
            authors.push(forem_core::story_card::StoryAuthorInput {
                user_id: extract_i64_val(chunk[0])?,
                name: borrow_utf8_rstr(chunk[1])?,
                username: borrow_utf8_rstr(chunk[2])?,
                profile_image_90: borrow_utf8_rstr(chunk[3])?,
                is_subscriber: chunk[4].to_bool(),
                is_community_leader: chunk[5].to_bool(),
            });
        }

        let o_chunks = exact_stride_chunks(orgs_arr.as_slice(), STORY_ORG_STRIDE)?;
        let mut orgs = Vec::with_capacity(o_chunks.len());
        for chunk in o_chunks {
            orgs.push(forem_core::story_card::StoryOrgInput {
                slug: borrow_utf8_rstr(chunk[0])?,
                name: borrow_utf8_rstr(chunk[1])?,
                profile_image_90: borrow_utf8_rstr(chunk[2])?,
            });
        }

        let c_chunks = exact_stride_chunks(cards_flat_arr.as_slice(), STORY_CARD_STRIDE)?;
        let mut cards = Vec::with_capacity(c_chunks.len());
        for chunk in c_chunks {
            let org_idx = match extract_opt_i64_val(chunk[2])? {
                Some(idx) => Some(usize::try_from(idx).ok()?),
                None => None,
            };
            let displayable_published_at = match extract_opt_i64_val(chunk[19])? {
                Some(tv_sec) => Some((tv_sec, extract_i64_val(chunk[20])?)),
                None => None,
            };
            let mut reaction_icon_indices = Vec::new();
            if !chunk[25].is_nil() {
                let idx_arr = RArray::from_value(chunk[25])?;
                let idx_slice = idx_arr.as_slice();
                reaction_icon_indices.reserve(idx_slice.len());
                for &idx_val in idx_slice {
                    reaction_icon_indices.push(usize::try_from(extract_i64_val(idx_val)?).ok()?);
                }
            }
            cards.push(forem_core::story_card::StoryCardInput {
                id: extract_i64_val(chunk[0])?,
                author_idx: usize::try_from(extract_i64_val(chunk[1])?).ok()?,
                org_idx,
                featured: chunk[3].to_bool(),
                pinned: chunk[4].to_bool(),
                type_of: borrow_utf8_rstr(chunk[5])?,
                title: borrow_utf8_rstr(chunk[6])?,
                path: borrow_utf8_rstr(chunk[7])?,
                explicit_article_url: borrow_opt_utf8_rstr(chunk[8])?,
                main_image: borrow_opt_utf8_rstr(chunk[9])?,
                explicit_cover_url: borrow_opt_utf8_rstr(chunk[10])?,
                main_image_height: extract_opt_i64_val(chunk[11])?,
                main_image_bg_hex: borrow_opt_utf8_rstr(chunk[12])?,
                video: borrow_opt_utf8_rstr(chunk[13])?,
                video_thumbnail_url: borrow_opt_utf8_rstr(chunk[14])?,
                cloudinary_video_url: borrow_opt_utf8_rstr(chunk[15])?,
                video_duration_str: borrow_opt_utf8_rstr(chunk[16])?,
                context_note_html: borrow_opt_utf8_rstr(chunk[17])?,
                published: chunk[18].to_bool(),
                displayable_published_at,
                published_at_int: extract_i64_val(chunk[21])?,
                cached_tag_list: borrow_utf8_rstr(chunk[22])?,
                status_body_preview_html: borrow_opt_utf8_rstr(chunk[23])?,
                public_reactions_count: extract_i64_val(chunk[24])?,
                reaction_icon_indices,
                favorited_by_user_id: extract_opt_i64_val(chunk[26])?,
                curation_picker_state: u8::try_from(extract_i64_val(chunk[27])?).ok()?,
                favorited_by_username: borrow_opt_utf8_rstr(chunk[28])?,
                comments_count: extract_i64_val(chunk[29])?,
                reading_time: extract_i64_val(chunk[30])?,
            });
        }

        forem_core::story_card::render_story_cards(&static_ctx, &view_ctx, &authors, &orgs, &cards)
    }?;

    Some(ruby.str_new(&html))
}

/// Runs a pure-Rust `Send` closure with Ruby's Global VM Lock (GVL) released via
/// `rb_thread_call_without_gvl` and catches any Rust panic before crossing the C FFI boundary.
///
/// Because `Ruby`, `Value`, and `RString` are `!Send`, the `F: Send` bound statically prevents
/// touching any Ruby VM object while the GVL is released.
fn without_gvl<F, T>(ruby: &Ruby, f: F) -> Result<T, Error>
where
    F: FnOnce() -> T + Send,
    T: Send,
{
    struct GvlPayload<F, T> {
        func: Option<F>,
        output: Option<std::thread::Result<T>>,
    }

    unsafe extern "C" fn gvl_trampoline<F, T>(data: *mut std::ffi::c_void) -> *mut std::ffi::c_void
    where
        F: FnOnce() -> T + Send,
        T: Send,
    {
        let payload = unsafe { &mut *(data as *mut GvlPayload<F, T>) };
        if let Some(func) = payload.func.take() {
            payload.output = Some(std::panic::catch_unwind(std::panic::AssertUnwindSafe(func)));
        }
        std::ptr::null_mut()
    }

    let mut payload = GvlPayload {
        func: Some(f),
        output: None,
    };
    unsafe {
        rb_sys::rb_thread_call_without_gvl(
            Some(gvl_trampoline::<F, T>),
            (&mut payload as *mut GvlPayload<F, T>).cast::<std::ffi::c_void>(),
            None,
            std::ptr::null_mut(),
        );
    }

    match payload.output {
        Some(Ok(value)) => Ok(value),
        Some(Err(panic_payload)) => {
            let msg = if let Some(s) = panic_payload.downcast_ref::<&str>() {
                (*s).to_owned()
            } else if let Some(s) = panic_payload.downcast_ref::<String>() {
                s.clone()
            } else {
                "unexpected panic inside native image operation".to_owned()
            };
            Err(Error::new(ruby.exception_runtime_error(), msg))
        }
        None => Err(Error::new(
            ruby.exception_runtime_error(),
            "native image operation interrupted before completion",
        )),
    }
}

fn load_optional_font_bytes(
    ruby: &Ruby,
    font_path: Option<RString>,
) -> Result<Option<Arc<Vec<u8>>>, Error> {
    let Some(path_rstr) = font_path else {
        return Ok(None);
    };
    let path_str = std::str::from_utf8(unsafe { path_rstr.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid font path encoding"))?
        .to_owned();
    load_cached_font_bytes(ruby, &path_str).map(Some)
}

fn with_font_ref<T>(
    font_bytes: Option<&[u8]>,
    f: impl FnOnce(Option<&forem_core::social_image::Font<'_>>) -> Result<T, String>,
) -> Result<T, String> {
    match font_bytes {
        Some(bytes) => {
            let font =
                forem_core::social_image::Font::from_bytes(bytes).map_err(|e| e.to_string())?;
            f(Some(&font))
        }
        None => f(None),
    }
}

fn render_profile_image_png(ruby: &Ruby, flat_traits: RArray) -> Result<RString, Error> {
    let owned = extract_utf8_string_vec(flat_traits).ok_or_else(|| {
        Error::new(
            ruby.exception_arg_error(),
            "expected array of UTF-8 trait strings",
        )
    })?;
    let refs: Vec<&str> = owned.iter().map(String::as_str).collect();
    let traits = forem_core::social_image::avatar::ProfileAvatarTraits::from_flat_strings(&refs)
        .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?;
    let png = without_gvl(ruby, move || {
        forem_core::social_image::avatar::render_profile_avatar_png(&traits)
            .map_err(|e| e.to_string())
    })?
    .map_err(|msg| Error::new(ruby.exception_runtime_error(), msg))?;
    Ok(ruby.str_from_slice(&png))
}

fn image_inspect(ruby: &Ruby, bytes: RString) -> Result<(String, u32, u32, usize, u8), Error> {
    let info = {
        let slice = unsafe { bytes.as_slice() };
        forem_core::image_ops::inspect_image(slice)
            .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?
    };
    Ok((
        info.format.as_str().to_owned(),
        info.width,
        info.height,
        info.frame_count,
        info.exif_orientation,
    ))
}

fn image_strip_and_auto_orient(
    ruby: &Ruby,
    bytes: RString,
    frame_strip_max: usize,
) -> Result<Option<RString>, Error> {
    let input = unsafe { bytes.as_slice() }.to_vec();
    let result = without_gvl(ruby, move || {
        forem_core::image_ops::strip_and_auto_orient(&input, frame_strip_max)
            .map_err(|e| e.to_string())
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok(result.map(|buf| ruby.str_from_slice(&buf)))
}

fn image_resize_to_fill(
    ruby: &Ruby,
    bytes: RString,
    width: usize,
    height: usize,
    gravity: RString,
    font_path: Option<RString>,
) -> Result<(RString, String), Error> {
    let input = unsafe { bytes.as_slice() }.to_vec();
    let grav = std::str::from_utf8(unsafe { gravity.as_slice() })
        .map_err(|_| Error::new(ruby.exception_arg_error(), "invalid gravity encoding"))?
        .to_owned();
    let font_bytes = load_optional_font_bytes(ruby, font_path)?;
    let (out, fmt) = without_gvl(ruby, move || {
        with_font_ref(font_bytes.as_deref().map(Vec::as_slice), |font| {
            forem_core::image_ops::resize_to_fill_bytes(&input, width, height, &grav, font)
                .map_err(|e| e.to_string())
        })
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok((ruby.str_from_slice(&out), fmt.as_str().to_owned()))
}

fn image_resize_to_limit(
    ruby: &Ruby,
    bytes: RString,
    max_width: Option<usize>,
    max_height: Option<usize>,
    font_path: Option<RString>,
) -> Result<(RString, String), Error> {
    let input = unsafe { bytes.as_slice() }.to_vec();
    let font_bytes = load_optional_font_bytes(ruby, font_path)?;
    let (out, fmt) = without_gvl(ruby, move || {
        with_font_ref(font_bytes.as_deref().map(Vec::as_slice), |font| {
            forem_core::image_ops::resize_to_limit_bytes(&input, max_width, max_height, font)
                .map_err(|e| e.to_string())
        })
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok((ruby.str_from_slice(&out), fmt.as_str().to_owned()))
}

fn image_convert_to_png(
    ruby: &Ruby,
    bytes: RString,
    font_path: Option<RString>,
) -> Result<RString, Error> {
    image_convert_to_png_checked(ruby, bytes, font_path, false)
}

fn image_convert_to_png_checked(
    ruby: &Ruby,
    bytes: RString,
    font_path: Option<RString>,
    reject_blank: bool,
) -> Result<RString, Error> {
    let input = unsafe { bytes.as_slice() }.to_vec();
    let font_bytes = load_optional_font_bytes(ruby, font_path)?;
    let png = without_gvl(ruby, move || {
        with_font_ref(font_bytes.as_deref().map(Vec::as_slice), |font| {
            forem_core::image_ops::convert_to_png_bytes_with_options(&input, font, reject_blank)
                .map_err(|e| e.to_string())
        })
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok(ruby.str_from_slice(&png))
}

fn subforem_resize_png(
    ruby: &Ruby,
    bytes: RString,
    width: usize,
    height: usize,
    font_path: Option<RString>,
) -> Result<RString, Error> {
    let input = unsafe { bytes.as_slice() }.to_vec();
    let font_bytes = load_optional_font_bytes(ruby, font_path)?;
    let png = without_gvl(ruby, move || {
        with_font_ref(font_bytes.as_deref().map(Vec::as_slice), |font| {
            forem_core::image_ops::subforem_resize_png(&input, width, height, font)
                .map_err(|e| e.to_string())
        })
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok(ruby.str_from_slice(&png))
}

fn subforem_social_image_png(
    ruby: &Ruby,
    logo_bytes: RString,
    bg_bytes: RString,
    custom_background: bool,
    font_path: Option<RString>,
) -> Result<RString, Error> {
    let logo = unsafe { logo_bytes.as_slice() }.to_vec();
    let bg = unsafe { bg_bytes.as_slice() }.to_vec();
    let font_bytes = load_optional_font_bytes(ruby, font_path)?;
    let png = without_gvl(ruby, move || {
        with_font_ref(font_bytes.as_deref().map(Vec::as_slice), |font| {
            forem_core::image_ops::subforem_social_image_png(&logo, &bg, custom_background, font)
                .map_err(|e| e.to_string())
        })
    })?
    .map_err(|msg| Error::new(ruby.exception_arg_error(), msg))?;
    Ok(ruby.str_from_slice(&png))
}

fn ahoy_signature(
    ruby: &Ruby,
    secret_token: RString,
    token: RString,
    campaign: RString,
    url: RString,
) -> Option<RString> {
    let sig_bytes = {
        // SAFETY: Pure Rust stack HMAC-SHA256; no Ruby VM calls while borrowing slices.
        let secret = unsafe { secret_token.as_slice() };
        let tok = unsafe { token.as_slice() };
        let camp = unsafe { campaign.as_slice() };
        let u = unsafe { url.as_slice() };
        forem_core::ahoy_link::ahoy_signature_bytes(secret, tok, camp, u)
    };
    let sig_str = std::str::from_utf8(&sig_bytes).ok()?;
    Some(ruby.str_new(sig_str))
}

fn ahoy_decorate_url(
    ruby: &Ruby,
    href: RString,
    app_domain: RString,
    token: RString,
    campaign: Option<RString>,
    secret_token: RString,
    external_base_url: Option<RString>,
) -> Value {
    if !href.is_utf8_compatible_encoding()
        || !app_domain.is_utf8_compatible_encoding()
        || !token.is_utf8_compatible_encoding()
        || campaign
            .as_ref()
            .is_some_and(|c| !c.is_utf8_compatible_encoding())
        || external_base_url
            .as_ref()
            .is_some_and(|u| !u.is_utf8_compatible_encoding())
    {
        return ruby.qnil().as_value();
    }

    let outcome = {
        // SAFETY: Pure Rust slice processing; all borrows end before returning to Ruby.
        let Ok(href_str) = std::str::from_utf8(unsafe { href.as_slice() }) else {
            return ruby.qnil().as_value();
        };
        let Ok(domain_str) = std::str::from_utf8(unsafe { app_domain.as_slice() }) else {
            return ruby.qnil().as_value();
        };
        let Ok(token_str) = std::str::from_utf8(unsafe { token.as_slice() }) else {
            return ruby.qnil().as_value();
        };
        let camp_str = match campaign.as_ref() {
            Some(c) => match std::str::from_utf8(unsafe { c.as_slice() }) {
                Ok(s) => Some(s),
                Err(_) => return ruby.qnil().as_value(),
            },
            None => None,
        };
        let secret_bytes = unsafe { secret_token.as_slice() };
        let ext_str = match external_base_url.as_ref() {
            Some(u) => match std::str::from_utf8(unsafe { u.as_slice() }) {
                Ok(s) => Some(s),
                Err(_) => return ruby.qnil().as_value(),
            },
            None => None,
        };
        forem_core::ahoy_link::ahoy_decorate_url(
            href_str,
            domain_str,
            token_str,
            camp_str,
            secret_bytes,
            ext_str,
        )
    };

    match outcome {
        forem_core::ahoy_link::UrlOutcome::Decorated(s) => ruby.str_new(&s).as_value(),
        forem_core::ahoy_link::UrlOutcome::Unchanged => ruby.qfalse().as_value(),
        forem_core::ahoy_link::UrlOutcome::DeferToRuby => ruby.qnil().as_value(),
    }
}

fn ahoy_decorate_html(
    ruby: &Ruby,
    html: RString,
    app_domain: RString,
    token: RString,
    campaign: Option<RString>,
    secret_token: RString,
    external_base_url: Option<RString>,
) -> Option<RString> {
    if !html.is_utf8_compatible_encoding()
        || !app_domain.is_utf8_compatible_encoding()
        || !token.is_utf8_compatible_encoding()
        || campaign
            .as_ref()
            .is_some_and(|c| !c.is_utf8_compatible_encoding())
        || external_base_url
            .as_ref()
            .is_some_and(|u| !u.is_utf8_compatible_encoding())
    {
        return None;
    }

    let rewritten: Option<String> = {
        // SAFETY: Pure Rust slice processing; all borrows end before allocating any Ruby String.
        let html_str = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        let domain_str = std::str::from_utf8(unsafe { app_domain.as_slice() }).ok()?;
        let token_str = std::str::from_utf8(unsafe { token.as_slice() }).ok()?;
        let camp_str = match campaign.as_ref() {
            Some(c) => Some(std::str::from_utf8(unsafe { c.as_slice() }).ok()?),
            None => None,
        };
        let secret_bytes = unsafe { secret_token.as_slice() };
        let ext_str = match external_base_url.as_ref() {
            Some(u) => Some(std::str::from_utf8(unsafe { u.as_slice() }).ok()?),
            None => None,
        };
        match forem_core::ahoy_link::ahoy_decorate_html(
            html_str,
            domain_str,
            token_str,
            camp_str,
            secret_bytes,
            ext_str,
        )? {
            Cow::Borrowed(_) => None,
            Cow::Owned(s) => Some(s),
        }
    };

    match rewritten {
        Some(s) => Some(ruby.str_new(&s)),
        None => Some(html),
    }
}

struct AhoyPayloadCtx<'a> {
    app_domain: &'a str,
    token: &'a str,
    campaign: Option<&'a str>,
    secret_token: &'a [u8],
    external_base_url: Option<&'a str>,
    hash_class_raw: rb_sys::VALUE,
    array_class_raw: rb_sys::VALUE,
    string_class_raw: rb_sys::VALUE,
    id_compare_by_identity: magnus::value::Id,
}

fn decorate_payload_value(
    ruby: &Ruby,
    val: Value,
    ctx: &AhoyPayloadCtx<'_>,
    depth: usize,
) -> Option<Value> {
    if depth > 32 {
        return None;
    }
    let class_raw = val.class().as_raw();
    if class_raw == ctx.string_class_raw {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        enum StrAction {
            KeepOriginal,
            Replace(String),
        }
        let action = {
            // SAFETY: Pure Rust slice borrow ends before any Ruby allocation.
            let s = std::str::from_utf8(unsafe { rstr.as_slice() }).ok()?;
            if s.contains("<a") {
                match forem_core::ahoy_link::ahoy_decorate_html(
                    s,
                    ctx.app_domain,
                    ctx.token,
                    ctx.campaign,
                    ctx.secret_token,
                    ctx.external_base_url,
                )? {
                    Cow::Borrowed(_) => StrAction::KeepOriginal,
                    Cow::Owned(owned) => StrAction::Replace(owned),
                }
            } else {
                match forem_core::ahoy_link::ahoy_decorate_url(
                    s,
                    ctx.app_domain,
                    ctx.token,
                    ctx.campaign,
                    ctx.secret_token,
                    ctx.external_base_url,
                ) {
                    forem_core::ahoy_link::UrlOutcome::Decorated(owned) => {
                        StrAction::Replace(owned)
                    }
                    forem_core::ahoy_link::UrlOutcome::Unchanged => StrAction::KeepOriginal,
                    forem_core::ahoy_link::UrlOutcome::DeferToRuby => return None,
                }
            }
        };
        return match action {
            StrAction::KeepOriginal => Some(val),
            StrAction::Replace(owned) => Some(ruby.str_new(&owned).as_value()),
        };
    }

    if class_raw == ctx.hash_class_raw {
        let hash = RHash::from_value(val)?;
        // Defer identity-compared hashes to Ruby so `Hash#transform_values` preserves
        // `compare_by_identity` and distinct same-content keys.
        if hash
            .funcall::<_, _, bool>(ctx.id_compare_by_identity, ())
            .ok()?
        {
            return None;
        }
        // Snapshot (key, value) pairs into a Ruby-managed Array so Ruby's GC scans and
        // updates every pending handle across recursive allocations / `GC.compact`.
        let len = hash.len();
        let pairs = ruby.ary_new_capa(len * 2);
        hash.foreach(|k: Value, v: Value| {
            pairs.push(k)?;
            pairs.push(v)?;
            Ok(ForEach::Continue)
        })
        .ok()?;
        let out = ruby.hash_new_capa(len);
        let pair_count = pairs.len() / 2;
        for idx in 0..pair_count {
            let v: Value = pairs.entry((idx * 2 + 1) as isize).ok()?;
            let decorated_v = decorate_payload_value(ruby, v, ctx, depth + 1)?;
            // Re-read `k` from the GC-managed container after the allocating call.
            let k: Value = pairs.entry((idx * 2) as isize).ok()?;
            out.aset(k, decorated_v).ok()?;
        }
        return Some(out.as_value());
    }

    if class_raw == ctx.array_class_raw {
        let ary = RArray::from_value(val)?;
        let len = ary.len();
        let out = ruby.ary_new_capa(len);
        for idx in 0..len {
            // Read each element from the live Ruby Array at point of use so `GC.compact`
            // never leaves stale handles on the Rust heap.
            let item: Value = ary.entry(idx as isize).ok()?;
            let decorated_item = decorate_payload_value(ruby, item, ctx, depth + 1)?;
            out.push(decorated_item).ok()?;
        }
        return Some(out.as_value());
    }

    // Defer Hash/Array/String subclasses to Ruby so subclass return types (e.g. HashWithIndifferentAccess)
    // and custom behaviors are preserved 100%.
    if RHash::from_value(val).is_some()
        || RArray::from_value(val).is_some()
        || RString::from_value(val).is_some()
    {
        return None;
    }

    Some(val)
}

fn ahoy_decorate_payload(
    ruby: &Ruby,
    payload: Value,
    app_domain: RString,
    token: RString,
    campaign: Option<RString>,
    secret_token: RString,
    external_base_url: Option<RString>,
) -> Option<Value> {
    if !app_domain.is_utf8_compatible_encoding()
        || !token.is_utf8_compatible_encoding()
        || campaign
            .as_ref()
            .is_some_and(|c| !c.is_utf8_compatible_encoding())
        || external_base_url
            .as_ref()
            .is_some_and(|u| !u.is_utf8_compatible_encoding())
    {
        return None;
    }

    // Copy small config strings into Rust memory up front so zero RString borrows
    // exist during recursive Ruby Hash/Array traversal.
    let domain_owned = std::str::from_utf8(unsafe { app_domain.as_slice() })
        .ok()?
        .to_owned();
    let token_owned = std::str::from_utf8(unsafe { token.as_slice() })
        .ok()?
        .to_owned();
    let campaign_owned = match campaign.as_ref() {
        Some(c) => Some(
            std::str::from_utf8(unsafe { c.as_slice() })
                .ok()?
                .to_owned(),
        ),
        None => None,
    };
    let secret_owned = unsafe { secret_token.as_slice() }.to_vec();
    let ext_owned = match external_base_url.as_ref() {
        Some(u) => Some(
            std::str::from_utf8(unsafe { u.as_slice() })
                .ok()?
                .to_owned(),
        ),
        None => None,
    };

    let ctx = AhoyPayloadCtx {
        app_domain: &domain_owned,
        token: &token_owned,
        campaign: campaign_owned.as_deref(),
        secret_token: &secret_owned,
        external_base_url: ext_owned.as_deref(),
        hash_class_raw: ruby.class_hash().as_raw(),
        array_class_raw: ruby.class_array().as_raw(),
        string_class_raw: ruby.class_string().as_raw(),
        id_compare_by_identity: ruby.intern("compare_by_identity?"),
    };

    decorate_payload_value(ruby, payload, &ctx, 0)
}

fn encode_base26_id(id: i64) -> String {
    forem_core::api_comments::encode_base26_id(id)
}

fn format_utc_iso8601(epoch_secs: i64) -> Option<String> {
    forem_core::api_comments::format_utc_iso8601(epoch_secs)
}

/// Borrows an optional UTF-8 compatible Ruby `String` in place without allocating.
///
/// # Safety
/// The returned `&str` must not outlive any Ruby VM call or GC-triggering allocation.
unsafe fn borrow_opt_utf8_str<'a>(val: Value) -> Option<Option<&'a str>> {
    if val.is_nil() {
        return Some(None);
    }
    let rstr = RString::from_value(val)?;
    if !rstr.is_utf8_compatible_encoding() {
        return None;
    }
    let s = rstr.test_as_str()?;
    // SAFETY: Caller guarantees no Ruby VM calls or mutations occur while this slice lives.
    Some(Some(std::mem::transmute::<&str, &'a str>(s)))
}

/// Borrows a required UTF-8 compatible Ruby `String` in place without allocating.
///
/// # Safety
/// The returned `&str` must not outlive any Ruby VM call or GC-triggering allocation.
unsafe fn borrow_req_utf8_str<'a>(val: Value) -> Option<&'a str> {
    borrow_opt_utf8_str(val)?
}

#[allow(clippy::too_many_arguments)]
fn serialize_api_comments_json(
    ruby: &Ruby,
    comments_flat: RArray,
    users_flat: RArray,
    labels_arr: RArray,
    max_depth: i64,
    single_root: bool,
    root_offset: i64,
    root_limit: Option<i64>,
    escape_html_entities: bool,
) -> Option<RArray> {
    use forem_core::api_comments::{
        ApiCommentLabels, ApiCommentRow, ApiCommentUser, ApiCommentsOptions,
    };

    let max_depth = usize::try_from(max_depth).ok()?;
    let root_offset = usize::try_from(root_offset).ok()?;
    let root_limit = match root_limit {
        Some(limit) => Some(usize::try_from(limit).ok()?),
        None => None,
    };

    let result = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let comments_slice = comments_flat.as_slice();
            let users_slice = users_flat.as_slice();
            let labels_slice = labels_arr.as_slice();

            if comments_slice.len() % 8 != 0
                || users_slice.len() % 8 != 0
                || labels_slice.len() != 6
            {
                return None;
            }

            let labels = ApiCommentLabels {
                deleted_body_html: borrow_req_utf8_str(labels_slice[0])?,
                hidden_body_html: borrow_req_utf8_str(labels_slice[1])?,
                ai_disclosure_labels: [
                    borrow_req_utf8_str(labels_slice[2])?,
                    borrow_req_utf8_str(labels_slice[3])?,
                    borrow_req_utf8_str(labels_slice[4])?,
                    borrow_req_utf8_str(labels_slice[5])?,
                ],
            };

            let mut users = Vec::with_capacity(users_slice.len() / 8);
            for chunk in users_slice.chunks_exact(8) {
                let id = Integer::from_value(chunk[0])?.to_i64().ok()?;
                users.push(ApiCommentUser {
                    id,
                    name: borrow_opt_utf8_str(chunk[1])?,
                    username: borrow_opt_utf8_str(chunk[2])?,
                    twitter_username: borrow_opt_utf8_str(chunk[3])?,
                    github_username: borrow_opt_utf8_str(chunk[4])?,
                    website_url: borrow_opt_utf8_str(chunk[5])?,
                    profile_image: borrow_opt_utf8_str(chunk[6])?,
                    profile_image_90: borrow_opt_utf8_str(chunk[7])?,
                });
            }

            let mut rows = Vec::with_capacity(comments_slice.len() / 8);
            for chunk in comments_slice.chunks_exact(8) {
                let id = Integer::from_value(chunk[0])?.to_i64().ok()?;
                let ancestry = borrow_opt_utf8_str(chunk[1])?;
                let processed_html = borrow_opt_utf8_str(chunk[2])?;
                let user_idx = Integer::from_value(chunk[3])?.to_i64().ok()?;
                let deleted = chunk[4].to_bool();
                let hidden = chunk[5].to_bool();
                let created_at_sec = extract_optional_i64(chunk[6])?;
                let ai_raw = Integer::from_value(chunk[7])?.to_i64().ok()?;
                let ai_disclosure_idx = u8::try_from(ai_raw).ok()?;

                rows.push(ApiCommentRow {
                    id,
                    ancestry,
                    processed_html,
                    user_idx,
                    deleted,
                    hidden,
                    created_at_sec,
                    ai_disclosure_idx,
                });
            }

            let options = ApiCommentsOptions {
                max_depth,
                single_root,
                root_offset,
                root_limit,
                escape_html_entities,
            };

            forem_core::api_comments::serialize_api_comments_json(&rows, &users, &labels, &options)
        }
    };

    let (json, included_ids) = result?;
    let out = ruby.ary_new_capa(2);
    let _ = out.push(ruby.str_new(&json));
    let _ = out.push(ruby.ary_from_iter(included_ids));
    Some(out)
}

fn format_readable_publish_date(
    ruby: &Ruby,
    epoch_secs: i64,
    current_year: i64,
) -> Option<RString> {
    let formatted =
        forem_core::api_articles::format_readable_publish_date(epoch_secs, current_year)?;
    Some(ruby.str_new(&formatted))
}

fn format_utc_iso8601_millis(ruby: &Ruby, epoch_secs: i64, millis: i64) -> Option<RString> {
    let millis_u32 = u32::try_from(millis).ok()?;
    let formatted = forem_core::api_articles::format_utc_iso8601_millis(epoch_secs, millis_u32)?;
    Some(ruby.str_new(&formatted))
}

unsafe fn parse_api_articles_config(
    config_slice: &[Value],
) -> Option<forem_core::api_articles::ApiArticlesConfig<'_>> {
    use forem_core::api_articles::{ApiArticlesConfig, ImageOptimizerMode};

    if config_slice.len() != 13 {
        return None;
    }

    let current_year = Integer::from_value(config_slice[0])?.to_i64().ok()?;
    let main_social_image = borrow_req_utf8_str(config_slice[1])?;
    let cover_image_height = Integer::from_value(config_slice[2])?.to_i64().ok()?;
    let cover_image_fit = borrow_req_utf8_str(config_slice[3])?;
    let is_development = config_slice[4].to_bool();
    let optimizer_mode = match Integer::from_value(config_slice[5])?.to_i64().ok()? {
        0 => ImageOptimizerMode::Passthrough,
        1 => ImageOptimizerMode::Cloudflare,
        _ => return None,
    };
    let cloudflare_domain = borrow_opt_utf8_str(config_slice[6])?;
    let cloudflare_directory = borrow_req_utf8_str(config_slice[7])?;
    let ai_disclosure_labels = [
        borrow_req_utf8_str(config_slice[8])?,
        borrow_req_utf8_str(config_slice[9])?,
        borrow_req_utf8_str(config_slice[10])?,
        borrow_req_utf8_str(config_slice[11])?,
    ];
    let escape_html_entities = config_slice[12].to_bool();

    Some(ApiArticlesConfig {
        current_year,
        main_social_image,
        cover_image_height,
        cover_image_fit,
        is_development,
        optimizer_mode,
        cloudflare_domain,
        cloudflare_directory,
        ai_disclosure_labels,
        escape_html_entities,
    })
}

unsafe fn parse_api_article_users(
    users_slice: &[Value],
) -> Option<Vec<forem_core::api_articles::ApiArticleUser<'_>>> {
    if users_slice.len() % 8 != 0 {
        return None;
    }
    let mut users = Vec::with_capacity(users_slice.len() / 8);
    for chunk in users_slice.chunks_exact(8) {
        let id = Integer::from_value(chunk[0])?.to_i64().ok()?;
        users.push(forem_core::api_articles::ApiArticleUser {
            id,
            name: borrow_opt_utf8_str(chunk[1])?,
            username: borrow_opt_utf8_str(chunk[2])?,
            twitter_username: borrow_opt_utf8_str(chunk[3])?,
            github_username: borrow_opt_utf8_str(chunk[4])?,
            website_url: borrow_opt_utf8_str(chunk[5])?,
            profile_image: borrow_opt_utf8_str(chunk[6])?,
            profile_image_90: borrow_opt_utf8_str(chunk[7])?,
        });
    }
    Some(users)
}

unsafe fn parse_api_article_orgs(
    orgs_slice: &[Value],
) -> Option<Vec<forem_core::api_articles::ApiArticleOrganization<'_>>> {
    if orgs_slice.len() % 5 != 0 {
        return None;
    }
    let mut orgs = Vec::with_capacity(orgs_slice.len() / 5);
    for chunk in orgs_slice.chunks_exact(5) {
        orgs.push(forem_core::api_articles::ApiArticleOrganization {
            name: borrow_opt_utf8_str(chunk[0])?,
            username: borrow_opt_utf8_str(chunk[1])?,
            slug: borrow_opt_utf8_str(chunk[2])?,
            profile_image: borrow_opt_utf8_str(chunk[3])?,
            profile_image_90: borrow_opt_utf8_str(chunk[4])?,
        });
    }
    Some(orgs)
}

unsafe fn parse_api_article_flare_tags(
    flare_tags_slice: &[Value],
) -> Option<Vec<forem_core::api_articles::ApiArticleFlareTag<'_>>> {
    if flare_tags_slice.len() % 4 != 0 {
        return None;
    }
    let mut flare_tags = Vec::with_capacity(flare_tags_slice.len() / 4);
    for chunk in flare_tags_slice.chunks_exact(4) {
        flare_tags.push(forem_core::api_articles::ApiArticleFlareTag {
            match_name: borrow_req_utf8_str(chunk[0])?,
            name: borrow_opt_utf8_str(chunk[1])?,
            bg_color_hex: borrow_opt_utf8_str(chunk[2])?,
            text_color_hex: borrow_opt_utf8_str(chunk[3])?,
        });
    }
    Some(flare_tags)
}

unsafe fn parse_api_article_base_urls(base_urls_slice: &[Value]) -> Option<Vec<&str>> {
    let mut base_urls = Vec::with_capacity(base_urls_slice.len());
    for &val in base_urls_slice {
        base_urls.push(borrow_req_utf8_str(val)?);
    }
    Some(base_urls)
}

unsafe fn parse_api_article_rows(
    articles_slice: &[Value],
) -> Option<Vec<forem_core::api_articles::ApiArticleRow<'_>>> {
    if articles_slice.len() % 28 != 0 {
        return None;
    }
    let mut rows = Vec::with_capacity(articles_slice.len() / 28);
    for chunk in articles_slice.chunks_exact(28) {
        let id = Integer::from_value(chunk[0])?.to_i64().ok()?;
        let user_idx = Integer::from_value(chunk[1])?.to_i64().ok()?;
        let org_idx = Integer::from_value(chunk[2])?.to_i64().ok()?;
        let base_url_idx = Integer::from_value(chunk[3])?.to_i64().ok()?;
        let ai_raw = Integer::from_value(chunk[21])?.to_i64().ok()?;
        let ai_disclosure_idx = u8::try_from(ai_raw).ok()?;

        rows.push(forem_core::api_articles::ApiArticleRow {
            id,
            user_idx,
            org_idx,
            base_url_idx,
            url_path: borrow_opt_utf8_str(chunk[4])?,
            collection_id: extract_optional_i64(chunk[5])?,
            title: borrow_opt_utf8_str(chunk[6])?,
            description: borrow_opt_utf8_str(chunk[7])?,
            main_image: borrow_opt_utf8_str(chunk[8])?,
            social_image: borrow_opt_utf8_str(chunk[9])?,
            video_thumbnail_url: borrow_opt_utf8_str(chunk[10])?,
            cached_tag_list: borrow_opt_utf8_str(chunk[11])?,
            slug: borrow_opt_utf8_str(chunk[12])?,
            path: borrow_opt_utf8_str(chunk[13])?,
            canonical_url: borrow_opt_utf8_str(chunk[14])?,
            comments_count: extract_optional_i64(chunk[15])?,
            public_reactions_count: extract_optional_i64(chunk[16])?,
            reading_time: extract_optional_i64(chunk[17])?,
            subforem_id: extract_optional_i64(chunk[18])?,
            language: borrow_opt_utf8_str(chunk[19])?,
            published: chunk[20].to_bool(),
            ai_disclosure_idx,
            created_at_sec: extract_optional_i64(chunk[22])?,
            edited_at_sec: extract_optional_i64(chunk[23])?,
            crossposted_at_sec: extract_optional_i64(chunk[24])?,
            published_at_sec: extract_optional_i64(chunk[25])?,
            last_comment_at_sec: extract_optional_i64(chunk[26])?,
            social_image_large: chunk[27].to_bool(),
        });
    }
    Some(rows)
}

#[allow(clippy::too_many_arguments)]
fn serialize_api_articles_json(
    ruby: &Ruby,
    articles_flat: RArray,
    users_flat: RArray,
    orgs_flat: RArray,
    flare_tags_flat: RArray,
    base_urls_arr: RArray,
    config_arr: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let config = parse_api_articles_config(config_arr.as_slice())?;
            let base_urls = parse_api_article_base_urls(base_urls_arr.as_slice())?;
            let users = parse_api_article_users(users_flat.as_slice())?;
            let orgs = parse_api_article_orgs(orgs_flat.as_slice())?;
            let flare_tags = parse_api_article_flare_tags(flare_tags_flat.as_slice())?;
            let rows = parse_api_article_rows(articles_flat.as_slice())?;

            forem_core::api_articles::serialize_api_articles_json(
                &rows,
                &users,
                &orgs,
                &flare_tags,
                &base_urls,
                &config,
            )
        }
    }?;

    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn serialize_api_article_show_json(
    ruby: &Ruby,
    article_flat: RArray,
    body_html: Value,
    body_markdown: Value,
    users_flat: RArray,
    orgs_flat: RArray,
    flare_tags_flat: RArray,
    base_urls_arr: RArray,
    config_arr: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let config = parse_api_articles_config(config_arr.as_slice())?;
            let base_urls = parse_api_article_base_urls(base_urls_arr.as_slice())?;
            let users = parse_api_article_users(users_flat.as_slice())?;
            let orgs = parse_api_article_orgs(orgs_flat.as_slice())?;
            let flare_tags = parse_api_article_flare_tags(flare_tags_flat.as_slice())?;
            let rows = parse_api_article_rows(article_flat.as_slice())?;
            if rows.len() != 1 {
                return None;
            }
            let body_html_str = borrow_opt_utf8_str(body_html)?;
            let body_markdown_str = borrow_opt_utf8_str(body_markdown)?;

            forem_core::api_articles::serialize_api_article_show_json(
                &rows[0],
                body_html_str,
                body_markdown_str,
                &users,
                &orgs,
                &flare_tags,
                &base_urls,
                &config,
            )
        }
    }?;

    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn serialize_api_articles_search_json(
    ruby: &Ruby,
    articles_flat: RArray,
    include_body_markdown: bool,
    single_body_markdown: Value,
    users_flat: RArray,
    orgs_flat: RArray,
    flare_tags_flat: RArray,
    base_urls_arr: RArray,
    config_arr: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let config = parse_api_articles_config(config_arr.as_slice())?;
            let base_urls = parse_api_article_base_urls(base_urls_arr.as_slice())?;
            let users = parse_api_article_users(users_flat.as_slice())?;
            let orgs = parse_api_article_orgs(orgs_flat.as_slice())?;
            let flare_tags = parse_api_article_flare_tags(flare_tags_flat.as_slice())?;
            let rows = parse_api_article_rows(articles_flat.as_slice())?;
            let single_md = if include_body_markdown {
                Some(borrow_opt_utf8_str(single_body_markdown)?)
            } else {
                None
            };

            forem_core::api_articles::serialize_api_articles_search_json(
                &rows,
                single_md,
                &users,
                &orgs,
                &flare_tags,
                &base_urls,
                &config,
            )
        }
    }?;

    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn serialize_api_articles_me_json(
    ruby: &Ruby,
    articles_flat: RArray,
    user_flat: RArray,
    orgs_flat: RArray,
    flare_tags_flat: RArray,
    base_urls_arr: RArray,
    config_arr: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let articles_slice = articles_flat.as_slice();
            if articles_slice.len() % 20 != 0 {
                return None;
            }
            let config = parse_api_articles_config(config_arr.as_slice())?;
            let base_urls = parse_api_article_base_urls(base_urls_arr.as_slice())?;
            let users = parse_api_article_users(user_flat.as_slice())?;
            if users.len() != 1 {
                return None;
            }
            let orgs = parse_api_article_orgs(orgs_flat.as_slice())?;
            let flare_tags = parse_api_article_flare_tags(flare_tags_flat.as_slice())?;

            let mut rows = Vec::with_capacity(articles_slice.len() / 20);
            for chunk in articles_slice.chunks_exact(20) {
                let id = Integer::from_value(chunk[0])?.to_i64().ok()?;
                let org_idx = Integer::from_value(chunk[1])?.to_i64().ok()?;
                let base_url_idx = Integer::from_value(chunk[2])?.to_i64().ok()?;
                let published = if chunk[6].is_nil() {
                    None
                } else {
                    Some(chunk[6].to_bool())
                };
                let published_at_millis = match extract_optional_i64(chunk[8])? {
                    Some(m) => Some(u32::try_from(m).ok()?),
                    None => None,
                };

                rows.push(forem_core::api_articles::ApiArticleMeRow {
                    id,
                    org_idx,
                    base_url_idx,
                    url_path: borrow_opt_utf8_str(chunk[3])?,
                    title: borrow_opt_utf8_str(chunk[4])?,
                    description: borrow_opt_utf8_str(chunk[5])?,
                    published,
                    published_at_sec: extract_optional_i64(chunk[7])?,
                    published_at_millis,
                    crossposted_at_sec: extract_optional_i64(chunk[9])?,
                    slug: borrow_opt_utf8_str(chunk[10])?,
                    path: borrow_opt_utf8_str(chunk[11])?,
                    comments_count: extract_optional_i64(chunk[12])?,
                    public_reactions_count: extract_optional_i64(chunk[13])?,
                    page_views_count: extract_optional_i64(chunk[14])?,
                    body_markdown: borrow_opt_utf8_str(chunk[15])?,
                    main_image: borrow_opt_utf8_str(chunk[16])?,
                    cached_tag_list: borrow_opt_utf8_str(chunk[17])?,
                    canonical_url: borrow_opt_utf8_str(chunk[18])?,
                    reading_time: extract_optional_i64(chunk[19])?,
                });
            }

            forem_core::api_articles::serialize_api_articles_me_json(
                &rows,
                &users[0],
                &orgs,
                &flare_tags,
                &base_urls,
                &config,
            )
        }
    }?;

    Some(ruby.str_new(&json))
}

unsafe fn parse_public_reaction_categories(
    cats_slice: &[Value],
) -> Option<Vec<forem_core::homepage_articles::PublicReactionCategory<'_>>> {
    if cats_slice.len() % 4 != 0 {
        return None;
    }
    let mut categories = Vec::with_capacity(cats_slice.len() / 4);
    for chunk in cats_slice.chunks_exact(4) {
        categories.push(forem_core::homepage_articles::PublicReactionCategory {
            slug: borrow_req_utf8_str(chunk[0])?,
            name: borrow_opt_utf8_str(chunk[1])?,
            icon: borrow_opt_utf8_str(chunk[2])?,
            position: Integer::from_value(chunk[3])?.to_i64().ok()?,
        });
    }
    Some(categories)
}

unsafe fn parse_reaction_counts(counts_slice: &[Value]) -> Option<Vec<(&str, i64)>> {
    if counts_slice.len() % 2 != 0 {
        return None;
    }
    let mut counts = Vec::with_capacity(counts_slice.len() / 2);
    for chunk in counts_slice.chunks_exact(2) {
        counts.push((
            borrow_req_utf8_str(chunk[0])?,
            Integer::from_value(chunk[1])?.to_i64().ok()?,
        ));
    }
    Some(counts)
}

fn select_top_public_reaction_categories(
    ruby: &Ruby,
    counts_flat: RArray,
    categories_flat: RArray,
) -> Option<RArray> {
    let (indices, len) = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let categories = parse_public_reaction_categories(categories_flat.as_slice())?;
            let counts = parse_reaction_counts(counts_flat.as_slice())?;
            forem_core::homepage_articles::select_top_public_reaction_categories(
                &counts,
                &categories,
            )
        }
    };

    let out = ruby.ary_new_capa(len);
    for &idx in &indices[..len] {
        out.push(idx as i64).ok()?;
    }
    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn serialize_homepage_articles_json(
    ruby: &Ruby,
    articles_flat: RArray,
    users_flat: RArray,
    orgs_flat: RArray,
    flare_tags_flat: RArray,
    reaction_categories_flat: RArray,
    reaction_counts_flat: RArray,
    reaction_counts_lens_arr: RArray,
    config_arr: RArray,
) -> Option<RString> {
    use forem_core::api_articles::ImageOptimizerMode;
    use forem_core::homepage_articles::{
        HomepageArticleFlareTag, HomepageArticleOrganization, HomepageArticleRow,
        HomepageArticleUser, HomepageArticlesConfig,
    };

    let json = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let articles_slice = articles_flat.as_slice();
            let users_slice = users_flat.as_slice();
            let orgs_slice = orgs_flat.as_slice();
            let flare_tags_slice = flare_tags_flat.as_slice();
            let reaction_cats_slice = reaction_categories_flat.as_slice();
            let reaction_counts_slice = reaction_counts_flat.as_slice();
            let reaction_lens_slice = reaction_counts_lens_arr.as_slice();
            let config_slice = config_arr.as_slice();

            if articles_slice.len() % 16 != 0
                || users_slice.len() % 5 != 0
                || orgs_slice.len() % 3 != 0
                || flare_tags_slice.len() % 4 != 0
                || reaction_cats_slice.len() % 4 != 0
                || reaction_counts_slice.len() % 2 != 0
                || config_slice.len() != 5
            {
                return None;
            }

            let current_year = Integer::from_value(config_slice[0])?.to_i64().ok()?;
            let optimizer_mode = match Integer::from_value(config_slice[1])?.to_i64().ok()? {
                0 => ImageOptimizerMode::Passthrough,
                1 => ImageOptimizerMode::Cloudflare,
                _ => return None,
            };
            let cloudflare_domain = borrow_opt_utf8_str(config_slice[2])?;
            let cloudflare_directory = borrow_req_utf8_str(config_slice[3])?;
            let escape_html_entities = config_slice[4].to_bool();

            let config = HomepageArticlesConfig {
                current_year,
                optimizer_mode,
                cloudflare_domain,
                cloudflare_directory,
                escape_html_entities,
            };

            let qtrue = ruby.qtrue().as_raw();
            let qfalse = ruby.qfalse().as_raw();
            let mut users = Vec::with_capacity(users_slice.len() / 5);
            for chunk in users_slice.chunks_exact(5) {
                let cached_base_subscriber = if chunk[3].as_raw() == qtrue {
                    true
                } else if chunk[3].as_raw() == qfalse {
                    false
                } else {
                    return None;
                };
                let cached_community_leader = if chunk[4].as_raw() == qtrue {
                    true
                } else if chunk[4].as_raw() == qfalse {
                    false
                } else {
                    return None;
                };
                users.push(HomepageArticleUser {
                    name: borrow_opt_utf8_str(chunk[0])?,
                    profile_image_90: borrow_opt_utf8_str(chunk[1])?,
                    username: borrow_opt_utf8_str(chunk[2])?,
                    cached_base_subscriber,
                    cached_community_leader,
                });
            }

            let mut orgs = Vec::with_capacity(orgs_slice.len() / 3);
            for chunk in orgs_slice.chunks_exact(3) {
                orgs.push(HomepageArticleOrganization {
                    name: borrow_opt_utf8_str(chunk[0])?,
                    profile_image_90: borrow_opt_utf8_str(chunk[1])?,
                    slug: borrow_opt_utf8_str(chunk[2])?,
                });
            }

            let mut flare_tags = Vec::with_capacity(flare_tags_slice.len() / 4);
            for chunk in flare_tags_slice.chunks_exact(4) {
                flare_tags.push(HomepageArticleFlareTag {
                    match_name: borrow_req_utf8_str(chunk[0])?,
                    name: borrow_opt_utf8_str(chunk[1])?,
                    bg_color_hex: borrow_opt_utf8_str(chunk[2])?,
                    text_color_hex: borrow_opt_utf8_str(chunk[3])?,
                });
            }

            let reaction_categories = parse_public_reaction_categories(reaction_cats_slice)?;
            let reaction_counts = parse_reaction_counts(reaction_counts_slice)?;

            let mut reaction_lens = Vec::with_capacity(reaction_lens_slice.len());
            for &val in reaction_lens_slice {
                let n = Integer::from_value(val)?.to_i64().ok()?;
                reaction_lens.push(usize::try_from(n).ok()?);
            }

            let mut rows = Vec::with_capacity(articles_slice.len() / 16);
            for chunk in articles_slice.chunks_exact(16) {
                rows.push(HomepageArticleRow {
                    id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                    user_idx: Integer::from_value(chunk[1])?.to_i64().ok()?,
                    org_idx: Integer::from_value(chunk[2])?.to_i64().ok()?,
                    favorited_by_user_id: extract_optional_i64(chunk[3])?,
                    path: borrow_opt_utf8_str(chunk[4])?,
                    public_reactions_count: extract_optional_i64(chunk[5])?,
                    reading_time: extract_optional_i64(chunk[6])?,
                    title: borrow_opt_utf8_str(chunk[7])?,
                    user_id: extract_optional_i64(chunk[8])?,
                    comments_count: extract_optional_i64(chunk[9])?,
                    displayed_comments_count: extract_optional_i64(chunk[10])?,
                    video_duration_in_seconds: extract_optional_i64(chunk[11])?,
                    video_thumbnail_url: borrow_opt_utf8_str(chunk[12])?,
                    cached_tag_list: borrow_opt_utf8_str(chunk[13])?,
                    published_at_sec: extract_optional_i64(chunk[14])?,
                    crossposted_at_sec: extract_optional_i64(chunk[15])?,
                });
            }

            forem_core::homepage_articles::serialize_homepage_articles_json(
                &rows,
                &users,
                &orgs,
                &flare_tags,
                &reaction_categories,
                &reaction_counts,
                &reaction_lens,
                &config,
            )
        }
    }?;

    Some(ruby.str_new(&json))
}

enum OwnedReactionField {
    Null,
    Int(i64),
    Float(f64),
    Str(String),
    UtcMillis { secs: i64, millis: u32 },
    Bool(bool),
}

impl OwnedReactionField {
    fn as_borrowed(&self) -> forem_core::reactions::ReactionFieldValue<'_> {
        match self {
            Self::Null => forem_core::reactions::ReactionFieldValue::Null,
            Self::Int(n) => forem_core::reactions::ReactionFieldValue::Int(*n),
            Self::Float(f) => forem_core::reactions::ReactionFieldValue::Float(*f),
            Self::Str(s) => forem_core::reactions::ReactionFieldValue::Str(s.as_str()),
            Self::UtcMillis { secs, millis } => {
                forem_core::reactions::ReactionFieldValue::UtcMillis {
                    secs: *secs,
                    millis: *millis,
                }
            }
            Self::Bool(b) => forem_core::reactions::ReactionFieldValue::Bool(*b),
        }
    }
}

fn extract_plain_utf8_string(ruby: &Ruby, val: Value) -> Option<String> {
    let rstr = RString::from_value(val)?;
    if !is_instance_of(val, ruby.class_string()) || !rstr.is_utf8_compatible_encoding() {
        return None;
    }
    let slice = unsafe { rstr.as_slice() };
    std::str::from_utf8(slice).ok().map(str::to_owned)
}

fn extract_optional_user_id(val: Value) -> Option<Option<i64>> {
    if val.is_nil() {
        return Some(None);
    }
    let int = Integer::from_value(val)?;
    int.to_i64().ok().map(Some)
}

fn extract_reaction_field(ruby: &Ruby, val: Value) -> Option<OwnedReactionField> {
    if val.is_nil() {
        return Some(OwnedReactionField::Null);
    }
    if Qtrue::from_value(val).is_some() {
        return Some(OwnedReactionField::Bool(true));
    }
    if Qfalse::from_value(val).is_some() {
        return Some(OwnedReactionField::Bool(false));
    }
    if let Some(int) = Integer::from_value(val) {
        return int.to_i64().ok().map(OwnedReactionField::Int);
    }
    if let Some(fl) = Float::from_value(val) {
        return Some(OwnedReactionField::Float(fl.to_f64()));
    }
    if RString::from_value(val).is_some() {
        return extract_plain_utf8_string(ruby, val).map(OwnedReactionField::Str);
    }
    if val.respond_to("tv_sec", false).unwrap_or(false) {
        let is_utc: bool = val.funcall("utc?", ()).ok()?;
        let utc_offset: i64 = val.funcall("utc_offset", ()).ok()?;
        if !is_utc || utc_offset != 0 {
            return None;
        }
        let secs: i64 = val.funcall("tv_sec", ()).ok()?;
        let nsec: i64 = val.funcall("tv_nsec", ()).ok()?;
        if !(0..1_000_000_000).contains(&nsec) {
            return None;
        }
        return Some(OwnedReactionField::UtcMillis {
            secs,
            millis: (nsec / 1_000_000) as u32,
        });
    }
    None
}

fn extract_column_names(ruby: &Ruby, column_names: RArray) -> Option<Vec<String>> {
    let len = column_names.len();
    let mut cols = Vec::with_capacity(len);
    for idx in 0..len {
        let val: Value = column_names.entry(idx as isize).ok()?;
        cols.push(extract_plain_utf8_string(ruby, val)?);
    }
    Some(cols)
}

fn extract_reaction_rows(
    ruby: &Ruby,
    column_names: RArray,
    rows: RArray,
) -> Option<Vec<OwnedReactionField>> {
    let width = column_names.len();
    let row_count = rows.len();
    if width == 0 && row_count > 0 {
        return None;
    }
    let total_cells = row_count.checked_mul(width)?;
    let mut out = Vec::with_capacity(total_cells);

    for row_idx in 0..row_count {
        // Read each row and cell from the live Ruby Array at point of use so `GC.compact`
        // never leaves stale handles on the Rust heap across Ruby method calls.
        let row_val: Value = rows.entry(row_idx as isize).ok()?;
        if let Some(row_arr) = RArray::from_value(row_val) {
            if row_arr.len() != width {
                return None;
            }
            for col_idx in 0..width {
                let cell: Value = row_arr.entry(col_idx as isize).ok()?;
                out.push(extract_reaction_field(ruby, cell)?);
            }
        } else {
            let row_hash = RHash::from_value(row_val)?;
            if row_hash.len() != width {
                return None;
            }
            for col_idx in 0..width {
                let key: Value = column_names.entry(col_idx as isize).ok()?;
                let cell = row_hash.get(key)?;
                out.push(extract_reaction_field(ruby, cell)?);
            }
        }
    }

    Some(out)
}

fn format_json_float(ruby: &Ruby, value: f64) -> Option<RString> {
    let formatted = forem_core::reactions::format_json_float(value)?;
    Some(ruby.str_new(&formatted))
}

fn serialize_article_reactions_json(
    ruby: &Ruby,
    user_id: Value,
    column_names: RArray,
    reaction_rows: RArray,
    article_counts: RArray,
) -> Option<RString> {
    let uid = extract_optional_user_id(user_id)?;
    let cols = extract_column_names(ruby, column_names)?;
    let owned_fields = extract_reaction_rows(ruby, column_names, reaction_rows)?;

    let count_len = article_counts.len();
    let sym_category = ruby.to_symbol("category");
    let sym_count = ruby.to_symbol("count");

    let mut owned_counts: Vec<(String, i64)> = Vec::with_capacity(count_len);
    for idx in 0..count_len {
        let entry_val: Value = article_counts.entry(idx as isize).ok()?;
        if let Some(hash) = RHash::from_value(entry_val) {
            if hash.len() != 2 {
                return None;
            }
            let cat_val = hash
                .get(sym_category)
                .or_else(|| hash.get(ruby.str_new("category")))?;
            let category = extract_plain_utf8_string(ruby, cat_val)?;
            let cnt_val = hash
                .get(sym_count)
                .or_else(|| hash.get(ruby.str_new("count")))?;
            let count = Integer::from_value(cnt_val)?.to_i64().ok()?;
            owned_counts.push((category, count));
        } else {
            let arr = RArray::from_value(entry_val)?;
            if arr.len() != 2 {
                return None;
            }
            let cat_val: Value = arr.entry(0).ok()?;
            let cnt_val: Value = arr.entry(1).ok()?;
            let category = extract_plain_utf8_string(ruby, cat_val)?;
            let count = Integer::from_value(cnt_val)?.to_i64().ok()?;
            owned_counts.push((category, count));
        }
    }

    let col_refs: Vec<&str> = cols.iter().map(String::as_str).collect();
    let category_col_idx = col_refs.iter().position(|&c| c == "category");
    let borrowed_fields: Vec<forem_core::reactions::ReactionFieldValue<'_>> = owned_fields
        .iter()
        .map(OwnedReactionField::as_borrowed)
        .collect();
    let count_refs: Vec<forem_core::reactions::ArticleReactionCount<'_>> = owned_counts
        .iter()
        .map(|(cat, count)| forem_core::reactions::ArticleReactionCount {
            category: cat.as_str(),
            count: *count,
        })
        .collect();

    let json = forem_core::reactions::serialize_article_reactions_json(
        uid,
        &col_refs,
        category_col_idx,
        &borrowed_fields,
        &count_refs,
    )?;
    Some(ruby.str_new(&json))
}

fn serialize_comment_reactions_json(
    ruby: &Ruby,
    user_id: Value,
    column_names: RArray,
    reactions: RArray,
    comment_rows: RArray,
) -> Option<RString> {
    let uid = extract_optional_user_id(user_id)?;
    let cols = extract_column_names(ruby, column_names)?;
    let owned_fields = extract_reaction_rows(ruby, column_names, reactions)?;

    let count_len = comment_rows.len();
    let sym_id = ruby.to_symbol("id");
    let sym_count = ruby.to_symbol("count");

    let mut counts = Vec::with_capacity(count_len);
    for idx in 0..count_len {
        let entry_val: Value = comment_rows.entry(idx as isize).ok()?;
        if let Some(arr) = RArray::from_value(entry_val) {
            if arr.len() != 2 {
                return None;
            }
            let id_val: Value = arr.entry(0).ok()?;
            let cnt_val: Value = arr.entry(1).ok()?;
            let id = Integer::from_value(id_val)?.to_i64().ok()?;
            let count = Integer::from_value(cnt_val)?.to_i64().ok()?;
            counts.push(forem_core::reactions::CommentReactionCount { id, count });
        } else {
            let hash = RHash::from_value(entry_val)?;
            if hash.len() != 2 {
                return None;
            }
            let id_val = hash.get(sym_id).or_else(|| hash.get(ruby.str_new("id")))?;
            let id = Integer::from_value(id_val)?.to_i64().ok()?;
            let cnt_val = hash
                .get(sym_count)
                .or_else(|| hash.get(ruby.str_new("count")))?;
            let count = Integer::from_value(cnt_val)?.to_i64().ok()?;
            counts.push(forem_core::reactions::CommentReactionCount { id, count });
        }
    }

    let col_refs: Vec<&str> = cols.iter().map(String::as_str).collect();
    let borrowed_fields: Vec<forem_core::reactions::ReactionFieldValue<'_>> = owned_fields
        .iter()
        .map(OwnedReactionField::as_borrowed)
        .collect();

    let json = forem_core::reactions::serialize_comment_reactions_json(
        uid,
        &col_refs,
        &borrowed_fields,
        &counts,
    )?;
    Some(ruby.str_new(&json))
}

fn format_joined_at_date(ruby: &Ruby, epoch_secs: i64) -> Option<RString> {
    let formatted = forem_core::api_users::format_joined_at_date(epoch_secs)?;
    Some(ruby.str_new(&formatted))
}

unsafe fn parse_api_user_row(chunk: &[Value]) -> Option<forem_core::api_users::ApiUserRow<'_>> {
    if chunk.len() != 10 {
        return None;
    }
    let id = Integer::from_value(chunk[0])?.to_i64().ok()?;
    let created_at_sec = Integer::from_value(chunk[8])?.to_i64().ok()?;
    Some(forem_core::api_users::ApiUserRow {
        id,
        username: borrow_opt_utf8_str(chunk[1])?,
        name: borrow_opt_utf8_str(chunk[2])?,
        twitter_username: borrow_opt_utf8_str(chunk[3])?,
        github_username: borrow_opt_utf8_str(chunk[4])?,
        summary: borrow_opt_utf8_str(chunk[5])?,
        location: borrow_opt_utf8_str(chunk[6])?,
        website_url: borrow_opt_utf8_str(chunk[7])?,
        created_at_sec,
        profile_image: borrow_opt_utf8_str(chunk[9])?,
    })
}

fn serialize_api_user_json(
    ruby: &Ruby,
    user_fields: RArray,
    extended: bool,
    email: Value,
    badge_ids: Value,
    followers_count: Value,
) -> Option<RString> {
    let followers = extract_opt_i64_val(followers_count)?;
    let badges = if extended {
        if badge_ids.is_nil() {
            Vec::new()
        } else {
            extract_strict_i64_vec(RArray::from_value(badge_ids)?)?
        }
    } else {
        Vec::new()
    };

    let json = {
        // SAFETY: Zero-copy borrows of `user_fields` and `email` strings; `forem_core`
        // never calls into Ruby, and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { user_fields.as_slice() };
        let row = unsafe { parse_api_user_row(slice) }?;
        let email_str = if extended {
            unsafe { borrow_opt_utf8_str(email) }?
        } else {
            None
        };
        forem_core::api_users::serialize_api_user_json(
            &row, extended, email_str, &badges, followers,
        )?
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_users_json(ruby: &Ruby, users_flat: RArray) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `users_flat` elements; `forem_core` never calls into
        // Ruby, and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { users_flat.as_slice() };
        if slice.len() % 10 != 0 {
            return None;
        }
        let mut rows = Vec::with_capacity(slice.len() / 10);
        for chunk in slice.chunks_exact(10) {
            rows.push(unsafe { parse_api_user_row(chunk) }?);
        }
        forem_core::api_users::serialize_api_users_json(&rows)?
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_organization_json(ruby: &Ruby, org_fields: RArray) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `org_fields` elements; `forem_core` never calls into
        // Ruby, and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { org_fields.as_slice() };
        if slice.len() != 13 {
            return None;
        }
        let id = Integer::from_value(slice[0])?.to_i64().ok()?;
        let created_at_sec = extract_opt_i64_val(slice[11])?;
        let org = forem_core::api_users::ApiOrganizationRow {
            id,
            username: unsafe { borrow_opt_utf8_str(slice[1]) }?,
            name: unsafe { borrow_opt_utf8_str(slice[2]) }?,
            summary: unsafe { borrow_opt_utf8_str(slice[3]) }?,
            twitter_username: unsafe { borrow_opt_utf8_str(slice[4]) }?,
            github_username: unsafe { borrow_opt_utf8_str(slice[5]) }?,
            url: unsafe { borrow_opt_utf8_str(slice[6]) }?,
            location: unsafe { borrow_opt_utf8_str(slice[7]) }?,
            tech_stack: unsafe { borrow_opt_utf8_str(slice[8]) }?,
            tag_line: unsafe { borrow_opt_utf8_str(slice[9]) }?,
            story: unsafe { borrow_opt_utf8_str(slice[10]) }?,
            created_at_sec,
            profile_image: unsafe { borrow_opt_utf8_str(slice[12]) }?,
        };
        forem_core::api_users::serialize_api_organization_json(&org)?
    };
    Some(ruby.str_new(&json))
}

fn xml_escape_text(ruby: &Ruby, text: RString) -> Option<RString> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    let escaped = {
        // SAFETY: `forem_core::rss::xml_escape_text` never calls into Ruby; the
        // borrow ends before `ruby.str_new` allocates.
        let s = unsafe { text.as_str() }.ok()?;
        forem_core::rss::xml_escape_text(s)
    };
    Some(ruby.str_new(&escaped))
}

fn xml_escape_attribute(ruby: &Ruby, text: RString) -> Option<RString> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    let escaped = {
        // SAFETY: `forem_core::rss::xml_escape_attribute` never calls into Ruby; the
        // borrow ends before `ruby.str_new` allocates.
        let s = unsafe { text.as_str() }.ok()?;
        forem_core::rss::xml_escape_attribute(s)
    };
    Some(ruby.str_new(&escaped))
}

fn format_rfc822_timestamp(ruby: &Ruby, epoch_secs: i64, utc_offset_secs: i64) -> Option<RString> {
    let offset = i32::try_from(utc_offset_secs).ok()?;
    let formatted = forem_core::rss::format_rfc822_timestamp(epoch_secs, offset)?;
    Some(ruby.str_new(&formatted))
}

fn serialize_rss_feed_xml(
    ruby: &Ruby,
    channel_fields: RArray,
    items_flat: RArray,
) -> Option<RString> {
    let xml = {
        // SAFETY: Zero-copy borrows of `channel_fields` and `items_flat` elements;
        // `forem_core::rss::serialize_rss_feed_xml` never calls into Ruby, and all
        // borrows end before `ruby.str_new` allocates.
        let ch = unsafe { channel_fields.as_slice() };
        if ch.len() != 9 {
            return None;
        }
        let has_image = ch[3].to_bool();
        let image = if has_image {
            Some(forem_core::rss::RssChannelImage {
                url: unsafe { borrow_opt_utf8_str(ch[4]) }?,
                title: unsafe { borrow_opt_utf8_str(ch[5]) }?,
                link: unsafe { borrow_opt_utf8_str(ch[6]) }?,
            })
        } else {
            None
        };
        let channel = forem_core::rss::RssChannel {
            title: unsafe { borrow_opt_utf8_str(ch[0]) }?,
            description: unsafe { borrow_opt_utf8_str(ch[1]) }?,
            link: unsafe { borrow_opt_utf8_str(ch[2]) }?,
            image,
            self_href: unsafe { borrow_req_utf8_str(ch[7]) }?,
            language: unsafe { borrow_req_utf8_str(ch[8]) }?,
        };

        let items_slice = unsafe { items_flat.as_slice() };
        if items_slice.len() % 8 != 0 {
            return None;
        }
        let mut items = Vec::with_capacity(items_slice.len() / 8);
        for chunk in items_slice.chunks_exact(8) {
            let pub_sec = extract_opt_i64_val(chunk[2])?;
            let pub_off = extract_opt_i64_val(chunk[3])?;
            let published_at = match (pub_sec, pub_off) {
                (Some(sec), Some(off)) => Some((sec, i32::try_from(off).ok()?)),
                (None, None) => None,
                _ => return None,
            };
            items.push(forem_core::rss::RssItem {
                title: unsafe { borrow_opt_utf8_str(chunk[0]) }?,
                creator: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                published_at,
                link: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                guid: unsafe { borrow_opt_utf8_str(chunk[5]) }?,
                description: unsafe { borrow_opt_utf8_str(chunk[6]) }?,
                cached_tag_list: unsafe { borrow_opt_utf8_str(chunk[7]) }?,
            });
        }

        forem_core::rss::serialize_rss_feed_xml(&channel, &items)?
    };
    Some(ruby.str_new(&xml))
}

fn extract_opt_f64_val(val: Value) -> Option<Option<f64>> {
    if val.is_nil() {
        return Some(None);
    }
    if let Some(f) = Float::from_value(val) {
        return Some(Some(f.to_f64()));
    }
    if let Some(i) = Integer::from_value(val) {
        return Some(Some(i.to_i64().ok()? as f64));
    }
    None
}

fn serialize_api_tags_json(ruby: &Ruby, tags_flat: RArray, escape_html: bool) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `tags_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { tags_flat.as_slice() };
        if slice.len() % 5 != 0 {
            return None;
        }
        let mut rows = Vec::with_capacity(slice.len() / 5);
        for chunk in slice.chunks_exact(5) {
            rows.push(forem_core::api_collections::ApiTagRow {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                name: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                bg_color_hex: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
                text_color_hex: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
                short_summary: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
            });
        }
        forem_core::api_collections::serialize_api_tags_json(&rows, escape_html)
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_followed_tags_json(
    ruby: &Ruby,
    tags_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `tags_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { tags_flat.as_slice() };
        if slice.len() % 3 != 0 {
            return None;
        }
        let mut rows = Vec::with_capacity(slice.len() / 3);
        for chunk in slice.chunks_exact(3) {
            rows.push(forem_core::api_collections::ApiFollowedTagRow {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                name: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                points: extract_opt_f64_val(chunk[2])?,
            });
        }
        forem_core::api_collections::serialize_api_followed_tags_json(&rows, escape_html)?
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_followers_json(
    ruby: &Ruby,
    followers_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `followers_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { followers_flat.as_slice() };
        if slice.len() % 7 != 0 {
            return None;
        }
        let mut rows = Vec::with_capacity(slice.len() / 7);
        for chunk in slice.chunks_exact(7) {
            rows.push(forem_core::api_collections::ApiFollowerRow {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                created_at_sec: extract_opt_i64_val(chunk[1])?,
                user_id: Integer::from_value(chunk[2])?.to_i64().ok()?,
                name: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
                path: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                username: unsafe { borrow_opt_utf8_str(chunk[5]) }?,
                profile_image: unsafe { borrow_opt_utf8_str(chunk[6]) }?,
            });
        }
        forem_core::api_collections::serialize_api_followers_json(&rows, escape_html)?
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_podcast_episodes_json(
    ruby: &Ruby,
    episodes_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `episodes_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { episodes_flat.as_slice() };
        if slice.len() % 7 != 0 {
            return None;
        }
        let mut rows = Vec::with_capacity(slice.len() / 7);
        for chunk in slice.chunks_exact(7) {
            rows.push(forem_core::api_collections::ApiPodcastEpisodeRow {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                slug: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                title: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
                image_url: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
                podcast_title: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                podcast_slug: unsafe { borrow_opt_utf8_str(chunk[5]) }?,
                podcast_image_url: unsafe { borrow_opt_utf8_str(chunk[6]) }?,
            });
        }
        forem_core::api_collections::serialize_api_podcast_episodes_json(&rows, escape_html)
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_videos_json(
    ruby: &Ruby,
    videos_flat: RArray,
    config_arr: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `videos_flat` and `config_arr`; `forem_core` never
        // calls into Ruby, and all borrows end before `ruby.str_new` allocates.
        let cfg = unsafe { config_arr.as_slice() };
        if cfg.len() != 4 {
            return None;
        }
        let optimizer_mode = match Integer::from_value(cfg[0])?.to_i64().ok()? {
            0 => forem_core::api_articles::ImageOptimizerMode::Passthrough,
            1 => forem_core::api_articles::ImageOptimizerMode::Cloudflare,
            _ => return None,
        };
        let cloudflare_domain = unsafe { borrow_opt_utf8_str(cfg[1]) }?;
        let cloudflare_directory = unsafe { borrow_opt_utf8_str(cfg[2]) }?.unwrap_or("cdn-cgi");
        let escape_html_entities = if cfg[3].is_kind_of(ruby.class_true_class()) {
            true
        } else if cfg[3].is_kind_of(ruby.class_false_class()) {
            false
        } else {
            return None;
        };
        let config = forem_core::api_collections::ApiVideosConfig {
            optimizer_mode,
            cloudflare_domain,
            cloudflare_directory,
            escape_html_entities,
        };

        let slice = unsafe { videos_flat.as_slice() };
        if slice.len() % 9 != 0 {
            return None;
        }
        let mut rows = Vec::with_capacity(slice.len() / 9);
        for chunk in slice.chunks_exact(9) {
            rows.push(forem_core::api_collections::ApiVideoRow {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                path: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                video_thumbnail_url: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
                video: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
                title: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                user_id: extract_opt_i64_val(chunk[5])?,
                video_duration_in_seconds: extract_opt_i64_val(chunk[6])?,
                video_source_url: unsafe { borrow_opt_utf8_str(chunk[7]) }?,
                user_name: unsafe { borrow_opt_utf8_str(chunk[8]) }?,
            });
        }
        forem_core::api_collections::serialize_api_videos_json(&rows, &config)?
    };
    Some(ruby.str_new(&json))
}

fn serialize_api_readinglist_json(
    ruby: &Ruby,
    reactions_flat: RArray,
    articles_flat: RArray,
    users_flat: RArray,
    orgs_flat: RArray,
    base_urls_arr: RArray,
    config_arr: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of all input arrays; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        unsafe {
            let config = parse_api_articles_config(config_arr.as_slice())?;
            let base_urls = parse_api_article_base_urls(base_urls_arr.as_slice())?;
            let users = parse_api_article_users(users_flat.as_slice())?;
            let orgs = parse_api_article_orgs(orgs_flat.as_slice())?;
            let articles = parse_api_article_rows(articles_flat.as_slice())?;

            let rx_slice = reactions_flat.as_slice();
            if rx_slice.len() % 3 != 0 || rx_slice.len() / 3 != articles.len() {
                return None;
            }
            let mut items = Vec::with_capacity(articles.len());
            for (chunk, article) in rx_slice.chunks_exact(3).zip(articles) {
                items.push(forem_core::api_collections::ApiReadinglistItem {
                    id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                    status: borrow_opt_utf8_str(chunk[1])?,
                    created_at_sec: extract_opt_i64_val(chunk[2])?,
                    article,
                });
            }

            forem_core::api_collections::serialize_api_readinglist_json(
                &items, &users, &orgs, &base_urls, &config,
            )
        }
    }?;
    Some(ruby.str_new(&json))
}

fn normalize_overly_nested_lists(ruby: &Ruby, content: RString) -> Option<RString> {
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby, and the borrow
    // ends before we allocate any Ruby String.
    let owned = {
        let text = unsafe { content.test_as_str() }?;
        match forem_core::redcarpet::normalize_overly_nested_lists(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(s) => Some(s),
        }
    };
    Some(match owned {
        None => RString::new_shared(content),
        Some(s) => ruby.str_new(&s),
    })
}

fn redcarpet_slugify_header(ruby: &Ruby, title: RString) -> Option<RString> {
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let slug = {
        let text = unsafe { title.test_as_str() }?;
        forem_core::redcarpet::slugify_header(text)?
    };
    Some(ruby.str_new(&slug))
}

fn redcarpet_render_header(ruby: &Ruby, title: RString, header_number: i64) -> Option<RString> {
    // SAFETY: Zero-copy `RString` borrow; `forem_core` never calls into Ruby.
    let html = {
        let text = unsafe { title.test_as_str() }?;
        forem_core::redcarpet::render_header(text, header_number)?
    };
    Some(ruby.str_new(&html))
}

fn redcarpet_extract_img_attrs(ruby: &Ruby, content: RString) -> Option<RArray> {
    // SAFETY: Zero-copy `RString` borrow; slices are copied to owned Strings before Ruby allocation.
    let (src, alt, title) = {
        let text = unsafe { content.test_as_str() }?;
        let (s, a, t) = forem_core::redcarpet::extract_img_attrs(text)?;
        (
            s.map(str::to_owned),
            a.map(str::to_owned),
            t.map(str::to_owned),
        )
    };
    let ary = ruby.ary_new_capa(3);
    ary.push(match src {
        Some(s) => ruby.str_new(&s).as_value(),
        None => ruby.qnil().as_value(),
    })
    .ok()?;
    ary.push(match alt {
        Some(s) => ruby.str_new(&s).as_value(),
        None => ruby.qnil().as_value(),
    })
    .ok()?;
    ary.push(match title {
        Some(s) => ruby.str_new(&s).as_value(),
        None => ruby.qnil().as_value(),
    })
    .ok()?;
    Some(ary)
}

fn redcarpet_render_image(
    ruby: &Ruby,
    link: Option<RString>,
    resolved_url: Option<RString>,
    title: Option<RString>,
    alt_text: Option<RString>,
) -> Option<RString> {
    // SAFETY: Zero-copy `RString` borrows; `forem_core` never calls into Ruby.
    let html = {
        let link_str = match link.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        let resolved_str = match resolved_url.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        let title_str = match title.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        let alt_str = match alt_text.as_ref() {
            Some(s) => Some(unsafe { s.test_as_str() }?),
            None => None,
        };
        forem_core::redcarpet::render_image(link_str, resolved_str, title_str, alt_str)?
    };
    Some(ruby.str_new(&html))
}

fn redcarpet_render_link(
    ruby: &Ruby,
    link: Option<RString>,
    content: Option<RString>,
    link_attrs_html: RString,
    app_protocol: RString,
    app_domain: RString,
    raw_href: bool,
) -> Value {
    // SAFETY: Zero-copy `RString` borrows; `forem_core` never calls into Ruby.
    let result = {
        let link_str = match link.as_ref() {
            Some(s) => match unsafe { s.test_as_str() } {
                Some(t) => Some(t),
                None => return ruby.qnil().as_value(),
            },
            None => None,
        };
        let content_str = match content.as_ref() {
            Some(s) => match unsafe { s.test_as_str() } {
                Some(t) => Some(t),
                None => return ruby.qnil().as_value(),
            },
            None => None,
        };
        let Some(attrs_str) = (unsafe { link_attrs_html.test_as_str() }) else {
            return ruby.qnil().as_value();
        };
        let Some(proto_str) = (unsafe { app_protocol.test_as_str() }) else {
            return ruby.qnil().as_value();
        };
        let Some(domain_str) = (unsafe { app_domain.test_as_str() }) else {
            return ruby.qnil().as_value();
        };
        forem_core::redcarpet::render_link(
            link_str,
            content_str,
            attrs_str,
            proto_str,
            domain_str,
            raw_href,
        )
    };
    match result {
        None => ruby.qnil().as_value(),
        Some(forem_core::redcarpet::RenderLinkResult::NestedLink) => {
            ruby.to_symbol("nested_link").as_value()
        }
        Some(forem_core::redcarpet::RenderLinkResult::Html(s)) => ruby.str_new(&s).as_value(),
    }
}

fn format_iso_date(ruby: &Ruby, unix_secs: i64, utc_offset_secs: i32) -> Option<RString> {
    forem_core::sitemap::format_iso_date(unix_secs, utc_offset_secs).map(|s| ruby.str_new(&s))
}

fn serialize_sitemap_index_xml(
    ruby: &Ruby,
    base_url: RString,
    articles_count: i64,
    page_limit: i64,
    include_users_and_tags: bool,
) -> Option<RString> {
    let xml = {
        // SAFETY: Pure Rust borrow of `base_url`; ends before `ruby.str_new` allocates.
        let base = unsafe { borrow_req_utf8_str(base_url.as_value()) }?;
        forem_core::sitemap::serialize_sitemap_index_xml(
            base,
            articles_count,
            page_limit,
            include_users_and_tags,
        )?
    };
    Some(ruby.str_new(&xml))
}

fn serialize_sitemap_urlset_xml(
    ruby: &Ruby,
    base_url: RString,
    path_prefix: RString,
    rows: RArray,
) -> Result<Option<RString>, Error> {
    // Copy small strings and outer `Value` handles before any Ruby VM calls (`funcall`)
    // so no `as_slice()` borrow is ever held across a Ruby VM call or GC point.
    let base_url_str = match unsafe { borrow_req_utf8_str(base_url.as_value()) } {
        Some(s) => s.to_owned(),
        None => return Ok(None),
    };
    let path_prefix_str = match unsafe { borrow_req_utf8_str(path_prefix.as_value()) } {
        Some(s) => s.to_owned(),
        None => return Ok(None),
    };
    let row_count = rows.len();

    let mut path_arena = String::with_capacity(row_count.saturating_mul(32));
    let mut entries: Vec<(usize, usize, i64, i32)> = Vec::with_capacity(row_count);
    let id_to_i = ruby.intern("to_i");
    let id_utc_offset = ruby.intern("utc_offset");

    for idx in 0..row_count {
        let row_val: Value = rows.entry(idx as isize)?;
        let Some(pair) = RArray::from_value(row_val) else {
            return Ok(None);
        };
        if pair.len() != 2 {
            return Ok(None);
        }
        let path_val: Value = pair.entry(0)?;
        let time_val: Value = pair.entry(1)?;

        let start = path_arena.len();
        match unsafe { borrow_req_utf8_str(path_val) } {
            Some(p) => path_arena.push_str(p),
            None => return Ok(None),
        }
        let end = path_arena.len();

        if time_val.is_nil() {
            return Ok(None);
        }
        if !time_val.respond_to(id_to_i, false)? || !time_val.respond_to(id_utc_offset, false)? {
            return Ok(None);
        }
        let secs_val: Value = match time_val.funcall(id_to_i, ()) {
            Ok(v) => v,
            Err(_) => return Ok(None),
        };
        let Some(secs_int) = Integer::from_value(secs_val) else {
            return Ok(None);
        };
        let Ok(secs) = secs_int.to_i64() else {
            return Ok(None);
        };

        let offset_val: Value = match time_val.funcall(id_utc_offset, ()) {
            Ok(v) => v,
            Err(_) => return Ok(None),
        };
        let Some(offset_int) = Integer::from_value(offset_val) else {
            return Ok(None);
        };
        let Ok(offset) = offset_int.to_i32() else {
            return Ok(None);
        };

        entries.push((start, end, secs, offset));
    }

    let xml = forem_core::sitemap::serialize_sitemap_urlset_xml_indexed(
        &base_url_str,
        &path_prefix_str,
        &path_arena,
        &entries,
    );
    Ok(xml.map(|s| ruby.str_new(&s)))
}

/// Borrows UTF-8 `&str` slices directly from a Ruby `Array` of UTF-8-compatible `String`s.
///
/// # Safety
/// - `val` (and every `RString` element inside it) must remain rooted on the Ruby stack for the
///   entire lifetime `'a` of the returned slices (e.g. a direct FFI argument or an element of a
///   rooted container argument).
/// - The caller must hold the Ruby GVL and must not invoke any Ruby VM allocation, GC, or method
///   call while any returned `&str` slice is alive, so GC compaction cannot move or mutate the
///   backing buffers.
unsafe fn borrow_rarray_utf8_slices<'a>(val: &'a Value) -> Option<Vec<&'a str>> {
    let arr = RArray::from_value(*val)?;
    let slice = arr.as_slice();
    let mut out = Vec::with_capacity(slice.len());
    for &v in slice {
        let s = RString::from_value(v)?;
        if !s.is_utf8_compatible_encoding() {
            return None;
        }
        let raw = s.as_slice();
        // SAFETY: `s` is rooted inside `*val` for `'a`; caller holds the GVL and makes no Ruby
        // VM calls while the returned slices are alive.
        let bytes: &'a [u8] = std::slice::from_raw_parts(raw.as_ptr(), raw.len());
        let st = std::str::from_utf8(bytes).ok()?;
        out.push(st);
    }
    Some(out)
}

fn collect_follows_map(ruby: &Ruby, val: Value) -> Option<std::collections::HashMap<String, i64>> {
    let mut out = std::collections::HashMap::new();
    if val.is_nil() {
        return Some(out);
    }
    let hash = RHash::from_value(val)?;
    let pairs = collect_hash_pairs(ruby, hash)?;
    let slice = pairs.as_slice();
    out.reserve(slice.len());
    for &(k, v) in slice {
        let ks = RString::from_value(k)?;
        if !ks.is_utf8_compatible_encoding() {
            return None;
        }
        let key_str = std::str::from_utf8(unsafe { ks.as_slice() })
            .ok()?
            .to_owned();
        let count = Integer::from_value(v)?.to_i64().ok()?;
        out.insert(key_str, count);
    }
    Some(out)
}

fn extract_opt_utf8_string(val: Value) -> Option<Option<String>> {
    if val.is_nil() {
        return Some(None);
    }
    let s = RString::from_value(val)?;
    if !s.is_utf8_compatible_encoding() {
        return None;
    }
    let st = std::str::from_utf8(unsafe { s.as_slice() })
        .ok()?
        .to_owned();
    Some(Some(st))
}

fn analytics_aggregate_totals(
    ruby: &Ruby,
    pv_val: Value,
    rx_val: Value,
    cm_val: Value,
    start_val: Value,
    end_val: Value,
) -> Option<RArray> {
    let start_iso = extract_opt_utf8_string(start_val)?;
    let end_iso = extract_opt_utf8_string(end_val)?;

    let res = {
        // SAFETY: `pv_val`, `rx_val`, and `cm_val` are rooted FFI arguments; we hold the GVL
        // and perform no Ruby VM calls or allocations within this block.
        let pv_slices = unsafe { borrow_rarray_utf8_slices(&pv_val) }?;
        let rx_slices = unsafe { borrow_rarray_utf8_slices(&rx_val) }?;
        let cm_slices = unsafe { borrow_rarray_utf8_slices(&cm_val) }?;
        forem_core::analytics::analytics_aggregate_totals(
            &pv_slices,
            &rx_slices,
            &cm_slices,
            start_iso.as_deref(),
            end_iso.as_deref(),
        )?
    };

    let arr = ruby.ary_new_capa(12);
    arr.push(res.comments_total).ok()?;
    arr.push(res.reactions.total).ok()?;
    arr.push(res.reactions.like).ok()?;
    arr.push(res.reactions.readinglist).ok()?;
    arr.push(res.reactions.unicorn).ok()?;
    arr.push(res.reactions.exploding_head).ok()?;
    arr.push(res.reactions.raised_hands).ok()?;
    arr.push(res.reactions.fire).ok()?;
    arr.push(res.reactions.unique_reactors).ok()?;
    arr.push(res.page_views.total).ok()?;
    arr.push(res.page_views.average_read_time_in_seconds).ok()?;
    arr.push(res.page_views.total_read_time_in_seconds).ok()?;
    Some(arr)
}

fn analytics_aggregate_referrers(
    ruby: &Ruby,
    ref_val: Value,
    start_val: Value,
    end_val: Value,
    top_val: Value,
) -> Option<RArray> {
    let start_iso = extract_opt_utf8_string(start_val)?;
    let end_iso = extract_opt_utf8_string(end_val)?;
    let top_i64 = Integer::from_value(top_val)?.to_i64().ok()?;
    if top_i64 < 0 {
        return None;
    }
    let top = usize::try_from(top_i64).ok()?;

    let ranked = {
        // SAFETY: `ref_val` is a rooted FFI argument; we hold the GVL and perform no Ruby VM
        // calls or allocations within this block.
        let ref_slices = unsafe { borrow_rarray_utf8_slices(&ref_val) }?;
        forem_core::analytics::analytics_aggregate_referrers(
            &ref_slices,
            start_iso.as_deref(),
            end_iso.as_deref(),
            top,
        )?
    };

    let out = ruby.ary_new_capa(ranked.len());
    for (domain, count) in ranked {
        let pair = ruby.ary_new_capa(2);
        pair.push(ruby.str_new(&domain)).ok()?;
        pair.push(count).ok()?;
        out.push(pair).ok()?;
    }
    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn analytics_aggregate_grouped_by_day(
    ruby: &Ruby,
    pv_val: Value,
    rx_val: Value,
    cm_val: Value,
    follows_val: Value,
    start_val: Value,
    end_val: Value,
    weekly_bucketing: bool,
    weekly_start_val: Value,
    cutoff_val: Value,
) -> Option<RHash> {
    let follows_owned = collect_follows_map(ruby, follows_val)?;
    let start_iso = extract_opt_utf8_string(start_val)??;
    let end_iso = extract_opt_utf8_string(end_val)??;
    let weekly_start_iso = extract_opt_utf8_string(weekly_start_val)?;
    let cutoff_iso = extract_opt_utf8_string(cutoff_val)?;

    let buckets = {
        // SAFETY: `pv_val`, `rx_val`, and `cm_val` are rooted FFI arguments; we hold the GVL
        // and perform no Ruby VM calls or allocations within this block.
        let pv_slices = unsafe { borrow_rarray_utf8_slices(&pv_val) }?;
        let rx_slices = unsafe { borrow_rarray_utf8_slices(&rx_val) }?;
        let cm_slices = unsafe { borrow_rarray_utf8_slices(&cm_val) }?;
        let follows_ref: std::collections::HashMap<&str, i64> = follows_owned
            .iter()
            .map(|(k, &v)| (k.as_str(), v))
            .collect();
        forem_core::analytics::analytics_aggregate_grouped_by_day(
            &pv_slices,
            &rx_slices,
            &cm_slices,
            &follows_ref,
            &start_iso,
            &end_iso,
            weekly_bucketing,
            weekly_start_iso.as_deref(),
            cutoff_iso.as_deref(),
        )?
    };

    let sym_comments = ruby.to_symbol("comments");
    let sym_follows = ruby.to_symbol("follows");
    let sym_reactions = ruby.to_symbol("reactions");
    let sym_page_views = ruby.to_symbol("page_views");
    let sym_total = ruby.to_symbol("total");
    let sym_like = ruby.to_symbol("like");
    let sym_readinglist = ruby.to_symbol("readinglist");
    let sym_unicorn = ruby.to_symbol("unicorn");
    let sym_exploding_head = ruby.to_symbol("exploding_head");
    let sym_raised_hands = ruby.to_symbol("raised_hands");
    let sym_fire = ruby.to_symbol("fire");
    let sym_unique_reactors = ruby.to_symbol("unique_reactors");
    let sym_avg_read = ruby.to_symbol("average_read_time_in_seconds");
    let sym_total_read = ruby.to_symbol("total_read_time_in_seconds");

    let out = ruby.hash_new_capa(buckets.len());
    for b in buckets {
        let cm_hash = ruby.hash_new_capa(1);
        cm_hash.aset(sym_total, b.comments_total).ok()?;

        let fl_hash = ruby.hash_new_capa(1);
        fl_hash.aset(sym_total, b.follows_total).ok()?;

        let rx_hash = ruby.hash_new_capa(8);
        rx_hash.aset(sym_total, b.reactions.total).ok()?;
        rx_hash.aset(sym_like, b.reactions.like).ok()?;
        rx_hash
            .aset(sym_readinglist, b.reactions.readinglist)
            .ok()?;
        rx_hash.aset(sym_unicorn, b.reactions.unicorn).ok()?;
        rx_hash
            .aset(sym_exploding_head, b.reactions.exploding_head)
            .ok()?;
        rx_hash
            .aset(sym_raised_hands, b.reactions.raised_hands)
            .ok()?;
        rx_hash.aset(sym_fire, b.reactions.fire).ok()?;
        rx_hash
            .aset(sym_unique_reactors, b.reactions.unique_reactors)
            .ok()?;

        let pv_hash = ruby.hash_new_capa(3);
        pv_hash.aset(sym_total, b.page_views.total).ok()?;
        pv_hash
            .aset(sym_avg_read, b.page_views.average_read_time_in_seconds)
            .ok()?;
        pv_hash
            .aset(sym_total_read, b.page_views.total_read_time_in_seconds)
            .ok()?;

        let day_hash = ruby.hash_new_capa(4);
        day_hash.aset(sym_comments, cm_hash).ok()?;
        day_hash.aset(sym_follows, fl_hash).ok()?;
        day_hash.aset(sym_reactions, rx_hash).ok()?;
        day_hash.aset(sym_page_views, pv_hash).ok()?;

        out.aset(ruby.str_new(&b.iso), day_hash).ok()?;
    }
    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn analytics_grouped_by_day_json(
    ruby: &Ruby,
    pv_val: Value,
    rx_val: Value,
    cm_val: Value,
    follows_val: Value,
    start_val: Value,
    end_val: Value,
    weekly_bucketing: bool,
    weekly_start_val: Value,
    cutoff_val: Value,
) -> Option<RString> {
    let follows_owned = collect_follows_map(ruby, follows_val)?;
    let start_iso = extract_opt_utf8_string(start_val)??;
    let end_iso = extract_opt_utf8_string(end_val)??;
    let weekly_start_iso = extract_opt_utf8_string(weekly_start_val)?;
    let cutoff_iso = extract_opt_utf8_string(cutoff_val)?;

    let json = {
        // SAFETY: `pv_val`, `rx_val`, and `cm_val` are rooted FFI arguments; we hold the GVL
        // and perform no Ruby VM calls or allocations within this block.
        let pv_slices = unsafe { borrow_rarray_utf8_slices(&pv_val) }?;
        let rx_slices = unsafe { borrow_rarray_utf8_slices(&rx_val) }?;
        let cm_slices = unsafe { borrow_rarray_utf8_slices(&cm_val) }?;
        let follows_ref: std::collections::HashMap<&str, i64> = follows_owned
            .iter()
            .map(|(k, &v)| (k.as_str(), v))
            .collect();
        forem_core::analytics::analytics_grouped_by_day_json(
            &pv_slices,
            &rx_slices,
            &cm_slices,
            &follows_ref,
            &start_iso,
            &end_iso,
            weekly_bucketing,
            weekly_start_iso.as_deref(),
            cutoff_iso.as_deref(),
        )?
    };

    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn analytics_dashboard_json(
    ruby: &Ruby,
    activity_columns_val: Value,
    follows_val: Value,
    follows_total_val: Value,
    window_val: Value,
    top_referrers_val: Value,
    top_contributors_json_val: Value,
    follower_engagement_json_val: Value,
    start_date_floor_iso_val: Value,
) -> Option<RString> {
    let cols_arr = RArray::from_value(activity_columns_val)?;
    if cols_arr.len() != 4 {
        return None;
    }

    let follows_owned = collect_follows_map(ruby, follows_val)?;
    let follows_total = Integer::from_value(follows_total_val)?.to_i64().ok()?;

    let win_arr = RArray::from_value(window_val)?;
    if win_arr.len() != 5 {
        return None;
    }
    let start_iso = extract_opt_utf8_string(win_arr.entry(0).ok()?)??;
    let end_iso = extract_opt_utf8_string(win_arr.entry(1).ok()?)??;
    let weekly_bucketing = win_arr.entry::<Value>(2).ok()?.to_bool();
    let weekly_start_iso = extract_opt_utf8_string(win_arr.entry(3).ok()?)?;
    let cutoff_iso = extract_opt_utf8_string(win_arr.entry(4).ok()?)?;

    let top_i64 = Integer::from_value(top_referrers_val)?.to_i64().ok()?;
    if top_i64 < 0 {
        return None;
    }
    let top_referrers = usize::try_from(top_i64).ok()?;

    let top_contributors_json = extract_opt_utf8_string(top_contributors_json_val)??;
    let follower_engagement_json = extract_opt_utf8_string(follower_engagement_json_val)??;
    let start_date_floor_iso = extract_opt_utf8_string(start_date_floor_iso_val)??;

    let json = {
        // SAFETY: `activity_columns_val` and its nested column arrays/strings are rooted FFI
        // arguments; we hold the GVL and perform no Ruby VM calls or allocations within this block.
        let pv_col: Value = cols_arr.entry(0).ok()?;
        let rx_col: Value = cols_arr.entry(1).ok()?;
        let cm_col: Value = cols_arr.entry(2).ok()?;
        let ref_col: Value = cols_arr.entry(3).ok()?;
        let pv_slices = unsafe { borrow_rarray_utf8_slices(&pv_col) }?;
        let rx_slices = unsafe { borrow_rarray_utf8_slices(&rx_col) }?;
        let cm_slices = unsafe { borrow_rarray_utf8_slices(&cm_col) }?;
        let ref_slices = unsafe { borrow_rarray_utf8_slices(&ref_col) }?;
        let follows_ref: std::collections::HashMap<&str, i64> = follows_owned
            .iter()
            .map(|(k, &v)| (k.as_str(), v))
            .collect();
        forem_core::analytics::analytics_dashboard_json(
            &pv_slices,
            &rx_slices,
            &cm_slices,
            &ref_slices,
            &follows_ref,
            follows_total,
            &start_iso,
            &end_iso,
            weekly_bucketing,
            weekly_start_iso.as_deref(),
            cutoff_iso.as_deref(),
            top_referrers,
            &top_contributors_json,
            &follower_engagement_json,
            &start_date_floor_iso,
        )?
    };

    Some(ruby.str_new(&json))
}

fn splice_stories_feed_item_json(
    ruby: &Ruby,
    cached_fragment: RString,
    url: RString,
    current_user_signed_in: bool,
    feed_config_id: Option<i64>,
    escape_html_entities: bool,
) -> Option<RString> {
    if !cached_fragment.is_utf8_compatible_encoding() || !url.is_utf8_compatible_encoding() {
        return None;
    }

    let out = {
        // SAFETY: No Ruby VM calls or allocations occur while these borrowed slices are live.
        unsafe {
            let frag_str = cached_fragment.test_as_str()?;
            let url_str = url.test_as_str()?;
            forem_core::stories_feed::splice_stories_feed_item_json(
                frag_str,
                url_str,
                current_user_signed_in,
                feed_config_id,
                escape_html_entities,
            )?
        }
    };

    Some(ruby.str_new(&out))
}

#[inline]
fn extract_opt_i64(val: Value) -> Option<Option<i64>> {
    if val.is_nil() {
        return Some(None);
    }
    Some(Some(Integer::from_value(val)?.to_i64().ok()?))
}

#[inline]
fn extract_opt_f64(val: Value) -> Option<Option<f64>> {
    if val.is_nil() {
        return Some(None);
    }
    let f = magnus::Float::from_value(val)?;
    Some(Some(f.to_f64()))
}

#[inline]
fn extract_opt_bool(ruby: &Ruby, val: Value) -> Option<Option<bool>> {
    if val.is_nil() {
        return Some(None);
    }
    let raw = val.as_raw();
    if raw == ruby.qtrue().as_raw() {
        Some(Some(true))
    } else if raw == ruby.qfalse().as_raw() {
        Some(Some(false))
    } else {
        None
    }
}

#[allow(clippy::too_many_arguments)]
fn serialize_stories_feed_json(
    ruby: &Ruby,
    entries_flat: RArray,
    uncached_items_flat: RArray,
    comments_flat: RArray,
    comment_lens_arr: RArray,
    reaction_counts_flat: RArray,
    reaction_counts_lens_arr: RArray,
    reaction_categories_flat: RArray,
    config_arr: RArray,
) -> Option<RArray> {
    use forem_core::api_articles::ImageOptimizerMode;
    use forem_core::homepage_articles::PublicReactionCategory;
    use forem_core::stories_feed::{
        StoriesFeedCachedEntity, StoriesFeedComment, StoriesFeedConfig, StoriesFeedEntry,
        StoriesFeedFlareTag, StoriesFeedItem,
    };

    let (json, fragments) = {
        // SAFETY: No Ruby VM calls or allocations happen inside this block while
        // borrowed `RArray` / `RString` slices are live.
        unsafe {
            let entries_slice = entries_flat.as_slice();
            let items_slice = uncached_items_flat.as_slice();
            let comments_slice = comments_flat.as_slice();
            let comment_lens_slice = comment_lens_arr.as_slice();
            let reaction_counts_slice = reaction_counts_flat.as_slice();
            let reaction_lens_slice = reaction_counts_lens_arr.as_slice();
            let reaction_cats_slice = reaction_categories_flat.as_slice();
            let config_slice = config_arr.as_slice();

            if entries_slice.len() % 4 != 0
                || items_slice.len() % 53 != 0
                || comments_slice.len() % 8 != 0
                || reaction_counts_slice.len() % 2 != 0
                || reaction_cats_slice.len() % 4 != 0
                || config_slice.len() != 10
            {
                return None;
            }

            let current_year = Integer::from_value(config_slice[0])?.to_i64().ok()?;
            let optimizer_mode = match Integer::from_value(config_slice[1])?.to_i64().ok()? {
                0 => ImageOptimizerMode::Passthrough,
                1 => ImageOptimizerMode::Cloudflare,
                _ => return None,
            };
            let config = StoriesFeedConfig {
                current_year,
                optimizer_mode,
                cloudflare_domain: borrow_opt_utf8_str(config_slice[2])?,
                cloudflare_directory: borrow_req_utf8_str(config_slice[3])?,
                escape_html_entities: config_slice[4].to_bool(),
                ai_disclosure_labels: [
                    borrow_req_utf8_str(config_slice[5])?,
                    borrow_req_utf8_str(config_slice[6])?,
                    borrow_req_utf8_str(config_slice[7])?,
                    borrow_req_utf8_str(config_slice[8])?,
                ],
                capture_fragments: config_slice[9].to_bool(),
            };

            let mut entries = Vec::with_capacity(entries_slice.len() / 4);
            for chunk in entries_slice.chunks_exact(4) {
                entries.push(StoriesFeedEntry {
                    cached_fragment: borrow_opt_utf8_str(chunk[0])?,
                    url: borrow_req_utf8_str(chunk[1])?,
                    current_user_signed_in: chunk[2].to_bool(),
                    feed_config_id: extract_opt_i64(chunk[3])?,
                });
            }

            let mut items = Vec::with_capacity(items_slice.len() / 53);
            for c in items_slice.chunks_exact(53) {
                let edited_at_utc = match extract_opt_i64(c[10])? {
                    Some(secs) => {
                        let millis_i64 = Integer::from_value(c[11])?.to_i64().ok()?;
                        let millis = u32::try_from(millis_i64).ok()?;
                        Some((secs, millis))
                    }
                    None => None,
                };

                let user = StoriesFeedCachedEntity {
                    name: borrow_opt_utf8_str(c[19])?,
                    username: borrow_opt_utf8_str(c[20])?,
                    slug: borrow_opt_utf8_str(c[21])?,
                    profile_image_90: borrow_opt_utf8_str(c[22])?,
                    profile_image_url: borrow_opt_utf8_str(c[23])?,
                    cached_base_subscriber: extract_opt_bool(ruby, c[24])?,
                    cached_community_leader: extract_opt_bool(ruby, c[25])?,
                };

                let organization = if c[26].to_bool() {
                    Some(StoriesFeedCachedEntity {
                        name: borrow_opt_utf8_str(c[27])?,
                        username: borrow_opt_utf8_str(c[28])?,
                        slug: borrow_opt_utf8_str(c[29])?,
                        profile_image_90: borrow_opt_utf8_str(c[30])?,
                        profile_image_url: borrow_opt_utf8_str(c[31])?,
                        cached_base_subscriber: extract_opt_bool(ruby, c[32])?,
                        cached_community_leader: extract_opt_bool(ruby, c[33])?,
                    })
                } else {
                    None
                };

                let flare_tag = if c[40].to_bool() {
                    Some(StoriesFeedFlareTag {
                        name: borrow_opt_utf8_str(c[41])?,
                        bg_color_hex: borrow_opt_utf8_str(c[42])?,
                        text_color_hex: borrow_opt_utf8_str(c[43])?,
                    })
                } else {
                    None
                };

                items.push(StoriesFeedItem {
                    title: borrow_opt_utf8_str(c[0])?,
                    path: borrow_opt_utf8_str(c[1])?,
                    id: Integer::from_value(c[2])?.to_i64().ok()?,
                    user_id: extract_opt_i64(c[3])?,
                    comments_count: extract_opt_i64(c[4])?,
                    public_reactions_count: extract_opt_i64(c[5])?,
                    organization_id: extract_opt_i64(c[6])?,
                    reading_time: extract_opt_i64(c[7])?,
                    video_thumbnail_url: borrow_opt_utf8_str(c[8])?,
                    video: borrow_opt_utf8_str(c[9])?,
                    edited_at_utc,
                    experience_level_rating: extract_opt_f64(c[12])?,
                    experience_level_rating_distribution: extract_opt_f64(c[13])?,
                    main_image_height: extract_opt_i64(c[14])?,
                    type_of: borrow_opt_utf8_str(c[15])?,
                    subforem_id: extract_opt_i64(c[16])?,
                    favorited_by_user_id: extract_opt_i64(c[17])?,
                    ai_disclosure_level: borrow_opt_utf8_str(c[18])?,
                    user,
                    organization,
                    pinned: c[34].to_bool(),
                    main_image: borrow_opt_utf8_str(c[35])?,
                    cached_tag_list: borrow_opt_utf8_str(c[36])?,
                    body_preview: borrow_opt_utf8_str(c[37])?,
                    title_finalized_for_feed: borrow_opt_utf8_str(c[38])?,
                    title_for_metadata: borrow_opt_utf8_str(c[39])?,
                    flare_tag,
                    class_name: borrow_req_utf8_str(c[44])?,
                    published: c[45].to_bool(),
                    published_at_int: Integer::from_value(c[46])?.to_i64().ok()?,
                    displayable_published_at_sec: extract_opt_i64(c[47])?,
                    main_image_background_hex_color: borrow_opt_utf8_str(c[48])?,
                    readable_publish_date_override: borrow_opt_utf8_str(c[49])?,
                    video_duration_in_seconds: extract_opt_i64(c[50])?,
                    subforem_logo: borrow_opt_utf8_str(c[51])?,
                    context_note: borrow_opt_utf8_str(c[52])?,
                });
            }

            let mut comments = Vec::with_capacity(comments_slice.len() / 8);
            for c in comments_slice.chunks_exact(8) {
                comments.push(StoriesFeedComment {
                    comment_id: Integer::from_value(c[0])?.to_i64().ok()?,
                    user_id: extract_opt_i64(c[1])?,
                    created_at_sec: extract_opt_i64(c[2])?,
                    safe_processed_html: borrow_opt_utf8_str(c[3])?,
                    path: borrow_opt_utf8_str(c[4])?,
                    username: borrow_opt_utf8_str(c[5])?,
                    name: borrow_opt_utf8_str(c[6])?,
                    profile_image_90: borrow_opt_utf8_str(c[7])?,
                });
            }

            let mut comment_lens = Vec::with_capacity(comment_lens_slice.len());
            for &val in comment_lens_slice {
                let len = usize::try_from(Integer::from_value(val)?.to_i64().ok()?).ok()?;
                comment_lens.push(len);
            }

            let mut reaction_counts = Vec::with_capacity(reaction_counts_slice.len() / 2);
            for c in reaction_counts_slice.chunks_exact(2) {
                reaction_counts.push((
                    borrow_req_utf8_str(c[0])?,
                    Integer::from_value(c[1])?.to_i64().ok()?,
                ));
            }

            let mut reaction_lens = Vec::with_capacity(reaction_lens_slice.len());
            for &val in reaction_lens_slice {
                let len = usize::try_from(Integer::from_value(val)?.to_i64().ok()?).ok()?;
                reaction_lens.push(len);
            }

            let mut reaction_categories = Vec::with_capacity(reaction_cats_slice.len() / 4);
            for c in reaction_cats_slice.chunks_exact(4) {
                reaction_categories.push(PublicReactionCategory {
                    slug: borrow_req_utf8_str(c[0])?,
                    name: borrow_opt_utf8_str(c[1])?,
                    icon: borrow_opt_utf8_str(c[2])?,
                    position: Integer::from_value(c[3])?.to_i64().ok()?,
                });
            }

            forem_core::stories_feed::serialize_stories_feed_json(
                &entries,
                &items,
                &comments,
                &comment_lens,
                &reaction_counts,
                &reaction_lens,
                &reaction_categories,
                &config,
            )?
        }
    };

    let frag_arr = ruby.ary_new_capa(fragments.len());
    for frag in fragments {
        frag_arr.push(ruby.str_new(&frag)).ok()?;
    }

    let out = ruby.ary_new_capa(2);
    out.push(ruby.str_new(&json)).ok()?;
    out.push(frag_arr).ok()?;
    Some(out)
}

unsafe fn parse_search_nested_users<'a>(
    users_slice: &'a [Value],
) -> Option<Vec<forem_core::search_results::SearchNestedUser<'a>>> {
    if users_slice.len() % 3 != 0 {
        return None;
    }
    let mut users = Vec::with_capacity(users_slice.len() / 3);
    for chunk in users_slice.chunks_exact(3) {
        users.push(forem_core::search_results::SearchNestedUser {
            name: unsafe { borrow_opt_utf8_str(chunk[0]) }?,
            profile_image_90: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
            username: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
        });
    }
    Some(users)
}

fn serialize_search_reading_list_json(
    ruby: &Ruby,
    items_flat: RArray,
    users_flat: RArray,
    total: i64,
    current_year: i64,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `items_flat` and `users_flat`; `forem_core` never calls
        // into Ruby, and all borrows end before `ruby.str_new` allocates.
        let items_slice = unsafe { items_flat.as_slice() };
        let users_slice = unsafe { users_flat.as_slice() };
        if items_slice.len() % 9 != 0 {
            return None;
        }
        let users = unsafe { parse_search_nested_users(users_slice) }?;
        let mut items = Vec::with_capacity(items_slice.len() / 9);
        for chunk in items_slice.chunks_exact(9) {
            let user_idx_i64 = Integer::from_value(chunk[8])?.to_i64().ok()?;
            let user_idx = usize::try_from(user_idx_i64).ok()?;
            items.push(forem_core::search_results::SearchReadingListItem {
                reaction_id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                reaction_user_id: Integer::from_value(chunk[1])?.to_i64().ok()?,
                path: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
                published_at_sec: extract_opt_i64(chunk[3])?,
                crossposted_at_sec: extract_opt_i64(chunk[4])?,
                reading_time: extract_opt_i64(chunk[5])?,
                cached_tag_list: unsafe { borrow_opt_utf8_str(chunk[6]) }?,
                title: unsafe { borrow_opt_utf8_str(chunk[7]) }?,
                user_idx,
            });
        }
        forem_core::search_results::serialize_search_reading_list_json(
            &items,
            &users,
            total,
            current_year,
            escape_html,
        )?
    };
    Some(ruby.str_new(&json))
}

fn serialize_search_comments_json(
    ruby: &Ruby,
    comments_flat: RArray,
    users_flat: RArray,
    current_year: i64,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `comments_flat` and `users_flat`; `forem_core` never calls
        // into Ruby, and all borrows end before `ruby.str_new` allocates.
        let comments_slice = unsafe { comments_flat.as_slice() };
        let users_slice = unsafe { users_flat.as_slice() };
        if comments_slice.len() % 10 != 0 {
            return None;
        }
        let users = unsafe { parse_search_nested_users(users_slice) }?;
        let mut comments = Vec::with_capacity(comments_slice.len() / 10);
        for chunk in comments_slice.chunks_exact(10) {
            let millis_i64 = Integer::from_value(chunk[7])?.to_i64().ok()?;
            let created_at_millis = u32::try_from(millis_i64).ok()?;
            if created_at_millis > 999 {
                return None;
            }
            let user_idx_raw = Integer::from_value(chunk[9])?.to_i64().ok()?;
            let user_idx = if user_idx_raw < 0 {
                None
            } else {
                Some(usize::try_from(user_idx_raw).ok()?)
            };
            comments.push(forem_core::search_results::SearchCommentItem {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                public_reactions_count: Integer::from_value(chunk[1])?.to_i64().ok()?,
                body_text: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
                has_highlight: extract_opt_bool(ruby, chunk[3])??,
                highlight_body_text: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                hotness_score: extract_opt_i64(chunk[5])?,
                created_at_sec: Integer::from_value(chunk[6])?.to_i64().ok()?,
                created_at_millis,
                title: unsafe { borrow_opt_utf8_str(chunk[8]) }?,
                user_idx,
            });
        }
        forem_core::search_results::serialize_search_comments_json(
            &comments,
            &users,
            current_year,
            escape_html,
        )?
    };
    Some(ruby.str_new(&json))
}

fn serialize_search_organizations_json(
    ruby: &Ruby,
    orgs_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `orgs_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { orgs_flat.as_slice() };
        if slice.len() % 6 != 0 {
            return None;
        }
        let mut orgs = Vec::with_capacity(slice.len() / 6);
        for chunk in slice.chunks_exact(6) {
            orgs.push(forem_core::search_results::SearchOrganizationItem {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                name: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                summary: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
                profile_image_url: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
                twitter_username: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                slug: unsafe { borrow_opt_utf8_str(chunk[5]) }?,
            });
        }
        forem_core::search_results::serialize_search_organizations_json(&orgs, escape_html)
    };
    Some(ruby.str_new(&json))
}

fn serialize_search_podcast_episodes_json(
    ruby: &Ruby,
    episodes_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `episodes_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { episodes_flat.as_slice() };
        if slice.len() % 14 != 0 {
            return None;
        }
        let mut episodes = Vec::with_capacity(slice.len() / 14);
        for chunk in slice.chunks_exact(14) {
            let millis_i64 = Integer::from_value(chunk[6])?.to_i64().ok()?;
            let published_at_millis = u32::try_from(millis_i64).ok()?;
            if published_at_millis > 999 {
                return None;
            }
            episodes.push(forem_core::search_results::SearchPodcastEpisodeItem {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                body_text: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                comments_count: extract_opt_i64(chunk[2])?,
                slug: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
                podcast_slug: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                published_at_sec: extract_opt_i64(chunk[5])?,
                published_at_millis,
                quote: unsafe { borrow_opt_utf8_str(chunk[7]) }?,
                reactions_count: extract_opt_i64(chunk[8])?,
                subtitle: unsafe { borrow_opt_utf8_str(chunk[9]) }?,
                summary: unsafe { borrow_opt_utf8_str(chunk[10]) }?,
                title: unsafe { borrow_opt_utf8_str(chunk[11]) }?,
                website_url: unsafe { borrow_opt_utf8_str(chunk[12]) }?,
                podcast_image_url: unsafe { borrow_opt_utf8_str(chunk[13]) }?,
            });
        }
        forem_core::search_results::serialize_search_podcast_episodes_json(&episodes, escape_html)?
    };
    Some(ruby.str_new(&json))
}

fn serialize_search_tags_json(
    ruby: &Ruby,
    tags_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `tags_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { tags_flat.as_slice() };
        if slice.len() % 9 != 0 {
            return None;
        }
        let mut tags = Vec::with_capacity(slice.len() / 9);
        for chunk in slice.chunks_exact(9) {
            tags.push(forem_core::search_results::SearchTagItem {
                id: Integer::from_value(chunk[0])?.to_i64().ok()?,
                name: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
                hotness_score: extract_opt_i64(chunk[2])?,
                supported: extract_opt_bool(ruby, chunk[3])?,
                short_summary: unsafe { borrow_opt_utf8_str(chunk[4]) }?,
                rules_html: unsafe { borrow_opt_utf8_str(chunk[5]) }?,
                bg_color_hex: unsafe { borrow_opt_utf8_str(chunk[6]) }?,
                has_badge: extract_opt_bool(ruby, chunk[7])??,
                badge_image_url: unsafe { borrow_opt_utf8_str(chunk[8]) }?,
            });
        }
        forem_core::search_results::serialize_search_tags_json(&tags, escape_html)
    };
    Some(ruby.str_new(&json))
}

unsafe fn parse_search_user_items<'a>(
    slice: &'a [Value],
) -> Option<Vec<forem_core::search_results::SearchUserItem<'a>>> {
    if slice.len() % 4 != 0 {
        return None;
    }
    let mut users = Vec::with_capacity(slice.len() / 4);
    for chunk in slice.chunks_exact(4) {
        users.push(forem_core::search_results::SearchUserItem {
            id: Integer::from_value(chunk[0])?.to_i64().ok()?,
            name: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
            profile_image_90: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
            username: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
        });
    }
    Some(users)
}

fn serialize_search_users_json(
    ruby: &Ruby,
    users_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `users_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { users_flat.as_slice() };
        let users = unsafe { parse_search_user_items(slice) }?;
        forem_core::search_results::serialize_search_users_json(&users, escape_html)
    };
    Some(ruby.str_new(&json))
}

fn serialize_search_usernames_json(
    ruby: &Ruby,
    users_flat: RArray,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows of `users_flat`; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let slice = unsafe { users_flat.as_slice() };
        let users = unsafe { parse_search_user_items(slice) }?;
        forem_core::search_results::serialize_search_usernames_json(&users, escape_html)
    };
    Some(ruby.str_new(&json))
}

unsafe fn parse_opt_utc_millis(sec_val: Value, millis_val: Value) -> Option<Option<(i64, u32)>> {
    let sec = extract_opt_i64(sec_val)?;
    let millis = extract_opt_i64(millis_val)?;
    match (sec, millis) {
        (None, None) => Some(None),
        (Some(s), Some(m)) if (0..1000).contains(&m) => Some(Some((s, m as u32))),
        _ => None,
    }
}

unsafe fn parse_article_notification_payload<'a>(
    user_slice: &'a [Value],
    article_slice: &'a [Value],
    org_slice: Option<&'a [Value]>,
) -> Option<forem_core::notifications::ArticleNotificationPayload<'a>> {
    if user_slice.len() != 8 || article_slice.len() != 10 {
        return None;
    }

    let user = forem_core::notifications::NotificationUserData {
        id: extract_opt_i64(user_slice[0])?,
        name: unsafe { borrow_opt_utf8_str(user_slice[1]) }?,
        username: unsafe { borrow_opt_utf8_str(user_slice[2]) }?,
        path: unsafe { borrow_opt_utf8_str(user_slice[3]) }?,
        profile_image_90: unsafe { borrow_opt_utf8_str(user_slice[4]) }?,
        comments_count: extract_opt_i64(user_slice[5])?,
        created_at: unsafe { parse_opt_utc_millis(user_slice[6], user_slice[7]) }?,
    };

    let article = forem_core::notifications::NotificationArticleData {
        id: extract_opt_i64(article_slice[0])?,
        cached_tag_list: unsafe { borrow_opt_utf8_str(article_slice[1]) }?,
        title: unsafe { borrow_opt_utf8_str(article_slice[2]) }?,
        path: unsafe { borrow_opt_utf8_str(article_slice[3]) }?,
        updated_at: unsafe { parse_opt_utc_millis(article_slice[4], article_slice[5]) }?,
        published_at: unsafe { parse_opt_utc_millis(article_slice[6], article_slice[7]) }?,
        readable_publish_date: unsafe { borrow_opt_utf8_str(article_slice[8]) }?,
        reading_time: extract_opt_i64(article_slice[9])?,
    };

    let organization = match org_slice {
        None => None,
        Some(os) => {
            if os.len() != 5 {
                return None;
            }
            Some(forem_core::notifications::NotificationOrganizationData {
                id: extract_opt_i64(os[0])?,
                name: unsafe { borrow_opt_utf8_str(os[1]) }?,
                slug: unsafe { borrow_opt_utf8_str(os[2]) }?,
                path: unsafe { borrow_opt_utf8_str(os[3]) }?,
                profile_image_90: unsafe { borrow_opt_utf8_str(os[4]) }?,
            })
        }
    };

    Some(forem_core::notifications::ArticleNotificationPayload {
        user,
        article,
        organization,
    })
}

fn serialize_article_notification_json(
    ruby: &Ruby,
    user_fields: RArray,
    article_fields: RArray,
    org_fields: Value,
) -> Option<RString> {
    let org_arr = if org_fields.is_nil() {
        None
    } else {
        Some(RArray::from_value(org_fields)?)
    };
    let json = {
        // SAFETY: Zero-copy borrows of flat arrays; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let user_slice = unsafe { user_fields.as_slice() };
        let article_slice = unsafe { article_fields.as_slice() };
        let org_slice = org_arr.as_ref().map(|a| unsafe { a.as_slice() });
        let payload =
            unsafe { parse_article_notification_payload(user_slice, article_slice, org_slice) }?;
        forem_core::notifications::serialize_article_notification_json(&payload)?
    };
    Some(ruby.str_new(&json))
}

/// Borrows a Ruby `Array` row of exactly `len` elements in place.
///
/// # Safety
/// The returned slice must not outlive any Ruby VM call or GC-triggering allocation.
unsafe fn borrow_exact_row<'a>(val: Value, len: usize) -> Option<&'a [Value]> {
    let arr = RArray::from_value(val)?;
    let slice = arr.as_slice();
    if slice.len() != len {
        return None;
    }
    Some(std::mem::transmute::<&[Value], &'a [Value]>(slice))
}

#[inline]
fn fixnum_i64(val: Value) -> Option<i64> {
    Fixnum::from_value(val).map(|f| f.to_i64())
}

/// Folds the plucked `ArticleActivity` aggregate rows into the encoded rollup.
///
/// Rows: page views `[iso, domain|nil, total, sum_read_seconds, logged_in_count]`,
/// reactions `[iso, total, like, readinglist, unicorn, exploding_head, raised_hands, fire,
/// reactor_ids|nil]`, comments `[iso, count]`. Any non-`Fixnum` count, non-UTF-8 string,
/// or malformed row returns `None` so Ruby falls back to the legacy builder.
fn compute_article_activity_rollup(
    page_views: RArray,
    reactions: RArray,
    comments: RArray,
) -> Option<forem_core::article_activity::ArticleActivityRollup> {
    use forem_core::article_activity::{
        build_article_activity_rollup, CommentRollupRow, PageViewRollupRow, ReactionRollupRow,
    };

    // SAFETY: Every borrow below (outer/inner `RArray` slices and `RString` bytes) is used
    // only by pure Rust code; nothing calls into the Ruby VM or allocates Ruby objects until
    // the owned rollup is returned, so no borrow can be invalidated by GC or mutation.
    unsafe {
        let pv_slice = page_views.as_slice();
        let mut pv_rows = Vec::with_capacity(pv_slice.len());
        for &row in pv_slice {
            let r = borrow_exact_row(row, 5)?;
            pv_rows.push(PageViewRollupRow {
                iso: borrow_utf8_rstr(r[0])?,
                domain: borrow_opt_utf8_rstr(r[1])?,
                total: fixnum_i64(r[2])?,
                sum_read_seconds: fixnum_i64(r[3])?,
                logged_in_count: fixnum_i64(r[4])?,
            });
        }

        let rx_slice = reactions.as_slice();
        let mut reactor_ids: Vec<i64> = Vec::new();
        let mut rx_meta = Vec::with_capacity(rx_slice.len());
        for &row in rx_slice {
            let r = borrow_exact_row(row, 9)?;
            let iso = borrow_utf8_rstr(r[0])?;
            let total = fixnum_i64(r[1])?;
            let mut categories = [0i64; 6];
            for (slot, &val) in categories.iter_mut().zip(&r[2..8]) {
                *slot = fixnum_i64(val)?;
            }
            let start = reactor_ids.len();
            if !r[8].is_nil() {
                for &id in RArray::from_value(r[8])?.as_slice() {
                    reactor_ids.push(fixnum_i64(id)?);
                }
            }
            rx_meta.push((iso, total, categories, start..reactor_ids.len()));
        }
        let rx_rows: Vec<ReactionRollupRow<'_>> = rx_meta
            .into_iter()
            .map(|(iso, total, categories, range)| ReactionRollupRow {
                iso,
                total,
                categories,
                reactor_ids: &reactor_ids[range],
            })
            .collect();

        let cm_slice = comments.as_slice();
        let mut cm_rows = Vec::with_capacity(cm_slice.len());
        for &row in cm_slice {
            let r = borrow_exact_row(row, 2)?;
            cm_rows.push(CommentRollupRow {
                iso: borrow_utf8_rstr(r[0])?,
                count: fixnum_i64(r[1])?,
            });
        }

        build_article_activity_rollup(&pv_rows, &rx_rows, &cm_rows)
    }
}

fn article_activity_rollup_json(
    ruby: &Ruby,
    page_views: RArray,
    reactions: RArray,
    comments: RArray,
) -> Option<RArray> {
    let rollup = compute_article_activity_rollup(page_views, reactions, comments)?;
    let out = ruby.ary_new_capa(7);
    out.push(ruby.str_new(&rollup.daily_page_views)).ok()?;
    out.push(ruby.str_new(&rollup.daily_reactions)).ok()?;
    out.push(ruby.str_new(&rollup.daily_comments)).ok()?;
    out.push(ruby.str_new(&rollup.daily_referrers)).ok()?;
    out.push(rollup.total_page_views).ok()?;
    out.push(rollup.total_reactions).ok()?;
    out.push(rollup.total_comments).ok()?;
    Some(out)
}

fn article_activity_recompute_sql(
    ruby: &Ruby,
    id: i64,
    page_views: RArray,
    reactions: RArray,
    comments: RArray,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let rollup = compute_article_activity_rollup(page_views, reactions, comments)?;
    let sql = forem_core::article_activity::article_activity_recompute_sql(
        id,
        &rollup,
        now_sec,
        now_usec as u32,
    )?;
    Some(ruby.str_new(&sql))
}

// --- Article#update_score / BlackBox.article_hotness_score ---------------------

fn extract_strict_bool(val: Value) -> Option<bool> {
    if Qtrue::from_value(val).is_some() {
        Some(true)
    } else if Qfalse::from_value(val).is_some() {
        Some(false)
    } else {
        None
    }
}

fn extract_score_num(val: Value) -> Option<forem_core::article_score::ScoreNum> {
    use forem_core::article_score::ScoreNum;
    if let Some(int) = Integer::from_value(val) {
        return Some(ScoreNum::Int(int.to_i64().ok()?));
    }
    // Only exact `Float` instances; anything else (BigDecimal, Rational, nil) defers.
    let float = magnus::Float::from_value(val)?;
    Some(ScoreNum::Float(float.to_f64()))
}

fn extract_score_int(val: Value) -> Option<i64> {
    Integer::from_value(val)?.to_i64().ok()
}

fn article_update_score(ruby: &Ruby, inputs: RArray) -> Option<RArray> {
    use forem_core::article_score::ArticleScoreInputs;
    if inputs.len() != 16 {
        return None;
    }
    // Copy the handles out first so no `as_slice` borrow is held across Ruby calls.
    let mut v = [ruby.qnil().as_value(); 16];
    {
        // SAFETY: Short-lived borrow, copied into a stack array before any VM call.
        let slice = unsafe { inputs.as_slice() };
        v.copy_from_slice(slice);
    }
    let parsed = ArticleScoreInputs {
        reaction_points: extract_score_num(v[0])?,
        spam_adjustment: extract_score_num(v[1])?,
        user_reaction_points: extract_score_num(v[2])?,
        base_subscriber_adjustment: extract_score_num(v[3])?,
        featured_count: extract_score_int(v[4])?,
        negative_count: extract_score_int(v[5])?,
        context_note_count: extract_score_num(v[6])?,
        automod_adjustment: extract_score_num(v[7])?,
        badge_bonus_weight_sum: extract_score_int(v[8])?,
        organization_baseline_score: extract_score_num(v[9])?,
        established_user_adjustment: extract_score_num(v[10])?,
        favorited: extract_strict_bool(v[11])?,
        max_score: extract_score_int(v[12])?,
        user_max_score: extract_score_int(v[13])?,
        baseline_score: extract_score_int(v[14])?,
        comment_score_sum: extract_score_int(v[15])?,
    };
    let (score, comment_score) = forem_core::article_score::article_update_score(&parsed)?;
    let out = ruby.ary_new_capa(2);
    out.push(score).ok()?;
    out.push(comment_score).ok()?;
    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn article_hotness_score(
    ruby: &Ruby,
    published_at_ns: Value,
    crossposted_at_ns: Value,
    now_ns: Value,
    our_epoch: Value,
    score: Value,
    comment_score: Value,
    featured: Value,
    favorited: Value,
    cached_tag_list: Value,
) -> Option<i64> {
    use forem_core::article_score::{article_hotness_score, tag_list_includes, HotnessInputs};
    let watercooler = if cached_tag_list.is_nil() {
        false
    } else {
        let list = RString::from_value(cached_tag_list)?;
        let enc = list.enc_get();
        if enc != ruby.utf8_encindex() && enc != ruby.usascii_encindex() {
            return None;
        }
        // SAFETY: Zero-copy borrow; the scan never calls into Ruby.
        let bytes = unsafe { list.as_slice() };
        if std::str::from_utf8(bytes).is_err() {
            return None;
        }
        tag_list_includes(bytes, b"watercooler")
    };
    let inputs = HotnessInputs {
        published_at_ns: extract_score_int(published_at_ns)?,
        crossposted_at_ns: extract_opt_i64(crossposted_at_ns)?,
        now_ns: extract_score_int(now_ns)?,
        our_epoch: extract_score_int(our_epoch)?,
        score: extract_score_int(score)?,
        comment_score: extract_score_int(comment_score)?,
        featured: extract_strict_bool(featured)?,
        favorited: extract_strict_bool(favorited)?,
        watercooler,
    };
    article_hotness_score(&inputs)
}

fn article_score_aggregates_sql(
    ruby: &Ruby,
    article_id: Value,
    user_id: Value,
    organization_id: Value,
    privileged_categories: RArray,
) -> Option<RString> {
    let article_id = extract_score_int(article_id)?;
    let user_id = extract_score_int(user_id)?;
    let organization_id = extract_opt_i64(organization_id)?;
    let handles: Vec<Value> = privileged_categories.into_iter().collect();
    let mut owned = Vec::with_capacity(handles.len());
    for handle in handles {
        let rstr = RString::from_value(handle)?;
        owned.push(rstr.to_string().ok()?);
    }
    let categories: Vec<&str> = owned.iter().map(String::as_str).collect();
    let sql = forem_core::article_score::article_score_aggregates_sql(
        article_id,
        user_id,
        organization_id,
        &categories,
    )?;
    Some(ruby.str_new(&sql))
}

#[allow(clippy::too_many_arguments)]
fn build_notification_bulk_upsert_sql(
    ruby: &Ruby,
    user_ids: RArray,
    notifiable_id: i64,
    notifiable_type: RString,
    subforem_id: Value,
    action: Value,
    json_data: RString,
    now_sec: i64,
    now_usec: i64,
    returning_id: bool,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let subforem_opt = extract_opt_i64(subforem_id)?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let id_slice = unsafe { user_ids.as_slice() };
        let mut ids = Vec::with_capacity(id_slice.len());
        for &val in id_slice {
            ids.push(Integer::from_value(val)?.to_i64().ok()?);
        }
        let ntype = std::str::from_utf8(unsafe { notifiable_type.as_slice() }).ok()?;
        let action_opt = unsafe { borrow_opt_utf8_str(action) }?;
        let json_str = std::str::from_utf8(unsafe { json_data.as_slice() }).ok()?;
        forem_core::notifications::build_notification_bulk_upsert_sql(
            &forem_core::notifications::NotificationBulkUpsert {
                user_ids: &ids,
                notifiable_id,
                notifiable_type: ntype,
                subforem_id: subforem_opt,
                action: action_opt,
                json_data: json_str,
                now_sec,
                now_usec: now_usec as u32,
                returning_id,
                skip_existing: false,
            },
        )?
    };
    Some(ruby.str_new(&sql))
}

#[allow(clippy::too_many_arguments)]
fn build_article_notification_bulk_upsert_sql(
    ruby: &Ruby,
    user_ids: RArray,
    notifiable_type: RString,
    subforem_id: Value,
    action: Value,
    user_fields: RArray,
    article_fields: RArray,
    org_fields: Value,
    now_sec: i64,
    now_usec: i64,
    returning_id: bool,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let subforem_opt = extract_opt_i64(subforem_id)?;
    let org_arr = if org_fields.is_nil() {
        None
    } else {
        Some(RArray::from_value(org_fields)?)
    };
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let id_slice = unsafe { user_ids.as_slice() };
        let mut ids = Vec::with_capacity(id_slice.len());
        for &val in id_slice {
            ids.push(Integer::from_value(val)?.to_i64().ok()?);
        }
        let ntype = std::str::from_utf8(unsafe { notifiable_type.as_slice() }).ok()?;
        let action_opt = unsafe { borrow_opt_utf8_str(action) }?;
        let user_slice = unsafe { user_fields.as_slice() };
        let article_slice = unsafe { article_fields.as_slice() };
        let org_slice = org_arr.as_ref().map(|a| unsafe { a.as_slice() });
        let payload =
            unsafe { parse_article_notification_payload(user_slice, article_slice, org_slice) }?;
        forem_core::notifications::build_article_notification_bulk_upsert_sql(
            &ids,
            ntype,
            subforem_opt,
            action_opt,
            &payload,
            now_sec,
            now_usec as u32,
            returning_id,
        )?
    };
    Some(ruby.str_new(&sql))
}

const REACTION_USER_STRIDE: usize = 7;
const REACTION_SIBLING_STRIDE: usize = 4;
const REACTION_REACTABLE_LEN: usize = 5;
const COMMENT_FIELDS_LEN: usize = 13;
const COMMENT_ANCESTOR_STRIDE: usize = 7;

unsafe fn parse_reaction_notification_users<'a>(
    users_slice: &'a [Value],
) -> Option<Vec<forem_core::notifications::ReactionNotificationUser<'a>>> {
    if users_slice.len() % REACTION_USER_STRIDE != 0 {
        return None;
    }
    let count = users_slice.len() / REACTION_USER_STRIDE;
    let mut users = Vec::with_capacity(count);
    for chunk in users_slice.chunks_exact(REACTION_USER_STRIDE) {
        users.push(forem_core::notifications::ReactionNotificationUser {
            id: extract_opt_i64(chunk[0])?,
            name: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
            username: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
            profile_image_90: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
            comments_count: extract_opt_i64(chunk[4])?,
            created_at: unsafe { parse_opt_utc_millis(chunk[5], chunk[6]) }?,
        });
    }
    Some(users)
}

unsafe fn parse_reaction_notification_siblings<'a>(
    siblings_slice: &'a [Value],
) -> Option<Vec<forem_core::notifications::ReactionNotificationSibling<'a>>> {
    if siblings_slice.is_empty() || siblings_slice.len() % REACTION_SIBLING_STRIDE != 0 {
        return None;
    }
    let count = siblings_slice.len() / REACTION_SIBLING_STRIDE;
    let mut siblings = Vec::with_capacity(count);
    for chunk in siblings_slice.chunks_exact(REACTION_SIBLING_STRIDE) {
        let user_idx = usize::try_from(Integer::from_value(chunk[3])?.to_i64().ok()?).ok()?;
        siblings.push(forem_core::notifications::ReactionNotificationSibling {
            category: unsafe { borrow_opt_utf8_str(chunk[0]) }?,
            created_at: unsafe { parse_opt_utc_millis(chunk[1], chunk[2]) }?,
            user_idx,
        });
    }
    Some(siblings)
}

unsafe fn parse_reaction_notification_reactable<'a>(
    reactable_slice: &'a [Value],
) -> Option<forem_core::notifications::ReactionNotificationReactable<'a>> {
    if reactable_slice.len() != REACTION_REACTABLE_LEN {
        return None;
    }
    let id = Integer::from_value(reactable_slice[0])?.to_i64().ok()?;
    let reactable_type = unsafe { borrow_opt_utf8_str(reactable_slice[1]) }??;
    let path = unsafe { borrow_opt_utf8_str(reactable_slice[2]) }?;
    let title = unsafe { borrow_opt_utf8_str(reactable_slice[3]) }?;
    let class_name = unsafe { borrow_opt_utf8_str(reactable_slice[4]) }??;
    Some(forem_core::notifications::ReactionNotificationReactable {
        id,
        reactable_type,
        path,
        title,
        class_name,
    })
}

fn serialize_reaction_notification_json(
    ruby: &Ruby,
    users_flat: RArray,
    siblings_flat: RArray,
    recent_updated_sec: Value,
    recent_updated_ms: Value,
    reactable_fields: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let users = unsafe { parse_reaction_notification_users(users_flat.as_slice()) }?;
        let siblings = unsafe { parse_reaction_notification_siblings(siblings_flat.as_slice()) }?;
        let recent_updated_at =
            unsafe { parse_opt_utc_millis(recent_updated_sec, recent_updated_ms) }?;
        let reactable =
            unsafe { parse_reaction_notification_reactable(reactable_fields.as_slice()) }?;
        let payload = forem_core::notifications::ReactionNotificationPayload {
            users: &users,
            siblings: &siblings,
            recent_updated_at,
            reactable,
        };
        forem_core::notifications::serialize_reaction_notification_json(&payload)?
    };
    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn build_reaction_notification_upsert_sql(
    ruby: &Ruby,
    receiver_type: RString,
    receiver_id: i64,
    subforem_id: Value,
    users_flat: RArray,
    siblings_flat: RArray,
    recent_updated_sec: Value,
    recent_updated_ms: Value,
    reactable_fields: RArray,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let subforem_opt = extract_opt_i64(subforem_id)?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let rtype = std::str::from_utf8(unsafe { receiver_type.as_slice() }).ok()?;
        let users = unsafe { parse_reaction_notification_users(users_flat.as_slice()) }?;
        let siblings = unsafe { parse_reaction_notification_siblings(siblings_flat.as_slice()) }?;
        let recent_updated_at =
            unsafe { parse_opt_utc_millis(recent_updated_sec, recent_updated_ms) }?;
        let reactable =
            unsafe { parse_reaction_notification_reactable(reactable_fields.as_slice()) }?;
        let payload = forem_core::notifications::ReactionNotificationPayload {
            users: &users,
            siblings: &siblings,
            recent_updated_at,
            reactable,
        };
        forem_core::notifications::build_reaction_notification_upsert_sql(
            rtype,
            receiver_id,
            subforem_opt,
            &payload,
            now_sec,
            now_usec as u32,
        )?
    };
    Some(ruby.str_new(&sql))
}

unsafe fn parse_comment_notification_ancestors<'a>(
    ancestors_slice: &'a [Value],
) -> Option<Vec<forem_core::notifications::NotificationCommentAncestor<'a>>> {
    if ancestors_slice.len() % COMMENT_ANCESTOR_STRIDE != 0 {
        return None;
    }
    let count = ancestors_slice.len() / COMMENT_ANCESTOR_STRIDE;
    let mut ancestors = Vec::with_capacity(count);
    for chunk in ancestors_slice.chunks_exact(COMMENT_ANCESTOR_STRIDE) {
        ancestors.push(forem_core::notifications::NotificationCommentAncestor {
            id: extract_opt_i64(chunk[0])?,
            title: unsafe { borrow_opt_utf8_str(chunk[1]) }?,
            path: unsafe { borrow_opt_utf8_str(chunk[2]) }?,
            ancestry: unsafe { borrow_opt_utf8_str(chunk[3]) }?,
            depth: extract_opt_i64(chunk[4])?,
            user_username: unsafe { borrow_opt_utf8_str(chunk[5]) }?,
            user_name: unsafe { borrow_opt_utf8_str(chunk[6]) }?,
        });
    }
    Some(ancestors)
}

unsafe fn parse_comment_notification_user_and_comment<'a>(
    user_slice: &'a [Value],
    comment_slice: &'a [Value],
    ancestors: &'a [forem_core::notifications::NotificationCommentAncestor<'a>],
) -> Option<forem_core::notifications::CommentNotificationPayload<'a>> {
    if user_slice.len() != 8 || comment_slice.len() != COMMENT_FIELDS_LEN {
        return None;
    }
    let user = forem_core::notifications::NotificationUserData {
        id: extract_opt_i64(user_slice[0])?,
        name: unsafe { borrow_opt_utf8_str(user_slice[1]) }?,
        username: unsafe { borrow_opt_utf8_str(user_slice[2]) }?,
        path: unsafe { borrow_opt_utf8_str(user_slice[3]) }?,
        profile_image_90: unsafe { borrow_opt_utf8_str(user_slice[4]) }?,
        comments_count: extract_opt_i64(user_slice[5])?,
        created_at: unsafe { parse_opt_utc_millis(user_slice[6], user_slice[7]) }?,
    };
    let comment = forem_core::notifications::NotificationCommentData {
        id: extract_opt_i64(comment_slice[0])?,
        path: unsafe { borrow_opt_utf8_str(comment_slice[1]) }?,
        processed_html: unsafe { borrow_opt_utf8_str(comment_slice[2]) }?,
        created_at: unsafe { parse_opt_utc_millis(comment_slice[3], comment_slice[4]) }?,
        updated_at: unsafe { parse_opt_utc_millis(comment_slice[5], comment_slice[6]) }?,
        ancestry: unsafe { borrow_opt_utf8_str(comment_slice[7]) }?,
        depth: extract_opt_i64(comment_slice[8])?,
        ancestors,
        commentable_id: extract_opt_i64(comment_slice[9])?,
        commentable_title: unsafe { borrow_opt_utf8_str(comment_slice[10]) }?,
        commentable_path: unsafe { borrow_opt_utf8_str(comment_slice[11]) }?,
        commentable_class_name: unsafe { borrow_opt_utf8_str(comment_slice[12]) }?,
    };
    Some(forem_core::notifications::CommentNotificationPayload { user, comment })
}

fn serialize_comment_notification_json(
    ruby: &Ruby,
    user_fields: RArray,
    comment_fields: RArray,
    ancestors_flat: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let ancestors = unsafe { parse_comment_notification_ancestors(ancestors_flat.as_slice()) }?;
        let payload = unsafe {
            parse_comment_notification_user_and_comment(
                user_fields.as_slice(),
                comment_fields.as_slice(),
                &ancestors,
            )
        }?;
        forem_core::notifications::serialize_comment_notification_json(&payload)?
    };
    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn build_comment_notification_bulk_upsert_sql(
    ruby: &Ruby,
    user_ids: RArray,
    notifiable_type: RString,
    subforem_id: Value,
    user_fields: RArray,
    comment_fields: RArray,
    ancestors_flat: RArray,
    now_sec: i64,
    now_usec: i64,
    returning_id: bool,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let subforem_opt = extract_opt_i64(subforem_id)?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let id_slice = unsafe { user_ids.as_slice() };
        let mut ids = Vec::with_capacity(id_slice.len());
        for &val in id_slice {
            ids.push(Integer::from_value(val)?.to_i64().ok()?);
        }
        let ntype = std::str::from_utf8(unsafe { notifiable_type.as_slice() }).ok()?;
        let ancestors = unsafe { parse_comment_notification_ancestors(ancestors_flat.as_slice()) }?;
        let payload = unsafe {
            parse_comment_notification_user_and_comment(
                user_fields.as_slice(),
                comment_fields.as_slice(),
                &ancestors,
            )
        }?;
        forem_core::notifications::build_comment_notification_bulk_upsert_sql(
            &ids,
            ntype,
            subforem_opt,
            &payload,
            now_sec,
            now_usec as u32,
            returning_id,
        )?
    };
    Some(ruby.str_new(&sql))
}

unsafe fn parse_notification_user_data<'a>(
    user_slice: &'a [Value],
) -> Option<forem_core::notifications::NotificationUserData<'a>> {
    if user_slice.len() != 8 {
        return None;
    }
    Some(forem_core::notifications::NotificationUserData {
        id: extract_opt_i64(user_slice[0])?,
        name: unsafe { borrow_opt_utf8_str(user_slice[1]) }?,
        username: unsafe { borrow_opt_utf8_str(user_slice[2]) }?,
        path: unsafe { borrow_opt_utf8_str(user_slice[3]) }?,
        profile_image_90: unsafe { borrow_opt_utf8_str(user_slice[4]) }?,
        comments_count: extract_opt_i64(user_slice[5])?,
        created_at: unsafe { parse_opt_utc_millis(user_slice[6], user_slice[7]) }?,
    })
}

unsafe fn parse_notification_article_data<'a>(
    article_slice: &'a [Value],
) -> Option<forem_core::notifications::NotificationArticleData<'a>> {
    if article_slice.len() != 10 {
        return None;
    }
    Some(forem_core::notifications::NotificationArticleData {
        id: extract_opt_i64(article_slice[0])?,
        cached_tag_list: unsafe { borrow_opt_utf8_str(article_slice[1]) }?,
        title: unsafe { borrow_opt_utf8_str(article_slice[2]) }?,
        path: unsafe { borrow_opt_utf8_str(article_slice[3]) }?,
        updated_at: unsafe { parse_opt_utc_millis(article_slice[4], article_slice[5]) }?,
        published_at: unsafe { parse_opt_utc_millis(article_slice[6], article_slice[7]) }?,
        readable_publish_date: unsafe { borrow_opt_utf8_str(article_slice[8]) }?,
        reading_time: extract_opt_i64(article_slice[9])?,
    })
}

unsafe fn parse_badge_achievement_payload<'a>(
    user_slice: &'a [Value],
    badge_slice: &'a [Value],
) -> Option<forem_core::notifications::BadgeAchievementNotificationPayload<'a>> {
    if badge_slice.len() != 6 {
        return None;
    }
    let user = unsafe { parse_notification_user_data(user_slice) }?;
    Some(
        forem_core::notifications::BadgeAchievementNotificationPayload {
            user,
            badge_id: extract_opt_i64(badge_slice[0])?,
            rewarding_context_message: unsafe { borrow_opt_utf8_str(badge_slice[1]) }?,
            badge_title: unsafe { borrow_opt_utf8_str(badge_slice[2]) }?,
            badge_description: unsafe { borrow_opt_utf8_str(badge_slice[3]) }?,
            badge_image_url: unsafe { borrow_opt_utf8_str(badge_slice[4]) }?,
            credits_awarded: extract_opt_i64(badge_slice[5])?,
        },
    )
}

fn serialize_follower_notification_json(
    ruby: &Ruby,
    users_flat: RArray,
    primary_user_idx: i64,
    sibling_count: i64,
) -> Option<RString> {
    let primary_idx = usize::try_from(primary_user_idx).ok()?;
    let sib_count = usize::try_from(sibling_count).ok()?;
    let json = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let users = unsafe { parse_reaction_notification_users(users_flat.as_slice()) }?;
        forem_core::notifications::serialize_follower_notification_json(
            &users,
            primary_idx,
            sib_count,
        )?
    };
    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn build_follower_notification_upsert_sql(
    ruby: &Ruby,
    receiver_type: RString,
    receiver_id: i64,
    notifiable_id: i64,
    is_read: bool,
    users_flat: RArray,
    primary_user_idx: i64,
    sibling_count: i64,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let primary_idx = usize::try_from(primary_user_idx).ok()?;
    let sib_count = usize::try_from(sibling_count).ok()?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let rtype = std::str::from_utf8(unsafe { receiver_type.as_slice() }).ok()?;
        let users = unsafe { parse_reaction_notification_users(users_flat.as_slice()) }?;
        forem_core::notifications::build_follower_notification_upsert_sql(
            rtype,
            receiver_id,
            notifiable_id,
            is_read,
            &users,
            primary_idx,
            sib_count,
            now_sec,
            now_usec as u32,
        )?
    };
    Some(ruby.str_new(&sql))
}

#[allow(clippy::too_many_arguments)]
fn build_article_mention_notification_insert_sql(
    ruby: &Ruby,
    user_id: i64,
    mention_id: i64,
    subforem_id: Value,
    user_fields: RArray,
    article_fields: RArray,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let subforem_opt = extract_opt_i64(subforem_id)?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let payload = unsafe {
            parse_article_notification_payload(
                user_fields.as_slice(),
                article_fields.as_slice(),
                None,
            )
        }?;
        forem_core::notifications::build_article_mention_notification_insert_sql(
            user_id,
            mention_id,
            subforem_opt,
            &payload,
            now_sec,
            now_usec as u32,
        )?
    };
    Some(ruby.str_new(&sql))
}

#[allow(clippy::too_many_arguments)]
fn build_comment_mention_notification_insert_sql(
    ruby: &Ruby,
    user_id: i64,
    mention_id: i64,
    subforem_id: Value,
    user_fields: RArray,
    comment_fields: RArray,
    ancestors_flat: RArray,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let subforem_opt = extract_opt_i64(subforem_id)?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let ancestors = unsafe { parse_comment_notification_ancestors(ancestors_flat.as_slice()) }?;
        let payload = unsafe {
            parse_comment_notification_user_and_comment(
                user_fields.as_slice(),
                comment_fields.as_slice(),
                &ancestors,
            )
        }?;
        forem_core::notifications::build_comment_mention_notification_insert_sql(
            user_id,
            mention_id,
            subforem_opt,
            &payload,
            now_sec,
            now_usec as u32,
        )?
    };
    Some(ruby.str_new(&sql))
}

fn serialize_milestone_notification_json(
    ruby: &Ruby,
    article_fields: RArray,
    gif_id: RString,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let article = unsafe { parse_notification_article_data(article_fields.as_slice()) }?;
        let gid = std::str::from_utf8(unsafe { gif_id.as_slice() }).ok()?;
        forem_core::notifications::serialize_milestone_notification_json(&article, gid)?
    };
    Some(ruby.str_new(&json))
}

#[allow(clippy::too_many_arguments)]
fn build_milestone_notification_insert_sql(
    ruby: &Ruby,
    user_id: i64,
    organization_id: Value,
    action: RString,
    article_fields: RArray,
    user_gif_id: RString,
    org_gif_id: Value,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let org_id_opt = extract_opt_i64(organization_id)?;
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let action_str = std::str::from_utf8(unsafe { action.as_slice() }).ok()?;
        let article = unsafe { parse_notification_article_data(article_fields.as_slice()) }?;
        let ugid = std::str::from_utf8(unsafe { user_gif_id.as_slice() }).ok()?;
        let ogid = unsafe { borrow_opt_utf8_str(org_gif_id) }?;
        forem_core::notifications::build_milestone_notification_insert_sql(
            user_id,
            org_id_opt,
            action_str,
            &article,
            ugid,
            ogid,
            now_sec,
            now_usec as u32,
        )?
    };
    Some(ruby.str_new(&sql))
}

fn serialize_badge_achievement_notification_json(
    ruby: &Ruby,
    user_fields: RArray,
    badge_fields: RArray,
) -> Option<RString> {
    let json = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let payload = unsafe {
            parse_badge_achievement_payload(user_fields.as_slice(), badge_fields.as_slice())
        }?;
        forem_core::notifications::serialize_badge_achievement_notification_json(&payload)?
    };
    Some(ruby.str_new(&json))
}

fn build_badge_achievement_notification_insert_sql(
    ruby: &Ruby,
    user_id: i64,
    badge_achievement_id: i64,
    user_fields: RArray,
    badge_fields: RArray,
    now_sec: i64,
    now_usec: i64,
) -> Option<RString> {
    if !(0..1_000_000).contains(&now_usec) {
        return None;
    }
    let sql = {
        // SAFETY: Zero-copy borrows; `forem_core` never calls into Ruby,
        // and all borrows end before `ruby.str_new` allocates.
        let payload = unsafe {
            parse_badge_achievement_payload(user_fields.as_slice(), badge_fields.as_slice())
        }?;
        forem_core::notifications::build_badge_achievement_notification_insert_sql(
            user_id,
            badge_achievement_id,
            &payload,
            now_sec,
            now_usec as u32,
        )?
    };
    Some(ruby.str_new(&sql))
}

const JSON_LD_ARTICLE_LEN: usize = 13;
const JSON_LD_ROOT_COMMENT_STRIDE: usize = 10;
const JSON_LD_REPLY_COMMENT_STRIDE: usize = 9;

#[allow(clippy::too_many_arguments)]
fn serialize_user_json_ld(
    ruby: &Ruby,
    url_val: Value,
    twitter_val: Value,
    github_val: Value,
    website_val: Value,
    image_val: Value,
    name_val: Value,
    description_val: Value,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: All Value arguments are rooted on the Ruby stack; we hold the GVL
        // and perform no Ruby VM calls or allocations within this block.
        let user = unsafe {
            forem_core::json_ld::UserJsonLd {
                url: borrow_opt_utf8_rstr(url_val)?,
                twitter_username: borrow_opt_utf8_rstr(twitter_val)?,
                github_username: borrow_opt_utf8_rstr(github_val)?,
                website_url: borrow_opt_utf8_rstr(website_val)?,
                image: borrow_opt_utf8_rstr(image_val)?,
                name: borrow_opt_utf8_rstr(name_val)?,
                description: borrow_opt_utf8_rstr(description_val)?,
            }
        };
        forem_core::json_ld::serialize_user_json_ld(&user, escape_html)?
    };
    Some(ruby.str_new(&json))
}

fn serialize_organization_json_ld(
    ruby: &Ruby,
    url_val: Value,
    image_val: Value,
    name_val: Value,
    description_val: Value,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: All Value arguments are rooted on the Ruby stack; we hold the GVL
        // and perform no Ruby VM calls or allocations within this block.
        let org = unsafe {
            forem_core::json_ld::OrganizationJsonLd {
                url: borrow_opt_utf8_rstr(url_val)?,
                image: borrow_opt_utf8_rstr(image_val)?,
                name: borrow_opt_utf8_rstr(name_val)?,
                description: borrow_opt_utf8_rstr(description_val)?,
            }
        };
        forem_core::json_ld::serialize_organization_json_ld(&org, escape_html)
    };
    Some(ruby.str_new(&json))
}

unsafe fn parse_json_ld_comment<'a>(
    c: &[Value],
    reply_start: usize,
    reply_count: usize,
) -> Option<forem_core::json_ld::CommentJsonLd<'a>> {
    Some(forem_core::json_ld::CommentJsonLd {
        id: extract_i64_val(c[0])?,
        text: unsafe { borrow_opt_utf8_rstr(c[1]) }?,
        author_name: unsafe { borrow_opt_utf8_rstr(c[2]) }?,
        author_url: unsafe { borrow_opt_utf8_rstr(c[3]) }?,
        created_at_sec: extract_i64_val(c[4])?,
        edited_at_sec: extract_opt_i64_val(c[5])?,
        url: unsafe { borrow_opt_utf8_rstr(c[6]) }?,
        public_reactions_count: extract_i64_val(c[7])?,
        ancestry: unsafe { borrow_opt_utf8_rstr(c[8]) }?,
        reply_start,
        reply_count,
    })
}

fn serialize_article_json_ld(
    ruby: &Ruby,
    article_val: Value,
    roots_val: Value,
    replies_val: Value,
    escape_html: bool,
) -> Option<RString> {
    let json = {
        // SAFETY: All Value arguments are rooted on the Ruby stack; we hold the GVL
        // and perform no Ruby VM calls or allocations within this block.
        let article_row = unsafe { borrow_exact_row(article_val, JSON_LD_ARTICLE_LEN) }?;
        let images_arr = RArray::from_value(article_row[2])?;
        let images_slice = unsafe { images_arr.as_slice() };
        let mut images = Vec::with_capacity(images_slice.len());
        for &img_val in images_slice {
            images.push(unsafe { borrow_opt_utf8_rstr(img_val) }?);
        }

        let article = forem_core::json_ld::ArticleJsonLd {
            id: extract_i64_val(article_row[0])?,
            url: unsafe { borrow_opt_utf8_rstr(article_row[1]) }?,
            images: &images,
            publisher_name: unsafe { borrow_utf8_rstr(article_row[3]) }?,
            logo_url: unsafe { borrow_opt_utf8_rstr(article_row[4]) }?,
            headline: unsafe { borrow_opt_utf8_rstr(article_row[5]) }?,
            author_url: unsafe { borrow_opt_utf8_rstr(article_row[6]) }?,
            author_name: unsafe { borrow_opt_utf8_rstr(article_row[7]) }?,
            date_published: unsafe { borrow_opt_utf8_rstr(article_row[8]) }?,
            edited_at_sec: extract_opt_i64_val(article_row[9])?,
            comments_count: extract_i64_val(article_row[10])?,
            processed_html_final: unsafe { borrow_opt_utf8_rstr(article_row[11]) }?,
            public_reactions_count: extract_i64_val(article_row[12])?,
        };

        let mut roots = Vec::new();
        let mut replies = Vec::new();
        let mut expected_replies = 0usize;
        if !roots_val.is_nil() {
            let roots_arr = RArray::from_value(roots_val)?;
            let roots_slice = unsafe { roots_arr.as_slice() };
            let root_chunks = exact_stride_chunks(roots_slice, JSON_LD_ROOT_COMMENT_STRIDE)?;
            roots.reserve(root_chunks.len());
            for c in root_chunks {
                let reply_count_i64 = extract_i64_val(c[9])?;
                let reply_count = usize::try_from(reply_count_i64).ok()?;
                roots.push(unsafe { parse_json_ld_comment(c, expected_replies, reply_count) }?);
                expected_replies = expected_replies.checked_add(reply_count)?;
            }
        }
        if !replies_val.is_nil() {
            let replies_arr = RArray::from_value(replies_val)?;
            let replies_slice = unsafe { replies_arr.as_slice() };
            let reply_chunks = exact_stride_chunks(replies_slice, JSON_LD_REPLY_COMMENT_STRIDE)?;
            replies.reserve(reply_chunks.len());
            for c in reply_chunks {
                replies.push(unsafe { parse_json_ld_comment(c, 0, 0) }?);
            }
        }
        if expected_replies != replies.len() {
            return None;
        }

        forem_core::json_ld::serialize_article_json_ld(&article, &roots, &replies, escape_html)?
    };
    Some(ruby.str_new(&json))
}

fn spam_text_matches_any_term_ci(ruby: &Ruby, text: RString, terms: RArray) -> Option<bool> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    let term_vals = collect_array_values(ruby, terms);
    let mut term_rstrs: Vec<RString> = Vec::with_capacity(term_vals.as_slice().len());
    for &val in term_vals.as_slice() {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        term_rstrs.push(rstr);
    }

    // SAFETY: Pure Rust slice reads only; no Ruby VM calls while slices are live.
    let text_str = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
    let mut term_slices: Vec<&str> = Vec::with_capacity(term_rstrs.len());
    for rstr in &term_rstrs {
        term_slices.push(std::str::from_utf8(unsafe { rstr.as_slice() }).ok()?);
    }
    forem_core::spam::text_matches_any_term_ci(text_str, &term_slices)
}

fn spam_unicode_obfuscated(text: RString) -> Option<bool> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; no Ruby VM calls while slice is live.
    let s = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
    Some(forem_core::spam::unicode_obfuscated(s))
}

fn spam_normalize_obfuscated_text(ruby: &Ruby, text: RString) -> Option<Value> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    enum NormOutcome {
        Unchanged,
        Empty,
        Rewritten(String),
    }
    let outcome = {
        // SAFETY: Pure Rust slice read only; borrow ends before any Ruby allocation.
        let s = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
        match forem_core::spam::normalize_obfuscated_text(s)? {
            std::borrow::Cow::Borrowed(b) if b.len() == s.len() => NormOutcome::Unchanged,
            std::borrow::Cow::Borrowed(_) => NormOutcome::Empty,
            std::borrow::Cow::Owned(owned) => NormOutcome::Rewritten(owned),
        }
    };
    Some(match outcome {
        NormOutcome::Unchanged => text.as_value(),
        NormOutcome::Empty => ruby.str_new("").as_value(),
        NormOutcome::Rewritten(owned) => ruby.str_new(&owned).as_value(),
    })
}

fn spam_extract_first_html_link_domain(ruby: &Ruby, html: RString) -> Option<Value> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    let result = {
        // SAFETY: Pure Rust slice read only; borrow ends before any Ruby allocation.
        let s = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::spam::extract_first_html_link_domain(s)?
    };
    Some(match result {
        Some(host) => ruby.str_new(&host).as_value(),
        None => ruby.qfalse().as_value(),
    })
}

fn spam_extract_html_link_domains(ruby: &Ruby, html: RString, limit: i64) -> Option<RArray> {
    if limit <= 0 {
        return Some(ruby.ary_new());
    }
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    let limit_usize = usize::try_from(limit).ok()?;
    let domains = {
        // SAFETY: Pure Rust slice read only; borrow ends before any Ruby allocation.
        let s = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::spam::extract_html_link_domains(s, limit_usize)?
    };
    let out = ruby.ary_new_capa(domains.len());
    for domain in domains {
        out.push(ruby.str_new(&domain)).ok()?;
    }
    Some(out)
}

fn spam_text_has_phishing_or_signup_cues(text: RString, html: Option<RString>) -> Option<bool> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    if let Some(ref h) = html {
        if !h.is_utf8_compatible_encoding() {
            return None;
        }
    }
    // SAFETY: Pure Rust slice reads only; no Ruby VM calls while slices are live.
    let text_str = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
    let html_str = match html {
        Some(ref h) => Some(std::str::from_utf8(unsafe { h.as_slice() }).ok()?),
        None => None,
    };
    forem_core::spam::text_has_phishing_or_signup_cues(text_str, html_str)
}

fn spam_profile_trigger_term_match(text: RString) -> Option<bool> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; no Ruby VM calls while slice is live.
    let s = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
    forem_core::spam::profile_spam_trigger_term_match(s)
}

fn agent_pages_excluded_path(path: RString) -> Option<bool> {
    if !path.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; no Ruby VM calls while slice is live.
    let s = std::str::from_utf8(unsafe { path.as_slice() }).ok()?;
    forem_core::agent_pages::excluded_path(s)
}

fn agent_pages_simplify_liquid_tags(ruby: &Ruby, markdown: RString) -> Option<RString> {
    if !markdown.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice is dropped before allocating any Ruby String.
    let owned = {
        let s = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        match forem_core::agent_pages::simplify_liquid_tags(s)? {
            std::borrow::Cow::Borrowed(_) => None,
            std::borrow::Cow::Owned(out) => Some(out),
        }
    };
    Some(match owned {
        Some(out) => ruby.str_new(&out),
        None => markdown,
    })
}

fn agent_pages_tidy_markdown(ruby: &Ruby, markdown: RString) -> Option<RString> {
    if !markdown.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice is dropped before allocating Ruby String.
    let out = {
        let s = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        forem_core::agent_pages::tidy_markdown(s)
    };
    Some(ruby.str_new(&out))
}

fn agent_pages_normalize_markdown_body(ruby: &Ruby, markdown: RString) -> Option<RString> {
    if !markdown.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice is dropped before allocating Ruby String.
    let out = {
        let s = std::str::from_utf8(unsafe { markdown.as_slice() }).ok()?;
        forem_core::agent_pages::normalize_markdown_body(s)?
    };
    Some(ruby.str_new(&out))
}

fn agent_pages_insert_markdown_ad(
    ruby: &Ruby,
    body_markdown: RString,
    ad_block: RString,
    target_paragraph: i64,
) -> Option<RString> {
    if !body_markdown.is_utf8_compatible_encoding() || !ad_block.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice reads only; slices are dropped before allocating any Ruby String.
    let owned = {
        let body = std::str::from_utf8(unsafe { body_markdown.as_slice() }).ok()?;
        let ad = std::str::from_utf8(unsafe { ad_block.as_slice() }).ok()?;
        match forem_core::agent_pages::insert_markdown_ad(body, ad, target_paragraph) {
            std::borrow::Cow::Borrowed(_) => None,
            std::borrow::Cow::Owned(out) => Some(out),
        }
    };
    Some(match owned {
        Some(out) => ruby.str_new(&out),
        None => body_markdown,
    })
}

fn agent_pages_insert_html_ad(
    ruby: &Ruby,
    body_html: RString,
    ad_html: RString,
    target_paragraph: i64,
) -> Option<RString> {
    if !body_html.is_utf8_compatible_encoding() || !ad_html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice reads only; slices are dropped before allocating Ruby String.
    let out = {
        let body = std::str::from_utf8(unsafe { body_html.as_slice() }).ok()?;
        let ad = std::str::from_utf8(unsafe { ad_html.as_slice() }).ok()?;
        forem_core::agent_pages::insert_html_ad(body, ad, target_paragraph)?
    };
    Some(ruby.str_new(&out))
}

fn agent_pages_match_user_agent(ruby: &Ruby, user_agent: RString) -> Value {
    if !user_agent.is_utf8_compatible_encoding() {
        return ruby.qnil().as_value();
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let matched = {
        let Ok(ua) = std::str::from_utf8(unsafe { user_agent.as_slice() }) else {
            return ruby.qnil().as_value();
        };
        forem_core::agent_pages::match_user_agent(ua)
    };
    match matched {
        Some(Some(token)) => ruby.str_new(token).as_value(),
        Some(None) => ruby.qfalse().as_value(),
        None => ruby.qnil().as_value(),
    }
}

fn agent_pages_sanitize_ad_html(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let out = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::rendered_markdown_sanitize::sanitize_agent_ad_html(text)?
    };
    Some(ruby.str_new(&out))
}

fn opt_utf8_rstring(val: Value) -> Option<Option<RString>> {
    if val.is_nil() {
        return Some(None);
    }
    let rstr = RString::from_value(val)?;
    if !rstr.is_utf8_compatible_encoding() {
        return None;
    }
    Some(Some(rstr))
}

fn req_utf8_rstring(val: Value) -> Option<RString> {
    let rstr = RString::from_value(val)?;
    if !rstr.is_utf8_compatible_encoding() {
        return None;
    }
    Some(rstr)
}

fn agent_pages_render_slim_html_document(ruby: &Ruby, payload: RArray) -> Option<RString> {
    // Complete all Ruby Value conversions before borrowing any RString byte slices so
    // no Ruby VM call occurs while slices are borrowed and zero intermediate String copies occur.
    let vals: [Value; 14] = {
        // SAFETY: Read-only slice copy of 14 Value handles; no Ruby VM calls during borrow.
        let slice = unsafe { payload.as_slice() };
        if slice.len() != 14 {
            return None;
        }
        slice.try_into().ok()?
    };

    let locale_rs = req_utf8_rstring(vals[0])?;
    let title_rs = req_utf8_rstring(vals[1])?;
    let canonical_rs = opt_utf8_rstring(vals[2])?;
    let description_rs = opt_utf8_rstring(vals[3])?;
    let preview = bool::try_convert(vals[4]).ok()?;

    let tags_arr = RArray::from_value(vals[5])?;
    let tag_vals: Vec<Value> = {
        // SAFETY: Read-only slice copy of Value handles; no Ruby VM calls during borrow.
        unsafe { tags_arr.as_slice() }.to_vec()
    };
    let mut tag_rstrs = Vec::with_capacity(tag_vals.len());
    for tv in tag_vals {
        tag_rstrs.push(req_utf8_rstring(tv)?);
    }

    let author_rs = opt_utf8_rstring(vals[6])?;
    let pub_iso_rs = opt_utf8_rstring(vals[7])?;
    let pub_date_rs = opt_utf8_rstring(vals[8])?;
    let body_rs = req_utf8_rstring(vals[9])?;
    let ad_rs = opt_utf8_rstring(vals[10])?;
    let target_paragraph = i64::try_convert(vals[11]).ok()?;
    let comments_rs = req_utf8_rstring(vals[12])?;
    let footer_rs = req_utf8_rstring(vals[13])?;

    // SAFETY: All RString handles are validated UTF-8-compatible and rooted on the Rust stack
    // for the duration of this block; zero Ruby VM calls occur while slices are borrowed.
    let out = {
        let locale = std::str::from_utf8(unsafe { locale_rs.as_slice() }).ok()?;
        let title = std::str::from_utf8(unsafe { title_rs.as_slice() }).ok()?;
        let canonical_url = match &canonical_rs {
            Some(rs) => Some(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?),
            None => None,
        };
        let description = match &description_rs {
            Some(rs) => Some(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?),
            None => None,
        };
        let mut tag_refs = Vec::with_capacity(tag_rstrs.len());
        for rs in &tag_rstrs {
            tag_refs.push(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?);
        }
        let author = match &author_rs {
            Some(rs) => Some(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?),
            None => None,
        };
        let published_at_iso = match &pub_iso_rs {
            Some(rs) => Some(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?),
            None => None,
        };
        let published_at_date = match &pub_date_rs {
            Some(rs) => Some(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?),
            None => None,
        };
        let body_html = std::str::from_utf8(unsafe { body_rs.as_slice() }).ok()?;
        let ad_html_fragment = match &ad_rs {
            Some(rs) => Some(std::str::from_utf8(unsafe { rs.as_slice() }).ok()?),
            None => None,
        };
        let comments_html = std::str::from_utf8(unsafe { comments_rs.as_slice() }).ok()?;
        let footer_html = std::str::from_utf8(unsafe { footer_rs.as_slice() }).ok()?;

        let input = forem_core::agent_pages::SlimHtmlDocInput {
            locale,
            title,
            canonical_url,
            description,
            preview,
            tags: &tag_refs,
            author,
            published_at_iso,
            published_at_date,
            body_html,
            ad_html_fragment,
            target_paragraph,
            comments_html,
            footer_html,
        };

        forem_core::agent_pages::render_slim_html_document(&input)?
    };
    Some(ruby.str_new(&out))
}

fn agent_pages_extract_html_metadata(ruby: &Ruby, html: RString) -> Option<RArray> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let meta = {
        let s = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::agent_pages_html::extract_html_metadata(s)?
    };
    let arr = ruby.ary_new_capa(3);
    let title_val: Value = match meta.title {
        Some(t) => ruby.str_new(&t).as_value(),
        None => ruby.qnil().as_value(),
    };
    let desc_val: Value = match meta.description {
        Some(d) => ruby.str_new(&d).as_value(),
        None => ruby.qnil().as_value(),
    };
    let canon_val: Value = match meta.canonical {
        Some(c) => ruby.str_new(&c).as_value(),
        None => ruby.qnil().as_value(),
    };
    arr.push(title_val).ok()?;
    arr.push(desc_val).ok()?;
    arr.push(canon_val).ok()?;
    Some(arr)
}

fn agent_pages_html_to_markdown(
    ruby: &Ruby,
    html: RString,
    prefer_main_content: bool,
) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let out = {
        let s = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::agent_pages_html::html_to_markdown(s, prefer_main_content)?
    };
    Some(ruby.str_new(&out))
}

fn agent_pages_extract_html_fallback(ruby: &Ruby, html: RString) -> Option<RArray> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let res = {
        let s = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::agent_pages_html::extract_html_fallback(s)?
    };
    let arr = ruby.ary_new_capa(4);
    let title_val: Value = match res.title {
        Some(t) => ruby.str_new(&t).as_value(),
        None => ruby.qnil().as_value(),
    };
    let desc_val: Value = match res.description {
        Some(d) => ruby.str_new(&d).as_value(),
        None => ruby.qnil().as_value(),
    };
    let canon_val: Value = match res.canonical {
        Some(c) => ruby.str_new(&c).as_value(),
        None => ruby.qnil().as_value(),
    };
    let body_val: Value = ruby.str_new(&res.body_markdown).as_value();
    arr.push(title_val).ok()?;
    arr.push(desc_val).ok()?;
    arr.push(canon_val).ok()?;
    arr.push(body_val).ok()?;
    Some(arr)
}

fn strip_highlight_panels(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let stripped = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        match forem_core::rss_sanitize::strip_highlight_panels(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(owned) => Some(owned),
        }
    };
    Some(stripped.map_or(html, |s| ruby.str_new(&s)))
}

fn sanitize_feed_html(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let sanitized = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::rss_sanitize::sanitize_feed_html(text)?
    };
    Some(ruby.str_new(&sanitized))
}

fn collect_utf8_lowercase_strings(ruby: &Ruby, arr: RArray) -> Option<Vec<String>> {
    let values = collect_array_values(ruby, arr);
    let slice = values.as_slice();
    let mut out = Vec::with_capacity(slice.len());
    for &val in slice {
        let rstr = RString::from_value(val)?;
        if !rstr.is_utf8_compatible_encoding() {
            return None;
        }
        // SAFETY: Pure Rust slice read only; converted to owned String before next iteration.
        let s = std::str::from_utf8(unsafe { rstr.as_slice() }).ok()?;
        if !s.bytes().all(|b| !b.is_ascii_uppercase()) {
            // Preserve exact case-sensitivity of PermitScrubber's `tags.include?(node.name)`:
            // if a caller passes mixed-case names (e.g. SVG `clipPath`), defer to Ruby.
            return None;
        }
        out.push(s.to_string());
    }
    Some(out)
}

fn sanitize_html_allowlist(
    ruby: &Ruby,
    html: RString,
    tags: RArray,
    attrs: RArray,
) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    let owned_tags = collect_utf8_lowercase_strings(ruby, tags)?;
    let owned_attrs = collect_utf8_lowercase_strings(ruby, attrs)?;
    let tag_refs: Vec<&str> = owned_tags.iter().map(String::as_str).collect();
    let attr_refs: Vec<&str> = owned_attrs.iter().map(String::as_str).collect();

    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let sanitized = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::rendered_markdown_sanitize::sanitize_html_allowlist(
            text, &tag_refs, &attr_refs,
        )?
    };
    Some(ruby.str_new(&sanitized))
}

fn sanitize_rendered_markdown(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let sanitized = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::rendered_markdown_sanitize::sanitize_rendered_markdown(text)?
    };
    Some(ruby.str_new(&sanitized))
}

fn sanitize_embed_friendly_markdown(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let sanitized = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::rendered_markdown_sanitize::sanitize_embed_friendly_markdown(text)?
    };
    Some(ruby.str_new(&sanitized))
}

fn sanitize_transcript_html(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let sanitized = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::rendered_markdown_sanitize::sanitize_transcript_html(text)?
    };
    Some(ruby.str_new(&sanitized))
}

fn shorten_comment_url_text(ruby: &Ruby, url: RString) -> Option<RString> {
    if !url.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let shortened = {
        let text = std::str::from_utf8(unsafe { url.as_slice() }).ok()?;
        match forem_core::comment_html::shorten_comment_url_text(text) {
            Cow::Borrowed(_) => None,
            Cow::Owned(s) => Some(s),
        }
    };
    Some(shortened.map_or_else(|| RString::new_shared(url), |s| ruby.str_new(&s)))
}

fn shorten_comment_urls(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let shortened = {
        let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        match forem_core::comment_html::shorten_comment_urls(text)? {
            Cow::Borrowed(_) => None,
            Cow::Owned(s) => Some(s),
        }
    };
    Some(shortened.map_or_else(|| RString::new_shared(html), |s| ruby.str_new(&s)))
}

fn comment_html_has_content(html: RString) -> Option<bool> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; no Ruby VM calls during borrow.
    let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
    forem_core::comment_html::comment_html_has_content(text)
}

fn count_mentioned_user_links(html: RString) -> Option<usize> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; no Ruby VM calls during borrow.
    let text = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
    forem_core::comment_html::count_mentioned_user_links(text)
}

fn svg_safe_attribute_value(name: RString, value: RString) -> Option<bool> {
    if !name.is_utf8_compatible_encoding() || !value.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice reads only; no Ruby VM calls during borrow.
    let name_str = std::str::from_utf8(unsafe { name.as_slice() }).ok()?;
    let value_str = std::str::from_utf8(unsafe { value.as_slice() }).ok()?;
    forem_core::svg_sanitize::svg_safe_attribute_value(name_str, value_str)
}

fn sanitize_svg_icon(ruby: &Ruby, svg: RString) -> Option<RString> {
    if !svg.is_utf8_compatible_encoding() {
        return None;
    }
    let sanitized = {
        // SAFETY: Pure Rust slice read only; dropped before allocating Ruby string.
        let text = std::str::from_utf8(unsafe { svg.as_slice() }).ok()?;
        forem_core::svg_sanitize::sanitize_svg_icon(text)?
    };
    Some(ruby.str_new(&sanitized))
}

fn valid_svg_icon(svg: RString) -> Option<bool> {
    if !svg.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; no Ruby VM calls during borrow.
    let text = std::str::from_utf8(unsafe { svg.as_slice() }).ok()?;
    forem_core::svg_sanitize::valid_svg_icon(text)
}

fn simple_format_html(ruby: &Ruby, text: RString) -> Option<RString> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let formatted = {
        let s = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
        forem_core::text_html::simple_format_html(s)?
    };
    Some(ruby.str_new(&formatted))
}

fn sanitized_sidebar(ruby: &Ruby, text: RString) -> Option<RString> {
    if !text.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let formatted = {
        let s = std::str::from_utf8(unsafe { text.as_slice() }).ok()?;
        forem_core::text_html::sanitized_sidebar(s)?
    };
    Some(ruby.str_new(&formatted))
}

fn sanitize_comment_email(ruby: &Ruby, html: RString) -> Option<RString> {
    if !html.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; slice borrow ends before any Ruby allocation.
    let sanitized = {
        let s = std::str::from_utf8(unsafe { html.as_slice() }).ok()?;
        forem_core::text_html::sanitize_comment_email(s)?
    };
    Some(ruby.str_new(&sanitized))
}

fn embed_html_clean_raw_string(ruby: &Ruby, raw: RString) -> Option<RString> {
    if !raw.is_utf8_compatible_encoding() {
        return None;
    }
    // SAFETY: Pure Rust slice read only; borrow ends before any Ruby allocation.
    let cleaned = {
        let s = unsafe { raw.test_as_str() }?;
        match forem_core::embed_html::clean_raw_string(s) {
            std::borrow::Cow::Borrowed(b) if b.len() == s.len() => None,
            other => Some(other.into_owned()),
        }
    };
    match cleaned {
        None => Some(raw),
        Some(owned) => Some(ruby.enc_str_new(&owned, raw.enc_get())),
    }
}

fn embed_html_validate_complexity(
    ruby: &Ruby,
    raw: RString,
    max_depth: i64,
    max_nodes: i64,
) -> Option<Value> {
    if !raw.is_utf8_compatible_encoding() || max_depth < 0 || max_nodes < 0 {
        return None;
    }
    let max_depth = usize::try_from(max_depth).ok()?;
    let max_nodes = usize::try_from(max_nodes).ok()?;
    // SAFETY: Pure Rust slice read only; borrow ends before symbol creation.
    let status = {
        let s = unsafe { raw.test_as_str() }?;
        forem_core::embed_html::validate_complexity(s, max_depth, max_nodes)?
    };
    let sym = match status {
        forem_core::embed_html::ComplexityStatus::Ok => "ok",
        forem_core::embed_html::ComplexityStatus::TooDeep => "too_deep",
        forem_core::embed_html::ComplexityStatus::TooManyNodes => "too_many_nodes",
    };
    Some(ruby.to_symbol(sym).as_value())
}

fn embed_html_sanitize_and_wrap(
    ruby: &Ruby,
    raw: RString,
    csp_content: RString,
    base_css: RString,
    guard_bootstrap_js: RString,
    max_depth: i64,
    max_nodes: i64,
) -> Option<Value> {
    if !raw.is_utf8_compatible_encoding()
        || !csp_content.is_utf8_compatible_encoding()
        || !base_css.is_utf8_compatible_encoding()
        || !guard_bootstrap_js.is_utf8_compatible_encoding()
        || max_depth < 0
        || max_nodes < 0
    {
        return None;
    }
    let max_depth = usize::try_from(max_depth).ok()?;
    let max_nodes = usize::try_from(max_nodes).ok()?;
    // SAFETY: Pure Rust slice reads only; all borrows end before any Ruby allocation.
    let outcome = {
        let raw_s = unsafe { raw.test_as_str() }?;
        let csp_s = unsafe { csp_content.test_as_str() }?;
        let css_s = unsafe { base_css.test_as_str() }?;
        let js_s = unsafe { guard_bootstrap_js.test_as_str() }?;
        forem_core::embed_html::sanitize_and_wrap(raw_s, csp_s, css_s, js_s, max_depth, max_nodes)?
    };
    match outcome {
        forem_core::embed_html::WrapResult::Wrapped(html) => Some(ruby.str_new(&html).as_value()),
        forem_core::embed_html::WrapResult::TooComplex => {
            Some(ruby.to_symbol("too_complex").as_value())
        }
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let forem_native = ruby.define_module("ForemNative")?;
    let native_mod = forem_native.define_module("Native")?;
    native_mod.define_singleton_method("split_word_count", function!(split_word_count, 1))?;
    native_mod.define_singleton_method(
        "calculate_reading_time",
        function!(calculate_reading_time, 1),
    )?;
    native_mod.define_singleton_method("color_brightness", function!(color_brightness, 3))?;
    native_mod.define_singleton_method("color_accent", function!(color_accent, 2))?;
    native_mod.define_singleton_method("color_opacity", function!(color_opacity, 2))?;
    native_mod.define_singleton_method(
        "convert_deeply_nested_links_to_html",
        function!(convert_deeply_nested_links_to_html, 1),
    )?;
    native_mod.define_singleton_method(
        "escape_liquid_tags_in_codeblock",
        function!(escape_liquid_tags_in_codeblock, 1),
    )?;
    native_mod.define_singleton_method(
        "convert_escaped_pipes_outside_codeblocks",
        function!(convert_escaped_pipes_outside_codeblocks, 1),
    )?;
    native_mod.define_singleton_method(
        "fixer_add_quotes_to_section",
        function!(fixer_add_quotes_to_section, 2),
    )?;
    native_mod.define_singleton_method(
        "fixer_convert_new_lines",
        function!(fixer_convert_new_lines, 1),
    )?;
    native_mod.define_singleton_method("fixer_split_tags", function!(fixer_split_tags, 1))?;
    native_mod.define_singleton_method(
        "fixer_lowercase_published",
        function!(fixer_lowercase_published, 1),
    )?;
    native_mod.define_singleton_method(
        "fixer_underscores_in_usernames",
        function!(fixer_underscores_in_usernames, 1),
    )?;
    native_mod.define_singleton_method("fixer_fix_all", function!(fixer_fix_all, 1))?;
    native_mod
        .define_singleton_method("fixer_fix_for_preview", function!(fixer_fix_for_preview, 1))?;
    native_mod
        .define_singleton_method("fixer_fix_for_comment", function!(fixer_fix_for_comment, 1))?;
    native_mod.define_singleton_method(
        "preprocess_markdown_for_finalize",
        function!(preprocess_markdown_for_finalize, 1),
    )?;
    native_mod.define_singleton_method(
        "contains_unlabeled_code_blocks",
        function!(contains_unlabeled_code_blocks, 1),
    )?;
    native_mod.define_singleton_method(
        "extract_unlabeled_code_blocks",
        function!(extract_unlabeled_code_blocks, 1),
    )?;
    native_mod.define_singleton_method(
        "apply_code_block_languages",
        function!(apply_code_block_languages, 2),
    )?;
    native_mod.define_singleton_method(
        "convert_code_tags_to_triple_backticks",
        function!(convert_code_tags_to_triple_backticks, 1),
    )?;
    native_mod
        .define_singleton_method("markdown_xss_attempt", function!(markdown_xss_attempt, 1))?;
    native_mod.define_singleton_method(
        "strip_default_image_alt_text",
        function!(strip_default_image_alt_text, 1),
    )?;
    native_mod
        .define_singleton_method("cloudflare_image_url", function!(cloudflare_image_url, 7))?;
    native_mod.define_singleton_method("normalize_url", function!(normalize_url, 1))?;
    native_mod.define_singleton_method("join_url", function!(join_url, 2))?;
    native_mod.define_singleton_method("quickie_title_html", function!(quickie_title_html, 2))?;
    native_mod.define_singleton_method("title_for_metadata", function!(title_for_metadata, 1))?;
    native_mod.define_singleton_method("host_without_www", function!(host_without_www, 1))?;
    native_mod.define_singleton_method(
        "content_includes_title",
        function!(content_includes_title, 2),
    )?;
    native_mod.define_singleton_method(
        "subforem_request_domain",
        function!(subforem_request_domain, 1),
    )?;
    native_mod.define_singleton_method(
        "subforem_subdomain_host",
        function!(subforem_subdomain_host, 3),
    )?;
    native_mod
        .define_singleton_method("public_suffix_domain", function!(public_suffix_domain, 1))?;
    native_mod.define_singleton_method(
        "public_suffix_subdomain_host",
        function!(public_suffix_subdomain_host, 1),
    )?;
    native_mod.define_singleton_method("original_host_valid", function!(original_host_valid, 1))?;
    native_mod.define_singleton_method("inline_svg_icon", function!(inline_svg_icon, 7))?;
    native_mod.define_singleton_method("full_sanitize", function!(full_sanitize, 1))?;
    native_mod.define_singleton_method("gsub_literal", function!(gsub_literal, 3))?;
    native_mod.define_singleton_method(
        "sanitize_strip_all_tags",
        function!(sanitize_strip_all_tags, 1),
    )?;
    native_mod.define_singleton_method(
        "sanitized_text_preview",
        function!(sanitized_text_preview, 2),
    )?;
    native_mod.define_singleton_method("comment_title", function!(comment_title, 2))?;
    native_mod.define_singleton_method(
        "slugify_heading_anchor",
        function!(slugify_heading_anchor, 1),
    )?;
    native_mod.define_singleton_method("beautified_url", function!(beautified_url, 1))?;
    native_mod.define_singleton_method("parse_emojis", function!(parse_emojis, 1))?;
    native_mod.define_singleton_method(
        "escape_colon_emojis_in_codeblock",
        function!(escape_colon_emojis_in_codeblock, 1),
    )?;
    native_mod.define_singleton_method("emoji_by_alias", function!(emoji_by_alias, 1))?;
    native_mod.define_singleton_method("strip_rgi_emoji", function!(strip_rgi_emoji, 1))?;
    native_mod.define_singleton_method("wcag_contrast_ratio", function!(wcag_contrast_ratio, 2))?;
    native_mod.define_singleton_method(
        "activity_distinct_days_since",
        function!(activity_distinct_days_since, 3),
    )?;
    native_mod.define_singleton_method(
        "activity_pageviews_since",
        function!(activity_pageviews_since, 3),
    )?;
    native_mod
        .define_singleton_method("dynamic_shuffle_count", function!(dynamic_shuffle_count, 4))?;
    native_mod.define_singleton_method("weighted_shuffle", function!(weighted_shuffle, 3))?;
    native_mod
        .define_singleton_method("format_video_duration", function!(format_video_duration, 1))?;
    native_mod.define_singleton_method("sql_int_list", function!(sql_int_list, 2))?;
    native_mod.define_singleton_method(
        "sql_string_array_literal",
        function!(sql_string_array_literal, 2),
    )?;
    native_mod.define_singleton_method("sql_vector_literal", function!(sql_vector_literal, 1))?;
    native_mod.define_singleton_method("sql_squish", function!(sql_squish, 1))?;
    native_mod
        .define_singleton_method("feed_config_score_sql", function!(feed_config_score_sql, 2))?;
    native_mod.define_singleton_method("score_followed_tags", function!(score_followed_tags, 5))?;
    native_mod.define_singleton_method(
        "score_experience_level",
        function!(score_experience_level, 3),
    )?;
    native_mod.define_singleton_method("score_ai_disclosure", function!(score_ai_disclosure, 4))?;
    native_mod.define_singleton_method(
        "score_article_for_user",
        function!(score_article_for_user, 8),
    )?;
    native_mod.define_singleton_method(
        "rank_articles_for_basic_feed",
        function!(rank_articles_for_basic_feed, 3),
    )?;
    native_mod.define_singleton_method(
        "filter_tracked_article_ids",
        function!(filter_tracked_article_ids, 2),
    )?;
    native_mod.define_singleton_method(
        "aggregate_recent_activity_metadata",
        function!(aggregate_recent_activity_metadata, 6),
    )?;
    native_mod.define_singleton_method("order_subforem_ids", function!(order_subforem_ids, 3))?;
    native_mod.define_singleton_method(
        "build_activity_heatmap_payload",
        function!(build_activity_heatmap_payload, 5),
    )?;
    native_mod.define_singleton_method(
        "link_heading_anchor_fragments",
        function!(link_heading_anchor_fragments, 2),
    )?;
    native_mod
        .define_singleton_method("scrub_sensitive_text", function!(scrub_sensitive_text, 2))?;
    native_mod.define_singleton_method(
        "scrub_sensitive_text_with_counts",
        function!(scrub_sensitive_text_with_counts, 2),
    )?;
    native_mod.define_singleton_method(
        "scrub_agent_session_messages",
        function!(scrub_agent_session_messages, 1),
    )?;
    native_mod.define_singleton_method(
        "aggregate_transcript_redactions",
        function!(aggregate_transcript_redactions, 1),
    )?;
    native_mod.define_singleton_method(
        "add_control_class_to_codeblock",
        function!(add_control_class_to_codeblock, 1),
    )?;
    native_mod.define_singleton_method(
        "add_control_panel_to_codeblock",
        function!(add_control_panel_to_codeblock, 1),
    )?;
    native_mod.define_singleton_method(
        "wrap_untagged_codeblocks",
        function!(wrap_untagged_codeblocks, 1),
    )?;
    native_mod.define_singleton_method(
        "style_redaction_markers",
        function!(style_redaction_markers, 1),
    )?;
    native_mod.define_singleton_method(
        "postprocess_transcript_html",
        function!(postprocess_transcript_html, 2),
    )?;
    native_mod.define_singleton_method("wrap_all_tables", function!(wrap_all_tables, 1))?;
    native_mod.define_singleton_method(
        "remove_empty_paragraphs",
        function!(remove_empty_paragraphs, 1),
    )?;
    native_mod.define_singleton_method(
        "wrap_all_images_in_links",
        function!(wrap_all_images_in_links, 1),
    )?;
    native_mod.define_singleton_method(
        "unescape_raw_tag_in_codeblocks",
        function!(unescape_raw_tag_in_codeblocks, 1),
    )?;
    native_mod.define_singleton_method(
        "extract_mention_usernames",
        function!(extract_mention_usernames, 1),
    )?;
    native_mod.define_singleton_method(
        "wrap_mentions_with_links",
        function!(wrap_mentions_with_links, 3),
    )?;
    native_mod.define_singleton_method(
        "extract_mentioned_usernames",
        function!(extract_mentioned_usernames, 1),
    )?;
    native_mod.define_singleton_method(
        "add_target_blank_to_outbound_links",
        function!(add_target_blank_to_outbound_links, 2),
    )?;
    native_mod.define_singleton_method(
        "remove_nested_linebreak_in_list_fragment",
        function!(remove_nested_linebreak_in_list_fragment, 1),
    )?;
    native_mod.define_singleton_method(
        "enforce_gif_like_videos",
        function!(enforce_gif_like_videos, 1),
    )?;
    native_mod.define_singleton_method(
        "add_fullscreen_button_to_panel",
        function!(add_fullscreen_button_to_panel, 2),
    )?;
    native_mod.define_singleton_method(
        "postprocess_rendered_html",
        function!(postprocess_rendered_html, 7),
    )?;
    native_mod.define_singleton_method(
        "calendar_grid_days_html",
        function!(calendar_grid_days_html, 10),
    )?;
    native_mod.define_singleton_method("json_quote", function!(json_quote, 2))?;
    native_mod.define_singleton_method("encode_json", function!(encode_json, 2))?;
    native_mod.define_singleton_method("json_encoded_size", function!(json_encoded_size, 2))?;
    native_mod.define_singleton_method(
        "validate_agent_session_data",
        function!(validate_agent_session_data, 5),
    )?;
    native_mod.define_singleton_method(
        "truncate_feed_xml_items",
        function!(truncate_feed_xml_items, 2),
    )?;
    native_mod.define_singleton_method("feed_html_content", function!(feed_html_content, 1))?;
    native_mod.define_singleton_method(
        "postprocess_feed_markdown",
        function!(postprocess_feed_markdown, 1),
    )?;
    native_mod.define_singleton_method(
        "resolve_feed_markdown_images",
        function!(resolve_feed_markdown_images, 3),
    )?;
    native_mod.define_singleton_method("format_feed_tags", function!(format_feed_tags, 1))?;
    native_mod.define_singleton_method("extract_feed_author", function!(extract_feed_author, 1))?;
    native_mod.define_singleton_method("sanitize_feed_error", function!(sanitize_feed_error, 1))?;
    native_mod.define_singleton_method(
        "verify_authenticity_token",
        function!(verify_authenticity_token, 4),
    )?;
    native_mod.define_singleton_method("verify_hs256_jwt", function!(verify_hs256_jwt, 3))?;
    native_mod.define_singleton_method(
        "billboard_event_update_sql",
        function!(billboard_event_update_sql, 7),
    )?;
    native_mod.define_singleton_method(
        "billboard_event_insert_sql",
        function!(billboard_event_insert_sql, 1),
    )?;
    native_mod
        .define_singleton_method("origin_in_comma_list", function!(origin_in_comma_list, 2))?;
    native_mod.define_singleton_method("valid_uuid", function!(valid_uuid, 1))?;
    native_mod.define_singleton_method(
        "feed_events_advisory_lock_key",
        function!(feed_events_advisory_lock_key, 1),
    )?;
    native_mod
        .define_singleton_method("valid_request_origin", function!(valid_request_origin, 5))?;
    native_mod.define_singleton_method(
        "extract_referrer_domain_and_path",
        function!(extract_referrer_domain_and_path, 1),
    )?;
    native_mod.define_singleton_method(
        "match_metal_telemetry_route",
        function!(match_metal_telemetry_route, 2),
    )?;
    native_mod.define_singleton_method(
        "billboard_event_create_from_json_sql",
        function!(billboard_event_create_from_json_sql, 7),
    )?;
    native_mod.define_singleton_method(
        "extract_ga_event_params",
        function!(extract_ga_event_params, 3),
    )?;
    native_mod.define_singleton_method(
        "validate_and_normalize_feed_events",
        function!(validate_and_normalize_feed_events, 1),
    )?;
    native_mod.define_singleton_method("encode_hs256_jwt", function!(encode_hs256_jwt, 3))?;
    native_mod.define_singleton_method(
        "mask_authenticity_token",
        function!(mask_authenticity_token, 2),
    )?;
    native_mod.define_singleton_method(
        "parse_auth_pass_origin",
        function!(parse_auth_pass_origin, 1),
    )?;
    native_mod
        .define_singleton_method("build_base_data_json", function!(build_base_data_json, 7))?;
    native_mod.define_singleton_method(
        "resolve_bulk_follow_json",
        function!(resolve_bulk_follow_json, 5),
    )?;
    native_mod.define_singleton_method(
        "extract_liquid_embed_tags",
        function!(extract_liquid_embed_tags, 1),
    )?;
    native_mod.define_singleton_method(
        "extract_markdown_webpage_urls",
        function!(extract_markdown_webpage_urls, 1),
    )?;
    native_mod.define_singleton_method(
        "extract_markdown_and_html_image_urls",
        function!(extract_markdown_and_html_image_urls, 2),
    )?;
    native_mod.define_singleton_method("clean_tag_list", function!(clean_tag_list, 1))?;
    native_mod
        .define_singleton_method("match_first_flare_tag", function!(match_first_flare_tag, 2))?;
    native_mod.define_singleton_method(
        "match_articles_flare_tags",
        function!(match_articles_flare_tags, 2),
    )?;
    native_mod.define_singleton_method(
        "build_relevancy_lever_sql",
        function!(build_relevancy_lever_sql, 3),
    )?;
    native_mod.define_singleton_method(
        "build_variant_relevancy_score_sql",
        function!(build_variant_relevancy_score_sql, 3),
    )?;
    native_mod.define_singleton_method(
        "classify_billboard_browser_context",
        function!(classify_billboard_browser_context, 1),
    )?;
    native_mod.define_singleton_method(
        "geolocation_code_covered_by",
        function!(geolocation_code_covered_by, 2),
    )?;
    native_mod.define_singleton_method(
        "extract_viewer_country",
        function!(extract_viewer_country, 1),
    )?;
    native_mod.define_singleton_method(
        "build_billboard_tag_clause_sql",
        function!(build_billboard_tag_clause_sql, 3),
    )?;
    native_mod.define_singleton_method(
        "build_billboard_role_filter_sql",
        function!(build_billboard_role_filter_sql, 1),
    )?;
    native_mod.define_singleton_method(
        "build_billboard_weighted_random_sql",
        function!(build_billboard_weighted_random_sql, 4),
    )?;
    native_mod.define_singleton_method(
        "build_billboard_new_only_sql",
        function!(build_billboard_new_only_sql, 3),
    )?;
    native_mod.define_singleton_method(
        "build_filtered_ads_where_sql",
        function!(build_filtered_ads_where_sql, 1),
    )?;
    native_mod.define_singleton_method(
        "syntax_supported_language_tags",
        function!(syntax_supported_language_tags, 0),
    )?;
    native_mod.define_singleton_method(
        "syntax_language_criteria",
        function!(syntax_language_criteria, 0),
    )?;
    native_mod.define_singleton_method("syntax_lexer_tag", function!(syntax_lexer_tag, 1))?;
    native_mod.define_singleton_method(
        "syntax_normalize_language",
        function!(syntax_normalize_language, 1),
    )?;
    native_mod
        .define_singleton_method("syntax_find_fancy_tag", function!(syntax_find_fancy_tag, 3))?;
    native_mod.define_singleton_method(
        "syntax_language_from_path",
        function!(syntax_language_from_path, 1),
    )?;
    native_mod
        .define_singleton_method("syntax_highlight_html", function!(syntax_highlight_html, 2))?;
    native_mod.define_singleton_method(
        "syntax_highlight_code_block",
        function!(syntax_highlight_code_block, 2),
    )?;
    let canvas_class = forem_native.define_class("SocialCanvas", ruby.class_object())?;
    canvas_class.define_method("width", method!(RubySocialCanvas::width, 0))?;
    canvas_class.define_method("height", method!(RubySocialCanvas::height, 0))?;
    canvas_class.define_method("destroyed?", method!(RubySocialCanvas::is_destroyed, 0))?;
    canvas_class.define_method("destroy!", method!(RubySocialCanvas::destroy, 0))?;
    canvas_class.define_method("to_png", method!(RubySocialCanvas::to_png, 0))?;
    canvas_class.define_method("to_rgb8", method!(RubySocialCanvas::to_rgb8, 0))?;
    canvas_class.define_method("write", method!(RubySocialCanvas::write, 1))?;
    canvas_class.define_method("pixel_rgba8", method!(RubySocialCanvas::pixel_rgba8, 2))?;
    native_mod.define_singleton_method("social_image_decode", function!(social_image_decode, 1))?;
    native_mod.define_singleton_method(
        "social_image_open_cached_mask",
        function!(social_image_open_cached_mask, 1),
    )?;
    native_mod.define_singleton_method(
        "social_image_draw_background",
        function!(social_image_draw_background, 2),
    )?;
    native_mod.define_singleton_method(
        "social_image_draw_window",
        function!(social_image_draw_window, 1),
    )?;
    native_mod.define_singleton_method(
        "social_image_draw_profile_window",
        function!(social_image_draw_profile_window, 2),
    )?;
    native_mod.define_singleton_method(
        "social_image_render_text",
        function!(social_image_render_text, 6),
    )?;
    native_mod
        .define_singleton_method("social_image_add_logo", function!(social_image_add_logo, 2))?;
    native_mod.define_singleton_method(
        "social_image_add_quote",
        function!(social_image_add_quote, 4),
    )?;
    native_mod.define_singleton_method(
        "social_image_add_profile_image",
        function!(social_image_add_profile_image, 3),
    )?;
    native_mod.define_singleton_method(
        "social_image_add_profile_card_avatar",
        function!(social_image_add_profile_card_avatar, 3),
    )?;
    native_mod.define_singleton_method(
        "social_image_add_profile_header",
        function!(social_image_add_profile_header, 4),
    )?;
    native_mod.define_singleton_method(
        "social_image_add_profile_bio",
        function!(social_image_add_profile_bio, 2),
    )?;
    native_mod.define_singleton_method(
        "social_image_add_profile_meta",
        function!(social_image_add_profile_meta, 2),
    )?;
    native_mod.define_singleton_method(
        "social_image_add_byline",
        function!(social_image_add_byline, 3),
    )?;
    native_mod.define_singleton_method("render_comment_tree", function!(render_comment_tree, 5))?;
    native_mod.define_singleton_method("render_tag_link", function!(render_tag_link, 7))?;
    native_mod.define_singleton_method("render_story_cards", function!(render_story_cards, 5))?;
    native_mod.define_singleton_method(
        "render_profile_image_png",
        function!(render_profile_image_png, 1),
    )?;
    native_mod.define_singleton_method("image_inspect", function!(image_inspect, 1))?;
    native_mod.define_singleton_method(
        "image_strip_and_auto_orient",
        function!(image_strip_and_auto_orient, 2),
    )?;
    native_mod
        .define_singleton_method("image_resize_to_fill", function!(image_resize_to_fill, 5))?;
    native_mod
        .define_singleton_method("image_resize_to_limit", function!(image_resize_to_limit, 4))?;
    native_mod
        .define_singleton_method("image_convert_to_png", function!(image_convert_to_png, 2))?;
    native_mod.define_singleton_method(
        "image_convert_to_png_checked",
        function!(image_convert_to_png_checked, 3),
    )?;
    native_mod.define_singleton_method("subforem_resize_png", function!(subforem_resize_png, 4))?;
    native_mod.define_singleton_method(
        "subforem_social_image_png",
        function!(subforem_social_image_png, 4),
    )?;
    native_mod.define_singleton_method("ahoy_signature", function!(ahoy_signature, 4))?;
    native_mod.define_singleton_method("ahoy_decorate_url", function!(ahoy_decorate_url, 6))?;
    native_mod.define_singleton_method("ahoy_decorate_html", function!(ahoy_decorate_html, 6))?;
    native_mod
        .define_singleton_method("ahoy_decorate_payload", function!(ahoy_decorate_payload, 6))?;
    native_mod.define_singleton_method(
        "feed_events_timebox_lookup_sql",
        function!(feed_events_timebox_lookup_sql, 1),
    )?;
    native_mod.define_singleton_method(
        "deduplicate_feed_events",
        function!(deduplicate_feed_events, 2),
    )?;
    native_mod.define_singleton_method(
        "article_freshness_multiplier",
        function!(article_freshness_multiplier, 3),
    )?;
    native_mod.define_singleton_method(
        "aggregate_feed_config_counters",
        function!(aggregate_feed_config_counters, 2),
    )?;
    native_mod.define_singleton_method("encode_base26_id", function!(encode_base26_id, 1))?;
    native_mod.define_singleton_method("format_utc_iso8601", function!(format_utc_iso8601, 1))?;
    native_mod.define_singleton_method(
        "serialize_api_comments_json",
        function!(serialize_api_comments_json, 8),
    )?;
    native_mod.define_singleton_method(
        "format_readable_publish_date",
        function!(format_readable_publish_date, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_articles_json",
        function!(serialize_api_articles_json, 6),
    )?;
    native_mod.define_singleton_method(
        "format_utc_iso8601_millis",
        function!(format_utc_iso8601_millis, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_article_show_json",
        function!(serialize_api_article_show_json, 8),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_articles_search_json",
        function!(serialize_api_articles_search_json, 8),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_articles_me_json",
        function!(serialize_api_articles_me_json, 6),
    )?;
    native_mod.define_singleton_method(
        "select_top_public_reaction_categories",
        function!(select_top_public_reaction_categories, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_homepage_articles_v2_json",
        function!(serialize_homepage_articles_json, 8),
    )?;
    native_mod.define_singleton_method("format_json_float", function!(format_json_float, 1))?;
    native_mod.define_singleton_method(
        "serialize_article_reactions_json",
        function!(serialize_article_reactions_json, 4),
    )?;
    native_mod.define_singleton_method(
        "serialize_comment_reactions_json",
        function!(serialize_comment_reactions_json, 4),
    )?;
    native_mod
        .define_singleton_method("format_joined_at_date", function!(format_joined_at_date, 1))?;
    native_mod.define_singleton_method(
        "serialize_api_user_json",
        function!(serialize_api_user_json, 5),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_users_json",
        function!(serialize_api_users_json, 1),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_organization_json",
        function!(serialize_api_organization_json, 1),
    )?;
    native_mod.define_singleton_method("xml_escape_text", function!(xml_escape_text, 1))?;
    native_mod
        .define_singleton_method("xml_escape_attribute", function!(xml_escape_attribute, 1))?;
    native_mod.define_singleton_method(
        "format_rfc822_timestamp",
        function!(format_rfc822_timestamp, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_rss_feed_xml",
        function!(serialize_rss_feed_xml, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_tags_json",
        function!(serialize_api_tags_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_followed_tags_json",
        function!(serialize_api_followed_tags_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_followers_json",
        function!(serialize_api_followers_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_podcast_episodes_json",
        function!(serialize_api_podcast_episodes_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_videos_json",
        function!(serialize_api_videos_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_api_readinglist_json",
        function!(serialize_api_readinglist_json, 6),
    )?;
    native_mod.define_singleton_method("prefix_all_images", function!(prefix_all_images, 6))?;
    native_mod.define_singleton_method(
        "transform_markdown_alerts",
        function!(transform_markdown_alerts, 2),
    )?;
    native_mod.define_singleton_method(
        "wrap_all_figures_with_tags",
        function!(wrap_all_figures_with_tags, 1),
    )?;
    native_mod.define_singleton_method(
        "postprocess_rendered_html_full",
        function!(postprocess_rendered_html_full, 9),
    )?;
    native_mod.define_singleton_method(
        "billboard_prepare_shadow_inner_html",
        function!(billboard_prepare_shadow_inner_html, 2),
    )?;
    native_mod.define_singleton_method(
        "billboard_wrap_shadow_dom",
        function!(billboard_wrap_shadow_dom, 6),
    )?;
    native_mod.define_singleton_method(
        "billboard_append_bb_param",
        function!(billboard_append_bb_param, 2),
    )?;
    native_mod.define_singleton_method(
        "billboard_extract_internal_article_paths",
        function!(billboard_extract_internal_article_paths, 2),
    )?;
    native_mod.define_singleton_method(
        "normalize_overly_nested_lists",
        function!(normalize_overly_nested_lists, 1),
    )?;
    native_mod.define_singleton_method(
        "redcarpet_slugify_header",
        function!(redcarpet_slugify_header, 1),
    )?;
    native_mod.define_singleton_method(
        "redcarpet_render_header",
        function!(redcarpet_render_header, 2),
    )?;
    native_mod.define_singleton_method(
        "redcarpet_extract_img_attrs",
        function!(redcarpet_extract_img_attrs, 1),
    )?;
    native_mod.define_singleton_method(
        "redcarpet_render_image",
        function!(redcarpet_render_image, 4),
    )?;
    native_mod
        .define_singleton_method("redcarpet_render_link", function!(redcarpet_render_link, 6))?;
    native_mod.define_singleton_method("format_iso_date", function!(format_iso_date, 2))?;
    native_mod.define_singleton_method(
        "serialize_sitemap_index_xml",
        function!(serialize_sitemap_index_xml, 4),
    )?;
    native_mod.define_singleton_method(
        "serialize_sitemap_urlset_xml",
        function!(serialize_sitemap_urlset_xml, 3),
    )?;
    native_mod.define_singleton_method(
        "analytics_aggregate_totals",
        function!(analytics_aggregate_totals, 5),
    )?;
    native_mod.define_singleton_method(
        "analytics_aggregate_referrers",
        function!(analytics_aggregate_referrers, 4),
    )?;
    native_mod.define_singleton_method(
        "analytics_aggregate_grouped_by_day",
        function!(analytics_aggregate_grouped_by_day, 9),
    )?;
    native_mod.define_singleton_method(
        "analytics_grouped_by_day_json",
        function!(analytics_grouped_by_day_json, 9),
    )?;
    native_mod.define_singleton_method(
        "analytics_dashboard_json",
        function!(analytics_dashboard_json, 8),
    )?;
    native_mod.define_singleton_method(
        "splice_stories_feed_item_json",
        function!(splice_stories_feed_item_json, 5),
    )?;
    native_mod.define_singleton_method(
        "serialize_stories_feed_json",
        function!(serialize_stories_feed_json, 8),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_reading_list_json",
        function!(serialize_search_reading_list_json, 5),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_comments_json",
        function!(serialize_search_comments_json, 4),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_organizations_json",
        function!(serialize_search_organizations_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_podcast_episodes_json",
        function!(serialize_search_podcast_episodes_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_tags_json",
        function!(serialize_search_tags_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_users_json",
        function!(serialize_search_users_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_search_usernames_json",
        function!(serialize_search_usernames_json, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_article_notification_json",
        function!(serialize_article_notification_json, 3),
    )?;
    native_mod.define_singleton_method(
        "build_notification_bulk_upsert_sql",
        function!(build_notification_bulk_upsert_sql, 9),
    )?;
    native_mod.define_singleton_method(
        "build_article_notification_bulk_upsert_sql",
        function!(build_article_notification_bulk_upsert_sql, 10),
    )?;
    native_mod.define_singleton_method(
        "article_activity_rollup_json",
        function!(article_activity_rollup_json, 3),
    )?;
    native_mod.define_singleton_method(
        "article_activity_recompute_sql",
        function!(article_activity_recompute_sql, 6),
    )?;
    native_mod
        .define_singleton_method("article_update_score", function!(article_update_score, 1))?;
    native_mod
        .define_singleton_method("article_hotness_score", function!(article_hotness_score, 9))?;
    native_mod.define_singleton_method(
        "article_score_aggregates_sql",
        function!(article_score_aggregates_sql, 4),
    )?;
    native_mod.define_singleton_method(
        "serialize_user_json_ld",
        function!(serialize_user_json_ld, 8),
    )?;
    native_mod.define_singleton_method(
        "serialize_organization_json_ld",
        function!(serialize_organization_json_ld, 5),
    )?;
    native_mod.define_singleton_method(
        "serialize_article_json_ld",
        function!(serialize_article_json_ld, 4),
    )?;
    native_mod.define_singleton_method(
        "extract_enrichable_image_srcs",
        function!(extract_enrichable_image_srcs, 1),
    )?;
    native_mod.define_singleton_method(
        "enrich_html_image_attributes",
        function!(enrich_html_image_attributes, 2),
    )?;
    native_mod.define_singleton_method(
        "serialize_reaction_notification_json",
        function!(serialize_reaction_notification_json, 5),
    )?;
    native_mod.define_singleton_method(
        "build_reaction_notification_upsert_sql",
        function!(build_reaction_notification_upsert_sql, 10),
    )?;
    native_mod.define_singleton_method(
        "serialize_comment_notification_json",
        function!(serialize_comment_notification_json, 3),
    )?;
    native_mod.define_singleton_method(
        "build_comment_notification_bulk_upsert_sql",
        function!(build_comment_notification_bulk_upsert_sql, 9),
    )?;
    native_mod.define_singleton_method(
        "serialize_follower_notification_json",
        function!(serialize_follower_notification_json, 3),
    )?;
    native_mod.define_singleton_method(
        "build_follower_notification_upsert_sql",
        function!(build_follower_notification_upsert_sql, 9),
    )?;
    native_mod.define_singleton_method(
        "build_article_mention_notification_insert_sql",
        function!(build_article_mention_notification_insert_sql, 7),
    )?;
    native_mod.define_singleton_method(
        "build_comment_mention_notification_insert_sql",
        function!(build_comment_mention_notification_insert_sql, 8),
    )?;
    native_mod.define_singleton_method(
        "serialize_milestone_notification_json",
        function!(serialize_milestone_notification_json, 2),
    )?;
    native_mod.define_singleton_method(
        "build_milestone_notification_insert_sql",
        function!(build_milestone_notification_insert_sql, 8),
    )?;
    native_mod.define_singleton_method(
        "serialize_badge_achievement_notification_json",
        function!(serialize_badge_achievement_notification_json, 2),
    )?;
    native_mod.define_singleton_method(
        "build_badge_achievement_notification_insert_sql",
        function!(build_badge_achievement_notification_insert_sql, 6),
    )?;
    native_mod.define_singleton_method(
        "spam_text_matches_any_term_ci",
        function!(spam_text_matches_any_term_ci, 2),
    )?;
    native_mod.define_singleton_method(
        "spam_unicode_obfuscated",
        function!(spam_unicode_obfuscated, 1),
    )?;
    native_mod.define_singleton_method(
        "spam_normalize_obfuscated_text",
        function!(spam_normalize_obfuscated_text, 1),
    )?;
    native_mod.define_singleton_method(
        "spam_extract_first_html_link_domain",
        function!(spam_extract_first_html_link_domain, 1),
    )?;
    native_mod.define_singleton_method(
        "spam_extract_html_link_domains",
        function!(spam_extract_html_link_domains, 2),
    )?;
    native_mod.define_singleton_method(
        "spam_text_has_phishing_or_signup_cues",
        function!(spam_text_has_phishing_or_signup_cues, 2),
    )?;
    native_mod.define_singleton_method(
        "spam_profile_trigger_term_match",
        function!(spam_profile_trigger_term_match, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_excluded_path",
        function!(agent_pages_excluded_path, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_simplify_liquid_tags",
        function!(agent_pages_simplify_liquid_tags, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_tidy_markdown",
        function!(agent_pages_tidy_markdown, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_normalize_markdown_body",
        function!(agent_pages_normalize_markdown_body, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_insert_markdown_ad",
        function!(agent_pages_insert_markdown_ad, 3),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_insert_html_ad",
        function!(agent_pages_insert_html_ad, 3),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_match_user_agent",
        function!(agent_pages_match_user_agent, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_sanitize_ad_html",
        function!(agent_pages_sanitize_ad_html, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_render_slim_html_document",
        function!(agent_pages_render_slim_html_document, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_extract_html_metadata",
        function!(agent_pages_extract_html_metadata, 1),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_html_to_markdown",
        function!(agent_pages_html_to_markdown, 2),
    )?;
    native_mod.define_singleton_method(
        "agent_pages_extract_html_fallback",
        function!(agent_pages_extract_html_fallback, 1),
    )?;
    native_mod.define_singleton_method(
        "strip_highlight_panels",
        function!(strip_highlight_panels, 1),
    )?;
    native_mod.define_singleton_method("sanitize_feed_html", function!(sanitize_feed_html, 1))?;
    native_mod.define_singleton_method(
        "sanitize_html_allowlist",
        function!(sanitize_html_allowlist, 3),
    )?;
    native_mod.define_singleton_method(
        "sanitize_rendered_markdown",
        function!(sanitize_rendered_markdown, 1),
    )?;
    native_mod.define_singleton_method(
        "sanitize_embed_friendly_markdown",
        function!(sanitize_embed_friendly_markdown, 1),
    )?;
    native_mod.define_singleton_method(
        "sanitize_transcript_html",
        function!(sanitize_transcript_html, 1),
    )?;
    native_mod.define_singleton_method(
        "shorten_comment_url_text",
        function!(shorten_comment_url_text, 1),
    )?;
    native_mod
        .define_singleton_method("shorten_comment_urls", function!(shorten_comment_urls, 1))?;
    native_mod.define_singleton_method(
        "comment_html_has_content",
        function!(comment_html_has_content, 1),
    )?;
    native_mod.define_singleton_method(
        "count_mentioned_user_links",
        function!(count_mentioned_user_links, 1),
    )?;
    native_mod.define_singleton_method(
        "svg_safe_attribute_value",
        function!(svg_safe_attribute_value, 2),
    )?;
    native_mod.define_singleton_method("sanitize_svg_icon", function!(sanitize_svg_icon, 1))?;
    native_mod.define_singleton_method("valid_svg_icon", function!(valid_svg_icon, 1))?;
    native_mod.define_singleton_method("simple_format_html", function!(simple_format_html, 1))?;
    native_mod.define_singleton_method("sanitized_sidebar", function!(sanitized_sidebar, 1))?;
    native_mod.define_singleton_method(
        "sanitize_comment_email",
        function!(sanitize_comment_email, 1),
    )?;
    native_mod.define_singleton_method(
        "embed_html_clean_raw_string",
        function!(embed_html_clean_raw_string, 1),
    )?;
    native_mod.define_singleton_method(
        "embed_html_validate_complexity",
        function!(embed_html_validate_complexity, 3),
    )?;
    native_mod.define_singleton_method(
        "embed_html_sanitize_and_wrap",
        function!(embed_html_sanitize_and_wrap, 6),
    )?;
    ssr::register(native_mod)?;
    Ok(())
}
