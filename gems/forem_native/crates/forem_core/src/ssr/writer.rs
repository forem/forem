//! Shared zero-allocation SSR HTML writing, escaping, date formatting, and reusable component
//! primitives used across [`super::layout`], [`super::article_show`], [`super::user_profile`],
//! and [`super::billboard`].

use std::fmt::Write;

use crate::comment_tree::{
    format_strftime_date, local_civil_date, push_html_escaped as ct_push_html_escaped,
    push_utc_iso8601,
};

const UPPER_HEX: &[u8; 16] = b"0123456789ABCDEF";

/// Appends `s` with HTML-special characters (`&`, `<`, `>`, `"`, `'`) escaped identically to
/// Rails `ERB::Util.html_escape` (`h`).
#[inline]
pub fn push_html_escaped(out: &mut String, s: &str) {
    ct_push_html_escaped(out, s);
}

/// Appends `s` escaped identically to `ActionView::Helpers::JavaScriptHelper#escape_javascript`
/// (`j(...)`), WITHOUT subsequent HTML escaping (matches `<%= raw j(...) %>`).
pub fn push_js_escaped(out: &mut String, s: &str) {
    let bytes = s.as_bytes();
    let mut last = 0;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        let repl: Option<(&str, usize)> = match b {
            b'\\' => Some(("\\\\", 1)),
            b'<' if i + 1 < bytes.len() && bytes[i + 1] == b'/' => Some(("<\\/", 2)),
            b'\r' => {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                    Some(("\\n", 2))
                } else {
                    Some(("\\n", 1))
                }
            }
            b'\n' => Some(("\\n", 1)),
            b'"' => Some(("\\\"", 1)),
            b'\'' => Some(("\\'", 1)),
            b'`' => Some(("\\`", 1)),
            b'$' => Some(("\\$", 1)),
            // U+2028 (E2 80 A8) and U+2029 (E2 80 A9)
            0xE2 if i + 2 < bytes.len() && bytes[i + 1] == 0x80 => match bytes[i + 2] {
                0xA8 => Some(("&#x2028;", 3)),
                0xA9 => Some(("&#x2029;", 3)),
                _ => None,
            },
            _ => None,
        };
        if let Some((esc, skip)) = repl {
            if i > last {
                out.push_str(&s[last..i]);
            }
            out.push_str(esc);
            i += skip;
            last = i;
        } else {
            i += 1;
        }
    }
    if last < bytes.len() {
        out.push_str(&s[last..]);
    }
}

/// Appends `s` escaped by `j(...)` AND THEN HTML-escaped as ERB `<%= j(...) %>` does in HTML
/// attributes (`data-community-name="<%= j(community_name) %>"`).
pub fn push_js_then_html_escaped(out: &mut String, s: &str) {
    let bytes = s.as_bytes();
    let mut last = 0;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        let repl: Option<(&str, usize)> = match b {
            b'\\' => Some(("\\\\", 1)),
            b'<' if i + 1 < bytes.len() && bytes[i + 1] == b'/' => Some(("&lt;\\/", 2)),
            b'<' => Some(("&lt;", 1)),
            b'>' => Some(("&gt;", 1)),
            b'&' => Some(("&amp;", 1)),
            b'\r' => {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                    Some(("\\n", 2))
                } else {
                    Some(("\\n", 1))
                }
            }
            b'\n' => Some(("\\n", 1)),
            b'"' => Some(("\\&quot;", 1)),
            b'\'' => Some(("\\&#39;", 1)),
            b'`' => Some(("\\`", 1)),
            b'$' => Some(("\\$", 1)),
            0xE2 if i + 2 < bytes.len() && bytes[i + 1] == 0x80 => match bytes[i + 2] {
                0xA8 => Some(("&amp;#x2028;", 3)),
                0xA9 => Some(("&amp;#x2029;", 3)),
                _ => None,
            },
            _ => None,
        };
        if let Some((esc, skip)) = repl {
            if i > last {
                out.push_str(&s[last..i]);
            }
            out.push_str(esc);
            i += skip;
            last = i;
        } else {
            i += 1;
        }
    }
    if last < bytes.len() {
        out.push_str(&s[last..]);
    }
}

