//! Pure-Rust kernels for Forem's Notification JSON payload serialization and
//! single-statement bulk `INSERT ... SELECT ... FROM unnest(...) ON CONFLICT DO UPDATE`
//! SQL generation (`Notifications::NotifiableAction::Send` and `Notifications::CoAuthor::Send`).
//!
//! - **Tier 1 composable primitives**:
//!   - [`serialize_article_notification_json`]: single-pass streaming JSON serializer
//!     matching `Notifications.user_data` + `Notifications.article_data` + optional
//!     `Notifications.organization_data` (`ActiveSupport::JSON.encode` parity).
//!   - [`build_notification_bulk_upsert_sql`]: single-statement PostgreSQL `unnest`
//!     bulk upsert SQL builder that embeds `json_data` **once** (instead of `N` copies)
//!     and deduplicates `user_ids` in-place to prevent `PG::CardinalityViolation`.
//! - **Tier 2 single-pass fused kernel**:
//!   - [`build_article_notification_bulk_upsert_sql`]: crosses the Ruby <-> Rust FFI
//!     boundary once, streaming the article notification JSON directly into the bulk
//!     upsert SQL buffer with zero intermediate Ruby `Hash` or `String` allocations.

use std::collections::HashSet;
use std::fmt::Write as _;

use crate::api_articles::write_utc_iso8601_millis;
use crate::json::{write_json_string, write_json_string_inner};
use crate::metal::{push_quoted_nullable_sql_str, push_quoted_utc_timestamp};

/// Flat representation of `Notifications.user_data(user)`.
#[derive(Debug, Clone, Copy)]
pub struct NotificationUserData<'a> {
    pub id: Option<i64>,
    pub name: Option<&'a str>,
    pub username: Option<&'a str>,
    pub path: Option<&'a str>,
    pub profile_image_90: Option<&'a str>,
    pub comments_count: Option<i64>,
    pub created_at: Option<(i64, u32)>,
}

/// Flat representation of `Notifications.article_data(article)`.
#[derive(Debug, Clone, Copy)]
pub struct NotificationArticleData<'a> {
    pub id: Option<i64>,
    pub cached_tag_list: Option<&'a str>,
    pub title: Option<&'a str>,
    pub path: Option<&'a str>,
    pub updated_at: Option<(i64, u32)>,
    pub published_at: Option<(i64, u32)>,
    pub readable_publish_date: Option<&'a str>,
    pub reading_time: Option<i64>,
}

/// Flat representation of `Notifications.organization_data(organization)`.
#[derive(Debug, Clone, Copy)]
pub struct NotificationOrganizationData<'a> {
    pub id: Option<i64>,
    pub name: Option<&'a str>,
    pub slug: Option<&'a str>,
    pub path: Option<&'a str>,
    pub profile_image_90: Option<&'a str>,
}

/// Combined payload for article follower & co-author notifications.
#[derive(Debug, Clone, Copy)]
pub struct ArticleNotificationPayload<'a> {
    pub user: NotificationUserData<'a>,
    pub article: NotificationArticleData<'a>,
    pub organization: Option<NotificationOrganizationData<'a>>,
}

/// Parameters for [`build_notification_bulk_upsert_sql`].
#[derive(Debug, Clone, Copy)]
pub struct NotificationBulkUpsert<'a> {
    pub user_ids: &'a [i64],
    pub notifiable_id: i64,
    pub notifiable_type: &'a str,
    pub subforem_id: Option<i64>,
    pub action: Option<&'a str>,
    pub json_data: &'a str,
    pub now_sec: i64,
    pub now_usec: u32,
    pub returning_id: bool,
    /// When `true`, emits `ON CONFLICT (...) DO NOTHING` so redelivered jobs leave
    /// existing rows (and their `created_at` retention age) untouched, matching the
    /// legacy `Notification.create` uniqueness-validation behavior.
    pub skip_existing: bool,
}

#[inline]
fn write_opt_i64(out: &mut String, val: Option<i64>) {
    match val {
        Some(n) => {
            let _ = write!(out, "{n}");
        }
        None => out.push_str("null"),
    }
}

#[inline]
fn write_opt_str(out: &mut String, val: Option<&str>) {
    match val {
        Some(s) => write_json_string(out, s, true),
        None => out.push_str("null"),
    }
}

#[inline]
fn write_opt_utc_millis(out: &mut String, ts: Option<(i64, u32)>) -> bool {
    match ts {
        Some((sec, millis)) => {
            out.push('"');
            if !write_utc_iso8601_millis(out, sec, millis) {
                return false;
            }
            out.push('"');
            true
        }
        None => {
            out.push_str("null");
            true
        }
    }
}

/// Writes `ArticleDecorator#cached_tag_list_array` (`(cached_tag_list || "").split(", ")`)
/// as a JSON array of strings, matching Ruby's `String#split(", ")` trailing-empty trimming.
fn write_cached_tag_list_json_array(out: &mut String, cached_tag_list: Option<&str>) {
    out.push('[');
    if let Some(raw) = cached_tag_list {
        if !raw.is_empty() {
            // Ruby's `String#split(", ")` with default limit 0 drops trailing empty fields.
            let mut parts: Vec<&str> = raw.split(", ").collect();
            while parts.last() == Some(&"") {
                parts.pop();
            }
            for (idx, tag) in parts.iter().enumerate() {
                if idx > 0 {
                    out.push(',');
                }
                write_json_string(out, tag, true);
            }
        }
    }
    out.push(']');
}

#[inline]
fn write_notification_user_json(out: &mut String, u: &NotificationUserData<'_>) -> bool {
    out.push_str("{\"id\":");
    write_opt_i64(out, u.id);
    out.push_str(",\"class\":{\"name\":\"User\"},\"name\":");
    write_opt_str(out, u.name);
    out.push_str(",\"username\":");
    write_opt_str(out, u.username);
    out.push_str(",\"path\":");
    write_opt_str(out, u.path);
    out.push_str(",\"profile_image_90\":");
    write_opt_str(out, u.profile_image_90);
    out.push_str(",\"comments_count\":");
    write_opt_i64(out, u.comments_count);
    out.push_str(",\"created_at\":");
    if !write_opt_utc_millis(out, u.created_at) {
        return false;
    }
    out.push('}');
    true
}

#[inline]
fn write_notification_article_json(out: &mut String, a: &NotificationArticleData<'_>) -> bool {
    out.push_str("{\"id\":");
    write_opt_i64(out, a.id);
    out.push_str(",\"cached_tag_list_array\":");
    write_cached_tag_list_json_array(out, a.cached_tag_list);
    out.push_str(",\"class\":{\"name\":\"Article\"},\"title\":");
    write_opt_str(out, a.title);
    out.push_str(",\"path\":");
    write_opt_str(out, a.path);
    out.push_str(",\"updated_at\":");
    if !write_opt_utc_millis(out, a.updated_at) {
        return false;
    }
    out.push_str(",\"published_at\":");
    if !write_opt_utc_millis(out, a.published_at) {
        return false;
    }
    out.push_str(",\"readable_publish_date\":");
    write_opt_str(out, a.readable_publish_date);
    out.push_str(",\"reading_time\":");
    write_opt_i64(out, a.reading_time);
    out.push('}');
    true
}

/// Streams the article notification `json_data` object into `out`.
///
/// Returns `false` if any timestamp is outside the supported UTC millisecond domain.
pub fn write_article_notification_json(
    out: &mut String,
    payload: &ArticleNotificationPayload<'_>,
) -> bool {
    out.push_str("{\"user\":");
    if !write_notification_user_json(out, &payload.user) {
        return false;
    }

    out.push_str(",\"article\":");
    if !write_notification_article_json(out, &payload.article) {
        return false;
    }

    if let Some(org) = &payload.organization {
        out.push_str(",\"organization\":{\"id\":");
        write_opt_i64(out, org.id);
        out.push_str(",\"class\":{\"name\":\"Organization\"},\"name\":");
        write_opt_str(out, org.name);
        out.push_str(",\"slug\":");
        write_opt_str(out, org.slug);
        out.push_str(",\"path\":");
        write_opt_str(out, org.path);
        out.push_str(",\"profile_image_90\":");
        write_opt_str(out, org.profile_image_90);
        out.push('}');
    }

    out.push('}');
    true
}

