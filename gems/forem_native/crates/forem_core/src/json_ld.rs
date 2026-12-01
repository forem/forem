//! Single-pass streaming Schema.org JSON-LD serializers for `StoriesController`
//! (`articles/show`, `users/show`, and `organizations/show`).
//!
//! Replaces deep nested Ruby Hash/Array trees (`@article_json_ld`, `@user_json_ld`,
//! `@organization_json_ld`), repeated `Time#iso8601` and `#comment-#{id}` string
//! interpolations, and a second tree walk in `ForemNative.encode_json` with a single
//! pre-sized Rust streaming pass using [`crate::json::write_json_string`] and
//! [`crate::api_comments::write_utc_iso8601`]:
//!
//! - **Tier 1 composable primitives**:
//!   - [`serialize_user_json_ld`]: streams Schema.org `Person` JSON-LD matching
//!     `StoriesController#set_user_json_ld` (including `.compact_blank` semantics).
//!   - [`serialize_organization_json_ld`]: streams Schema.org `Organization` JSON-LD
//!     matching `StoriesController#set_organization_json_ld`.
//! - **Tier 2 single-pass pipeline kernel**:
//!   - [`serialize_article_json_ld`]: streams Schema.org `Article`, optional
//!     `DiscussionForumPosting` `mainEntity`, and nested `Comment` threads directly
//!     into one pre-allocated UTF-8 JSON buffer.

use std::fmt::Write;

use crate::api_comments::{parse_ancestry_parent_id, write_utc_iso8601};
use crate::json::{write_json_string, write_json_string_inner};

/// Flat fields for `StoriesController#set_user_json_ld`.
#[derive(Debug, Clone, Copy)]
pub struct UserJsonLd<'a> {
    pub url: Option<&'a str>,
    pub twitter_username: Option<&'a str>,
    pub github_username: Option<&'a str>,
    pub website_url: Option<&'a str>,
    pub image: Option<&'a str>,
    pub name: Option<&'a str>,
    pub description: Option<&'a str>,
}

/// Flat fields for `StoriesController#set_organization_json_ld`.
#[derive(Debug, Clone, Copy)]
pub struct OrganizationJsonLd<'a> {
    pub url: Option<&'a str>,
    pub image: Option<&'a str>,
    pub name: Option<&'a str>,
    pub description: Option<&'a str>,
}

/// Flat fields for `StoriesController#build_article_json_ld`.
#[derive(Debug, Clone, Copy)]
pub struct ArticleJsonLd<'a> {
    pub id: i64,
    pub url: Option<&'a str>,
    pub images: &'a [Option<&'a str>],
    pub publisher_name: &'a str,
    pub logo_url: Option<&'a str>,
    pub headline: Option<&'a str>,
    pub author_url: Option<&'a str>,
    pub author_name: Option<&'a str>,
    pub date_published: Option<&'a str>,
    /// UTC epoch seconds of `@article.edited_at`, or `None` to reuse `date_published`.
    pub edited_at_sec: Option<i64>,
    pub comments_count: i64,
    pub processed_html_final: Option<&'a str>,
    pub public_reactions_count: i64,
}

/// Flat fields for a comment in `StoriesController#build_comment_json_ld`.
#[derive(Debug, Clone, Copy)]
pub struct CommentJsonLd<'a> {
    pub id: i64,
    pub text: Option<&'a str>,
    pub author_name: Option<&'a str>,
    pub author_url: Option<&'a str>,
    pub created_at_sec: i64,
    pub edited_at_sec: Option<i64>,
    pub url: Option<&'a str>,
    pub public_reactions_count: i64,
    /// Raw `comment.ancestry` string (e.g. `"42"` or `"10/42"`), or `None` for root comments.
    pub ancestry: Option<&'a str>,
    /// Start index in the flat `replies` slice (root comments only).
    pub reply_start: usize,
    /// Number of immediate child replies in the flat `replies` slice (root comments only).
    pub reply_count: usize,
}

