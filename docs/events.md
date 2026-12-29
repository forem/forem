# Forem Events: Architecture, Operations, Best Practices & Programmatic API Guide

This document is the source of truth for how Forem's Events system (`Event`, `EventMembership`, `EventSignup`, Event-owned `Page`s, and Event-owned broadcast `Billboard`s) works end-to-end: data model, multi-level event hierarchies (DAGs), live hero schedule resolution, livestreams and automated site-wide broadcast billboards, custom pages and sandboxed HTML embeds, signups and reminder notifications, homepage sidebar elevation, operational best practices, fine-grained resource-admin sub-permissions, and programmatic REST API access.

---

## Table of Contents

1. [Core Concepts & Data Model](#1-core-concepts--data-model)
   - [Core Enums & Attributes](#core-enums--attributes)
   - [Structured Metadata (`data` JSONB Keys)](#structured-metadata-data-jsonb-keys)
   - [Visual Branding & Media Assets](#visual-branding--media-assets)
   - [Automatic Processing & Cache Invalidation on Save](#automatic-processing--cache-invalidation-on-save)
2. [Event Hierarchy & Sub-Event Schedule (`EventMembership` DAG)](#2-event-hierarchy--sub-event-schedule-eventmembership-dag)
   - [Hierarchy Architecture & Concurrency Safeguards](#hierarchy-architecture--concurrency-safeguards)
   - [Sub-Event Schedule & Live Hero Resolution](#sub-event-schedule--live-hero-resolution)
   - [Directory Visibility & Sibling Navigation](#directory-visibility--sibling-navigation)
3. [Public Discovery, Calendar, Sidebar Elevation & Embeds](#3-public-discovery-calendar-sidebar-elevation--embeds)
   - [Public Routes & View Templates](#public-routes--view-templates)
   - [Community Calendar (`/calendar`)](#community-calendar-calendar)
   - [Homepage Sidebar Elevation (`Events::UpcomingSidebarEvents`)](#homepage-sidebar-elevation-eventsupcomingsidebarevents)
   - [Liquid Tag & Unified Embed (`{% event %}`)](#liquid-tag--unified-embed--event-)
4. [Livestreams, Broadcast Billboards & Replay Lifecycle](#4-livestreams-broadcast-billboards--replay-lifecycle)
   - [Stream URL Normalization & Ended-Replay Behavior](#stream-url-normalization--ended-replay-behavior)
   - [Auto-Generated Broadcast Billboards & Delivery Overrides](#auto-generated-broadcast-billboards--delivery-overrides)
   - [Manual Broadcast Termination (`manual_broadcast_end`)](#manual-broadcast-termination-manual_broadcast_end)
5. [Custom Event Pages, Showcase (`readme`), Sandboxed Embeds & Legacy Delegation](#5-custom-event-pages-showcase-readme-sandboxed-embeds--legacy-delegation)
   - [Markdown Tabs & Showcase (`readme`) Page](#markdown-tabs--showcase-readme-page)
   - [Sandboxed HTML Embed Pages (`embed_html`)](#sandboxed-html-embed-pages-embed_html)
   - [Concurrent Slug Safety & Cache Purging](#concurrent-slug-safety--cache-purging)
   - [Legacy Page Delegation (`delegate_to_page`)](#legacy-page-delegation-delegate_to_page)
6. [Signups, Reminder Notifications, Challenges & Event-Tagged Articles](#6-signups-reminder-notifications-challenges--event-tagged-articles)
   - [Signups & Client-Side Hydration](#signups--client-side-hydration)
   - [Automated Reminder Notifications (`Events::SendNotificationsWorker`)](#automated-reminder-notifications-eventssendnotificationsworker)
   - [Challenges, Auto-Follow Tags & Activity Tracking](#challenges-auto-follow-tags--activity-tracking)
   - [Challenge Schedule Push](#challenge-schedule-push)
   - [Event-Tagged Articles (`allow_articles`)](#event-tagged-articles-allow_articles)
7. [Best Practices & Operational Playbooks](#7-best-practices--operational-playbooks)
   - [Nest Livestreams Inside a Main Parent Event](#nest-livestreams-inside-a-main-parent-event)
   - [Broadcast Config & Homepage Elevation Discipline](#broadcast-config--homepage-elevation-discipline)
   - [Slug Taxonomy, Media Sizing, Time Zones & Agent Context](#slug-taxonomy-media-sizing-time-zones--agent-context)
   - [Delegation Recipes with Restricted Sub-Permissions](#delegation-recipes-with-restricted-sub-permissions)
   - [Pre-Flight QA & Live Operations Checklist](#pre-flight-qa--live-operations-checklist)
8. [Permissions & Fine-Grained Sub-Permissions (`EventPolicy`)](#8-permissions--fine-grained-sub-permissions-eventpolicy)
9. [Programmatic Access (REST API — V1 & V0)](#9-programmatic-access-rest-api--v1--v0)
   - [Authentication, Versioning & Audit Logging](#authentication-versioning--audit-logging)
   - [Events API (`/api/events`)](#events-api-apievents)
   - [Event Memberships API (`/api/events/:event_id/memberships`)](#event-memberships-api-apieventsevent_idmemberships)
   - [Event Pages API (`/api/events/:event_id/pages`)](#event-pages-api-apieventsevent_idpages)
   - [End-to-End Programmatic Workflow (`curl`)](#end-to-end-programmatic-workflow-curl)
10. [Key Source Files](#10-key-source-files)

---

## 1. Core Concepts & Data Model

Events are Forem's first-class primitive for community gatherings, conferences, meetups, livestreams, site takeovers, and writing/coding challenges (`app/models/event.rb`, backed by the `events` table).

An `Event` sits at the center of five closely integrated subsystems:

- **Hierarchy (`EventMembership`, table `event_memberships`)**: Many-to-many directed acyclic graph (DAG) connecting parent events (such as a conference or multi-day series) to ordered, optionally featured sub-events (such as keynotes, workshops, livestreams, or sub-challenges).
- **Custom & Embed Pages (`Page`, `pages.event_id`)**: Owned Markdown tabs, an optional `readme` Showcase landing view, and sandboxed `embed_html` interactive widgets scoped to the event's slug prefix.
- **Broadcast Billboards (`Billboard`, `display_ads.event_id`)**: Automatically generated and scheduled `feed_first` and `post_fixed_bottom` billboards for `live_stream` and `takeover` events configured to broadcast.
- **Attendee Signups (`EventSignup`, table `event_signups`)**: Member RSVPs / challenge registrations with automated 1-day and 1-hour on-site reminder notifications, challenge tag auto-following, and CDP activity tracking.
- **Event Articles (`Article`, `articles.event_id`)**: Community posts explicitly associated with an event when `allow_articles: true`.

### Core Enums & Attributes

| Attribute | Values / Type | Default | Notes |
| --- | --- | --- | --- |
| `title` | `string` (required) | — | Public display title used across pages, cards, calendar, sidebar, and generated billboards. |
| `event_name_slug` | `string` (required) | — | Lowercase alphanumeric + dashes (`/\A[a-z0-9-]+\z/`). Root series/brand slug (e.g. `aie-europe`). |
| `event_variation_slug` | `string` (required) | — | Lowercase alphanumeric + dashes; unique scoped to `event_name_slug` (case-insensitive). Edition or session identifier (e.g. `2027`, `opening-keynote`). Canonical URL: `/events/:event_name_slug/:event_variation_slug`. |
| `type_of` | `live_stream`, `takeover`, `other`, `challenge`, `meetup`, `conference` | `live_stream` | Drives public layout template, format pill fallback, signup copy, directory landing pages (`/meetups`, `/conferences`), broadcast billboard generator, and challenge entry matching. |
| `start_time`, `end_time` | `datetime` (required, UTC) | — | `end_time` must be `>= start_time`. Drives `upcoming?`, `live?`, and `ended?` states, broadcast billboard activation windows, calendar spans, and reminder notifications. |
| `published` | `boolean` | `false` | When `false`, the event (and its owned pages, hierarchy edges, and API records) are hidden from public visitors and non-admin API callers. |
| `description` | `text` | `nil` | Short summary used for social meta tags, cards, sidebar items, billboards, and fallback page body when `body_markdown` is blank. |
| `body_markdown` / `processed_html` | `text` | `nil` | Optional full Markdown + Liquid body rendered via `ContentRenderer` on save. Stripped from public `Event#serializable_hash` API payloads; returned on single-event API responses to authenticated Event admins. |
| `full_details` | `text` | `nil` | Comprehensive raw text context (schedule, rules, bios, FAQs) exposed **only via the API** for AI agents and integrations — never rendered on public HTML pages. |
| `primary_stream_url` | `string` | `nil` | Validated HTTPS URL for `youtube.com`, `youtu.be`, `twitch.tv`, `player.twitch.tv`, or `streamyard.com`. Normalized to embed format on save. |
| `broadcast_config` | `no_broadcast`, `tagged_broadcast`, `global_broadcast` | `no_broadcast` | Controls automatic billboard generation and site-wide delivery overrides for `live_stream` and `takeover` events. |
| `manual_broadcast_end` / `broadcast_ended_at` | `boolean` / `datetime` | `false` / `nil` | Keeps broadcast billboards active past `end_time` until an admin explicitly triggers `end_broadcast`. |
| `elevated` | `boolean` | `false` | Opts a published upcoming/live event into the homepage right-sidebar **Upcoming Events** card (when `:elevated_events_sidebar` is enabled). |
| `priority_elevation` | `boolean` | `false` | Sorts the event ahead of standard elevated events in the homepage sidebar. Enabling `priority_elevation` automatically sets `elevated: true`; disabling `elevated` clears `priority_elevation`. |
| `allow_articles` | `boolean` | `false` | Enables members to tag posts with `article.event_id` while the event is published and live (Event admins can tag anytime). Event articles display publicly once `started?` is true. |
| `tag_list` / `tags_array` / `cached_tag_list` | `acts_as_taggable_on` | `[]` | Comma-separated tags synced to `tags_array` (GIN-indexed). First tag powers the related community articles section; all tags drive `tagged_broadcast` targeting and `Event.challenges_entered_by`. |
| `organization_id` / `user_id` | `bigint` | `nil` | Optional host `Organization` (preferred for conferences/partner events; also used as `ContentRenderer` `source` for Markdown/Liquid) and creator `User`. |
| `bg_color_hex` | `string` | `nil` | 6-digit hex (`#RRGGBB`). Falls back to the first supported tag's `bg_color_hex` on validation, or deterministically selects from `Event::DEFAULT_HEX_COLORS`. |
| `page_id` / `delegate_to_page` | `bigint` / `boolean` | `nil` / `false` | Legacy escape hatch that redirects `/events/:name/:var` to an arbitrary Forem `Page` (`page` must be present if `delegate_to_page?`). Prefer owned Event Pages for new events. |

### Structured Metadata (`data` JSONB Keys)

The `events.data` JSONB column stores optional display, stream, and challenge settings:

| Key | Purpose |
| --- | --- |
| `time_zone` | IANA time zone name (e.g. `America/Los_Angeles`, `Europe/London`). Used by `Event#time_zone` to group multi-day sub-event schedules by local event day and render fallback schedule times; falls back to `Time.zone`. |
| `location` | Human-readable venue or location string (e.g. `"ExCeL London, UK"` or `"Online Worldwide"`). Defaults to `"Everywhere, Worldwide"` in `location_display`. |
| `format` | Custom format badge override (e.g. `"HYBRID"`, `"IN-PERSON"`, `"DIGITAL"`). Uppercased in `format_pill_label`; falls back to `type_of` label. |
| `registration_url` | External registration or ticket link in the event overview and in the sidebar on custom gathering pages. It takes precedence over `website_url`. |
| `website_url` | External official event website link. |
| `banner_image_url` | External HTTPS fallback URL for the wide page banner when no `banner_image` file is uploaded (sanitized via `safe_event_url` in views). |
| `chat_url` | Live chat iframe URL (auto-populated for YouTube and Twitch on save, or customizable). Automatically stripped on save and suppressed in views when a YouTube stream has ended. |
| `auto_follow_tag_names` | Comma-separated tag names that users automatically follow when signing up for a `challenge` event (falls back to the event's first tag if blank). |

### Visual Branding & Media Assets

Events intentionally separate **wide page banners** from **social / card images** so neither gets awkwardly cropped:

| Asset | Uploader & Dimensions | Where It Renders | Removal / Fallback |
| --- | --- | --- | --- |
| `banner_image` | `EventBannerImageUploader` (max 25 MB, `:banner` version `1600×320`, 5:1) | Full-width event page hero banner (`Event#banner_image_url` returns full-resolution upload URL, or `data["banner_image_url"]` fallback) | Clear with `remove_banner_image: true`. Views can optionally fall back to `cover_image` on stream backdrops. |
| `cover_image` | `EventCoverImageUploader` (max 25 MB, `:social` version `1200×630`, 1.91:1) | OpenGraph `og:image` (`social_image_url`), event directory cards (`event_card_image_url`), and homepage sidebar cards | Clear with `remove_cover_image: true`. `social_image_url` falls back to `Settings::General.main_social_image`. |

### Automatic Processing & Cache Invalidation on Save

Every `Event` create, update, or destroy executes a coordinated pipeline:

1. **Defaults & Flag Sync (`before_validation`)**: `set_default_bg_color_hex` inherits the first supported tag's brand color if `bg_color_hex` is blank; `sync_elevation_flags` keeps `priority_elevation` and `elevated` consistent.
2. **Stream & Markdown Processing (`before_save`)**: `format_stream_urls` normalizes YouTube/Twitch/Streamyard URLs and chat embeds; `evaluate_markdown` compiles `body_markdown` → `processed_html` via `ContentRenderer`; `Taggable#sync_tags_array` keeps `tags_array` synced.
3. **Owned Page Slug Sync (`validate` + `after_update`)**: Renaming `event_name_slug` or `event_variation_slug` pre-validates (`validate_owned_page_slug_sync`) and transactionally rewrites (`sync_owned_page_slugs`) every owned `Page`'s slug prefix so event tabs and embeds never break.
4. **Broadcast Billboards (`after_commit`)**: `ensure_broadcast_billboards_and_workers` upserts `feed_first` and `post_fixed_bottom` billboards for broadcasting `live_stream` and `takeover` events.
5. **Cache & Edge-Cache Purging (`after_commit`)**:
   - Deletes `Rails.cache` key `upcoming_elevated_events`.
   - Clears `Event.active_broadcast_events` in `RequestStore` and `MemoryFirstCache`.
   - Enqueues `EdgeCache::PurgeByKeyWorker` for the event's `record_key` plus fallback paths for its current path, previous path (if renamed), all owned markdown/embed page paths, and every parent event's hierarchy edge cache (`parent_events.find_each(&:purge_hierarchy_edge_cache!)`).

---

## 2. Event Hierarchy & Sub-Event Schedule (`EventMembership` DAG)

Events support arbitrary **many-to-many parent/child relationships** through `EventMembership` (`parent_event_id`, `child_event_id`, `position`, `role`, `featured`). A conference can contain multiple tracks, days, workshops, challenges, and livestreams — and a single sub-event (such as a cross-posted keynote or joint workshop) can belong to more than one parent event.

```mermaid
flowchart TD
  P["Parent Event\n(e.g. Conference / Series)\n/events/aie-europe/2027"]
  M1["EventMembership\nposition: 0 · role: 'Main Stage'\nfeatured: true"]
  M2["EventMembership\nposition: 1 · role: 'Workshop Track'\nfeatured: false"]
  M3["EventMembership\nposition: 2 · role: 'Challenge'\nfeatured: false"]
  C1["Child Event (live_stream)\nOpening Keynote · LIVE NOW"]
  C2["Child Event (live_stream)\nHands-on Agents Workshop · Upcoming"]
  C3["Child Event (challenge)\nConference Hackathon · Active"]

  P --> M1 --> C1
  P --> M2 --> C2
  P --> M3 --> C3

  C1 --> S["Events::SubEventSchedule\nhero_state: :live → Promotes C1 into Parent Hero Stage"]
  C2 --> S
  C3 --> S
```

### Hierarchy Architecture & Concurrency Safeguards

`EventMembership` enforces graph integrity at both the database and application layers:

- **No self-references**: Database check constraint `event_memberships_no_self_reference` (`parent_event_id <> child_event_id`) + model validation.
- **No duplicate edges**: Unique index on `(parent_event_id, child_event_id)`.
- **Cycle prevention & bounded depth (`MAX_DEPTH = 5`)**: Recursive CTE queries (`EventMembership.ancestor_depths_for` and `descendant_depths_for`) reject any edge that would introduce a cycle or push total path depth beyond 5 levels.
- **Serialized DAG writes**: `EventMembership.acquire_hierarchy_write_lock!` acquires a transaction-scoped Postgres advisory lock (`pg_advisory_xact_lock(2_147_483_001)`) so two concurrent requests cannot interleave and create a cycle.
- **Atomic parent/child synchronization (`Events::SyncMemberships.sync_both`)**: Accepts `parent_event_ids`, `sub_event_ids`, or `sub_event_memberships` (`[{ child_event_id, position, role, featured }]`) in a single savepoint transaction. Obsolete edges are removed *before* inserting new edges so even valid parent/child direction reversals succeed atomically, and any error rolls back both the `Event` and its memberships.
- **Bounded Admin Tree Rendering (`Events::HierarchyTree`)**: The `/admin/content_manager/events` tree view groups roots, batch-loads descendants up to `MAX_DEPTH` in O(depth) queries, expands each shared diamond-DAG node at most once, and enforces a hard `MAX_EXPANDED_NODES = 500` budget (collapsing additional shared subtrees with a link to the parent's hierarchy panel).

### Sub-Event Schedule & Live Hero Resolution

`Events::SubEventSchedule` partitions a parent event's visible `child_event_memberships` into `live_memberships`, `upcoming_memberships`, and `past_memberships` at timestamp `at` (default `Time.current`):

1. **`hero_state`**:
   - `:live` when at least one child sub-event is currently live (`start_time <= at && end_time >= at`).
   - `:upcoming` when none are live and at least one is upcoming (`start_time > at`).
   - `:past` when all sub-events have ended (`end_time < at`).
   - `:empty` when the parent has no visible sub-events.
2. **Hero selection (`hero_membership`)**: Picks `live_memberships.first || upcoming_memberships.first`:
   - **Live sorting tuple** (highest priority first):
     1. `membership.featured?` (`true` beats `false`)
     2. `child.primary_stream_url.present?` (playable stream beats non-stream)
     3. `child.live_stream?` (`live_stream` type beats other types)
     4. `membership.position` (ascending)
     5. `child.start_time` (ascending), then `membership.id`
   - **Upcoming sorting tuple**: `[child.start_time, featured? ? 0 : 1, membership.position, membership.id]`.
   - **Past sorting tuple**: `[child.start_time, membership.position, membership.id]`.
3. **Hero rendering (`app/views/events/_sub_events_hero.html.erb`)**: When `hero_state == :live` and `hero_event.primary_stream_url` is present, the parent event page embeds the live sub-event's muted autoplaying stream player right at the top of the parent page with a CTA to open the dedicated sub-event page (with full chat), plus a switcher bar for `other_live_memberships`.
4. **Multi-day grouping**: `upcoming_by_day` and `past_by_day` group sessions by local date in the parent event's `time_zone` (`data["time_zone"]`).

### Directory Visibility & Sibling Navigation

- **Draft filtering**: Public visitors only see published sub-events and published parent events. Global admins on the public view (`@include_draft_hierarchy`) and Event admins via API (`include_drafts: true`) can inspect draft sub-events.
- **Automatic directory folding (`Event.top_level_active_published`)** — The unfiltered `/events` list groups a session under its parent while at least one published parent is still active (`parent_event.end_time >= now`). A parent with a live session appears once under **Live now**. Filtering by type, visiting `/meetups` or `/conferences`, or browsing `/calendar` shows individual sessions with their parent context.
- **Sibling sessions**: When viewing a sub-event page, `EventsController#load_sibling_sessions` loads up to `4` (`SIBLING_SESSIONS_LIMIT`) other live or upcoming sessions from its primary parent event, plus a top parent context bar (`_parent_context_bar.html.erb`) linking back to the main event.

---

## 3. Public Discovery, Calendar, Sidebar Elevation & Embeds

### Public Routes & View Templates

| Route | Controller & Action | Rendering Behavior |
| --- | --- | --- |
| `GET /events` | `EventsController#index` | Active (`end_time >= now`) top-level published events (`top_level_active_published`), or all active events of a specific `type_of` when `?type_of=...` is passed. Shows sub-event counts and live badges. |
| `GET /meetups`, `GET /conferences` | `EventsController#meetups`, `#conferences` | Dedicated type landing pages (`landing.html.erb`) showing active events on page 1 plus paginated past archive (`12` per page, `PAST_LANDING_LIMIT = 12`). |
| `GET /calendar` | `CalendarController#index` | Interactive month grid + date-range agenda across all published events (including sub-events, with parent context links). |
| `GET /events/:event_name_slug/:event_variation_slug` | `EventsController#show` | Redirects if `delegate_to_page?`; renders the `readme` Showcase page if present (unless `?mode=overview`); otherwise renders `challenge.html.erb` (`challenge`), `gathering.html.erb` (`meetup`/`conference`), or `show.html.erb` (`live_stream`/`takeover`/`other`). Falls back to a standalone `Page` with slug `events/:name/:var` if no `Event` exists. |
| `GET /events/:event_name_slug/:event_variation_slug/p/:page_suffix` | `EventsController#show` | Renders a custom Markdown tab (`page.html.erb`) with the event's navigation tabs and surrogate-key edge caching. |
| `GET /events/:event_name_slug/:event_variation_slug/embed/:slug_suffix?mode=embed` | `OrganizationEmbedsController#show` | Serves a sandboxed `embed_html` iframe document (no cookies, strict CSP sandbox, `Sec-Fetch-Dest: iframe`). |
| `GET/POST/DELETE /events/:name/:var/signup[_status]` | `EventSignupsController` | Uncached (`no-store`) signup status probe and RSVP toggle (`HTML` and `JSON`). |

### Community Calendar (`/calendar`)

Switching between **List** and **Calendar** keeps the event type. The list offers shortcuts for today, this weekend and the next seven days. In the calendar, choose a day, drag across dates with a mouse or pen, or enter a date range. Changing the type or paging through months keeps the selected range.

`CalendarController#index` accepts `month=YYYY-MM`, `start=YYYY-MM-DD`, `end=YYYY-MM-DD`, `type_of`, and `page` (`12` events/page):

- Multi-day events dot every day they span inside the visible Sunday–Saturday month grid.
- Uses a single combined `grid_event_time_spans` query (and skips Kaminari's `SELECT COUNT(*)` when the selected range fits inside the grid or returns fewer than 12 rows on page 1) to stay fast at scale.
- Displays parent-event links next to child sessions so users scanning the calendar can jump straight to either a single session or its parent conference.

### Homepage Sidebar Elevation (`Events::UpcomingSidebarEvents`)

When the `:elevated_events_sidebar` Flipper flag is enabled, the homepage right sidebar renders `app/views/sidebars/_upcoming_events.html.erb`:

- **Caching**: Queries `Event.published.elevated.where("end_time >= ?", now)` into `Rails.cache` under key `upcoming_elevated_events` (`CACHE_TTL = 5.minutes`), immediately busted on any `Event` create/update/destroy.
- **Ranking order**:
  1. Currently **live** `live_stream` events with an embeddable `primary_stream_url` (`youtube.com`, `youtu.be`, `youtube-nocookie.com`, `twitch.tv`, `streamyard.com`) — the top one renders as an inline live video player right in the sidebar (`featured_live_stream`)!
  2. Events with `priority_elevation: true`
  3. Earliest `start_time`, then `id`
- **Display cap & visual compaction**: Takes the top `5` (`LIMIT = 5`) ranked events and displays them chronologically (keeping `featured_live_stream` pinned first). If more than 5 elevated events exist (`has_more: true`), cover/banner thumbnails are automatically hidden to keep the sidebar compact and a **View all events →** footer link appears.

### Liquid Tag & Unified Embed (`{% event %}`)

Authors, admins, and billboards can embed rich event cards anywhere Markdown/Liquid is supported:

```liquid
{% event 42 %}
{% event aie-europe/2027 %}
{% event /events/aie-europe/2027 %}
{% embed https://dev.to/events/aie-europe/2027 %}
```

- `EventTag` only resolves **published** events (drafts raise `Event not found`).
- Renders `app/views/liquids/_event.html.erb` containing a `[data-event-signup-button="true"]` button.
- `eventSignupButtonsLoader.js` and `eventSignupButtons.js` hydrate signup state asynchronously via `GET /events/:name/:var/signup_status` (preserving Fastly edge caching on the enclosing article or billboard) and transparently traverse open **Billboard Shadow DOM** roots so event signup buttons work inside `isolate_content: true` billboards as well.

---

## 4. Livestreams, Broadcast Billboards & Replay Lifecycle

```mermaid
flowchart LR
  U["Upcoming\n(now < start_time)"] -->|"Countdown overlay\n(or ?state=forced_live)"| L["Live Window\nstart_time - 15m .. end_time - 5m\n(or manual_broadcast_end)"]
  L -->|"ManageBroadcastBillboardsWorker\nevery 5 min (*/5 * * * *)"| BB["Event Billboards\napproved: true (feed_first +\npost_fixed_bottom persistent)"]
  BB -->|"FilteredAdsQuery override\n+ 100% delivery rate"| SITE["Site-Wide / Tagged Delivery\n(global_broadcast or tagged_broadcast)"]
  L -->|"end_time passes OR\nPATCH end_broadcast"| E["Ended / Replay\nBillboards disabled\nautoplay=0 · YT live chat removed"]
```

### Stream URL Normalization & Ended-Replay Behavior

`Event#format_stream_urls` (`before_save`) automatically normalizes pasted URLs from three supported providers:

| Provider | Accepted Inputs | Normalized `primary_stream_url` | Auto-Populated `data["chat_url"]` |
| --- | --- | --- | --- |
| **YouTube** | `watch?v=`, `youtu.be/`, `/embed/`, `/live/`, `/v/`, `/shorts/`, or bare 11-char ID | `https://www.youtube.com/embed/<id>?autoplay=1` (or `?autoplay=0` if `ended?`) | `https://www.youtube.com/live_chat?v=<id>&embed_domain=<app_domain>` (deleted if `ended?`) |
| **Twitch** | `twitch.tv/<channel>` or `player.twitch.tv/?channel=<channel>` | `https://player.twitch.tv/?channel=<channel>&parent=<app_domain>` | `https://www.twitch.tv/embed/<channel>/chat?parent=<app_domain>` |
| **Streamyard** | `streamyard.com/.../<id>` | `https://streamyard.com/e/<id>` | *(none — optional manual override)* |

**Runtime safeguards in `_stream_player.html.erb` & `_sub_events_hero.html.erb`:**
- **Ended YouTube replays**: `Event#stream_embed_url` flips `autoplay=1` → `autoplay=0` once `ended?(at)` is true (unless `?state=forced_live` is active), and `_stream_player.html.erb` suppresses stale YouTube `live_chat` iframes after the event ends.
- **Twitch multi-domain `parent` patching**: Client-side script inspects `window.location.hostname` (and `window.location.ancestorOrigins`) and dynamically aligns Twitch's `parent=` query parameter so embeds work seamlessly across subforems and organization custom domains.
- **Theater mode & countdown**: Upcoming streams show a backdrop card with live days/hours/minutes/seconds countdown tiles and automatically swap into the player at `start_time`. Append `?state=forced_live` to any event page URL to QA the live player layout before `start_time`.

### Auto-Generated Broadcast Billboards & Delivery Overrides

When an `Event` has `type_of` of `live_stream` or `takeover` and `broadcast_config` is `tagged_broadcast` or `global_broadcast` (see also the [Billboards Guide](billboards.md) for general placement and caching mechanics):

1. **Creation/Update (`Event#ensure_broadcast_billboards_and_workers`)**:
   - Generates (or updates) two event-owned `Billboard` rows (`display_ads.event_id = event.id`, `render_mode: "raw"`, `template: "authorship_box"`, `published: true`, `approved: false` on create):
     - `placement_area: "feed_first"` — home feed stream/takeover hero card (`Events::Billboards::LiveStream#feed_html` or `Takeover#feed_html`).
     - `placement_area: "post_fixed_bottom"` — fixed bottom drawer (`post_html`); for `live_stream`, also sets `special_behavior: "persistent"` and `minimized_body_markdown` (`minimized_post_html`) so dismissing or navigating minimizes the stream into a compact sidebar pill.
2. **Scheduled Activation & Teardown (`Events::ManageBroadcastBillboardsWorker`, cron `*/5 * * * *`)**:
   - **Active approval window**: `Event.published.where.not(broadcast_config: :no_broadcast)` where `start_time <= now + 15.minutes` AND (`end_time >= now + 5.minutes` — i.e., `now` is between `start_time - 15m` and `end_time - 5m` — OR `manual_broadcast_end = true AND broadcast_ended_at IS NULL`).
   - **Step 1 (Activate)**: Approves (`approved: true`) all unapproved billboards owned by active events and purges each billboard's edge cache + `main_app_home_page` (`/`).
   - **Step 2 (Teardown)**: Keeps upcoming events (`start_time > now + 15.minutes`) untouched so pre-generated billboards stay ready, and disables (`approved: false, published: false`) all billboards belonging to ended or unpublished events.
3. **Billboard Delivery Overrides during Active Broadcasts**:
   - `Event.active_broadcast_events` queries published non-`no_broadcast` events with `start_time <= 15.minutes.from_now AND end_time >= 5.minutes.ago`, cached in `RequestStore` + `MemoryFirstCache` (15s memory TTL / 30s Redis TTL) and busted on event commits.
   - `BillboardPlacementAreaConfig.delivery_rate_for` automatically overrides `feed_first` and `post_fixed_bottom` to **`100%`** whenever `Event.active_broadcast_events.any?`.
   - `Billboards::FilteredAdsQuery#apply_event_broadcast_overrides!` scopes `feed_first` and `post_fixed_bottom` exclusively to matching active broadcast event billboards (`global_broadcast` matches all requests; `tagged_broadcast` matches when the event's `tags_array` intersects the current article's tags or signed-in user's followed tags). On all other requests/placements, `where(event_id: nil)` prevents event-owned billboards from leaking into standard rotation.
4. **Security coupling with `BillboardPolicy`**: Because `ManageBroadcastBillboardsWorker` approves event-owned billboards automatically when a broadcast begins, `BillboardPolicy` treats any billboard with `event_id.present?` as already approved (requiring `modify_approved` to edit/delete in the Billboard subsystem), and `EventPolicy` requires the `broadcast` sub-permission to configure or modify any event with an active `broadcast_config`.

### Manual Broadcast Termination (`manual_broadcast_end`)

For livestreams that may run over schedule, set `manual_broadcast_end: true`. `ManageBroadcastBillboardsWorker` keeps the event's billboards approved past `end_time - 5m` (note: if a broadcast runs more than 5 minutes past `end_time`, also extend `end_time` so `Event.active_broadcast_events` continues including it in the `100%` delivery-rate override and `FilteredAdsQuery` scope). Once the stream finishes, an admin with `broadcast` permission clicks **End Broadcast** on `/admin/content_manager/events/:id` (or calls `PATCH /api/events/:id/end_broadcast`), which stamps `broadcast_ended_at = Time.current` and immediately enqueues `Events::ManageBroadcastBillboardsWorker.perform_async`.

---

## 5. Custom Event Pages, Showcase (`readme`), Sandboxed Embeds & Legacy Delegation

Events own first-class `Page` records (`event.pages`, foreign key `pages.event_id`, `dependent: :destroy`), managed in Admin at `/admin/content_manager/events/:event_id/pages` and via `/api/events/:event_id/pages`.

### Markdown Tabs & Showcase (`readme`) Page

- **Custom Tabs (`template: "full_within_layout"`)**:
  - Stored with slug `events/<event_name_slug>/<event_variation_slug>/<suffix>` and served at `/events/<name>/<var>/p/<suffix>`.
  - Ordered by `(position, created_at, id)` (`position >= 1`), reorderable via `PATCH .../reorder` (`up` / `down`).
  - Set `show_in_navigation: false` to hide a tab from the event navigation bar while keeping its direct `/p/<suffix>` URL live (useful for speaker guides, sponsor briefs, or unlisted FAQ pages).
- **Optional Showcase / README Landing Page (`slug_suffix: "readme"`)**:
  - Stored at `events/<name>/<var>/readme` with `position: 0` and `show_in_navigation: true` (always pinned first).
  - When present, visiting `/events/<name>/<var>` renders the Showcase page as the default landing tab, while the native event overview (stream player, sub-event schedule, articles) remains accessible via the **Overview / Live Stream / Challenge Details** tab (`?mode=overview`).

### Sandboxed HTML Embed Pages (`embed_html`)

Events can host interactive custom HTML/CSS/JS widgets (live polls, interactive schedules, sponsor grids, leaderboards) using `template: "embed_html"`:

- Stored with slug `events/<name>/<var>/embed/<suffix>` and served exclusively inside iframes at `/events/<name>/<var>/embed/<suffix>?mode=embed` via `OrganizationEmbedsController` (`ActionController::Metal`).
- **Embed into any Event Page or Article** using standard Liquid syntax:
  ```liquid
  {% embed https://dev.to/events/aie-europe/2027/embed/schedule-widget %}
  ```
- **Security & isolation guarantees**:
  - Strictly validates `mode=embed` and `Sec-Fetch-Dest: iframe` (returns `403 Forbidden: embed only` on top-level navigation).
  - Strips session cookies, sets `Referrer-Policy: no-referrer`, `Cross-Origin-Opener-Policy: same-origin`, `X-Robots-Tag: noindex, nofollow, noarchive`, restrictive `Permissions-Policy`, and a sandboxed CSP wrapped by `Pages::EmbedHtmlWrapper`.
  - Enforces `MAX_EMBED_HTML_BYTES = 256 KB` and HTML complexity validation (`Pages::EmbedHtmlWrapper.validate_complexity`).
  - Only served publicly when the owning `Event` is `published: true`; embed pages are never returned by public `/api/events/:event_id/pages` or `/api/pages` calls.
  - Creating, editing, deleting, or previewing `embed_html` event pages requires the `manage_embed_pages` sub-permission for restricted Event admins.

### Concurrent Slug Safety & Cache Purging

- Both `Admin::EventPagesController` and `Api::EventPagesController` acquire a `FOR SHARE` row lock on the parent `Event` (`@event.reload(lock: "FOR SHARE")`) inside a transaction whenever creating a page or changing its slug, ensuring a concurrent event slug rename cannot leave an orphaned mismatched page slug.
- Updating or reordering an event page enqueues `Pages::BustCacheWorker.perform_async(page.slug, nil, nil, event.id)`, purging both the page surrogate key (`show-page-<slug>`) and the parent event's cache.

### Legacy Page Delegation (`delegate_to_page`)

Setting `delegate_to_page: true` and `page_id: <id>` makes `event_link_target(event)` and `GET /events/:name/:var` redirect to an arbitrary top-level `Page`. This is retained for backward compatibility with older standalone landing pages — for new events, prefer **Event-owned Showcase (`readme`) + custom Event Pages** so tabs, hierarchy, signups, and edge-cache invalidation stay unified. Configuring `delegate_to_page` or `page_id` requires the `manage_embed_pages` sub-permission.

---

## 6. Signups, Reminder Notifications, Challenges & Event-Tagged Articles

### Signups & Client-Side Hydration

- `EventSignup` enforces uniqueness on `(user_id, event_id)`.
- `EventSignupsController#create` / `#destroy` gracefully absorb concurrent duplicate inserts (`RecordNotUnique` / `:taken`) as idempotent successes and support both HTML form redirects and JSON XHR responses.
- Event pages use localized button labels. In English, challenges use **Join Challenge** and **Joined**. Other events use **I'm Interested** and **Interested**. Liquid embeds and signup JSON responses retain the model's **Sign Up** and **Signed Up** labels for challenges.
- On edge-cached pages (event cards, `{% event %}` Liquid tags, billboards), `eventSignupButtons.js` fetches `GET /events/:name/:var/signup_status` (`Cache-Control: no-store`) only when signed in, avoiding per-viewer state in Fastly caches.

### Automated Reminder Notifications (`Events::SendNotificationsWorker`)

Runs hourly (`0 * * * *`) via Sidekiq Cron:

1. **1-day reminder (`notified_1_day_before`)**: Targets signups where `start_time` is between `23` and `25` hours from now; sends an on-site notification via `Notifications::EventNotification::Send.call(signup, "1 day")` and marks the flag inside a transaction.
2. **1-hour reminder (`notified_1_hour_before`)**: Targets signups where `start_time` is between `0` and `1` hour from now; sends `"1 hour"` notification and marks the flag.
3. **Late-signup protection**: `EventSignup#initialize_notification_flags` (`before_validation on: :create`) pre-marks `notified_1_day_before = true` if `start_time < 23.hours.from_now` and `notified_1_hour_before = true` if `start_time <= Time.current`, so late signups never trigger stale reminders.

### Challenges, Auto-Follow Tags & Activity Tracking

For `type_of: :challenge` events:

- **Auto-follow tags (`after_create_commit :auto_follow_challenge_tags`)**: When a member signs up, they automatically follow every tag listed in `event.data["auto_follow_tag_names"]` (comma-separated), or the event's first tag if not specified.
- **Challenge entry matching (`Event.challenges_entered_by(tag_names, at:)`)**: Matches published challenges running at `at` whose every tag in `tags_array` is present on a post (`tags_array <@ ARRAY[...]::text[]`), supporting recurring series that reuse the same tags across different time windows.
- **CDP activity events (`ActivityTrackable`)**: Challenge signups emit `challenge_signed_up` on create and `challenge_unregistered` on destroy with `challenge_id`, `challenge_slug`, and `challenge_title`.

### Challenge Schedule Push

Forem can send schedule snapshots for existing published challenges through the
Customer.io CDP source. A committed start or end time edit, or publication of an
existing draft challenge, triggers the push. Draft edits, unrelated edits,
unpublishing, creating a challenge, and rolled-back writes do not send events.
Equal start and end times are valid and produce a zero-duration snapshot.

The Segment message is a `track` with `anonymousId: "dev:challenge:<id>"` and no
`userId` or profile/identify call. The bare event is `challenge_schedule_updated`;
`Trackable::EventName` prefixes it with `APP_NAME` (default:
`forem_challenge_schedule_updated`). Its `properties` are:

| Field | Value |
| --- | --- |
| `challenge_id` | Positive JSON integer, the Forem Event ID |
| `start_time`, `end_time` | RFC3339 UTC strings with six fractional digits, matching the Events API |
| `schedule_version` | Forem Event `updated_at` as an RFC3339 UTC string with six fractional digits; compare to `updated_at` in the Events API |

Core should ignore duplicate or older versions. The sender uses the existing
`customerio_cdp` entry in `TRACKABLE_ADAPTERS`, `CUSTOMERIO_CDP_WRITE_KEY`,
optional `CUSTOMERIO_CDP_HOST`, and the admin `customerio_cdp_enabled` setting.
Deploy and verify the Core receiver on both production fleets and deploy the
Forem sender before enabling the `challenge_schedule_cdp_push` feature flag,
which is off by default. Configure the outbound router to match both the
exact production CDP source and the fully prefixed event name for the Core
receiver only. Before enabling the flag, use the router's preview (without
delivering test traffic) to verify that a message matching both conditions
would route to Core, but an identically named message from a non-production
source would not. Do not route the event to profile or campaign destinations.

`Trackable::DispatchWorker` waits for CDP's HTTP response for schedule snapshots,
retries failures, and reports exhausted retries. There is no transactional
database-to-Sidekiq outbox. Enqueue failures are reported with the challenge ID
for reconciliation; a process exit in the post-commit enqueue gap can still miss
an event. CDP acceptance is not confirmation that Core applied the update.

### Event-Tagged Articles (`allow_articles`)

- When `event.allow_articles?` is `true`, authors can attach `article.event_id = event.id` while `event.published? && event.live?` (or anytime if the author is an Event admin via `Article#acting_as_event_admin?`).
- Once `event.started?` is `true`, `event.visible_articles` surfaces up to `15` published event-tagged posts ordered by `(hotness_score DESC, published_at DESC)` on the event page (alongside up to `15` community articles tagged with the event's primary tag).
- Changing or clearing `article.event_id` automatically purges the previous event's edge cache (`Article#purge_previous_event_cache`).

---

## 7. Best Practices & Operational Playbooks

### Nest Livestreams Inside a Main Parent Event

**Always treat a multi-session conference, summit, hackathon, or recurring stream series as a parent `Event` containing child `live_stream` (and `challenge` / `other`) sub-events**, rather than publishing dozens of disconnected top-level livestreams:

- **Why this works so well in Forem**:
  - **Clean `/events` directory**: `Event.top_level_active_published` automatically folds child sessions underneath their active parent event so `/events` stays curated instead of cluttered with 20 individual talk cards.
  - **Automatic live-stage takeover on the parent URL**: Attendees only need one canonical link (`/events/aie-europe/2027`). As each child `live_stream` enters its live window, `Events::SubEventSchedule` automatically promotes it into the parent page's top hero stage with an embedded player — and switches to the next session as soon as it ends.
  - **Dedicated stream + chat + replay per session**: Each child `live_stream` gets its own URL, YouTube/Twitch chat room, replay archive (`autoplay=0` after `end_time`), and sibling session strip linking to the rest of the conference schedule.
  - **Shared sessions without duplication**: Because `EventMembership` is a DAG, a keynote or joint workshop can belong to two parent events (e.g. a regional summit *and* a partner series) using a single canonical `Event` record.

- **Recommended parent + child setup**:
  1. **Parent Event** (`type_of: :conference`, `:meetup`, or `:other`):
     - Set `start_time` / `end_time` to span the full multi-day window (in UTC).
     - Set `data["time_zone"]` to the event's local IANA time zone (e.g. `Europe/London`) so `upcoming_by_day` / `past_by_day` group sessions on the right calendar days.
     - Keep `broadcast_config: :no_broadcast` on the parent unless you specifically want a `takeover` banner for the umbrella event.
     - Upload a wide `banner_image` (`1600×320`) and social `cover_image` (`1200×630`), set `bg_color_hex`, and add Event Pages (Showcase `readme`, Schedule, Speakers, FAQ, or an `embed_html` interactive agenda).
     - Set `elevated: true` (and `priority_elevation: true` for flagship events) on the **parent** so the sidebar links to the main hub.
  2. **Child Livestream Sessions** (`type_of: :live_stream`):
     - Reuse the parent's `event_name_slug` with a descriptive `event_variation_slug` (e.g. `aie-europe/day-1-keynote`, `aie-europe/agents-panel`).
     - Set exact per-session `start_time` and `end_time` (UTC) — avoid overlapping times unless sessions truly run concurrently.
     - On `EventMembership`, set `role` to the track/stage label (e.g. `"Main Stage"`, `"Track B"`, `"Workshop"`) and set `featured: true` on the primary stage whenever two sessions overlap so `SubEventSchedule` reliably promotes the main stage into the parent hero.
     - Enable `broadcast_config` (`tagged_broadcast` or `global_broadcast`) **only on the specific child `live_stream`(s)** that should broadcast site-wide billboards — never enable `broadcast_config` on both the parent and overlapping children simultaneously.

### Broadcast Config & Homepage Elevation Discipline

- **Prefer `tagged_broadcast` over `global_broadcast`** for topic-specific streams (e.g., tag `ruby`, `ai`, `devops` so only readers on matching posts or following those tags see the live takeover). Reserve `global_broadcast` for marquee community-wide events, since any active broadcast overrides `feed_first` and `post_fixed_bottom` delivery rates to `100%` and displaces regular billboards.
- **Avoid overlapping `global_broadcast` events** unless intentional — multiple active broadcasts compete in the same `feed_first` / `post_fixed_bottom` slots.
- **Use `manual_broadcast_end: true` for live shows with flexible runtimes**, and include calling `end_broadcast` in your post-stream runbook so billboards tear down immediately when the host signs off.
- **Keep active `elevated` events to 5 or fewer**: `Events::UpcomingSidebarEvents` renders at most 5 items and hides cover/banner imagery whenever a 6th elevated event is active (`has_more: true`). Elevate the parent conference rather than every individual child talk (unless a specific keynote should embed live directly in the homepage sidebar!).
- **Avoid editing an active broadcast event's copy/media mid-stream unnecessarily**: Every save on a non-`no_broadcast` `live_stream`/`takeover` re-runs `ensure_broadcast_billboards_and_workers` and rewrites the generated billboard HTML.

### Slug Taxonomy, Media Sizing, Time Zones & Agent Context

- **Keep slugs stable once published**: Renaming `event_name_slug` or `event_variation_slug` syncs owned `Page` slugs and purges caches, but external links and `{% event %}` Liquid tags referencing the old path will break. Always finalize slugs while `published: false`.
- **Use `event_name_slug` for the series and `event_variation_slug` for the edition/session**: e.g., `dev-weekend-challenge/spring-2026`, `dev-weekend-challenge/summer-2026` — and use **Fork Event** (`POST /api/events/:id/fork` or Admin Fork) to clone recurring series templates cleanly.
- **Upload distinct `banner_image` and `cover_image` assets**:
  - `banner_image`: `1600×320` (5:1 wide, no critical text near the top/bottom edges).
  - `cover_image`: `1200×630` (1.91:1 social/card ratio).
- **Always populate UTC timestamps + `data["time_zone"]`**: Admin forms and the API expect UTC `start_time`/`end_time`; `data["time_zone"]` ensures multi-day schedules and fallback labels match the venue's local calendar.
- **Separate public copy from `full_details`**: Keep `description` crisp (1–2 sentences for cards/meta tags), put public narrative in `body_markdown` or Event Pages, and put structured rules, judging rubrics, speaker bios, prize tiers, and FAQs into `full_details` so AI agents and MCP tools get rich context without bloating the public page.

### Delegation Recipes with Restricted Sub-Permissions

Use `/admin/member_manager/permissions` → **Resource Admin: Event → Restricted** to follow least privilege:

| Persona | Recommended Clauses | What They Can & Cannot Do |
| --- | --- | --- |
| **Event Draft Coordinator / Partner Helper** | *(none — `allow: []`)* | Create/edit unpublished draft events, draft markdown/showcase pages, draft-to-draft hierarchies, fork events as drafts, and emergency-unpublish live events; cannot publish, edit live events, delete, elevate, broadcast, author `embed_html`, or view signups. |
| **Event Content Publisher** | `publish` | Publish drafts and maintain live event copy, pages, and schedules; cannot delete events, elevate onto the homepage, trigger site-wide broadcasts, author raw HTML embeds, or view attendee lists. |
| **Livestream / Broadcast Producer** | `publish`, `broadcast`, `elevate` | Run live conference schedules, manage broadcast billboards, hold/end broadcasts, and elevate live streams in the homepage sidebar; cannot delete events, author raw HTML embeds, or view signups. |
| **Interactive Page Designer** | `manage_embed_pages` *(+ `publish` if editing live)* | Build and preview sandboxed `embed_html` widgets and configure legacy Page delegation on drafts (or live events with `publish`). |
| **Community / Ops Analyst** | `view_signups` | Inspect paginated signup rosters and notification status in Admin and via `GET /api/events/:id/signups` without mutating live events. |
| **Senior Event Manager** | **Full access** *(unrestricted)* | All capabilities including permanent event deletion. |

### Pre-Flight QA & Live Operations Checklist

1. **Draft and verify the hierarchy** — Create the parent and sessions as drafts. In `/admin/content_manager/events`, switch between **Hierarchy** and **Flat** to check the same filters. Choose **Manage** and open **Hierarchy** to review session order, roles and featured sessions.
2. **Test the stream transition** — As an admin, append `?state=forced_live` to the event URL to preview the player before `start_time`. For a livestream with a stream URL and generated billboards, open **Manage** → **Billboards** → **Test stream transition** to preview the broadcast.
3. **Preview pages & embeds**: Validate Markdown/Liquid and sandboxed `embed_html` via `POST /api/events/:event_id/pages/preview` (or the Admin embed editor) before publishing.
4. **Publish child sessions before (or alongside) the parent**: Ensures live/upcoming counts and schedule rows appear immediately when the parent goes public.
5. **Post-stream wrap-up**: If `manual_broadcast_end: true`, call `PATCH /api/events/:id/end_broadcast` (or click **End Broadcast**) as soon as the stream finishes. Verify the replay loads with `autoplay=0` and no stale YouTube live chat.

---

## 8. Permissions & Fine-Grained Sub-Permissions (`EventPolicy`)

Event administration uses Forem's `SubPermissions` framework (`app/lib/sub_permissions.rb`, `app/policies/event_policy.rb`), configurable in `/admin/member_manager/permissions`:

- **Full Access**: Global `Super Admin` / `Admin` users and **unrestricted** `Resource Admin: Event` grants (`users_roles.sub_permissions IS NULL`) have full access to every Admin UI and API action.
- **Restricted `Event` Resource Admin (`sub_permissions` JSON configured)**:
  - **Draft-safe baseline** (always permitted even with `allow: []`): view events and drafts, inspect generated event billboards, create and edit unpublished draft events (basic metadata, schedule, branding, Markdown, `full_details`, stream URLs, `allow_articles`, `data`), manage draft markdown/showcase pages and draft-to-draft hierarchies, fork events into drafts (privileged fields on the source event are automatically cleared), and **take down live events** via a pure unpublish (`published: false` with no other attribute, tag, image, or hierarchy edits).
  - **6 dedicated opt-in clauses** (enforced consistently in Admin UI and API, inside database row locks to prevent TOCTOU races; missing clauses return HTTP `403 Forbidden` with `Cache-Control: private, no-store` / `Surrogate-Control: no-store` and no audit log entry):

| Clause | What It Unlocks | Enforced Across |
| --- | --- | --- |
| `publish` | Setting `published: true`; editing any attribute, tags, image removals, or hierarchy on an already-published event; attaching/detaching a published parent event; mutating memberships or pages on a published event. | `Admin::EventsController`, `Admin::EventMembershipsController`, `Admin::EventPagesController`, and all Event API write endpoints |
| `delete` | Permanently destroying an event (which cascades `pages`, `billboards`, `event_signups`, and `event_memberships`). | `DELETE /admin/content_manager/events/:id`, `DELETE /api/events/:id` (also hides **Delete** in Admin UI) |
| `elevate` | Turning on `elevated: true` or `priority_elevation: true` (create or update). Turning elevation off or editing an already-elevated event without toggling elevation does not require `elevate`. | Event create/update (Admin UI & API) |
| `broadcast` | Setting or changing `broadcast_config` to `tagged_broadcast`/`global_broadcast`, enabling `manual_broadcast_end`, modifying any non-takedown field on an event with an active `broadcast_config` (protecting auto-approved broadcast billboards), and triggering `end_broadcast`. | Event create/update & `end_broadcast` (Admin UI & API; also hides **End Broadcast** in Admin UI) |
| `manage_embed_pages` | Creating, updating, deleting, and previewing sandboxed `embed_html` event pages, and enabling `delegate_to_page` or setting/changing `page_id`. | Event create/update & Event Pages create/update/destroy/preview (Admin UI & API; also hides embed editor actions in Admin UI) |
| `view_signups` | Viewing attendee signup lists and notification status, and receiving `signups_count` in admin event JSON. Without this clause, `Admin::EventsController#show` skips querying `event_signups` entirely. | `Admin::EventsController#show`, `GET /api/events/:id`, `GET /api/events/:id/signups` |

---

## 9. Programmatic Access (REST API — V1 & V0)

All Event endpoints are defined in `config/routes/api.rb` (served by `Api::V1::*` when `Accept: application/vnd.forem.api-v1+json` is sent, with full V0 backward compatibility via `Api::V0::*`) and documented in `swagger/v1/api_v1.json` (`spec/requests/api/v1/docs/events_spec.rb`).

### Authentication, Versioning & Audit Logging

- **Recommended headers**:
  - `Accept: application/vnd.forem.api-v1+json` (avoids the V0 deprecation warning header and enables V1 [Delegated Access](delegated_access.md) Bearer tokens).
  - `api-key: <API_KEY>` (or `Authorization: Bearer <JWT>` when delegated access is enabled) for admin reads (drafts, `body_markdown`, `signups`, `billboards`, `embed` pages) and all write endpoints.
  - `Content-Type: application/json` (or `multipart/form-data` when uploading `banner_image` / `cover_image`).
- **Audit logging**: Every successful write logs to `AuditLog` (`category: :admin_api`) with actor and target IDs:
  - Events: `api_event_create`, `api_event_update`, `api_event_destroy`, `api_event_fork`, `api_event_end_broadcast`
  - Memberships: `api_event_membership_create`, `api_event_membership_update`, `api_event_membership_destroy`, `api_event_membership_reorder`
  - Pages: `api_event_page_create`, `api_event_page_update`, `api_event_page_destroy`, `api_event_page_reorder`
- **Caching safety**: Authenticated Event admin responses and `403` errors always emit `Cache-Control: private, no-store` and `Surrogate-Control: no-store`.

### Events API (`/api/events`)

| Method & Path | Access | Purpose |
| --- | --- | --- |
| `GET /api/events` | Public (published) / Event Admin (all) | List events. Query params: `type_of`, `status` (`published`/`draft`), `q` (title/slug search), `organization_id`, `elevated`, `priority_elevation`, `scope=top_level` (`top_level=true`), `members=true` (`include_hierarchy=true`), `parent_event_id`, `child_event_id`, `page` (default 1), `per_page` (default 50, max `API_PER_PAGE_MAX` / 1000). |
| `GET /api/events/:id` | Public (published) / Event Admin (all) | Fetch single event with `parent_events`, `sub_events`, and `schedule`. Event admins also receive `body_markdown`, `pages_count`, `billboards_count`, `tagged_articles_count`, and (with `view_signups`) `signups_count`. |
| `POST /api/events` | Event Admin (+ clauses if gated fields set) | Create an event (with optional atomic `parent_event_ids`, `sub_event_ids`, or `sub_event_memberships`). Returns `201 Created`. |
| `PATCH /api/events/:id` | Event Admin (+ clauses if gated/published) | Update an event, remove images (`remove_cover_image`, `remove_banner_image`), or atomically sync hierarchy. Returns `200 OK`. |
| `DELETE /api/events/:id` | Event Admin (`delete` clause) | Permanently destroy an event. Returns `204 No Content`. |
| `POST /api/events/:id/fork` | Event Admin (+ clauses if overrides request gated fields) | Clone an event (tags + parent memberships) into a new draft with optional `event` overrides and automatic unique `event_variation_slug` generation. Returns `201 Created`. |
| `PATCH /api/events/:id/end_broadcast` | Event Admin (`broadcast` clause) | Stamp `broadcast_ended_at` and enqueue `Events::ManageBroadcastBillboardsWorker`. Returns `200 OK` with updated event JSON. |
| `GET /api/events/:id/signups` | Event Admin (`view_signups` clause) | Paginated signups (`page`, `per_page` default 50, max 200) with user public profile summary (`id`, `name`, `username`, `profile_image` — never email) and notification flags. |
| `GET /api/events/:id/billboards` | Event Admin | List generated broadcast billboards for the event. |

#### Permitted Event Parameters (`event: { ... }`)

`title`, `event_name_slug`, `event_variation_slug`, `description`, `body_markdown`, `full_details`, `primary_stream_url`, `published`, `elevated`, `priority_elevation`, `allow_articles`, `broadcast_config`, `manual_broadcast_end`, `bg_color_hex`, `page_id`, `delegate_to_page`, `start_time`, `end_time`, `type_of`, `organization_id`, `cover_image`, `remove_cover_image`, `banner_image`, `remove_banner_image`, `tag_list`, `data: {}`, plus atomic hierarchy params `parent_event_ids`, `sub_event_ids`, and `sub_event_memberships` (`[{ child_event_id, position, role, featured }]`).

### Event Memberships API (`/api/events/:event_id/memberships`)

| Method & Path | Access | Purpose |
| --- | --- | --- |
| `GET /api/events/:event_id/memberships` | Public (published) / Event Admin (all) | Full parent/sub-event hierarchy and categorized schedule (`hero_state`, `hero_sub_event`, `live_sub_events`, `upcoming_sub_events`, `past_sub_events`, `sub_events`, `parent_events`). |
| `POST /api/events/:event_id/memberships` | Event Admin (`publish` if parent published) | Attach an existing `child_event_id` with optional `position`, `role`, `featured`. Returns `201 Created`. |
| `PATCH /api/events/:event_id/memberships/:id` | Event Admin (`publish` if parent published) | Update `position`, `role`, or `featured`. Returns `200 OK`. |
| `DELETE /api/events/:event_id/memberships/:id` | Event Admin (`publish` if parent published) | Detach the link without deleting either event. Returns `204 No Content`. |
| `PATCH /api/events/:event_id/memberships/:id/reorder` | Event Admin (`publish` if parent published) | Atomically move a membership `up` or `down` (`{ "direction": "up" }`). Returns `200 OK` with updated memberships payload. |

### Event Pages API (`/api/events/:event_id/pages`)

| Method & Path | Access | Purpose |
| --- | --- | --- |
| `GET /api/events/:event_id/pages` | Public (markdown on published) / Event Admin (all) | List owned pages. Query param `kind`: `markdown` (default), `embed` (admin only), or `all` (admin only). |
| `GET /api/events/:event_id/pages/:id` | Public (markdown on published) / Event Admin (all) | Fetch a single event page (`slug_suffix`, `path`, `is_showcase`, `is_embed`, `embed_url`). |
| `POST /api/events/:event_id/pages` | Event Admin (`publish` if event published; `manage_embed_pages` for `embed_html`) | Create a custom markdown page, showcase (`?kind=showcase` or `slug_suffix: "readme"`), or sandboxed embed (`?kind=embed` or `template: "embed_html"`). Accepts nested `page: { ... }` or flat fields. Returns `201 Created`. |
| `PATCH /api/events/:event_id/pages/:id` | Event Admin (`publish` if event published; `manage_embed_pages` for `embed_html`) | Partially update page attributes (existing slug is preserved unless `slug_suffix` / `slug` is sent) and bust cache. Returns `200 OK`. |
| `DELETE /api/events/:event_id/pages/:id` | Event Admin (`publish` if event published; `manage_embed_pages` for `embed_html`) | Delete an event page. Returns `204 No Content`. |
| `PATCH /api/events/:event_id/pages/:id/reorder` | Event Admin (`publish` if event published) | Move a custom non-showcase markdown page `up` or `down` (`{ "direction": "up" }`). Returns `200 OK` with ordered pages. |
| `POST /api/events/:event_id/pages/preview` | Event Admin (`manage_embed_pages` for `body_html`) | Render preview of `body_markdown` (`{ processed_html }`) or sandboxed `body_html` (`{ wrapped_html }`) without saving. |

### End-to-End Programmatic Workflow (`curl`)

The workflow below creates a parent conference as a draft, attaches a live-stream keynote sub-event, adds a Showcase page and custom FAQ tab, previews Markdown, publishes both events, inspects generated billboards/signups, ends the broadcast, and forks the conference for next year:

```bash
export FOREM_URL="https://dev.to"
export API_KEY="your_event_admin_api_key"

# 1. Create a parent conference event as an unpublished draft
CONF_ID=$(curl -sS -X POST "$FOREM_URL/api/events" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{
    "event": {
      "title": "ForemConf 2027",
      "event_name_slug": "foremconf",
      "event_variation_slug": "2027",
      "type_of": "conference",
      "description": "Two days of talks, live streams, and workshops for community builders.",
      "body_markdown": "## Welcome to ForemConf 2027\n\nAll sessions stream live right here.",
      "full_details": "Full agent-readable schedule, speaker bios, code of conduct, and FAQs.",
      "start_time": "2027-06-10T13:00:00Z",
      "end_time": "2027-06-11T22:00:00Z",
      "tag_list": "forem, webdev, community",
      "bg_color_hex": "#3B49DF",
      "allow_articles": true,
      "published": false,
      "data": {
        "time_zone": "America/New_York",
        "location": "New York & Online Worldwide",
        "format": "HYBRID",
        "website_url": "https://forem.com/conf"
      }
    }
  }' | jq -r '.id')

# 2. Create a child livestream keynote and link it atomically to the parent conference
KEYNOTE_ID=$(curl -sS -X POST "$FOREM_URL/api/events" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d "{
    \"event\": {
      \"title\": \"Opening Keynote: Building Resilient Communities\",
      \"event_name_slug\": \"foremconf\",
      \"event_variation_slug\": \"2027-keynote\",
      \"type_of\": \"live_stream\",
      \"description\": \"Kickoff keynote streaming live from the main stage.\",
      \"primary_stream_url\": \"https://www.youtube.com/watch?v=dQw4w9WgXcQ\",
      \"start_time\": \"2027-06-10T14:00:00Z\",
      \"end_time\": \"2027-06-10T15:00:00Z\",
      \"tag_list\": \"forem, webdev\",
      \"broadcast_config\": \"tagged_broadcast\",
      \"manual_broadcast_end\": true,
      \"published\": false,
      \"parent_event_ids\": [$CONF_ID]
    }
  }" | jq -r '.id')

# 3. Mark the keynote membership as featured with a Main Stage track label
MEMBERSHIP_ID=$(curl -sS "$FOREM_URL/api/events/$CONF_ID/memberships" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  | jq -r '.sub_events[0].membership_id')

curl -sS -X PATCH "$FOREM_URL/api/events/$CONF_ID/memberships/$MEMBERSHIP_ID" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{"event_membership": {"role": "Main Stage", "featured": true, "position": 0}}'

# 4. Preview and create custom Event Pages (Showcase + FAQ tab)
curl -sS -X POST "$FOREM_URL/api/events/$CONF_ID/pages/preview" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{"body_markdown": "## Frequently Asked Questions\n\nSessions are free and open to all."}'

curl -sS -X POST "$FOREM_URL/api/events/$CONF_ID/pages" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{
    "page": {
      "title": "FAQ",
      "slug_suffix": "faq",
      "description": "ForemConf 2027 FAQs",
      "body_markdown": "## Frequently Asked Questions\n\nSessions are free and open to all."
    }
  }'

# 5. Publish child session first, then publish and elevate the parent conference
curl -sS -X PATCH "$FOREM_URL/api/events/$KEYNOTE_ID" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{"event": {"published": true}}'

curl -sS -X PATCH "$FOREM_URL/api/events/$CONF_ID" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{"event": {"published": true, "elevated": true, "priority_elevation": true}}'

# 6. Inspect generated broadcast billboards and paginated signups
curl -sS "$FOREM_URL/api/events/$KEYNOTE_ID/billboards" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json"

curl -sS "$FOREM_URL/api/events/$CONF_ID/signups?page=1&per_page=50" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json"

# 7. Manually end the keynote broadcast once the stream wraps up
curl -sS -X PATCH "$FOREM_URL/api/events/$KEYNOTE_ID/end_broadcast" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json"

# 8. Fork the conference into a fresh draft for the 2028 edition
curl -sS -X POST "$FOREM_URL/api/events/$CONF_ID/fork" \
  -H "api-key: $API_KEY" \
  -H "Accept: application/vnd.forem.api-v1+json" \
  -H "Content-Type: application/json" \
  -d '{"event": {"title": "ForemConf 2028", "event_variation_slug": "2028"}}'
```

---

## 10. Key Source Files

| Area | File |
| --- | --- |
| Core models | `app/models/event.rb`, `app/models/event_membership.rb`, `app/models/event_signup.rb`, `app/models/page.rb` |
| Hierarchy & schedule services | `app/services/events/sub_event_schedule.rb`, `app/services/events/sync_memberships.rb`, `app/services/events/hierarchy_tree.rb`, `app/services/events/upcoming_sidebar_events.rb`, `app/services/events/api_serializer.rb` |
| Broadcast billboards & workers | `app/services/events/billboards/live_stream.rb`, `app/services/events/billboards/takeover.rb`, `app/workers/events/manage_broadcast_billboards_worker.rb`, `app/workers/events/send_notifications_worker.rb`, `config/schedule.yml` |
| Billboard delivery integration | `app/queries/billboards/filtered_ads_query.rb`, `app/models/billboard_placement_area_config.rb`, `app/policies/billboard_policy.rb` |
| Public controllers, helpers & embeds | `app/controllers/events_controller.rb`, `app/controllers/calendar_controller.rb`, `app/controllers/event_signups_controller.rb`, `app/controllers/organization_embeds_controller.rb`, `app/helpers/events_helper.rb`, `app/liquid_tags/event_tag.rb` |
| Public views & client hydration | `app/views/events/`, `app/views/calendar/`, `app/views/sidebars/_upcoming_events.html.erb`, `app/views/liquids/_event.html.erb`, `app/javascript/packs/eventSignupButtons.js`, `app/javascript/utilities/eventSignupButtonsLoader.js` |
| Media uploaders | `app/uploaders/event_banner_image_uploader.rb`, `app/uploaders/event_cover_image_uploader.rb` |
| Permissions & policies | `app/lib/sub_permissions.rb`, `app/policies/event_policy.rb`, `app/policies/event_signup_policy.rb`, `app/controllers/admin/permissions_controller.rb` |
| Admin UI controllers & views | `app/controllers/admin/events_controller.rb`, `app/controllers/admin/event_memberships_controller.rb`, `app/controllers/admin/event_pages_controller.rb`, `app/views/admin/events/`, `app/views/admin/event_pages/` |
| REST APIs (V1 & V0) | `config/routes/api.rb`, `app/controllers/concerns/api/events_controller.rb`, `app/controllers/concerns/api/event_memberships_controller.rb`, `app/controllers/concerns/api/event_pages_controller.rb`, `app/controllers/api/v1/events_controller.rb`, `app/controllers/api/v1/event_memberships_controller.rb`, `app/controllers/api/v1/event_pages_controller.rb` |
| OpenAPI spec | `spec/swagger_helper.rb`, `spec/requests/api/v1/docs/events_spec.rb`, `swagger/v1/api_v1.json` |