/// Tier 1 primitive: serializes `{ user: ..., article: ..., organization?: ... }`
/// into a single pre-sized JSON `String` matching `ActiveSupport::JSON.encode`.
pub fn serialize_article_notification_json(
    payload: &ArticleNotificationPayload<'_>,
) -> Option<String> {
    let mut out = String::with_capacity(512);
    if !write_article_notification_json(&mut out, payload) {
        return None;
    }
    Some(out)
}

#[inline]
fn is_ruby_blank(s: &str) -> bool {
    s.chars().all(char::is_whitespace)
}

/// Tier 1 primitive: builds a single-statement PostgreSQL `INSERT INTO "notifications" ...
/// SELECT u_id, ... FROM unnest(ARRAY[...]::bigint[]) AS u_id ON CONFLICT (...) DO UPDATE SET ...`
/// query that embeds `json_data` once instead of repeating it `N` times.
///
/// Strict fast-path domain guards (returning `None` to defer to Ruby):
/// - `user_ids` is empty or contains any ID `<= 0`
/// - `notifiable_id <= 0` or `notifiable_type` is empty
/// - `action` is `Some(s)` where `s` is blank (Ruby treats `""` as blank, while PG treats `'' IS NOT NULL`)
/// - any string contains a NUL (`\0`) byte
/// - `now_sec`/`now_usec` is outside the valid UTC timestamp range
pub fn build_notification_bulk_upsert_sql(params: &NotificationBulkUpsert<'_>) -> Option<String> {
    if params.user_ids.is_empty() || params.notifiable_id <= 0 || params.notifiable_type.is_empty()
    {
        return None;
    }

    if let Some(action_str) = params.action {
        if is_ruby_blank(action_str) {
            return None;
        }
    }

    if let Some(subforem_id) = params.subforem_id {
        if subforem_id < 0 {
            return None;
        }
    }

    // Validate all user_ids up front so we never emit partial SQL on invalid input.
    for &uid in params.user_ids {
        if uid <= 0 {
            return None;
        }
    }

    // Format the shared timestamp once into a tiny stack/small String.
    let mut ts_buf = String::with_capacity(30);
    push_quoted_utc_timestamp(&mut ts_buf, params.now_sec, params.now_usec)?;

    // Estimate capacity: fixed SQL ~480 bytes + json_data + ~11 bytes per user_id.
    let estimated_cap = 512 + params.json_data.len() + params.user_ids.len() * 11;
    let mut out = String::with_capacity(estimated_cap);

    out.push_str(
        "INSERT INTO \"notifications\" (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"subforem_id\",\"action\",\"json_data\",\"created_at\",\"notified_at\",\"updated_at\") SELECT u_id, ",
    );
    let _ = write!(out, "{}, ", params.notifiable_id);
    push_quoted_nullable_sql_str(&mut out, Some(params.notifiable_type))?;
    out.push_str(", ");
    match params.subforem_id {
        Some(sid) => {
            let _ = write!(out, "{sid}");
        }
        None => out.push_str("NULL"),
    }
    out.push_str(", ");
    push_quoted_nullable_sql_str(&mut out, params.action)?;
    out.push_str(", ");
    push_quoted_nullable_sql_str(&mut out, Some(params.json_data))?;
    out.push_str("::jsonb, ");
    out.push_str(&ts_buf);
    out.push_str(", ");
    out.push_str(&ts_buf);
    out.push_str(", ");
    out.push_str(&ts_buf);
    out.push_str(" FROM unnest(ARRAY[");

    // Deduplicate user_ids in first-seen order so PostgreSQL `ON CONFLICT DO UPDATE`
    // can never raise `PG::CardinalityViolation`.
    if params.user_ids.len() == 1 {
        let _ = write!(out, "{}", params.user_ids[0]);
    } else {
        let mut seen: HashSet<i64> = HashSet::with_capacity(params.user_ids.len());
        let mut first = true;
        for &uid in params.user_ids {
            if !seen.insert(uid) {
                continue;
            }
            if !first {
                out.push(',');
            }
            first = false;
            let _ = write!(out, "{uid}");
        }
    }

    if params.skip_existing {
        if params.action.is_some() {
            out.push_str(
                "]::bigint[]) AS u_id ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"action\") WHERE (action IS NOT NULL) DO NOTHING",
            );
        } else {
            out.push_str(
                "]::bigint[]) AS u_id ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO NOTHING",
            );
        }
    } else if params.action.is_some() {
        out.push_str(
            "]::bigint[]) AS u_id ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"action\") WHERE (action IS NOT NULL) DO UPDATE SET \"subforem_id\"=excluded.\"subforem_id\",\"json_data\"=excluded.\"json_data\",\"created_at\"=excluded.\"created_at\",\"notified_at\"=excluded.\"notified_at\",\"updated_at\"=excluded.\"updated_at\"",
        );
    } else {
        out.push_str(
            "]::bigint[]) AS u_id ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO UPDATE SET \"subforem_id\"=excluded.\"subforem_id\",\"action\"=excluded.\"action\",\"json_data\"=excluded.\"json_data\",\"created_at\"=excluded.\"created_at\",\"notified_at\"=excluded.\"notified_at\",\"updated_at\"=excluded.\"updated_at\"",
        );
    }

    if params.returning_id {
        out.push_str(" RETURNING \"id\"");
    }

    Some(out)
}

/// Tier 2 fused single-pass kernel: serializes the article notification JSON payload
/// and constructs the complete PostgreSQL `unnest` bulk-upsert SQL in a single FFI call.
#[allow(clippy::too_many_arguments)]
pub fn build_article_notification_bulk_upsert_sql(
    user_ids: &[i64],
    notifiable_type: &str,
    subforem_id: Option<i64>,
    action: Option<&str>,
    payload: &ArticleNotificationPayload<'_>,
    now_sec: i64,
    now_usec: u32,
    returning_id: bool,
) -> Option<String> {
    let notifiable_id = payload.article.id?;
    if user_ids.is_empty() || notifiable_id <= 0 || notifiable_type.is_empty() {
        return None;
    }

    let json_data = serialize_article_notification_json(payload)?;
    build_notification_bulk_upsert_sql(&NotificationBulkUpsert {
        user_ids,
        notifiable_id,
        notifiable_type,
        subforem_id,
        action,
        json_data: &json_data,
        now_sec,
        now_usec,
        returning_id,
        skip_existing: false,
    })
}

/// Deduplicated reactor user record for `Notifications::Reactions::Send`.
///
/// `path` is streamed directly as `"/#{username}"` to avoid allocating per-user path strings.
#[derive(Debug, Clone, Copy)]
pub struct ReactionNotificationUser<'a> {
    pub id: Option<i64>,
    pub name: Option<&'a str>,
    pub username: Option<&'a str>,
    pub profile_image_90: Option<&'a str>,
    pub comments_count: Option<i64>,
    pub created_at: Option<(i64, u32)>,
}

/// Single sibling reaction entry pointing to a deduplicated reactor user by index.
#[derive(Debug, Clone, Copy)]
pub struct ReactionNotificationSibling<'a> {
    pub category: Option<&'a str>,
    pub created_at: Option<(i64, u32)>,
    pub user_idx: usize,
}

/// Reactable metadata (`Article` or `Comment`) for reaction notifications.
#[derive(Debug, Clone, Copy)]
pub struct ReactionNotificationReactable<'a> {
    pub id: i64,
    pub reactable_type: &'a str,
    pub path: Option<&'a str>,
    pub title: Option<&'a str>,
    pub class_name: &'a str,
}

/// Combined payload for `Notifications::Reactions::Send`.
#[derive(Debug, Clone, Copy)]
pub struct ReactionNotificationPayload<'a> {
    pub users: &'a [ReactionNotificationUser<'a>],
    pub siblings: &'a [ReactionNotificationSibling<'a>],
    pub recent_updated_at: Option<(i64, u32)>,
    pub reactable: ReactionNotificationReactable<'a>,
}

