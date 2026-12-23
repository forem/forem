# Forem Agent Pages & Agent Billboards Guide

This guide documents Forem's vendor-agnostic **Agent Pages** architecture: serving clean, structured **Markdown** (or script-free **Slim HTML**) renditions of canonical Forem URLs to opted-in AI agents, powered by **Fastly Edge Dictionary routing** and compatible with both **native Forem Billboards** (`agent_post` / `agent_page`) and optional **external agent ad decision providers**.

---

## Table of Contents

1. [Architecture & Request Flow](#1-architecture--request-flow)
2. [Deployment order and defaults](#2-deployment-order-and-defaults)
3. [Previewing Any Page (`?agent_view=`)](#3-previewing-any-page-agent_view)
4. [In-App Settings & Agent-by-Agent Rollout Playbook](#4-in-app-settings--agent-by-agent-rollout-playbook)
5. [Fastly VCL, Cache Isolation & Edge Dictionary Sync](#5-fastly-vcl-cache-isolation--edge-dictionary-sync)
6. [Supported Pages & Format Negotiation](#6-supported-pages--format-negotiation)
7. [Native Agent Billboards (`agent_post` & `agent_page`)](#7-native-agent-billboards-agent_post--agent_page)
8. [Integrating External Agent Ad Providers (Optional, Vendor-Agnostic)](#8-integrating-external-agent-ad-providers-optional-vendor-agnostic)
9. [Verification & Test Plan (`curl`)](#9-verification--test-plan-curl)
10. [Rollback](#10-rollback)
11. [Key Source Files](#11-key-source-files)

---

## 1. Architecture & Request Flow

### Public Markdown and crawler policy

When the public reader is enabled, public pages advertise a Markdown alternate in the HTML head and the HTTP `Link` header. Fetch `/index.md` for the homepage, append `.md` to a content URL, or send `Accept: text/markdown` to the HTML URL. Feeds, articles, profiles, podcasts and tags use their existing document builders. Other pages (including events, the calendar, tag directory and informational pages) use their server-rendered HTML; a new page using the public application layout needs no extra route or builder. This applies to signed-out GET and HEAD requests, not account pages, token links, fragments or API responses. The Markdown response links back to the HTML page. HTML wins when preferred; a wildcard alone does not opt a browser into Markdown. Responses vary on `Accept`.

This explicit reader mode respects the configured path prefixes and does not require enabling automatic User-Agent routing. It shows billboards and records impressions and page views for readers, as described below. Existing agent, fetcher and preview modes retain their own settings. Fastly isolates Markdown requests from cached browser HTML; ordinary browsers still use their normal cache key.

#### Who counts as a reader

HTML pages record page views and billboard impressions from JavaScript, which skips self-identified bots. Markdown runs no JavaScript, so `AgentPages::Audience` applies the equivalent rule on the server:

- **Counted**: agents that fetch a page for a person (registry types `user-triggered` and `dev-tool`, such as Claude Code and ChatGPT-User) and clients that don't identify themselves as a bot.
- **Not counted, and shown no billboard**: crawlers, automated checkers and search indexers (such as GPTBot, ClaudeBot and Bingbot), and requests without a User-Agent.

Each `GET` answered with a page is recorded in the same places as an HTML page:

- **Billboards**: a `BillboardEvent` impression, feeding the same counts, caps and pacing. Public Markdown uses the `agent_post` and `agent_page` placement areas and the **Agent ad delivery mode** setting; `none` turns its ads off.
- **Page views**: `PageView` rows and `articles.page_views_count`, sampled 1 in 10 and counted as 10, like signed-out HTML visits. The row keeps the `user_agent`, which tells agents apart.
- **Google Analytics 4**: a `page_view` event through the Measurement Protocol with `content_format` set to `markdown` or `html`; register it as a custom dimension to separate this traffic. It needs the GA4 measurement ID and API secret, and is not sent where signed-out visitors must answer the cookie banner first.

Agent mode records page views by the same rule, and keeps recording billboard impressions for every agent an admin enables. `HEAD` requests, previews, fetchers and errors record nothing. User-Agents can be faked, so treat these counts as you would any anonymous traffic.

DEV declares `search=yes, ai-input=yes` in the wildcard group of `/robots.txt` on its own hostname. It makes no declaration on training. Other communities have no default declaration. Operators can set `ROBOTS_CONTENT_SIGNAL_SEARCH`, `ROBOTS_CONTENT_SIGNAL_AI_INPUT`, and `ROBOTS_CONTENT_SIGNAL_AI_TRAIN` independently to `yes` or `no` to publish their own policy. These settings do not apply to organization-owned custom domains or private communities; existing crawl restrictions are unchanged.

Forem owns the entire content pipeline, agent routing, cache isolation, and ad assembly directly—no third-party proxy sits in front of canonical URLs, and human visitors and standard search engines (`Googlebot`, `GoogleOther`, `Bingbot`, `Applebot`) are never touched.

```mermaid
flowchart TD
  Req["Incoming GET/HEAD Request\n(Canonical URL, no redirect)"] --> Edge{"Fastly Edge POP\n(agent_page_routing.vcl)"}

  Edge -->|"Normal human, search bot,\nor un-enabled AI agent"| HumanHash["Standard vcl_hash\n(100% unchanged cache keys)"]
  HumanHash --> HumanResp["Normal Cached HTML Response"]

  Edge -->|"1. ?agent_view=...\n2. Valid Fetcher header\n3. Enabled agent in\nforem_agent_routing dictionary"| AgentHeaders["Set X-Forem-Agent-*\n& X-Forem-Agent-Variant"]
  AgentHeaders --> AgentHash["Isolated vcl_hash\n(req.hash += X-Forem-Agent-Variant)"]
  AgentHash --> Rails["Forem Rails Origin\n(AgentPageRenderable + RequestContext)"]

  Rails --> Builders["Domain Builders\n(Article, Tag, Feed, User, Org, Page, Podcast)\nor HtmlFallbackBuilder"]
  Builders --> AdMode{"AgentPages::AdResolver\n(skipped in fetcher mode)"}
  AdMode -->|"Native Forem Billboards"| BB["BillboardProvider\n(agent_post / agent_page +\nserver-side BillboardEvent)"]
  AdMode -->|"Optional External Provider"| Ext["HttpDecisionProvider\n(HTTPS POST, strict timeout,\nfail-open + async confirm)"]
  BB --> Render["MarkdownRenderer or\nSlimHtmlRenderer"]
  Ext --> Render
  AdMode -->|"none / no match"| Render

  Render --> Resp["200 OK · text/markdown or slim text/html\nCache-Control: private, no-store\nLink: <canonical>; rel=canonical"]
```

### Core Design Principles

- **Canonical URLs, zero redirects**: Enabled agents request `https://dev.to/author/article` or `https://dev.to/t/javascript` and receive the agent rendition directly at that URL with a `Link: <canonical>; rel="canonical"` header.
- **Strict cache isolation**: Agent, preview, and fetcher requests receive a distinct `X-Forem-Agent-Variant` hash key in `vcl_hash` and return `Cache-Control: private, no-store` / `Surrogate-Control: no-store`. An agent never receives cached human HTML, and a human never receives an agent page or hit-for-pass penalty.
- **Fail-open everywhere**: Missing Fastly dictionary, external decision API timeout/error, or billboard telemetry error never blocks or breaks a page.
- **Vendor-agnostic by construction**: Built-in Forem Billboards work natively out of the box; any external ad network implementing a JSON decision/confirm contract can be layered in via settings + environment variables without modifying code or VCL.

---

## 2. Deployment order and defaults

Upload the Fastly VCL **before serving the new Rails release**. The Heroku release phase runs `rake fastly:update_configs`; confirm that the service version containing the browser `Vary` rewrite is active before enabling readers. The VCL is compatible with the old Rails release, which does not send the public Markdown marker. Without the rewrite, `Vary: Accept` can fragment cached browser HTML.

Once the VCL and Rails release are live, enable **Offer public Markdown links and Accept negotiation to signed-out readers** under Admin → Customization → Config → Agent Pages. To roll back just public Markdown, uncheck the same setting. Rails stops advertising and serving it, and the Fastly dictionary sync disables reader routing. Existing cached HTML may advertise a link until expiry or a content purge. Other agent modes keep their own settings.

Before enabling readers in production, check both directions on staging. The Rails setting and the asynchronous Fastly dictionary sync protect different parts of delivery, so verify each:

1. Enable the setting, then confirm the `forem_agent_routing` dictionary entry for public readers has converged and that `/index.md` returns Markdown through Fastly.
2. Disable it, then confirm the dictionary entry clears and that a fresh origin response neither serves `/index.md` nor advertises a Markdown alternate.
3. Check browser HTML through Fastly separately. A cached page can keep an old alternate link until it expires or is purged; that is not evidence that the origin still serves Markdown.

If the queue or the sync fails, run `rake fastly:sync_agent_routing` to push the current settings to the dictionary.

| Layer | Initial State on Deploy | Live Impact |
| --- | --- | --- |
| `Settings::General.agent_pages_enabled` | `false` | Live User-Agent routing is completely off in Rails. |
| `Settings::General.agent_pages_enabled_user_agents` | `[]` | Zero agents selected. |
| `Settings::General.agent_pages_custom_user_agents` | `[]` | Zero custom User-Agents selected. |
| Fastly `forem_agent_routing` Edge Dictionary | Empty (`{}`) | `table.lookup(forem_agent_routing, "__enabled__", "")` returns `""` (O(1) short-circuit; the 61-agent regex never even runs). |
| `Settings::General.public_markdown_enabled` | `false` | With readers enabled, browser HTML exposes `Vary: Accept` to clients. Fastly uses a single internal browser-navigation class for marked HTML, separate from negotiated JSON and uncached Markdown. |
| `Settings::General.agent_pages_preview_enabled` | `true` | Allows immediate QA previewing with `?agent_view=1` / `?agent_view=html` on any public page (always `noindex`, never counted in reporting). |
| `Settings::General.agent_pages_ad_mode` | `"billboards_only"` | Zero outbound external HTTP calls. No billboards appear on agent pages until `agent_post` or `agent_page` billboards are created, approved, and published. |

---

## 3. Previewing Any Page (`?agent_view=`)

You can inspect the agent rendition of **any public Forem page**—articles, tag pages, home feed, user profiles, organization profiles/READMEs, custom pages, podcast pages, events, etc.—by appending `agent_view` to the URL (even while `agent_pages_enabled` is `false`):

| Query Parameter | Rendered Format | HTTP `Content-Type` | Best Used For |
| --- | --- | --- | --- |
| `?agent_view=1` (or `true`) | Markdown | `text/plain; charset=utf-8` in desktop/mobile browsers (renders inline instead of downloading) + `X-Forem-Agent-Content-Type: text/markdown; charset=utf-8`; `text/markdown; charset=utf-8` for `curl` / non-browsers | Opening directly in a browser tab or quick `curl` inspection |
| `?agent_view=md` (or `markdown`) | Markdown | `text/markdown; charset=utf-8` (always) | Verifying exact wire MIME type for agents |
| `?agent_view=html` | Slim HTML | `text/html; charset=utf-8` | Inspecting the script-free, style-free semantic HTML rendition |
| `?agent_view=auto` | Negotiated | Based on `Accept` header (and matched UA) | Testing `Accept: text/html` vs `Accept: text/markdown` negotiation |

### Previewing Specific Agent Billboards (Including Drafts)

Combine `agent_view` with `bb_test_id` (and optionally `bb_test_placement_area`):

```text
https://dev.to/<username>/<slug>?agent_view=1&bb_test_id=123
https://dev.to/<username>/<slug>?agent_view=html&bb_test_placement_area=agent_post&bb_test_id=123
https://dev.to/t/javascript?agent_view=1&bb_test_placement_area=agent_page&bb_test_id=456
```

- **Signed-in Admins** can preview unapproved/unpublished draft billboards this way.
- **Non-admins / signed-out requests** can only force already-approved and published billboards.
- Preview requests always return `X-Forem-Agent-Preview: 1` and `X-Robots-Tag: noindex, nofollow`, and **never** record billboard impressions or count against campaign caps.
- Unauthenticated `?agent_view=` requests are rate-limited in `Rack::Attack` (`30 req/min` per IP) to protect origin from uncached preview abuse; signed-in admins are not throttled.

---

## 4. In-App Settings & Agent-by-Agent Rollout Playbook

All rollout controls live in **Admin → Customization → Config** (`/admin/customization/config`) under **Agent Pages & Agent Billboards**. All settings are persisted globally (`subforem_id: nil`) so web dynos, subforems, Sidekiq workers, and rake tasks always see the exact same configuration.

### Settings Reference

| Setting (`Settings::General`) | Default | Synced to Fastly? | Purpose |
| --- | --- | --- | --- |
| `agent_pages_enabled` | `false` | Yes (`__enabled__`) | Master switch for live User-Agent routing. |
| `agent_pages_preview_enabled` | `true` | No (VCL allows param; Rails enforces) | Enables/disables `?agent_view=...` previewing. |
| `agent_pages_enabled_user_agents` | `[]` | Yes (`<token> => "1"`) | Individual tokens checked from the 62-agent built-in registry (`*` enables all built-in agents). |
| `agent_pages_custom_user_agents` | `[]` | Yes (`ua:<lowercase> => "1"`) | Additional custom User-Agent tokens (substring match in Rails; exact lowercase UA match in Fastly Edge Dictionary). |
| `agent_pages_html_user_agents` | 8 Google AI fetchers | Yes (`html:<token> => "1"`) | Agents that default to slim HTML when they do not explicitly send `Accept: text/markdown`. |
| `agent_pages_allowed_path_prefixes` | `[]` | Enforced in Rails | Optional path prefixes (e.g. `/t/javascript, /ben/`) to restrict rollout to a subset of the site. Blank = all supported public pages. |
| `agent_pages_ad_mode` | `"billboards_only"` | No | `billboards_only`, `billboards_first`, `external_first`, `external_only`, or `none`. |
| `agent_pages_billboard_insert_after_paragraph` | `2` | No | Inserts inline agent billboards after the Nth body paragraph (`0` = top of body; end of body if fewer paragraphs). |
| `agent_pages_external_provider_name` | `""` | No | Label emitted in `X-Forem-Agent-Ad-Source` for external ads. |
| `agent_pages_external_decision_url` | `""` | No | Optional HTTPS POST endpoint for external ad decisions. |
| `agent_pages_external_confirm_url` | `""` | No | Optional HTTPS POST endpoint for async impression confirmations. |
| `agent_pages_external_decision_timeout_ms` | `150` | No | Strict timeout (`25..2000` ms) for external decision API calls. |

### Recommended Phased Rollout Playbook

1. **Deploy with everything off**: Verify `rake fastly:update_configs` creates the empty `forem_agent_routing` Edge Dictionary and uploads `agent_page_routing.vcl` + updated `safe_params_list.vcl`. Confirm normal browser and agent requests return normal cached HTML.
2. **Preview across page types**: Test `?agent_view=1`, `?agent_view=md`, and `?agent_view=html` on an article, a `/t/<tag>` page, `/`, a user profile, an org page, and a custom page.
3. **Create and preview draft Agent Billboards**: Create an `agent_post` and/or `agent_page` billboard in `/admin/customization/billboards` (leaving `approved: false`), then click **Preview** (or visit `...?agent_view=1&bb_test_id=<id>`) to verify inline Markdown & Slim HTML insertion.
4. **Test end-to-end with a custom canary User-Agent first**:
   - In **Agent Pages & Agent Billboards**, add a unique test string such as `ForemAgentCanary/1.0` to **Custom User-Agent tokens**.
   - Check **Enable Agent Pages for selected User-Agents** and click **Update Settings**.
   - Wait ~2 seconds for `AgentPages::SyncFastlyRoutingWorker` to update `forem_agent_routing`, then verify with `curl -is -A "ForemAgentCanary/1.0" "https://dev.to/t/javascript"`.
   - Zero real AI agents are affected during this check!
5. **Optional path-scoped pilot**: Set **Allowed path prefixes** to e.g. `/t/javascript, /ben/` and check **one** real user-triggered agent (such as `chatgpt-user` or `claude-user`). Verify live traffic and metrics.
6. **Expand gradually**: Clear **Allowed path prefixes** to open site-wide, then enable additional agents one by one (e.g. user-triggered agents first via the **Select User-Triggered Only** button, then search-index agents, then crawlers as desired). Remove the canary token once verified.

---

## 5. Fastly VCL, Cache Isolation & Edge Dictionary Sync

### Files & Automation

- **`config/fastly/snippets/safe_params_list.vcl`**: Allows the `agent_view` query parameter through Fastly's query-string filter.
- **`config/fastly/snippets/agent_page_routing.vcl`**: Deployed as a `type: "init"` snippet via `FastlyConfig::Snippets` (`rake fastly:update_configs`).
- **`app/services/fastly_config/dictionaries.rb`**: Automatically creates the `forem_agent_routing` Edge Dictionary on the Fastly service during `FastlyConfig::Update` before snippets compile.
- **`app/services/fastly_config/agent_routing_dictionary_sync.rb`** & **`app/workers/agent_pages/sync_fastly_routing_worker.rb`**: Automatically diffs and updates items in `forem_agent_routing` via Fastly's Dictionary Items API whenever an admin updates Agent Pages settings in `/admin/customization/config`. Changes propagate globally at the Fastly edge in seconds **without cloning or activating a new Fastly service version**.
- **Manual / CLI sync**: Run `bundle exec rake fastly:sync_agent_routing` at any time to reconcile the Fastly Edge Dictionary with `Settings::General` and `AGENT_PAGES_FETCHER_KEY`.

### What Is Stored in `forem_agent_routing`

The Edge Dictionary contains **no secrets**—only routing flags:

| Key | Value | Meaning |
| --- | --- | --- |
| `__enabled__` | `"1"` | Master switch; absent means zero UA matching at the edge. |
| `__all_known__` | `"1"` | Present only if `*` is stored in `agent_pages_enabled_user_agents`. |
| `__fetcher_enabled__` | `"1"` | Present when `AGENT_PAGES_FETCHER_KEY` is configured in ENV. |
| `<agent_token>` | `"1"` | One entry per enabled built-in token (e.g. `chatgpt-user`, `claudebot`, `google-gemini-app`). |
| `ua:<lowercase_ua>` | `"1"` | One entry per custom User-Agent token for exact lowercase UA matching at the edge. |
| `html:<agent_token>` | `"1"` | One entry per token configured to receive slim HTML by default. |

### Shielding & Cache Isolation

- On the **Edge POP** (`fastly.ff.visits_this_service == 0 && req.restarts == 0`), VCL strips any client-supplied `X-Forem-Agent-*` headers, evaluates `?agent_view=`, fetcher auth header presence, or `forem_agent_routing`, and stamps `X-Forem-Agent-Request`, `X-Forem-Agent-Mode`, `X-Forem-Agent-Format`, `X-Forem-Agent-Token`, `X-Forem-Agent-Variant`, `X-Forem-Agent-Client-IP`, and `X-Forem-Agent-Country`.
- On the **Shield POP** (`fastly.ff.visits_this_service > 0`), those headers are preserved unchanged.
- In `sub vcl_hash`, when `X-Forem-Agent-Variant` is set (e.g. `agent:markdown`, `agent:html`, `preview:markdown`, `fetcher:markdown`), it is appended to `req.hash`. Normal human traffic leaves `X-Forem-Agent-Variant` unset so its hash is 100% unchanged.
- Rails always re-verifies `Settings::General` against the request's `User-Agent`, path prefixes, and (for fetcher requests) constant-time `AGENT_PAGES_FETCHER_KEY` comparison—so turning an agent off takes effect immediately at origin even before Fastly dictionary propagation completes, and direct-to-origin requests cannot spoof `X-Forem-Agent-*` headers.

### Caveat: Agents Blocked by `bad_bot_detection.vcl`

Three tokens in the 62-agent registry are currently blocked with HTTP `403` in `config/fastly/snippets/bad_bot_detection.vcl`:

- `amazonbot`
- `bytespider`
- `rednote-websearch-bot`

They are flagged in the Admin Config UI. Checking them in Agent Pages settings will **not** unblock them at Fastly unless you intentionally remove their rules from `config/fastly/snippets/bad_bot_detection.vcl`.

### Non-Fastly Environments (Local Dev, Kamal, Nginx)

When `FASTLY_API_KEY` / `FASTLY_SERVICE_ID` are not set, Fastly sync is skipped automatically and Rails handles User-Agent matching, `?agent_view=` previewing, format negotiation, and Agent Billboards directly.

---

## 6. Supported Pages & Format Negotiation

### Native Domain-Aware Builders

Core content routes bypass heavy browser ERB templates and render directly from Forem models:

| Route / Page Type | Builder | Billboard Placement | Context Passed |
| --- | --- | --- | --- |
| Articles (`/:username/:slug`, custom domain articles) | `AgentPages::Builders::ArticleBuilder` | `agent_post` | Article tags, `exclude_article_ids`, `preferred_article_ids`, author `permit_adjacent_sponsors?`, org `community` billboards, top comments, series links |
| Tag pages (`/t/:tag`, `/t/:tag/top/:timeframe`, `/t/:tag/latest`) | `AgentPages::Builders::TagBuilder` | `agent_page` | Tag targeting (`[@tag.name]`), wiki/summary, story list, pagination links |
| Home & timeframe feeds (`/`, `/latest`, `/top/:timeframe`) | `AgentPages::Builders::FeedBuilder` | `agent_page` | Untagged `agent_page` billboards, pinned/featured/feed stories |
| User profiles (`/:username`) | `AgentPages::Builders::UserBuilder` | `agent_page` | Bio, social links, pinned & recent articles |
| Organization profiles & READMEs (`/:org_slug`, custom domains) | `AgentPages::Builders::OrganizationBuilder` | `agent_page` | Org summary, README Markdown or article list |
| Custom Pages (`PagesController#show`, top-level `Page` slugs) | `AgentPages::Builders::PageBuilder` | `agent_page` | `page_id` targeting, page Markdown/HTML |
| Podcasts & Episodes | `AgentPages::Builders::PodcastBuilder` | `agent_page` | Show/episode metadata, audio link, episode body |
| Any other public 200 HTML page (e.g. `/events`, `/tags`, `/about`) | `AgentPages::Builders::HtmlFallbackBuilder` | `agent_page` | Extracts `<main>`/`<article>` HTML, strips scripts/styles/nav/footer/chrome, converts via `ReverseMarkdown` |

Excluded paths (API, Admin, Auth/Devise, Assets/Packs, `/bb`, `/bb_tabulations`, `/sitemaps`, `/robots.txt`, `/llms.txt`, non-GET/HEAD requests, and private Forems for signed-out requests) are never intercepted.

### Format Negotiation

1. If `Accept` explicitly includes `text/markdown` → **Markdown** (`text/markdown; charset=utf-8`).
2. Else if `Accept` explicitly includes `text/html` without `*/*` → **Slim HTML** (`text/html; charset=utf-8`).
3. Else if the matched agent token is in `agent_pages_html_user_agents` (defaults to Google's 8 AI fetchers) → **Slim HTML**.
4. Otherwise → **Markdown**.

---

## 7. Native Agent Billboards (`agent_post` & `agent_page`)

Agent Pages integrate directly with Forem's Billboard platform via two dedicated placement areas:

- **`agent_post`** (*Agent Page (Individual Post)*) — inserted inline inside article agent pages (default after paragraph 2, skipping headings and never splitting fenced code blocks).
- **`agent_page`** (*Agent Page (Home, Tag, Profile & General Pages)*) — inserted inline on non-article agent pages (tag-targeted on `/t/:tag`, untagged on home/profile/general pages, `page_id`-targeted on custom pages).

Key behaviors (see also [Billboards Guide](billboards.md)):

- **Authoring**: Use `render_mode: "forem_markdown"` with concise, factual, source-cited copy and zero hidden instructions. Forem automatically ensures a clear disclosure header (`Sponsored`, `From <Org>`, `Featured`, or `custom_display_label`) appears first if not already present in `body_markdown`.
- **Automatic `?bb=<id>` Attribution**: Markdown links `[label](https://...)` and `[label](/path)` automatically receive `?bb=<billboard_id>` when rendered into agent pages.
- **Server-Side Impression Tracking**: Because AI agents do not run JavaScript or `IntersectionObserver`, Forem records impressions server-side via `BillboardEvent.create_with_async_commit` + throttled `Billboards::DataUpdateWorker` on live, non-preview `GET` agent requests, and on public Markdown requests from readers (see [Who counts as a reader](#who-counts-as-a-reader)).
- **Full Billboard Platform Support**: `BillboardCampaign` shared expiration & caps, `ideal_daily_impressions` 10-minute titration/pacing, `BillboardPlacementAreaConfig` delivery rates (`signed_out_rate`) & selection weights, `exclude_article_ids`, author `permit_adjacent_sponsors?` opt-outs, geolocation targeting, and `/api/billboards` REST API all work identically to browser billboards.

---

## 8. Integrating External Agent Ad Providers (Optional, Vendor-Agnostic)

When you want to integrate a third-party agent ad network (such as Mobian V2 or any future partner) alongside or instead of native Forem Billboards:

### Configuration

1. Set secrets in your environment (never in the database or VCL):
   - `AGENT_PAGES_EXTERNAL_API_KEY`: Provider API key.
   - `AGENT_PAGES_EXTERNAL_API_AUTH_HEADER`: Auth header name expected by the provider (defaults to `x-agent-publisher-key`; for Mobian V2 set `x-mobian-publisher-key`).
   - `AGENT_PAGES_FETCHER_KEY` *(optional)*: Shared secret allowing the provider's out-of-band page classification crawler to fetch ad-free agent pages without triggering decision calls or counting impressions.
   - `AGENT_PAGES_FETCHER_AUTH_HEADER` *(optional)*: Header carrying the fetcher key (defaults to `X-Forem-Agent-Fetcher-Key`). Note: `agent_page_routing.vcl` inspects `X-Forem-Agent-Fetcher-Key` at the Fastly edge; if a partner requires a custom header name, keep `X-Forem-Agent-Fetcher-Key` or map it in VCL.
2. In **Admin → Config → Agent Pages & Agent Billboards**:
   - Set **Agent ad delivery mode** to `billboards_first`, `external_first`, or `external_only`.
   - Set **External provider label** (e.g. `mobian` or `partner`), **External decision endpoint URL** (must be `https://`), optional **External impression confirmation URL** (`https://`), and **External decision timeout (ms)** (recommended `150`).
3. If you added or removed `AGENT_PAGES_FETCHER_KEY`, run `bundle exec rake fastly:sync_agent_routing` (or `bundle exec rake fastly:update_configs`) so `__fetcher_enabled__` syncs to Fastly (re-saving unchanged in-app settings does not enqueue a sync for environment-only changes).

### HTTP Decision Contract (`POST <agent_pages_external_decision_url>`)

Forem sends an HTTPS `POST` (via `SafeHttp` with DNS-pinned SSRF protection, zero redirects, and strict timeout):

```json
{
  "request_id": "req-uuid",
  "url": "https://dev.to/author/article-slug",
  "method": "GET",
  "user_agent": "ChatGPT-User/1.0 ...",
  "client_ip": "203.0.113.10",
  "country": "US",
  "format": "markdown",
  "page": {
    "canonical": "https://dev.to/author/article-slug",
    "content_type": "article",
    "section": "",
    "tags": ["javascript", "webdev"],
    "published_at": "2026-11-13T06:10:00Z",
    "updated_at": "2026-11-13T06:40:00Z"
  },
  "test": false
}
```

Expected HTTP `200` response:

```json
{
  "decision_id": "dec_01",
  "ad": {
    "impression_id": "imp_03",
    "format": "markdown",
    "placement": "after_paragraph:2",
    "content": "Sponsored: ...\n\n- Fact one. [Source](https://example.com)"
  }
}
```

- When `ad` is `null`, the response times out, or any non-200 / network error occurs, Forem fails open: in `external_first` mode it falls back to native Forem Billboards; in `external_only` mode it serves the clean ad-free agent page.
- On live non-preview `GET` deliveries with an `impression_id` and configured `agent_pages_external_confirm_url`, Forem enqueues `AgentPages::ConfirmExternalImpressionWorker` to `POST {"impression_ids": ["imp_03"]}` asynchronously in Sidekiq (zero latency added to the response).
- Respects author `permit_adjacent_sponsors?`: if an article's author opted out of adjacent sponsors, Forem skips external ad calls on that article.

---

## 9. Verification & Test Plan (`curl`)

```bash
export BASE="https://dev.to"
export ART="$BASE/ben/some-article-slug"
export TAG="$BASE/t/javascript"
export AGENT="Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
export BROWSER="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"

# 1. Preview Markdown before enabling any live agents
# Expect: HTTP 200, content-type: text/markdown; charset=utf-8,
# x-forem-agent-page: 1, x-forem-agent-preview: 1, x-robots-tag: noindex, nofollow,
# cache-control: private, no-store, YAML front matter + Markdown body.
curl -is "$ART?agent_view=1" | head -30
curl -is "$TAG?agent_view=md" | head -30

# 2. Preview Slim HTML
# Expect: HTTP 200, content-type: text/html; charset=utf-8, x-forem-agent-format: html,
# minimal semantic HTML5 with no <script> or <style> tags.
curl -is "$ART?agent_view=html" | head -30

# 3. Verify normal browser traffic is 100% untouched (no X-Forem-Agent-* headers)
curl -is -A "$BROWSER" "$ART" | head -15
curl -is -A "$BROWSER" "$TAG" | head -15

# 4. Verify non-enabled AI agent is untouched BEFORE enabling it in Admin Config
curl -is -A "$AGENT" "$ART" | head -15

# 5. After enabling `chatgpt-user` + master switch in Admin Config:
# Expect: HTTP 200, content-type: text/markdown; charset=utf-8,
# x-forem-agent-page: 1, x-forem-agent-mode: agent, x-forem-agent-token: chatgpt-user,
# cache-control: private, no-store (and x-forem-agent-billboard-id if a billboard matched).
curl -is -A "$AGENT" "$ART" | head -30

# 6. Verify HTML negotiation for an enabled agent sending Accept: text/html
# Expect: HTTP 200, content-type: text/html; charset=utf-8, x-forem-agent-format: html
curl -is -A "$AGENT" -H "Accept: text/html" "$ART" | head -20

# 7. Verify another agent NOT checked in Admin Config (e.g. ClaudeBot) still gets normal HTML
curl -is -A "Mozilla/5.0 (compatible; ClaudeBot/1.0)" "$ART" | head -15

# 8. Verify non-GET methods are never routed to agent pages
curl -is -X POST -A "$AGENT" "$ART" | head -10
```

---

## 10. Rollback

You can disable Agent Pages instantly at any level:

1. **Disable one agent**: Uncheck that agent in `/admin/customization/config` → **Update Settings**. Rails stops immediately and Fastly's `forem_agent_routing` dictionary updates within seconds.
2. **Disable all live agent traffic**: Uncheck **Enable Agent Pages for selected User-Agents** → **Update Settings**. Clears `__enabled__` from Fastly immediately while keeping `?agent_view=` available for QA (or uncheck preview too).
3. **Disable agent ads only**: Switch **Agent ad delivery mode** to `none` (or unpublish/unapprove agent billboards, or set `signed_out_rate: 0` on `agent_post` / `agent_page` in `/admin/customization/billboard_placement_area_configs`).

---

## 11. Key Source Files

| Area | Files |
| --- | --- |
| Registry, Config & Request Context | `app/services/agent_pages/agent_registry.rb`, `app/services/agent_pages/config.rb`, `app/services/agent_pages/request_context.rb` |
| Document, Insertion & Renderers | `app/services/agent_pages/document.rb`, `app/services/agent_pages/markdown_inserter.rb`, `app/services/agent_pages/markdown_renderer.rb`, `app/services/agent_pages/slim_html_renderer.rb`, `app/services/agent_pages/html_converter.rb` |
| Page Builders | `app/services/agent_pages/builders/{article,tag,feed,user,organization,page,podcast,html_fallback}_builder.rb` |
| Ad Resolution & Providers | `app/services/agent_pages/ad_unit.rb`, `app/services/agent_pages/ad_resolver.rb`, `app/services/agent_pages/ad_providers/billboard_provider.rb`, `app/services/agent_pages/ad_providers/http_decision_provider.rb`, `app/workers/agent_pages/confirm_external_impression_worker.rb` |
| Controller Integration & Throttling | `app/controllers/concerns/agent_page_renderable.rb`, `app/controllers/stories_controller.rb`, `app/controllers/stories/tagged_articles_controller.rb`, `app/controllers/pages_controller.rb`, `config/initializers/rack_attack.rb` |
| Fastly VCL & Edge Dictionary Sync | `config/fastly/snippets/agent_page_routing.vcl`, `config/fastly/snippets/safe_params_list.vcl`, `app/services/fastly_config/dictionaries.rb`, `app/services/fastly_config/snippets.rb`, `app/services/fastly_config/update.rb`, `app/services/fastly_config/agent_routing_dictionary_sync.rb`, `app/workers/agent_pages/sync_fastly_routing_worker.rb`, `lib/tasks/fastly.rake` |
| Settings & Admin UI | `app/models/settings/general.rb`, `app/services/settings/general/upsert.rb`, `app/controllers/admin/settings/general_settings_controller.rb`, `app/views/admin/settings/forms/_agent_pages.html.erb` |
| Billboard Integration | `app/models/billboard.rb`, `app/helpers/billboard_helper.rb`, `app/helpers/admin/billboards_helper.rb`, `app/javascript/packs/admin/billboards.jsx`, `docs/billboards.md` |