/// Appends `s` percent-encoded identically to Ruby 3.3 / Rails 8.0 `ERB::Util.url_encode` (`u`).
///
/// Unreserved bytes `[A-Za-z0-9._~-]` pass through verbatim; every other UTF-8 byte is emitted
/// as uppercase `%XX`. Note: percent-encoded output contains only ASCII `[A-Za-z0-9._~%-]`,
/// which is already safe in both single- and double-quoted HTML attributes.
pub fn push_url_encoded(out: &mut String, s: &str) {
    let bytes = s.as_bytes();
    let mut last = 0;
    for (i, &b) in bytes.iter().enumerate() {
        let unreserved = b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~');
        if !unreserved {
            if i > last {
                out.push_str(&s[last..i]);
            }
            out.push('%');
            out.push(UPPER_HEX[usize::from(b >> 4)] as char);
            out.push(UPPER_HEX[usize::from(b & 0x0F)] as char);
            last = i + 1;
        }
    }
    if last < bytes.len() {
        out.push_str(&s[last..]);
    }
}

/// Appends `template`, substituting a single `placeholder` with `replacement` (optionally HTML-escaped).
#[inline]
pub fn push_template_replace(
    out: &mut String,
    template: &str,
    placeholder: &str,
    replacement: &str,
    escape_replacement: bool,
) {
    if let Some(pos) = template.find(placeholder) {
        out.push_str(&template[..pos]);
        if escape_replacement {
            push_html_escaped(out, replacement);
        } else {
            out.push_str(replacement);
        }
        out.push_str(&template[pos + placeholder.len()..]);
    } else {
        out.push_str(template);
    }
}

/// Appends `template`, replacing two distinct sentinels in a single left-to-right scan without
/// intermediate allocations. Each replacement specifies `(sentinel, value, html_escape_value)`.
pub fn push_template_replace_two(
    out: &mut String,
    template: &str,
    first: (&str, &str, bool),
    second: (&str, &str, bool),
) {
    let mut rest = template;
    while !rest.is_empty() {
        let p1 = rest.find(first.0);
        let p2 = rest.find(second.0);
        let next = match (p1, p2) {
            (Some(a), Some(b)) => {
                if a <= b {
                    Some((a, first))
                } else {
                    Some((b, second))
                }
            }
            (Some(a), None) => Some((a, first)),
            (None, Some(b)) => Some((b, second)),
            (None, None) => None,
        };
        if let Some((pos, (sentinel, value, escape))) = next {
            out.push_str(&rest[..pos]);
            if escape {
                push_html_escaped(out, value);
            } else {
                out.push_str(value);
            }
            rest = &rest[pos + sentinel.len()..];
        } else {
            out.push_str(rest);
            break;
        }
    }
}

/// Appends `text` truncated to `max_chars` Unicode scalar values with `"..."` omission,
/// matching Rails `ActionView::Helpers::TextHelper#truncate(text, length: max_chars)` followed
/// by HTML escaping.
pub fn push_truncated_html_escaped(out: &mut String, text: &str, max_chars: usize) {
    let char_count = text.chars().count();
    if char_count <= max_chars {
        push_html_escaped(out, text);
        return;
    }
    let keep = max_chars.saturating_sub(3);
    if keep > 0 {
        if let Some((byte_idx, _)) = text.char_indices().nth(keep) {
            push_html_escaped(out, &text[..byte_idx]);
        } else {
            push_html_escaped(out, text);
        }
    }
    out.push_str("...");
}

/// Appends `<time datetime="ISO8601Z" class="date[-no-year]">FORMATTED</time>`, matching
/// `DateHelper#local_date(datetime, show_year:)`.
pub fn push_local_date(
    out: &mut String,
    unix_sec: i64,
    utc_offset: i32,
    show_year: bool,
    fmt_short: &str,
    fmt_short_with_year: &str,
    abbr_months: &[&str; 12],
) {
    out.push_str("<time datetime=\"");
    let _ = push_utc_iso8601(out, unix_sec);
    if show_year {
        out.push_str("\" class=\"date\">");
    } else {
        out.push_str("\" class=\"date-no-year\">");
    }
    let fmt = if show_year {
        fmt_short_with_year
    } else {
        fmt_short
    };
    if let Some((year, month, day)) = local_civil_date(unix_sec, i64::from(utc_offset)) {
        if let Some(formatted) = format_strftime_date(fmt, year, month, day, abbr_months) {
            push_html_escaped(out, &formatted);
        }
    }
    out.push_str("</time>");
}

/// Formats an integer into `out` without allocating an intermediate `String`.
#[inline]
pub fn push_i64(out: &mut String, val: i64) {
    let _ = write!(out, "{val}");
}