#[inline]
fn write_reaction_user_json(out: &mut String, u: &ReactionNotificationUser<'_>) -> bool {
    out.push_str("{\"id\":");
    write_opt_i64(out, u.id);
    out.push_str(",\"class\":{\"name\":\"User\"},\"name\":");
    write_opt_str(out, u.name);
    out.push_str(",\"username\":");
    write_opt_str(out, u.username);
    out.push_str(",\"path\":\"/");
    if let Some(username) = u.username {
        write_json_string_inner(out, username, true);
    }
    out.push_str("\",\"profile_image_90\":");
    write_opt_str(out, u.profile_image_90);
    out.push_str(",\"comments_count\":");
    write_opt_i64(out, u.comments_count);
    out.push_str(",\"created_at\":");
    if !write_opt_utc_millis(out, u.created_at) {
        return false;
    }
    out.push('}');
    true
}

/// Streams `Notifications::Reactions::Send#reaction_json_data` into `out`.
///
/// Returns `false` if `siblings` is empty, any `user_idx` is out of bounds, or any
/// timestamp is outside the valid UTC millisecond domain.
pub fn write_reaction_notification_json(
    out: &mut String,
    payload: &ReactionNotificationPayload<'_>,
) -> bool {
    let Some(recent) = payload.siblings.first() else {
        return false;
    };
    let Some(recent_user) = payload.users.get(recent.user_idx) else {
        return false;
    };

    out.push_str("{\"user\":");
    if !write_reaction_user_json(out, recent_user) {
        return false;
    }

    let r = &payload.reactable;
    out.push_str(",\"reaction\":{\"category\":");
    write_opt_str(out, recent.category);
    out.push_str(",\"reactable_type\":");
    write_json_string(out, r.reactable_type, true);
    out.push_str(",\"reactable_id\":");
    let _ = write!(out, "{}", r.id);
    out.push_str(",\"reactable\":{\"path\":");
    write_opt_str(out, r.path);
    out.push_str(",\"title\":");
    write_opt_str(out, r.title);
    out.push_str(",\"class\":{\"name\":");
    write_json_string(out, r.class_name, true);
    out.push_str("}},\"aggregated_siblings\":[");

    for (idx, sibling) in payload.siblings.iter().enumerate() {
        let Some(u) = payload.users.get(sibling.user_idx) else {
            return false;
        };
        if idx > 0 {
            out.push(',');
        }
        out.push_str("{\"category\":");
        write_opt_str(out, sibling.category);
        out.push_str(",\"created_at\":");
        if !write_opt_utc_millis(out, sibling.created_at) {
            return false;
        }
        out.push_str(",\"user\":");
        if !write_reaction_user_json(out, u) {
            return false;
        }
        out.push('}');
    }

    out.push_str("],\"updated_at\":");
    if !write_opt_utc_millis(out, payload.recent_updated_at) {
        return false;
    }
    out.push_str("}}");
    true
}

/// Tier 1 primitive: serializes `Notifications::Reactions::Send#reaction_json_data`
/// into a single pre-sized JSON `String` matching `ActiveSupport::JSON.encode`.
pub fn serialize_reaction_notification_json(
    payload: &ReactionNotificationPayload<'_>,
) -> Option<String> {
    if payload.siblings.is_empty() {
        return None;
    }
    let estimated_cap = 512 + payload.siblings.len().saturating_mul(280);
    let mut out = String::with_capacity(estimated_cap);
    if !write_reaction_notification_json(&mut out, payload) {
        return None;
    }
    Some(out)
}

/// Tier 2 fused single-pass kernel: serializes the reaction notification `json_data`
/// and constructs a single atomic PostgreSQL `INSERT ... ON CONFLICT (...) DO UPDATE`
/// statement that updates `read = FALSE` only when `aggregated_siblings` grew, eliminating
/// `Notification.find_or_initialize_by` and full old-`json_data` deserialization.
#[allow(clippy::too_many_arguments)]
pub fn build_reaction_notification_upsert_sql(
    receiver_type: &str,
    receiver_id: i64,
    subforem_id: Option<i64>,
    payload: &ReactionNotificationPayload<'_>,
    now_sec: i64,
    now_usec: u32,
) -> Option<String> {
    let receiver_col = match receiver_type {
        "User" => "user_id",
        "Organization" => "organization_id",
        _ => return None,
    };
    if receiver_id <= 0 || payload.reactable.id <= 0 || payload.reactable.reactable_type.is_empty()
    {
        return None;
    }
    if let Some(sid) = subforem_id {
        if sid < 0 {
            return None;
        }
    }
    if payload.siblings.is_empty() {
        return None;
    }

    let json_data = serialize_reaction_notification_json(payload)?;

    let mut ts_buf = String::with_capacity(30);
    push_quoted_utc_timestamp(&mut ts_buf, now_sec, now_usec)?;

    let mut out = String::with_capacity(768 + json_data.len());
    out.push_str("INSERT INTO \"notifications\" (\"");
    out.push_str(receiver_col);
    out.push_str(
        "\",\"notifiable_id\",\"notifiable_type\",\"subforem_id\",\"action\",\"json_data\",\"read\",\"created_at\",\"notified_at\",\"updated_at\") VALUES (",
    );
    let _ = write!(out, "{receiver_id}, {}, ", payload.reactable.id);
    push_quoted_nullable_sql_str(&mut out, Some(payload.reactable.reactable_type))?;
    out.push_str(", ");
    match subforem_id {
        Some(sid) => {
            let _ = write!(out, "{sid}");
        }
        None => out.push_str("NULL"),
    }
    out.push_str(", 'Reaction', ");
    push_quoted_nullable_sql_str(&mut out, Some(&json_data))?;
    out.push_str("::jsonb, FALSE, ");
    out.push_str(&ts_buf);
    out.push_str(", ");
    out.push_str(&ts_buf);
    out.push_str(", ");
    out.push_str(&ts_buf);
    out.push_str(") ON CONFLICT (\"");
    out.push_str(receiver_col);
    out.push_str(
        "\",\"notifiable_id\",\"notifiable_type\",\"action\") WHERE (action IS NOT NULL) DO UPDATE SET \"subforem_id\"=excluded.\"subforem_id\",\"json_data\"=excluded.\"json_data\",\"notified_at\"=excluded.\"notified_at\",\"updated_at\"=excluded.\"updated_at\",\"read\"=CASE WHEN ",
    );
    let _ = write!(out, "{}", payload.siblings.len());
    out.push_str(
        " > CASE WHEN jsonb_typeof(\"notifications\".\"json_data\"->'reaction'->'aggregated_siblings') = 'array' THEN jsonb_array_length(\"notifications\".\"json_data\"->'reaction'->'aggregated_siblings') ELSE 0 END THEN FALSE ELSE \"notifications\".\"read\" END RETURNING \"id\"",
    );

    Some(out)
}

/// Ancestor comment entry for `Notifications.comment_data`.
#[derive(Debug, Clone, Copy)]
pub struct NotificationCommentAncestor<'a> {
    pub id: Option<i64>,
    pub title: Option<&'a str>,
    pub path: Option<&'a str>,
    pub ancestry: Option<&'a str>,
    pub depth: Option<i64>,
    pub user_username: Option<&'a str>,
    pub user_name: Option<&'a str>,
}

/// Flat representation of `Notifications.comment_data(comment)`.
#[derive(Debug, Clone, Copy)]
pub struct NotificationCommentData<'a> {
    pub id: Option<i64>,
    pub path: Option<&'a str>,
    pub processed_html: Option<&'a str>,
    pub created_at: Option<(i64, u32)>,
    pub updated_at: Option<(i64, u32)>,
    pub ancestry: Option<&'a str>,
    pub depth: Option<i64>,
    pub ancestors: &'a [NotificationCommentAncestor<'a>],
    pub commentable_id: Option<i64>,
    pub commentable_title: Option<&'a str>,
    pub commentable_path: Option<&'a str>,
    pub commentable_class_name: Option<&'a str>,
}

/// Combined payload for `Notifications::NewComment::Send`.
#[derive(Debug, Clone, Copy)]
pub struct CommentNotificationPayload<'a> {
    pub user: NotificationUserData<'a>,
    pub comment: NotificationCommentData<'a>,
}