/// Fast-path equivalent of ActiveSupport's `String#blank?`.
///
/// Returns `None` for non-ASCII all-whitespace strings so callers defer to Ruby's
/// `String#blank?` for exotic Unicode whitespace codepoints.
#[inline]
fn is_ruby_blank_fast(s: &str) -> Option<bool> {
    if s.is_empty() {
        return Some(true);
    }
    if s.is_ascii() {
        return Some(
            s.bytes()
                .all(|b| matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0B | 0x0C)),
        );
    }
    if s.chars().any(|c| !c.is_whitespace()) {
        return Some(false);
    }
    None
}

#[inline]
fn opt_present(val: Option<&str>) -> Option<Option<&str>> {
    match val {
        None => Some(None),
        Some(s) => match is_ruby_blank_fast(s)? {
            true => Some(None),
            false => Some(Some(s)),
        },
    }
}

#[inline]
fn write_opt_json_string(out: &mut String, val: Option<&str>, escape_html: bool) {
    match val {
        Some(s) => write_json_string(out, s, escape_html),
        None => out.push_str("null"),
    }
}

#[inline]
fn write_prefixed_json_string(out: &mut String, prefix: &str, suffix: &str, escape_html: bool) {
    out.reserve(prefix.len() + suffix.len() + 2);
    out.push('"');
    out.push_str(prefix);
    write_json_string_inner(out, suffix, escape_html);
    out.push('"');
}

#[inline]
fn write_quoted_utc_iso8601(out: &mut String, epoch_secs: i64) -> bool {
    out.push('"');
    if !write_utc_iso8601(out, epoch_secs) {
        return false;
    }
    out.push('"');
    true
}

/// Streams Schema.org `Person` JSON-LD matching `StoriesController#set_user_json_ld`.
///
/// Returns `None` if a string falls outside the fast blank-check domain (all-whitespace
/// non-ASCII), letting Ruby's `.compact_blank` handle it.
pub fn serialize_user_json_ld(user: &UserJsonLd<'_>, escape_html: bool) -> Option<String> {
    let url_present = opt_present(user.url)?;
    let twitter_present = opt_present(user.twitter_username)?;
    let github_present = opt_present(user.github_username)?;
    let website_present = opt_present(user.website_url)?;
    let image_present = opt_present(user.image)?;
    let name_present = opt_present(user.name)?;
    let description_present = opt_present(user.description)?;

    let estimated = 220
        + user.url.map_or(0, str::len) * 2
        + twitter_present.map_or(0, |s| s.len() + 24)
        + github_present.map_or(0, |s| s.len() + 24)
        + website_present.map_or(0, str::len)
        + image_present.map_or(0, str::len)
        + name_present.map_or(0, str::len)
        + description_present.map_or(0, str::len);
    let mut out = String::with_capacity(estimated);

    out.push_str(
        "{\"@context\":\"http://schema.org\",\"@type\":\"Person\",\
         \"mainEntityOfPage\":{\"@type\":\"WebPage\",\"@id\":",
    );
    write_opt_json_string(&mut out, user.url, escape_html);
    out.push('}');

    if let Some(url) = url_present {
        out.push_str(",\"url\":");
        write_json_string(&mut out, url, escape_html);
    }

    if twitter_present.is_some() || github_present.is_some() || website_present.is_some() {
        out.push_str(",\"sameAs\":[");
        let mut first = true;
        if let Some(tw) = twitter_present {
            write_prefixed_json_string(&mut out, "https://twitter.com/", tw, escape_html);
            first = false;
        }
        if let Some(gh) = github_present {
            if !first {
                out.push(',');
            }
            write_prefixed_json_string(&mut out, "https://github.com/", gh, escape_html);
            first = false;
        }
        if let Some(site) = website_present {
            if !first {
                out.push(',');
            }
            write_json_string(&mut out, site, escape_html);
        }
        out.push(']');
    }

    if let Some(image) = image_present {
        out.push_str(",\"image\":");
        write_json_string(&mut out, image, escape_html);
    }

    if let Some(name) = name_present {
        out.push_str(",\"name\":");
        write_json_string(&mut out, name, escape_html);
    }

    if let Some(description) = description_present {
        out.push_str(",\"description\":");
        write_json_string(&mut out, description, escape_html);
    }

    out.push('}');
    Some(out)
}