/// Formats a `usize` into `out` without allocating an intermediate `String`.
#[inline]
pub fn push_usize(out: &mut String, val: usize) {
    let _ = write!(out, "{val}");
}

/// Emits `ApplicationHelper#follow_button(actor, style, classes)` identically to Rails `tag.button`.
#[allow(clippy::too_many_arguments)]
pub fn push_follow_button(
    out: &mut String,
    button_text: &str,
    data_info_json: &str,
    classes: &str,
    is_user: bool,
    aria_label: &str,
) {
    out.push_str("<button name=\"button\" type=\"button\" data-info=\"");
    push_html_escaped(out, data_info_json);
    out.push_str("\" class=\"crayons-btn follow-action-button whitespace-nowrap ");
    push_html_escaped(out, classes);
    out.push(' ');
    if is_user {
        out.push_str("follow-user");
    }
    out.push_str("\" aria-label=\"");
    push_html_escaped(out, aria_label);
    out.push_str("\" aria-pressed=\"false\">");
    push_html_escaped(out, button_text);
    out.push_str("</button>");
}

/// Data needed to render `app/views/shared/_profile_card_content.html.erb`.
#[derive(Debug, Clone)]
pub struct ProfileCardInput<'a> {
    pub is_user: bool,
    pub is_organization: bool,
    pub path: &'a str,
    pub profile_image_90: &'a str,
    pub name: &'a str,
    pub subscription_icon_html: &'a str,
    pub community_leader_icon_html: &'a str,
    pub follow_button_text: &'a str,
    pub follow_data_info_json: &'a str,
    pub follow_aria_label: &'a str,
    pub tag_line: Option<&'a str>,
    pub summary_fallback: &'a str,
    pub show_email: bool,
    pub email: &'a str,
    pub location: Option<&'a str>,
    pub header_fields: Vec<(&'a str, &'a str)>,
    pub created_at_sec: Option<i64>,
    pub created_at_offset: i32,
    pub org_cta_sanitized_html: Option<&'a str>,
    pub org_cta_button_text: Option<&'a str>,
    pub org_cta_button_url: Option<&'a str>,
    pub label_email: &'a str,
    pub label_location: &'a str,
    pub label_joined: &'a str,
    pub fmt_short: &'a str,
    pub fmt_short_with_year: &'a str,
    pub abbr_months: &'a [&'a str; 12],
}