/// Streams `{ user: ..., comment: ... }` matching `Notifications.user_data` + `Notifications.comment_data`.
pub fn write_comment_notification_json(
    out: &mut String,
    payload: &CommentNotificationPayload<'_>,
) -> bool {
    let u = &payload.user;
    let c = &payload.comment;

    out.push_str("{\"user\":{\"id\":");
    write_opt_i64(out, u.id);
    out.push_str(",\"class\":{\"name\":\"User\"},\"name\":");
    write_opt_str(out, u.name);
    out.push_str(",\"username\":");
    write_opt_str(out, u.username);
    out.push_str(",\"path\":");
    write_opt_str(out, u.path);
    out.push_str(",\"profile_image_90\":");
    write_opt_str(out, u.profile_image_90);
    out.push_str(",\"comments_count\":");
    write_opt_i64(out, u.comments_count);
    out.push_str(",\"created_at\":");
    if !write_opt_utc_millis(out, u.created_at) {
        return false;
    }

    out.push_str("},\"comment\":{\"id\":");
    write_opt_i64(out, c.id);
    out.push_str(",\"class\":{\"name\":\"Comment\"},\"path\":");
    write_opt_str(out, c.path);
    out.push_str(",\"processed_html\":");
    write_opt_str(out, c.processed_html);
    out.push_str(",\"created_at\":");
    if !write_opt_utc_millis(out, c.created_at) {
        return false;
    }
    out.push_str(",\"updated_at\":");
    if !write_opt_utc_millis(out, c.updated_at) {
        return false;
    }
    out.push_str(",\"ancestry\":");
    write_opt_str(out, c.ancestry);
    out.push_str(",\"depth\":");
    write_opt_i64(out, c.depth);
    out.push_str(",\"ancestors\":[");

    for (idx, anc) in c.ancestors.iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        out.push_str("{\"id\":");
        write_opt_i64(out, anc.id);
        out.push_str(",\"title\":");
        write_opt_str(out, anc.title);
        out.push_str(",\"path\":");
        write_opt_str(out, anc.path);
        out.push_str(",\"ancestry\":");
        write_opt_str(out, anc.ancestry);
        out.push_str(",\"depth\":");
        write_opt_i64(out, anc.depth);
        out.push_str(",\"user\":{\"username\":");
        write_opt_str(out, anc.user_username);
        out.push_str(",\"name\":");
        write_opt_str(out, anc.user_name);
        out.push_str("}}");
    }

    out.push_str("],\"commentable\":{\"id\":");
    write_opt_i64(out, c.commentable_id);
    out.push_str(",\"title\":");
    write_opt_str(out, c.commentable_title);
    out.push_str(",\"path\":");
    write_opt_str(out, c.commentable_path);
    out.push_str(",\"class\":{\"name\":");
    write_opt_str(out, c.commentable_class_name);
    out.push_str("}}}}");
    true
}

/// Tier 1 primitive: serializes `{ user: ..., comment: ... }` into a single pre-sized JSON `String`.
pub fn serialize_comment_notification_json(
    payload: &CommentNotificationPayload<'_>,
) -> Option<String> {
    let html_len = payload.comment.processed_html.map_or(0, str::len);
    let estimated_cap = 512 + html_len + payload.comment.ancestors.len().saturating_mul(160);
    let mut out = String::with_capacity(estimated_cap);
    if !write_comment_notification_json(&mut out, payload) {
        return None;
    }
    Some(out)
}

/// Tier 2 fused single-pass kernel: serializes the comment notification JSON payload
/// and constructs the complete PostgreSQL `unnest` bulk-upsert SQL in a single FFI call.
#[allow(clippy::too_many_arguments)]
pub fn build_comment_notification_bulk_upsert_sql(
    user_ids: &[i64],
    notifiable_type: &str,
    subforem_id: Option<i64>,
    payload: &CommentNotificationPayload<'_>,
    now_sec: i64,
    now_usec: u32,
    returning_id: bool,
) -> Option<String> {
    let notifiable_id = payload.comment.id?;
    if user_ids.is_empty() || notifiable_id <= 0 || notifiable_type.is_empty() {
        return None;
    }

    let json_data = serialize_comment_notification_json(payload)?;
    build_notification_bulk_upsert_sql(&NotificationBulkUpsert {
        user_ids,
        notifiable_id,
        notifiable_type,
        subforem_id,
        action: None,
        json_data: &json_data,
        now_sec,
        now_usec,
        returning_id,
        skip_existing: true,
    })
}

/// Tier 1 primitive: serializes `Notifications::NewFollower::Send` `json_data`
/// (`{ user: <primary>, aggregated_siblings: [<sibling>, ...] }`) into a single pre-sized
/// JSON `String` matching `ActiveSupport::JSON.encode`.
///
/// `users[..sibling_count]` are emitted as `aggregated_siblings` and `users[primary_user_idx]`
/// is emitted as `user` (allowing the primary follower to be reused from `siblings` without
/// duplicating its fields across FFI, or appended at index `sibling_count` when unfollowed).
pub fn serialize_follower_notification_json(
    users: &[ReactionNotificationUser<'_>],
    primary_user_idx: usize,
    sibling_count: usize,
) -> Option<String> {
    if sibling_count == 0 || sibling_count > users.len() || primary_user_idx >= users.len() {
        return None;
    }

    let primary = &users[primary_user_idx];
    let estimated_cap = 256 + sibling_count.saturating_mul(220);
    let mut out = String::with_capacity(estimated_cap);

    out.push_str("{\"user\":");
    if !write_reaction_user_json(&mut out, primary) {
        return None;
    }

    out.push_str(",\"aggregated_siblings\":[");
    for (idx, u) in users[..sibling_count].iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        if !write_reaction_user_json(&mut out, u) {
            return None;
        }
    }
    out.push_str("]}");
    Some(out)
}