/// Streams Schema.org `Organization` JSON-LD matching `StoriesController#set_organization_json_ld`.
pub fn serialize_organization_json_ld(org: &OrganizationJsonLd<'_>, escape_html: bool) -> String {
    let estimated = 220
        + org.url.map_or(0, str::len) * 2
        + org.image.map_or(0, str::len)
        + org.name.map_or(0, str::len)
        + org.description.map_or(0, str::len);
    let mut out = String::with_capacity(estimated);

    out.push_str(
        "{\"@context\":\"http://schema.org\",\"@type\":\"Organization\",\
         \"mainEntityOfPage\":{\"@type\":\"WebPage\",\"@id\":",
    );
    write_opt_json_string(&mut out, org.url, escape_html);
    out.push_str("},\"url\":");
    write_opt_json_string(&mut out, org.url, escape_html);
    out.push_str(",\"image\":");
    write_opt_json_string(&mut out, org.image, escape_html);
    out.push_str(",\"name\":");
    write_opt_json_string(&mut out, org.name, escape_html);
    out.push_str(",\"description\":");
    write_opt_json_string(&mut out, org.description, escape_html);
    out.push('}');
    out
}

fn write_comment_json_ld(
    out: &mut String,
    comment: &CommentJsonLd<'_>,
    replies: &[CommentJsonLd<'_>],
    escape_html: bool,
) -> bool {
    out.push_str("{\"@type\":\"Comment\",\"@id\":\"#comment-");
    let _ = write!(out, "{}", comment.id);
    out.push_str("\",\"text\":");
    write_opt_json_string(out, comment.text, escape_html);
    out.push_str(",\"author\":{\"@type\":\"Person\",\"name\":");
    write_opt_json_string(out, comment.author_name, escape_html);
    out.push_str(",\"url\":");
    write_opt_json_string(out, comment.author_url, escape_html);
    out.push_str("},\"datePublished\":");
    if !write_quoted_utc_iso8601(out, comment.created_at_sec) {
        return false;
    }
    out.push_str(",\"dateModified\":");
    let modified_sec = comment.edited_at_sec.unwrap_or(comment.created_at_sec);
    if !write_quoted_utc_iso8601(out, modified_sec) {
        return false;
    }
    out.push_str(",\"url\":");
    write_opt_json_string(out, comment.url, escape_html);
    out.push_str(
        ",\"interactionStatistic\":[{\"@type\":\"InteractionCounter\",\
         \"interactionType\":\"https://schema.org/LikeAction\",\"userInteractionCount\":",
    );
    let _ = write!(out, "{}", comment.public_reactions_count);
    out.push_str("}]");

    if let Some(ancestry) = comment.ancestry {
        match is_ruby_blank_fast(ancestry) {
            Some(true) => {}
            Some(false) => {
                let Some(Some(parent_id)) = parse_ancestry_parent_id(Some(ancestry)) else {
                    return false;
                };
                out.push_str(",\"parentItem\":{\"@type\":\"Comment\",\"@id\":\"#comment-");
                let _ = write!(out, "{}", parent_id);
                out.push_str("\"}");
            }
            None => return false,
        }
    }

    if !replies.is_empty() {
        out.push_str(",\"comment\":[");
        for (idx, reply) in replies.iter().enumerate() {
            if idx > 0 {
                out.push(',');
            }
            if !write_comment_json_ld(out, reply, &[], escape_html) {
                return false;
            }
        }
        out.push(']');
    }

    out.push('}');
    true
}

/// Streams Schema.org `Article` (plus optional `DiscussionForumPosting` and nested
/// `Comment` threads) JSON-LD into a single pre-sized buffer, matching
/// `StoriesController#build_article_json_ld` + `ApplicationHelper#structured_data_json`
/// byte-for-byte.
///
/// Returns `None` if any timestamp year is outside `0000..=9999`, an ancestry path is
/// non-numeric, or reply slice bounds are invalid (deferring to the Ruby fallback).
pub fn serialize_article_json_ld(
    article: &ArticleJsonLd<'_>,
    roots: &[CommentJsonLd<'_>],
    replies: &[CommentJsonLd<'_>],
    escape_html: bool,
) -> Option<String> {
    let mut estimated = 640
        + article.url.map_or(0, str::len) * 3
        + article
            .images
            .iter()
            .map(|i| i.map_or(4, str::len) + 4)
            .sum::<usize>()
        + article.publisher_name.len()
        + article.logo_url.map_or(0, str::len)
        + article.headline.map_or(0, str::len) * 2
        + article.author_url.map_or(0, str::len) * 2
        + article.author_name.map_or(0, str::len) * 2;

    if article.comments_count > 0 {
        estimated += 384 + article.processed_html_final.map_or(0, str::len);
        for c in roots.iter().chain(replies.iter()) {
            estimated += 280
                + c.text.map_or(0, str::len)
                + c.author_name.map_or(0, str::len)
                + c.author_url.map_or(0, str::len)
                + c.url.map_or(0, str::len);
        }
    }

    let mut out = String::with_capacity(estimated);

    out.push_str(
        "{\"@context\":\"http://schema.org\",\"@type\":\"Article\",\
         \"mainEntityOfPage\":{\"@type\":\"WebPage\",\"@id\":",
    );
    write_opt_json_string(&mut out, article.url, escape_html);
    out.push_str("},\"url\":");
    write_opt_json_string(&mut out, article.url, escape_html);
    out.push_str(",\"image\":[");
    for (idx, img) in article.images.iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        write_opt_json_string(&mut out, *img, escape_html);
    }
    out.push_str(
        "],\"publisher\":{\"@context\":\"http://schema.org\",\"@type\":\"Organization\",\"name\":",
    );
    write_json_string(&mut out, article.publisher_name, escape_html);
    out.push_str(
        ",\"logo\":{\"@context\":\"http://schema.org\",\"@type\":\"ImageObject\",\"url\":",
    );
    write_opt_json_string(&mut out, article.logo_url, escape_html);
    out.push_str(",\"width\":\"192\",\"height\":\"192\"}},\"headline\":");
    write_opt_json_string(&mut out, article.headline, escape_html);
    out.push_str(",\"author\":{\"@context\":\"http://schema.org\",\"@type\":\"Person\",\"url\":");
    write_opt_json_string(&mut out, article.author_url, escape_html);
    out.push_str(",\"name\":");
    write_opt_json_string(&mut out, article.author_name, escape_html);
    out.push_str("},\"datePublished\":");
    write_opt_json_string(&mut out, article.date_published, escape_html);
    out.push_str(",\"dateModified\":");
    if let Some(edited_sec) = article.edited_at_sec {
        if !write_quoted_utc_iso8601(&mut out, edited_sec) {
            return None;
        }
    } else {
        write_opt_json_string(&mut out, article.date_published, escape_html);
    }

    if article.comments_count > 0 {
        out.push_str(
            ",\"mainEntity\":{\"@type\":\"DiscussionForumPosting\",\"@id\":\"#article-discussion-",
        );
        let _ = write!(out, "{}", article.id);
        out.push_str("\",\"headline\":");
        write_opt_json_string(&mut out, article.headline, escape_html);
        out.push_str(",\"text\":");
        write_opt_json_string(&mut out, article.processed_html_final, escape_html);
        out.push_str(",\"author\":{\"@type\":\"Person\",\"name\":");
        write_opt_json_string(&mut out, article.author_name, escape_html);
        out.push_str(",\"url\":");
        write_opt_json_string(&mut out, article.author_url, escape_html);
        out.push_str("},\"datePublished\":");
        write_opt_json_string(&mut out, article.date_published, escape_html);
        out.push_str(",\"dateModified\":");
        if let Some(edited_sec) = article.edited_at_sec {
            if !write_quoted_utc_iso8601(&mut out, edited_sec) {
                return None;
            }
        } else {
            write_opt_json_string(&mut out, article.date_published, escape_html);
        }
        out.push_str(",\"url\":");
        write_opt_json_string(&mut out, article.url, escape_html);
        out.push_str(
            ",\"interactionStatistic\":[{\"@type\":\"InteractionCounter\",\
             \"interactionType\":\"https://schema.org/CommentAction\",\"userInteractionCount\":",
        );
        let _ = write!(out, "{}", article.comments_count);
        out.push_str(
            "},{\"@type\":\"InteractionCounter\",\
             \"interactionType\":\"https://schema.org/LikeAction\",\"userInteractionCount\":",
        );
        let _ = write!(out, "{}", article.public_reactions_count);
        out.push_str("}]");

        if !roots.is_empty() {
            out.push_str(",\"comment\":[");
            for (idx, root) in roots.iter().enumerate() {
                if idx > 0 {
                    out.push(',');
                }
                let end = root.reply_start.checked_add(root.reply_count)?;
                let root_replies = replies.get(root.reply_start..end)?;
                if !write_comment_json_ld(&mut out, root, root_replies, escape_html) {
                    return None;
                }
            }
            out.push(']');
        }

        out.push('}');
    }

    out.push('}');
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_json_ld_compacts_blank_fields_and_escapes_html() {
        let user = UserJsonLd {
            url: Some("https://dev.to/alice"),
            twitter_username: Some("alice_tw"),
            github_username: Some("   "),
            website_url: Some("https://example.com?a=1&b=2"),
            image: Some(""),
            name: Some("Alice <dev>"),
            description: None,
        };
        let json = serialize_user_json_ld(&user, true).unwrap();
        assert_eq!(
            json,
            r#"{"@context":"http://schema.org","@type":"Person","mainEntityOfPage":{"@type":"WebPage","@id":"https://dev.to/alice"},"url":"https://dev.to/alice","sameAs":["https://twitter.com/alice_tw","https://example.com?a=1\u0026b=2"],"name":"Alice \u003cdev\u003e"}"#
        );
    }

    #[test]
    fn user_json_ld_omits_same_as_when_empty() {
        let user = UserJsonLd {
            url: None,
            twitter_username: None,
            github_username: Some(""),
            website_url: Some(" \t\n "),
            image: None,
            name: Some("Bob"),
            description: Some("Hello"),
        };
        let json = serialize_user_json_ld(&user, true).unwrap();
        assert_eq!(
            json,
            r#"{"@context":"http://schema.org","@type":"Person","mainEntityOfPage":{"@type":"WebPage","@id":null},"name":"Bob","description":"Hello"}"#
        );
    }

    #[test]
    fn user_json_ld_defers_on_unicode_whitespace_only() {
        let user = UserJsonLd {
            url: Some("https://dev.to/alice"),
            twitter_username: None,
            github_username: None,
            website_url: Some("\u{00A0}"),
            image: None,
            name: Some("Alice"),
            description: None,
        };
        assert!(serialize_user_json_ld(&user, true).is_none());
    }

    #[test]
    fn organization_json_ld_streams_exact_shape() {
        let org = OrganizationJsonLd {
            url: Some("https://dev.to/forem"),
            image: Some("https://media.dev.to/logo.png"),
            name: Some("Forem & Co"),
            description: Some("Open source <community>"),
        };
        let json = serialize_organization_json_ld(&org, true);
        assert_eq!(
            json,
            r#"{"@context":"http://schema.org","@type":"Organization","mainEntityOfPage":{"@type":"WebPage","@id":"https://dev.to/forem"},"url":"https://dev.to/forem","image":"https://media.dev.to/logo.png","name":"Forem \u0026 Co","description":"Open source \u003ccommunity\u003e"}"#
        );
    }

    #[test]
    fn article_json_ld_without_comments() {
        let images = [
            Some("https://img/1080.png"),
            Some("https://img/1280.png"),
            Some("https://img/1600.png"),
        ];
        let article = ArticleJsonLd {
            id: 42,
            url: Some("https://dev.to/alice/hello"),
            images: &images,
            publisher_name: "DEV Community",
            logo_url: Some("https://img/logo.png"),
            headline: Some("Hello <World>"),
            author_url: Some("https://dev.to/alice"),
            author_name: Some("Alice"),
            date_published: Some("2026-11-30T12:00:00Z"),
            edited_at_sec: None,
            comments_count: 0,
            processed_html_final: Some("<p>ignored</p>"),
            public_reactions_count: 7,
        };
        let json = serialize_article_json_ld(&article, &[], &[], true).unwrap();
        assert!(!json.contains("mainEntity\""));
        assert!(json.contains(r#""headline":"Hello \u003cWorld\u003e""#));
        assert!(json.contains(r#""dateModified":"2026-11-30T12:00:00Z""#));
    }

    #[test]
    fn article_json_ld_with_nested_comments() {
        let images = [Some("https://img/1.png")];
        let article = ArticleJsonLd {
            id: 99,
            url: Some("https://dev.to/alice/post"),
            images: &images,
            publisher_name: "DEV",
            logo_url: Some("https://img/logo.png"),
            headline: Some("Post"),
            author_url: Some("https://dev.to/alice"),
            author_name: Some("Alice"),
            date_published: Some("2026-11-30T10:00:00Z"),
            edited_at_sec: Some(1_796_036_400), // 2026-11-30T11:00:00Z
            comments_count: 2,
            processed_html_final: Some("<p>Body</p>"),
            public_reactions_count: 12,
        };
        let roots = [CommentJsonLd {
            id: 101,
            text: Some("<p>Root</p>"),
            author_name: Some("Bob"),
            author_url: Some("https://dev.to/bob"),
            created_at_sec: 1_796_036_400,
            edited_at_sec: None,
            url: Some("https://dev.to/bob/comment/1"),
            public_reactions_count: 3,
            ancestry: None,
            reply_start: 0,
            reply_count: 1,
        }];
        let replies = [CommentJsonLd {
            id: 102,
            text: Some("<p>Reply</p>"),
            author_name: Some("Alice"),
            author_url: Some("https://dev.to/alice"),
            created_at_sec: 1_796_036_460,
            edited_at_sec: Some(1_796_036_520),
            url: Some("https://dev.to/alice/comment/2"),
            public_reactions_count: 1,
            ancestry: Some("101"),
            reply_start: 0,
            reply_count: 0,
        }];
        let json = serialize_article_json_ld(&article, &roots, &replies, true).unwrap();
        assert!(json.contains(r##""@id":"#article-discussion-99""##));
        assert!(json.contains(r##""@id":"#comment-101""##));
        assert!(json.contains(r##""@id":"#comment-102""##));
        assert!(json.contains(r##""parentItem":{"@type":"Comment","@id":"#comment-101"}"##));
        assert!(json.contains(r#""text":"\u003cp\u003eBody\u003c/p\u003e""#));
    }

    #[test]
    fn article_json_ld_defers_on_malformed_ancestry() {
        let images = [Some("https://img/1.png")];
        let article = ArticleJsonLd {
            id: 1,
            url: Some("https://dev.to/a/b"),
            images: &images,
            publisher_name: "DEV",
            logo_url: None,
            headline: Some("T"),
            author_url: None,
            author_name: None,
            date_published: None,
            edited_at_sec: None,
            comments_count: 1,
            processed_html_final: None,
            public_reactions_count: 0,
        };
        let roots = [CommentJsonLd {
            id: 10,
            text: None,
            author_name: None,
            author_url: None,
            created_at_sec: 0,
            edited_at_sec: None,
            url: None,
            public_reactions_count: 0,
            ancestry: Some("not-a-number"),
            reply_start: 0,
            reply_count: 0,
        }];
        assert!(serialize_article_json_ld(&article, &roots, &[], true).is_none());
    }
}