/// Emits `app/views/shared/_profile_card_content.html.erb` into `out`.
pub fn push_profile_card_content(out: &mut String, input: &ProfileCardInput<'_>) {
    out.push_str("<div class=\"-mt-4\">\n  <a href=\"");
    push_html_escaped(out, input.path);
    out.push_str("\" class=\"flex\">\n    <span class=\"");
    if input.is_user {
        out.push_str("crayons-avatar crayons-avatar--xl");
    } else if input.is_organization {
        out.push_str("crayons-logo crayons-logo--xl");
    }
    out.push_str("  mr-2 shrink-0\">\n      <img src=\"");
    push_html_escaped(out, input.profile_image_90);
    out.push_str("\" class=\"");
    if input.is_user {
        out.push_str("crayons-avatar__image");
    } else if input.is_organization {
        out.push_str("crayons-logo__image");
    }
    out.push_str("\" alt=\"\" loading=\"lazy\" />\n    </span>\n    <span class=\"crayons-link crayons-subtitle-2 mt-5\">\n      ");
    push_html_escaped(out, input.name);
    out.push_str("\n      ");
    out.push_str(input.subscription_icon_html);
    out.push_str("\n      ");
    out.push_str(input.community_leader_icon_html);
    out.push_str("\n    </span>\n  </a>\n</div>\n\n<div class=\"print-hidden\">\n  ");
    push_follow_button(
        out,
        input.follow_button_text,
        input.follow_data_info_json,
        "w-100",
        input.is_user,
        input.follow_aria_label,
    );
    out.push_str("\n</div>\n");

    if let Some(tag_line) = input.tag_line {
        if !tag_line.trim().is_empty() {
            out.push_str("  <div class=\"color-base-70\">\n    ");
            push_truncated_html_escaped(out, tag_line, 200);
            out.push_str("\n  </div>\n");
        }
    }

    out.push('\n');
    if input.is_user {
        out.push_str("  <div class=\"user-metadata-details\">\n    <ul class=\"user-metadata-details-inner\">\n");
        if input.show_email {
            out.push_str("        <li>\n          <div class=\"key\">\n            ");
            push_html_escaped(out, input.label_email);
            out.push_str("\n          </div>\n          <div class=\"value\">\n            <a href=\"mailto:");
            push_html_escaped(out, input.email);
            out.push_str("\">");
            push_html_escaped(out, input.email);
            out.push_str("</a>\n          </div>\n        </li>\n");
        }
        if let Some(loc) = input.location {
            if !loc.trim().is_empty() {
                out.push_str("        <li>\n          <div class=\"key\">\n            ");
                push_html_escaped(out, input.label_location);
                out.push_str("\n          </div>\n          <div class=\"value\">\n            ");
                push_html_escaped(out, loc);
                out.push_str("\n          </div>\n        </li>\n");
            }
        }
        for &(title, value) in &input.header_fields {
            out.push_str("          <li>\n            <div class=\"key\">\n              ");
            push_html_escaped(out, title);
            out.push_str("\n            </div>\n            <div class=\"value\">\n              ");
            push_html_escaped(out, value);
            out.push_str("\n            </div>\n          </li>\n");
        }
        out.push_str("      <li>\n        <div class=\"key\">\n          ");
        push_html_escaped(out, input.label_joined);
        out.push_str("\n        </div>\n        <div class=\"value\">\n          ");
        if let Some(sec) = input.created_at_sec {
            push_local_date(
                out,
                sec,
                input.created_at_offset,
                true,
                input.fmt_short,
                input.fmt_short_with_year,
                input.abbr_months,
            );
        }
        out.push_str("\n        </div>\n      </li>\n    </ul>\n  </div>\n");
    } else if input.is_organization {
        if let Some(cta_html) = input.org_cta_sanitized_html {
            out.push_str("  <div>\n    ");
            out.push_str(cta_html);
            out.push_str("\n  </div>\n");
            if let (Some(btn_text), Some(btn_url)) =
                (input.org_cta_button_text, input.org_cta_button_url)
            {
                if !btn_text.trim().is_empty() && !btn_url.trim().is_empty() {
                    out.push_str("    <div>\n      <a href=\"");
                    push_html_escaped(out, btn_url);
                    out.push_str("\" class=\"crayons-btn crayons-btn--outlined w-100\">\n        ");
                    push_html_escaped(out, btn_text);
                    out.push_str("\n      </a>\n    </div>\n");
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn js_escape_matches_rails_escape_javascript() {
        let mut out = String::new();
        push_js_escaped(&mut out, "a\\b</script>\r\n\n\r\"'`$\u{2028}\u{2029}ok");
        assert_eq!(
            out,
            "a\\\\b<\\/script>\\n\\n\\n\\\"\\'\\`\\$&#x2028;&#x2029;ok"
        );
    }

    #[test]
    fn js_then_html_escape_matches_erb_j() {
        let mut out = String::new();
        push_js_then_html_escaped(&mut out, "A & B <x> \"q\" 's' </script> $`\\");
        assert_eq!(
            out,
            "A &amp; B &lt;x&gt; \\&quot;q\\&quot; \\&#39;s\\&#39; &lt;\\/script&gt; \\$\\`\\\\"
        );
    }

    #[test]
    fn url_encode_matches_erb_util_u() {
        let mut out = String::new();
        push_url_encoded(&mut out, "a b+c~d!*'()@:/?[]&=$,#%-._");
        assert_eq!(
            out,
            "a%20b%2Bc~d%21%2A%27%28%29%40%3A%2F%3F%5B%5D%26%3D%24%2C%23%25-._"
        );
    }

    #[test]
    fn truncate_handles_multibyte_utf8() {
        let mut out = String::new();
        push_truncated_html_escaped(&mut out, "🚀✨🔥🎉💡", 4);
        assert_eq!(out, "🚀...");
        out.clear();
        push_truncated_html_escaped(&mut out, "hello & <world>", 50);
        assert_eq!(out, "hello &amp; &lt;world&gt;");
    }

    #[test]
    fn template_replace_two_preserves_order() {
        let mut out = String::new();
        push_template_replace_two(
            &mut out,
            "Published at __FOREM_URL__ __FOREM_ON__!",
            ("__FOREM_URL__", "<a href=\"x\">site</a>", false),
            ("__FOREM_ON__", "on Jan 1", true),
        );
        assert_eq!(out, "Published at <a href=\"x\">site</a> on Jan 1!");
    }
}