/// Tier 2 fused single-pass kernel: serializes `Notifications::NewFollower::Send` `json_data`
/// and constructs a single atomic PostgreSQL CTE (`UPDATE` existing `Follow` notification for
/// `(receiver_col, 'Follow')` or `INSERT` if none exists) that embeds `json_data` once and
/// returns the persisted notification columns plus `_inserted` in a single round-trip.
#[allow(clippy::too_many_arguments)]
pub fn build_follower_notification_upsert_sql(
    receiver_type: &str,
    receiver_id: i64,
    notifiable_id: i64,
    is_read: bool,
    users: &[ReactionNotificationUser<'_>],
    primary_user_idx: usize,
    sibling_count: usize,
    now_sec: i64,
    now_usec: u32,
) -> Option<String> {
    let receiver_col = match receiver_type {
        "User" => "user_id",
        "Organization" => "organization_id",
        _ => return None,
    };
    if receiver_id <= 0 || notifiable_id <= 0 {
        return None;
    }

    let json_data = serialize_follower_notification_json(users, primary_user_idx, sibling_count)?;

    let mut ts_buf = String::with_capacity(30);
    push_quoted_utc_timestamp(&mut ts_buf, now_sec, now_usec)?;

    let read_sql = if is_read { "TRUE" } else { "FALSE" };
    let mut sql = String::with_capacity(json_data.len() + 900);
    sql.push_str("WITH payload AS (SELECT ");
    push_quoted_nullable_sql_str(&mut sql, Some(&json_data))?;
    let _ = write!(
        sql,
        "::jsonb AS json_data), target AS (SELECT id FROM \"notifications\" WHERE \"{receiver_col}\" = {receiver_id} AND \"action\" = 'Follow' ORDER BY id ASC LIMIT 1), updated AS (UPDATE \"notifications\" SET \"notifiable_id\" = {notifiable_id}, \"notifiable_type\" = 'Follow', \"json_data\" = payload.json_data, \"notified_at\" = {ts_buf}, \"read\" = {read_sql}, \"updated_at\" = {ts_buf} FROM payload WHERE \"notifications\".\"id\" IN (SELECT id FROM target) RETURNING \"notifications\".\"id\", \"notifications\".\"user_id\", \"notifications\".\"organization_id\", \"notifications\".\"notifiable_id\", \"notifications\".\"notifiable_type\", \"notifications\".\"action\", \"notifications\".\"json_data\", \"notifications\".\"notified_at\", \"notifications\".\"read\", \"notifications\".\"read_at\", \"notifications\".\"subforem_id\", \"notifications\".\"created_at\", \"notifications\".\"updated_at\", FALSE AS _inserted), inserted AS (INSERT INTO \"notifications\" (\"{receiver_col}\",\"notifiable_id\",\"notifiable_type\",\"action\",\"json_data\",\"notified_at\",\"read\",\"created_at\",\"updated_at\") SELECT {receiver_id}, {notifiable_id}, 'Follow', 'Follow', payload.json_data, {ts_buf}, {read_sql}, {ts_buf}, {ts_buf} FROM payload WHERE NOT EXISTS (SELECT 1 FROM updated) RETURNING \"id\", \"user_id\", \"organization_id\", \"notifiable_id\", \"notifiable_type\", \"action\", \"json_data\", \"notified_at\", \"read\", \"read_at\", \"subforem_id\", \"created_at\", \"updated_at\", TRUE AS _inserted) SELECT * FROM updated UNION ALL SELECT * FROM inserted"
    );

    Some(sql)
}

/// Tier 2 fused kernel for `Notifications::NewMention::Send` when `mentionable` is an `Article`.
///
/// Serializes `{ user: ..., article: ... }` (without `organization`) and builds a single
/// `INSERT ... ON CONFLICT (user_id, notifiable_id, notifiable_type) WHERE (action IS NULL) DO NOTHING RETURNING id`.
#[allow(clippy::too_many_arguments)]
pub fn build_article_mention_notification_insert_sql(
    user_id: i64,
    mention_id: i64,
    subforem_id: Option<i64>,
    payload: &ArticleNotificationPayload<'_>,
    now_sec: i64,
    now_usec: u32,
) -> Option<String> {
    if user_id <= 0 || mention_id <= 0 || payload.organization.is_some() {
        return None;
    }

    let json_data = serialize_article_notification_json(payload)?;
    build_notification_bulk_upsert_sql(&NotificationBulkUpsert {
        user_ids: &[user_id],
        notifiable_id: mention_id,
        notifiable_type: "Mention",
        subforem_id,
        action: None,
        json_data: &json_data,
        now_sec,
        now_usec,
        returning_id: true,
        skip_existing: true,
    })
}

/// Tier 2 fused kernel for `Notifications::NewMention::Send` when `mentionable` is a `Comment`.
///
/// Serializes `{ user: ..., comment: ... }` and builds a single
/// `INSERT ... ON CONFLICT (user_id, notifiable_id, notifiable_type) WHERE (action IS NULL) DO NOTHING RETURNING id`.
#[allow(clippy::too_many_arguments)]
pub fn build_comment_mention_notification_insert_sql(
    user_id: i64,
    mention_id: i64,
    subforem_id: Option<i64>,
    payload: &CommentNotificationPayload<'_>,
    now_sec: i64,
    now_usec: u32,
) -> Option<String> {
    if user_id <= 0 || mention_id <= 0 {
        return None;
    }

    let json_data = serialize_comment_notification_json(payload)?;
    build_notification_bulk_upsert_sql(&NotificationBulkUpsert {
        user_ids: &[user_id],
        notifiable_id: mention_id,
        notifiable_type: "Mention",
        subforem_id,
        action: None,
        json_data: &json_data,
        now_sec,
        now_usec,
        returning_id: true,
        skip_existing: true,
    })
}

/// Tier 1 primitive: serializes `Notifications::Milestone::Send#json_data`
/// (`{ article: ..., gif_id: ... }`) into a single pre-sized JSON `String`.
pub fn serialize_milestone_notification_json(
    article: &NotificationArticleData<'_>,
    gif_id: &str,
) -> Option<String> {
    let mut out = String::with_capacity(384);
    out.push_str("{\"article\":");
    if !write_notification_article_json(&mut out, article) {
        return None;
    }
    out.push_str(",\"gif_id\":");
    write_json_string(&mut out, gif_id, true);
    out.push('}');
    Some(out)
}

/// Tier 2 fused kernel for `Notifications::Milestone::Send`: serializes milestone `json_data`
/// and collapses user + optional organization milestone notifications into a single SQL `INSERT`.
#[allow(clippy::too_many_arguments)]
pub fn build_milestone_notification_insert_sql(
    user_id: i64,
    organization_id: Option<i64>,
    action: &str,
    article: &NotificationArticleData<'_>,
    user_gif_id: &str,
    org_gif_id: Option<&str>,
    now_sec: i64,
    now_usec: u32,
) -> Option<String> {
    let article_id = article.id?;
    if user_id <= 0 || article_id <= 0 || is_ruby_blank(action) {
        return None;
    }
    if let Some(oid) = organization_id {
        if oid <= 0 || org_gif_id.is_none() {
            return None;
        }
    }

    let user_json = serialize_milestone_notification_json(article, user_gif_id)?;
    let org_json = match (organization_id, org_gif_id) {
        (Some(_), Some(gid)) => Some(serialize_milestone_notification_json(article, gid)?),
        _ => None,
    };

    let mut ts_buf = String::with_capacity(30);
    push_quoted_utc_timestamp(&mut ts_buf, now_sec, now_usec)?;

    let mut sql =
        String::with_capacity(user_json.len() + org_json.as_ref().map_or(0, String::len) + 320);
    sql.push_str(
        "INSERT INTO \"notifications\" (\"user_id\",\"organization_id\",\"notifiable_id\",\"notifiable_type\",\"action\",\"json_data\",\"notified_at\",\"read\",\"created_at\",\"updated_at\") VALUES (",
    );
    let _ = write!(sql, "{user_id},NULL,{article_id},'Article',");
    push_quoted_nullable_sql_str(&mut sql, Some(action))?;
    sql.push(',');
    push_quoted_nullable_sql_str(&mut sql, Some(&user_json))?;
    let _ = write!(sql, "::jsonb,{ts_buf},FALSE,{ts_buf},{ts_buf})");

    if let (Some(oid), Some(oj)) = (organization_id, org_json.as_deref()) {
        let _ = write!(sql, ",(NULL,{oid},{article_id},'Article',");
        push_quoted_nullable_sql_str(&mut sql, Some(action))?;
        sql.push(',');
        push_quoted_nullable_sql_str(&mut sql, Some(oj))?;
        let _ = write!(sql, "::jsonb,{ts_buf},FALSE,{ts_buf},{ts_buf})");
    }

    // An existing row for one recipient (e.g. the organization copy surviving after the
    // author's notifications were cleaned up) must not roll back delivery to the other.
    sql.push_str(" ON CONFLICT DO NOTHING RETURNING \"id\"");
    Some(sql)
}

/// Combined payload for `Notifications::NewBadgeAchievement::Send`.
#[derive(Debug, Clone, Copy)]
pub struct BadgeAchievementNotificationPayload<'a> {
    pub user: NotificationUserData<'a>,
    pub badge_id: Option<i64>,
    pub rewarding_context_message: Option<&'a str>,
    pub badge_title: Option<&'a str>,
    pub badge_description: Option<&'a str>,
    pub badge_image_url: Option<&'a str>,
    pub credits_awarded: Option<i64>,
}

/// Tier 1 primitive: serializes `Notifications::NewBadgeAchievement::Send#json_data`
/// into a single pre-sized JSON `String` matching `ActiveSupport::JSON.encode`.
pub fn serialize_badge_achievement_notification_json(
    payload: &BadgeAchievementNotificationPayload<'_>,
) -> Option<String> {
    let mut out = String::with_capacity(512);
    out.push_str("{\"user\":");
    if !write_notification_user_json(&mut out, &payload.user) {
        return None;
    }
    out.push_str(",\"badge_achievement\":{\"badge_id\":");
    write_opt_i64(&mut out, payload.badge_id);
    out.push_str(",\"rewarding_context_message\":");
    write_opt_str(&mut out, payload.rewarding_context_message);
    out.push_str(",\"badge\":{\"title\":");
    write_opt_str(&mut out, payload.badge_title);
    out.push_str(",\"description\":");
    write_opt_str(&mut out, payload.badge_description);
    out.push_str(",\"badge_image_url\":");
    write_opt_str(&mut out, payload.badge_image_url);
    out.push_str(",\"credits_awarded\":");
    write_opt_i64(&mut out, payload.credits_awarded);
    out.push_str("}}}");
    Some(out)
}

/// Tier 2 fused kernel for `Notifications::NewBadgeAchievement::Send`: serializes `json_data`
/// and constructs a single PostgreSQL `INSERT ... ON CONFLICT DO NOTHING RETURNING ...` query.
pub fn build_badge_achievement_notification_insert_sql(
    user_id: i64,
    badge_achievement_id: i64,
    payload: &BadgeAchievementNotificationPayload<'_>,
    now_sec: i64,
    now_usec: u32,
) -> Option<String> {
    if user_id <= 0 || badge_achievement_id <= 0 {
        return None;
    }

    let json_data = serialize_badge_achievement_notification_json(payload)?;

    let mut ts_buf = String::with_capacity(30);
    push_quoted_utc_timestamp(&mut ts_buf, now_sec, now_usec)?;

    let mut sql = String::with_capacity(json_data.len() + 450);
    let _ = write!(
        sql,
        "INSERT INTO \"notifications\" (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"action\",\"json_data\",\"notified_at\",\"read\",\"created_at\",\"updated_at\") VALUES ({user_id},{badge_achievement_id},'BadgeAchievement',NULL,"
    );
    push_quoted_nullable_sql_str(&mut sql, Some(&json_data))?;
    let _ = write!(
        sql,
        "::jsonb,{ts_buf},FALSE,{ts_buf},{ts_buf}) ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO NOTHING RETURNING \"id\", \"user_id\", \"organization_id\", \"notifiable_id\", \"notifiable_type\", \"action\", \"json_data\", \"notified_at\", \"read\", \"read_at\", \"subforem_id\", \"created_at\", \"updated_at\""
    );
    Some(sql)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_payload() -> ArticleNotificationPayload<'static> {
        ArticleNotificationPayload {
            user: NotificationUserData {
                id: Some(42),
                name: Some("Ada Lovelace"),
                username: Some("ada"),
                path: Some("/ada"),
                profile_image_90: Some("https://cdn.example.com/ada-90.png"),
                comments_count: Some(17),
                created_at: Some((1_700_000_000, 123)),
            },
            article: NotificationArticleData {
                id: Some(9001),
                cached_tag_list: Some("rust, ruby, performance"),
                title: Some("It's <fast> & \"clean\""),
                path: Some("/ada/fast-and-clean"),
                updated_at: Some((1_700_000_500, 45)),
                published_at: Some((1_700_000_400, 0)),
                readable_publish_date: Some("Nov 14"),
                reading_time: Some(5),
            },
            organization: Some(NotificationOrganizationData {
                id: Some(7),
                name: Some("Forem Core"),
                slug: Some("forem"),
                path: Some("/forem"),
                profile_image_90: Some("https://cdn.example.com/forem-90.png"),
            }),
        }
    }

    #[test]
    fn serializes_article_notification_json_with_org() {
        let json = serialize_article_notification_json(&sample_payload()).unwrap();
        assert_eq!(
            json,
            concat!(
                "{\"user\":{\"id\":42,\"class\":{\"name\":\"User\"},\"name\":\"Ada Lovelace\",",
                "\"username\":\"ada\",\"path\":\"/ada\",",
                "\"profile_image_90\":\"https://cdn.example.com/ada-90.png\",",
                "\"comments_count\":17,\"created_at\":\"2023-11-14T22:13:20.123Z\"},",
                "\"article\":{\"id\":9001,\"cached_tag_list_array\":[\"rust\",\"ruby\",\"performance\"],",
                "\"class\":{\"name\":\"Article\"},",
                "\"title\":\"It's \\u003cfast\\u003e \\u0026 \\\"clean\\\"\",",
                "\"path\":\"/ada/fast-and-clean\",",
                "\"updated_at\":\"2023-11-14T22:21:40.045Z\",",
                "\"published_at\":\"2023-11-14T22:20:00.000Z\",",
                "\"readable_publish_date\":\"Nov 14\",\"reading_time\":5},",
                "\"organization\":{\"id\":7,\"class\":{\"name\":\"Organization\"},",
                "\"name\":\"Forem Core\",\"slug\":\"forem\",\"path\":\"/forem\",",
                "\"profile_image_90\":\"https://cdn.example.com/forem-90.png\"}}"
            )
        );
    }

    #[test]
    fn serializes_article_notification_json_without_org_and_edge_tag_lists() {
        let mut p = sample_payload();
        p.organization = None;
        p.article.cached_tag_list = Some(", ruby, ");
        p.article.published_at = None;
        let json = serialize_article_notification_json(&p).unwrap();
        assert!(json.contains("\"cached_tag_list_array\":[\"\",\"ruby\"]"));
        assert!(json.contains("\"published_at\":null"));
        assert!(!json.contains("\"organization\""));
    }

    #[test]
    fn builds_bulk_upsert_sql_with_action_and_deduplicates_user_ids() {
        let sql = build_article_notification_bulk_upsert_sql(
            &[10, 20, 10, 30, 20],
            "Article",
            Some(1),
            Some("Published"),
            &sample_payload(),
            1_700_000_600,
            654_321,
            false,
        )
        .unwrap();

        assert!(sql.starts_with(
            "INSERT INTO \"notifications\" (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"subforem_id\",\"action\",\"json_data\",\"created_at\",\"notified_at\",\"updated_at\") SELECT u_id, 9001, 'Article', 1, 'Published', '{"
        ));
        assert!(sql.contains("It''s \\u003cfast\\u003e"));
        assert!(sql.contains("::jsonb, '2023-11-14 22:23:20.654321', '2023-11-14 22:23:20.654321', '2023-11-14 22:23:20.654321' FROM unnest(ARRAY[10,20,30]::bigint[]) AS u_id ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"action\") WHERE (action IS NOT NULL) DO UPDATE SET"));
        assert!(!sql.ends_with("RETURNING \"id\""));
    }

    #[test]
    fn builds_bulk_upsert_sql_with_null_action_and_returning() {
        let sql = build_notification_bulk_upsert_sql(&NotificationBulkUpsert {
            user_ids: &[5],
            notifiable_id: 99,
            notifiable_type: "Article",
            subforem_id: None,
            action: None,
            json_data: "{\"ok\":true}",
            now_sec: 1_700_000_000,
            now_usec: 0,
            returning_id: true,
            skip_existing: false,
        })
        .unwrap();

        assert!(sql.contains(
            "SELECT u_id, 99, 'Article', NULL, NULL, '{\"ok\":true}'::jsonb, '2023-11-14 22:13:20'"
        ));
        assert!(sql.contains("FROM unnest(ARRAY[5]::bigint[]) AS u_id ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO UPDATE SET \"subforem_id\"=excluded.\"subforem_id\",\"action\"=excluded.\"action\","));
        assert!(sql.ends_with(" RETURNING \"id\""));
    }

    #[test]
    fn returns_none_for_out_of_domain_inputs() {
        let p = sample_payload();
        // Empty user_ids
        assert!(build_article_notification_bulk_upsert_sql(
            &[],
            "Article",
            Some(1),
            Some("Published"),
            &p,
            1_700_000_000,
            0,
            false,
        )
        .is_none());
        // Non-positive user_id
        assert!(build_article_notification_bulk_upsert_sql(
            &[1, 0],
            "Article",
            Some(1),
            Some("Published"),
            &p,
            1_700_000_000,
            0,
            false,
        )
        .is_none());
        // Blank action string (ASCII and Unicode whitespace)
        for blank in ["", "   ", "\u{00A0}", "\u{3000}", "\t\u{00A0}\n"] {
            assert!(build_article_notification_bulk_upsert_sql(
                &[1],
                "Article",
                Some(1),
                Some(blank),
                &p,
                1_700_000_000,
                0,
                false,
            )
            .is_none());
        }
        // NUL byte in json_data
        assert!(build_notification_bulk_upsert_sql(&NotificationBulkUpsert {
            user_ids: &[1],
            notifiable_id: 99,
            notifiable_type: "Article",
            subforem_id: None,
            action: Some("Published"),
            json_data: "{\"bad\":\"\0\"}",
            now_sec: 1_700_000_000,
            now_usec: 0,
            returning_id: false,
            skip_existing: false,
        })
        .is_none());
    }

    #[test]
    fn serializes_reaction_notification_json_with_deduped_users() {
        let users = [
            ReactionNotificationUser {
                id: Some(10),
                name: Some("Ada <Lovelace>"),
                username: Some("ada"),
                profile_image_90: Some("https://cdn.example.com/ada-90.png"),
                comments_count: Some(4),
                created_at: Some((1_700_000_000, 123)),
            },
            ReactionNotificationUser {
                id: Some(11),
                name: Some("Grace"),
                username: Some("grace"),
                profile_image_90: None,
                comments_count: Some(0),
                created_at: None,
            },
        ];
        let siblings = [
            ReactionNotificationSibling {
                category: Some("unicorn"),
                created_at: Some((1_700_001_000, 456)),
                user_idx: 0,
            },
            ReactionNotificationSibling {
                category: Some("like"),
                created_at: Some((1_700_000_900, 0)),
                user_idx: 1,
            },
            ReactionNotificationSibling {
                category: Some("fire"),
                created_at: Some((1_700_000_800, 7)),
                user_idx: 0,
            },
        ];
        let payload = ReactionNotificationPayload {
            users: &users,
            siblings: &siblings,
            recent_updated_at: Some((1_700_001_000, 789)),
            reactable: ReactionNotificationReactable {
                id: 42,
                reactable_type: "Article",
                path: Some("/author/post"),
                title: Some("It's <fast> & \"clean\""),
                class_name: "Article",
            },
        };

        let json = serialize_reaction_notification_json(&payload).unwrap();
        assert!(json.starts_with("{\"user\":{\"id\":10,\"class\":{\"name\":\"User\"},\"name\":\"Ada \\u003cLovelace\\u003e\",\"username\":\"ada\",\"path\":\"/ada\","));
        assert!(json.contains("\"reaction\":{\"category\":\"unicorn\",\"reactable_type\":\"Article\",\"reactable_id\":42,\"reactable\":{\"path\":\"/author/post\",\"title\":\"It's \\u003cfast\\u003e \\u0026 \\\"clean\\\"\",\"class\":{\"name\":\"Article\"}},\"aggregated_siblings\":["));
        assert!(json.contains("\"updated_at\":\"2023-11-14T22:30:00.789Z\"}}"));
    }

    #[test]
    fn builds_reaction_notification_upsert_sql_for_user_and_org() {
        let users = [ReactionNotificationUser {
            id: Some(10),
            name: Some("O'Connor"),
            username: Some("oconnor"),
            profile_image_90: Some("https://cdn.example.com/o.png"),
            comments_count: Some(1),
            created_at: Some((1_700_000_000, 0)),
        }];
        let siblings = [ReactionNotificationSibling {
            category: Some("like"),
            created_at: Some((1_700_000_100, 5)),
            user_idx: 0,
        }];
        let payload = ReactionNotificationPayload {
            users: &users,
            siblings: &siblings,
            recent_updated_at: Some((1_700_000_100, 5)),
            reactable: ReactionNotificationReactable {
                id: 99,
                reactable_type: "Article",
                path: Some("/u/post"),
                title: Some("Post"),
                class_name: "Article",
            },
        };

        let user_sql = build_reaction_notification_upsert_sql(
            "User",
            7,
            Some(2),
            &payload,
            1_700_000_200,
            123_456,
        )
        .unwrap();
        assert!(user_sql.starts_with("INSERT INTO \"notifications\" (\"user_id\","));
        assert!(user_sql.contains("O''Connor"));
        assert!(user_sql.contains("ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\",\"action\") WHERE (action IS NOT NULL) DO UPDATE SET"));
        assert!(user_sql.contains("CASE WHEN 1 > CASE WHEN jsonb_typeof("));
        assert!(user_sql.ends_with(" RETURNING \"id\""));

        let org_sql = build_reaction_notification_upsert_sql(
            "Organization",
            8,
            None,
            &payload,
            1_700_000_200,
            0,
        )
        .unwrap();
        assert!(org_sql.starts_with("INSERT INTO \"notifications\" (\"organization_id\","));
        assert!(org_sql.contains("ON CONFLICT (\"organization_id\",\"notifiable_id\",\"notifiable_type\",\"action\") WHERE (action IS NOT NULL) DO UPDATE SET"));

        // Out-of-domain checks
        assert!(build_reaction_notification_upsert_sql(
            "Admin",
            7,
            None,
            &payload,
            1_700_000_200,
            0
        )
        .is_none());
        assert!(build_reaction_notification_upsert_sql(
            "User",
            0,
            None,
            &payload,
            1_700_000_200,
            0
        )
        .is_none());
        let empty_payload = ReactionNotificationPayload {
            siblings: &[],
            ..payload
        };
        assert!(serialize_reaction_notification_json(&empty_payload).is_none());
    }

    #[test]
    fn serializes_and_builds_comment_notification_bulk_upsert_sql() {
        let ancestors = [NotificationCommentAncestor {
            id: Some(50),
            title: Some("Parent comment"),
            path: Some("/alice/comment/1y"),
            ancestry: None,
            depth: Some(0),
            user_username: Some("alice"),
            user_name: Some("Alice"),
        }];
        let payload = CommentNotificationPayload {
            user: NotificationUserData {
                id: Some(20),
                name: Some("Bob"),
                username: Some("bob"),
                path: Some("/bob"),
                profile_image_90: Some("https://cdn.example.com/bob.png"),
                comments_count: Some(3),
                created_at: Some((1_700_000_000, 0)),
            },
            comment: NotificationCommentData {
                id: Some(51),
                path: Some("/bob/comment/1z"),
                processed_html: Some("<p>Hello & welcome</p>"),
                created_at: Some((1_700_000_500, 12)),
                updated_at: Some((1_700_000_500, 12)),
                ancestry: Some("50"),
                depth: Some(1),
                ancestors: &ancestors,
                commentable_id: Some(100),
                commentable_title: Some("My Post"),
                commentable_path: Some("/alice/my-post"),
                commentable_class_name: Some("Article"),
            },
        };

        let json = serialize_comment_notification_json(&payload).unwrap();
        assert!(json.contains("\"comment\":{\"id\":51,\"class\":{\"name\":\"Comment\"},\"path\":\"/bob/comment/1z\",\"processed_html\":\"\\u003cp\\u003eHello \\u0026 welcome\\u003c/p\\u003e\","));
        assert!(json.contains("\"ancestors\":[{\"id\":50,\"title\":\"Parent comment\",\"path\":\"/alice/comment/1y\",\"ancestry\":null,\"depth\":0,\"user\":{\"username\":\"alice\",\"name\":\"Alice\"}}]"));
        assert!(json.contains("\"commentable\":{\"id\":100,\"title\":\"My Post\",\"path\":\"/alice/my-post\",\"class\":{\"name\":\"Article\"}}}}"));

        let sql = build_comment_notification_bulk_upsert_sql(
            &[1, 2, 1],
            "Comment",
            Some(1),
            &payload,
            1_700_000_600,
            0,
            false,
        )
        .unwrap();
        assert!(sql.contains("FROM unnest(ARRAY[1,2]::bigint[]) AS u_id"));
        // Redelivered comment jobs must leave existing rows (and their retention age) untouched.
        assert!(sql.ends_with(
            "ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO NOTHING"
        ));
        assert!(!sql.contains("DO UPDATE"));
    }

    #[test]
    fn follower_notification_json_and_upsert_sql() {
        let users = [
            ReactionNotificationUser {
                id: Some(10),
                name: Some("Alice <Dev>"),
                username: Some("alice"),
                profile_image_90: Some("https://cdn.example.com/a.png"),
                comments_count: Some(3),
                created_at: Some((1_700_000_000, 12)),
            },
            ReactionNotificationUser {
                id: Some(11),
                name: Some("Bob O'Reilly"),
                username: Some("bob"),
                profile_image_90: Some("https://cdn.example.com/b.png"),
                comments_count: Some(0),
                created_at: Some((1_700_000_100, 0)),
            },
        ];

        let json = serialize_follower_notification_json(&users, 1, 2).unwrap();
        assert!(json.starts_with("{\"user\":{\"id\":11,\"class\":{\"name\":\"User\"},\"name\":\"Bob O'Reilly\",\"username\":\"bob\",\"path\":\"/bob\""));
        assert!(json.contains("\"aggregated_siblings\":[{\"id\":10,\"class\":{\"name\":\"User\"},\"name\":\"Alice \\u003cDev\\u003e\""));

        // External primary user (unfollowed case: sibling_count == 1, primary at index 1)
        let ext_json = serialize_follower_notification_json(&users, 1, 1).unwrap();
        assert!(ext_json.starts_with("{\"user\":{\"id\":11,"));
        assert!(!ext_json.contains("\"aggregated_siblings\":[{\"id\":11,"));
        assert!(ext_json.contains("\"aggregated_siblings\":[{\"id\":10,"));

        let sql = build_follower_notification_upsert_sql(
            "User",
            99,
            501,
            true,
            &users,
            0,
            2,
            1_700_000_600,
            500,
        )
        .unwrap();
        assert!(sql.starts_with("WITH payload AS (SELECT '"));
        assert!(sql.contains("Bob O''Reilly"));
        assert!(sql.contains("WHERE \"user_id\" = 99 AND \"action\" = 'Follow'"));
        assert!(sql.contains("\"read\" = TRUE"));
        assert!(sql.contains("FALSE AS _inserted"));
        assert!(sql.contains("TRUE AS _inserted"));

        // Organization receiver
        let org_sql = build_follower_notification_upsert_sql(
            "Organization",
            77,
            502,
            false,
            &users,
            0,
            1,
            1_700_000_600,
            0,
        )
        .unwrap();
        assert!(org_sql.contains("WHERE \"organization_id\" = 77 AND \"action\" = 'Follow'"));
        assert!(org_sql.contains("\"read\" = FALSE"));

        // Out-of-domain guards
        assert!(serialize_follower_notification_json(&users, 0, 0).is_none());
        assert!(serialize_follower_notification_json(&users, 2, 2).is_none());
        assert!(serialize_follower_notification_json(&users, 0, 3).is_none());
        assert!(build_follower_notification_upsert_sql(
            "Tag",
            99,
            501,
            false,
            &users,
            0,
            1,
            1_700_000_600,
            0,
        )
        .is_none());
        assert!(build_follower_notification_upsert_sql(
            "User",
            0,
            501,
            false,
            &users,
            0,
            1,
            1_700_000_600,
            0,
        )
        .is_none());
    }

    #[test]
    fn mention_notification_insert_sql_for_article_and_comment() {
        let mut article_payload = sample_payload();
        article_payload.organization = None;

        let sql = build_article_mention_notification_insert_sql(
            77,
            888,
            Some(2),
            &article_payload,
            1_700_000_600,
            0,
        )
        .unwrap();
        assert!(sql.contains("FROM unnest(ARRAY[77]::bigint[]) AS u_id"));
        assert!(sql.contains("888, 'Mention', 2, NULL,"));
        assert!(sql.ends_with(
            "ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO NOTHING RETURNING \"id\""
        ));

        // Rejects article payload with organization attached
        let with_org = sample_payload();
        assert!(build_article_mention_notification_insert_sql(
            77,
            888,
            Some(2),
            &with_org,
            1_700_000_600,
            0,
        )
        .is_none());

        let comment_payload = CommentNotificationPayload {
            user: article_payload.user,
            comment: NotificationCommentData {
                id: Some(51),
                path: Some("/ada/comment/1z"),
                processed_html: Some("<p>@bob hi</p>"),
                created_at: Some((1_700_000_500, 0)),
                updated_at: Some((1_700_000_500, 0)),
                ancestry: None,
                depth: Some(0),
                ancestors: &[],
                commentable_id: Some(100),
                commentable_title: Some("Post"),
                commentable_path: Some("/ada/post"),
                commentable_class_name: Some("Article"),
            },
        };
        let comment_sql = build_comment_mention_notification_insert_sql(
            77,
            889,
            None,
            &comment_payload,
            1_700_000_600,
            0,
        )
        .unwrap();
        assert!(comment_sql.contains("889, 'Mention', NULL, NULL,"));
        assert!(comment_sql.ends_with("DO NOTHING RETURNING \"id\""));
    }

    #[test]
    fn milestone_notification_json_and_insert_sql() {
        let p = sample_payload();
        let json = serialize_milestone_notification_json(&p.article, "k2Da0UzLj9aQP").unwrap();
        assert!(json.starts_with("{\"article\":{\"id\":9001,"));
        assert!(json.ends_with(",\"gif_id\":\"k2Da0UzLj9aQP\"}"));

        // User-only milestone
        let single_sql = build_milestone_notification_insert_sql(
            42,
            None,
            "Milestone::View::2048",
            &p.article,
            "gifA",
            None,
            1_700_000_600,
            123,
        )
        .unwrap();
        assert!(single_sql.contains("VALUES (42,NULL,9001,'Article','Milestone::View::2048',"));
        assert!(!single_sql.contains(",(NULL,"));
        assert!(single_sql.ends_with(" ON CONFLICT DO NOTHING RETURNING \"id\""));

        // User + organization milestone in a single INSERT
        let dual_sql = build_milestone_notification_insert_sql(
            42,
            Some(99),
            "Milestone::Reaction::64",
            &p.article,
            "gifA",
            Some("gifB"),
            1_700_000_600,
            123,
        )
        .unwrap();
        assert!(dual_sql.contains("VALUES (42,NULL,9001,'Article','Milestone::Reaction::64',"));
        assert!(dual_sql.contains(",(NULL,99,9001,'Article','Milestone::Reaction::64',"));
        assert!(dual_sql.contains("\"gif_id\":\"gifA\""));
        assert!(dual_sql.contains("\"gif_id\":\"gifB\""));
        assert!(dual_sql.ends_with(" ON CONFLICT DO NOTHING RETURNING \"id\""));

        // Out-of-domain guards
        assert!(build_milestone_notification_insert_sql(
            42,
            Some(99),
            "Milestone::Reaction::64",
            &p.article,
            "gifA",
            None,
            1_700_000_600,
            0,
        )
        .is_none());
        assert!(build_milestone_notification_insert_sql(
            42,
            None,
            "   ",
            &p.article,
            "gifA",
            None,
            1_700_000_600,
            0,
        )
        .is_none());
    }

    #[test]
    fn badge_achievement_notification_json_and_insert_sql() {
        let p = sample_payload();
        let payload = BadgeAchievementNotificationPayload {
            user: p.user,
            badge_id: Some(7),
            rewarding_context_message: Some("Great <work> & 'dedication'!"),
            badge_title: Some("4-Week Streak"),
            badge_description: Some("Posted 4 weeks in a row"),
            badge_image_url: Some("https://cdn.example.com/badge.png"),
            credits_awarded: Some(5),
        };

        let json = serialize_badge_achievement_notification_json(&payload).unwrap();
        assert!(json.contains("\"badge_achievement\":{\"badge_id\":7,\"rewarding_context_message\":\"Great \\u003cwork\\u003e \\u0026 'dedication'!\",\"badge\":{\"title\":\"4-Week Streak\",\"description\":\"Posted 4 weeks in a row\",\"badge_image_url\":\"https://cdn.example.com/badge.png\",\"credits_awarded\":5}}}"));

        let sql =
            build_badge_achievement_notification_insert_sql(42, 1234, &payload, 1_700_000_600, 999)
                .unwrap();
        assert!(sql.contains("VALUES (42,1234,'BadgeAchievement',NULL,'"));
        assert!(sql.contains("''dedication''!"));
        assert!(sql.contains("ON CONFLICT (\"user_id\",\"notifiable_id\",\"notifiable_type\") WHERE (action IS NULL) DO NOTHING RETURNING "));

        // Out-of-domain guards
        assert!(build_badge_achievement_notification_insert_sql(
            0,
            1234,
            &payload,
            1_700_000_600,
            0,
        )
        .is_none());
    }
}
