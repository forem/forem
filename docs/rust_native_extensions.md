# Rust Native Extensions (`forem_native`)

Forem uses an incremental, zero-deployment-overhead architecture (`gems/forem_native/`) to methodically rewrite CPU-bound and allocation-heavy Ruby hot paths into memory-safe Rust as the **single source of truth**.

---

## 1. Architectural Overview: Why Option A (`magnus` + `forem_core`)

To eliminate Ruby VM compute bottlenecks and Garbage Collection (GC) pressure without introducing sidecar containers, network hops, or duplicate code paths to maintain, Forem packages native optimizations as an in-process Ruby C-ABI extension in `gems/forem_native/`.

### Clean Two-Layer Separation (`forem_core` + `forem_native`)
Inside `gems/forem_native/`, the Cargo workspace is strictly divided into two crates:

1. **`crates/forem_core` (Pure Rust Core)**:
   - Accepts and returns standard Rust types (`&[u8]`, `&str`, structs, primitives).
   - Has **zero** dependencies on Ruby, `magnus`, or `rb-sys`.
   - Tested standalone via `cargo test` in milliseconds.
   - **Future-Proof Portability**: Because `forem_core` is pure Rust, the exact same crate powers in-process `magnus` C-ABI extensions today (**Option A**), can compile unchanged to `wasm32-unknown-unknown` if hard fuel-limited sandboxing is ever needed for untrusted plugins (**Option B**), and can be linked directly into standalone Rust query/HTTP services in future phases.
2. **`ext/forem_native` (Thin `magnus` Wrapper)**:
   - ~15–20 lines per function.
   - Borrows Ruby `RString` byte buffers in-place (`unsafe { text.as_slice() }`) with **zero serialization or memory copy** across the VM boundary, calls `forem_core`, and returns standard Ruby values onto Ruby's stack/heap.

---

## 2. Running Everywhere (Heroku, Railway, Render, AWS, DigitalOcean, Docker, Kamal, Local)

`forem_native` runs natively in every deployment environment without needing a feature flag or a duplicate runtime Ruby implementation:

1. **Docker / Kamal / AWS / DigitalOcean / Render / Railway (`Containerfile`)**:
   - `Containerfile` includes a dedicated `FROM rust:1.85-bullseye as rust-builder` multi-stage build that compiles `gems/forem_native` in `--release` mode for the target container architecture (`amd64` or `arm64`) and copies `libforem_native.so` into `${APP_HOME}/gems/forem_native/lib/forem_native/forem_native.so`.
   - Zero Rust compiler toolchain (`rustc`/`cargo`) remains in the final production image.
2. **Heroku / Render Native / Railway Buildpacks & GitHub Actions CI (`x86_64-linux`)**:
   - Because `magnus` + `rb-sys` resolves CRuby C-API symbols dynamically from the host `ruby` process at `dlopen` time (linking only against system `libc`), a single stripped `gems/forem_native/lib/forem_native/x86_64-linux/forem_native.so` (~313 KB) is committed in the repository and verified on every PR by `.github/workflows/forem-native.yml`.
   - Standard Heroku `heroku/ruby` dynos, PaaS buildpacks, and all 30 parallel CI RSpec nodes load `x86_64-linux/forem_native.so` immediately on boot with **zero buildpack changes and zero compile time**.
3. **Local Development (`arm64-darwin`, `x86_64-darwin`, `x86_64-linux`, `aarch64-linux`)**:
   - Precompiled `arm64-darwin/forem_native.bundle` (`313 KB`), `x86_64-darwin/forem_native.bundle` (`299 KB`), and `x86_64-linux/forem_native.so` (`311 KB`) binaries are committed directly to the repository (with `RUBY_PLATFORM` version suffixes like `arm64-darwin23` normalized automatically to `arm64-darwin`).
   - The Linux binaries (`x86_64-linux`, and `aarch64-linux` for Docker and devcontainers on Apple Silicon) must load in the pinned development base image (`Containerfile` `base`, currently Debian bookworm with glibc 2.36).  Build them with `scripts/build_forem_native_linux.sh` (it uses the `Containerfile` `rust-builder` stage), or download the `forem-native-x86_64-linux` / `forem-native-aarch64-linux` artifacts from the `build-linux-binaries` CI job, rather than building on a newer host such as an `ubuntu-24.04` runner (glibc 2.39).  `scripts/check_forem_native_loads.sh` and the `dev-image-load` CI job check this.
   - Developers cloning the repo on macOS (Apple Silicon or Intel) or Linux do **not** need Rust or `cargo` installed to boot Rails or run tests—it loads the precompiled binary in `<1ms`. Only contributors actively editing `.rs` files inside `gems/forem_native/` (or exotic platforms where `ForemNative.load_native!` auto-compiles via `cargo`) ever invoke the Rust compiler.

---

## 3. Methodical 5-Step Strangler Pattern for Porting Hot Paths

When porting a Ruby method to Rust (manually or via autonomous performance loops), follow this strict 5-step pattern:

### Step 1: Candidate Selection
Target leaf methods on hot spans (high `avg_other_ruby_ms` relative to DB/Redis I/O) that:
- Perform pure CPU work: Markdown/HTML/Liquid parsing, string scanning, regex passes, feed scoring math, or hot serialization helpers.
- Accept primitive inputs (`String`, `Array`, `Hash`, numbers) and return primitive outputs without performing ActiveRecord or Redis I/O inside the loop.

### Step 2: Pure-Rust Implementation in `forem_core` & Thin `magnus` Binding
- Implement the algorithm in `gems/forem_native/crates/forem_core/` with zero-allocation slices where possible and comprehensive Rust `#[test]` unit tests.
- Expose a thin wrapper on `ForemNative::Native` in `gems/forem_native/ext/forem_native/src/lib.rs` and expose the public method on `ForemNative`.

### Step 3: Clean Module Boundary (Single Source of Truth)
Delegate the Ruby call site cleanly to `ForemNative`. Do **not** add runtime `FeatureFlag` checks, `ENV` toggles (such as `FOREM_NATIVE_FORCE_FALLBACK`), or duplicate `ForemNative::RubyFallback` modules inside `gems/forem_native`:

```ruby
module MarkdownProcessor
  module ReadingTime
    WORDS_READ_PER_MINUTE = 275.0

    def self.calculate(content)
      ForemNative.calculate_reading_time(content.to_s)
    end
  end
end
```

- **When a Rust function handles 100% of inputs** (e.g., `MarkdownProcessor::ReadingTime.calculate`), call `ForemNative.<method>` directly and delete the old runtime Ruby code from `app/`.
- **When a Rust function intentionally handles a strict common-case domain and returns `nil` for quirky/out-of-domain inputs** (e.g., `ForemNative.color_brightness` returning `nil` for malformed hex strings or `NaN`/`Infinity` multipliers so Ruby's rescue/formatting quirks apply), keep the legacy edge-case handler as a private method in the host Ruby class (`ForemNative.color_brightness(...) || legacy_brightness(...)`) so constants/regexes remain in one place rather than duplicating them inside `gems/forem_native`.
- **Update all committed precompiled binaries** (`x86_64-linux/forem_native.so` and `aarch64-linux/forem_native.so` via `scripts/build_forem_native_linux.sh amd64 arm64`, `arm64-darwin/forem_native.bundle`, `x86_64-darwin/forem_native.bundle`) whenever adding a new native symbol so every platform exports the full `ForemNative::Native` API without needing `respond_to?` guards.

### Step 4: Differential Equivalence & Edge-Case Verification
Every ported function **must** include an RSpec suite (`spec/lib/forem_native_spec.rb`) verifying:
- `nil`, empty string, whitespace-only, punctuation-only, Unicode/emoji, and boundary inputs.
- **Differential Equivalence Testing**: Keep the legacy Ruby calculation in the spec as a reference oracle and assert `ForemNative.<method>(input) == legacy_ruby.<method>(input)` across `1,000+` randomized realistic inputs.

### Step 5: Mandatory Benchmark & Allocation Proof
Run `bundle exec rake forem_native:benchmark` and include both `benchmark-ips` throughput and `memory_profiler` allocation results in the PR description.

---

## 4. First Iteration Benchmark: `MarkdownProcessor::ReadingTime`

Previously, `MarkdownProcessor::Parser#calculate_reading_time` ran `@content.split(/\W+/).count`, allocating thousands of transient Ruby `String` and `Array` objects on every article render just to count word tokens.

Benchmarking a ~5,000-word Markdown article (`36,960` bytes) via `bundle exec rake forem_native:benchmark`:

| Metric | Legacy Ruby (`split(/\W+/).count`) | Rust (`magnus` + `forem_core`) | Improvement |
| :--- | :--- | :--- | :--- |
| **Throughput (`benchmark-ips`)** | `723.1 i/s` | `38,732.1 i/s` | **53.56x faster** |
| **Ruby Heap Allocations (10 runs)** | `99,640 objects` (`10.81 MB`) | `0 objects` (`0 B`) | **100% allocation elimination** |

---

## 5. Second Iteration Pattern: Coarse-Grained Service & Query-Pipeline Kernels (`forem_core::feed`)

While leaf string/color/URL helpers (Section 4) eliminate isolated micro-allocations, request-level service pipelines such as `/stories/feed` (`Stories::FeedsController#show` -> `FeedConfig.select_for_feed` -> `FeedConfig#score_sql` -> `Articles::Feeds::Custom#default_home_feed` -> `show.json.jbuilder`) suffer from **compound multi-step overhead**:
- The same `UserActivity#recently_viewed_articles` JSONB array is scanned and parsed via `String#to_datetime` (`Date._parse`) hundreds of times per request across `FeedConfig.active_user?`, `FeedConfig#score_sql`, and `Articles::Feeds::Custom#calculate_dynamic_shuffle_count`.
- Dynamic SQL scoring expression assembly (`FeedConfig#score_sql`) concatenates intermediate follow arrays, quotes tag/label literals in loops, formats 768-float `pgvector` embeddings via `Array#join(',')` (769 string allocations per call), and runs regex `String#squish` passes over multi-KB SQL strings.
- Post-query candidate ranking (`Articles::Feeds::Custom#weighted_shuffle`) and story serialization (`Article#video_duration_in_minutes`) allocate intermediate tuple arrays, boxed float sort keys, and `ActiveSupport::Duration` hashes on every story.

To optimize service and query-builder pipelines in a general-purpose, reusable way without disrupting ActiveRecord models or controller contracts, follow the **Two-Tier Composable Primitives + Pipeline Kernel Pattern** in `crates/forem_core/src/feed.rs`:

1. **Tier 1 — General-Purpose Composable Primitives**:
   Expose standalone, zero-allocation building blocks on `forem_core::feed` and `ForemNative` that any feed, digest, notification, or query builder can call independently:
   - `ForemNative.activity_distinct_days_since(entries, cutoff_time)` & `ForemNative.activity_pageviews_since(entries, cutoff_time)` — zero-allocation ISO-8601/SQL timestamp parsing + Howard Hinnant civil-date window aggregation.
   - `ForemNative.dynamic_shuffle_count(most_recent_timestamp, now_time, weight)` & `ForemNative.weighted_shuffle(items, shuffle_weight)` — candidate re-ranking and recency-weighted window sizing.
   - `ForemNative.sql_int_list(ids, empty_fallback)`, `ForemNative.sql_string_array_literal(items, pg_type)`, `ForemNative.sql_vector_literal(values)`, & `ForemNative.sql_squish(sql)` — reusable SQL literal/array/vector/whitespace primitives.
   - `ForemNative.format_video_duration(seconds)` — zero-`ActiveSupport::Duration` duration formatting for feed JSON serialization.
   - `ForemNative.score_followed_tags(...)`, `ForemNative.score_experience_level(...)`, `ForemNative.score_ai_disclosure(...)`, `ForemNative.filter_tracked_article_ids(...)`, & `ForemNative.order_subforem_ids(...)` — reusable article-scoring, pageview filtering, and subforem ordering primitives.
2. **Tier 2 — Single-Pass Coarse-Grained Pipeline Kernel**:
   Compose those Tier 1 primitives into single-pass Rust pipelines (`ForemNative.feed_config_score_sql`, `ForemNative.score_article_for_user`, `ForemNative.rank_articles_for_basic_feed`, `ForemNative.aggregate_recent_activity_metadata`, and `ForemNative.build_activity_heatmap_payload`) that borrow Ruby arrays and hashes in-place, scan shared inputs once, and return pre-sized results across a single FFI call.

Benchmarking the complete `/stories/feed` custom feed pipeline (`FeedConfig.active_user?` + `FeedConfig#score_sql` with 768-float embedding + `calculate_dynamic_shuffle_count` + `weighted_shuffle` + 35x `Article#video_duration_in_minutes`) via `bundle exec rake forem_native:benchmark`:

| Metric | Legacy Ruby (`/stories/feed` pipeline) | Rust (`magnus` + `forem_core::feed`) | Improvement |
| :--- | :--- | :--- | :--- |
| **Throughput (`benchmark-ips`)** | `663.7 i/s` | `13,675.9 i/s` | **20.61x faster** |
| **Ruby Heap Allocations (10 runs)** | `66,159 objects` (`5.49 MB`) | `1,760 objects` (`169.1 KB`) | **97.3% fewer objects / 96.9% less memory** |

---

## 6. Third Iteration Pattern: Batch View-Partial HTML Rendering Kernels (`forem_core::comment_tree` & `forem_core::story_card`)

On SSR HTML endpoints (`StoriesController#show`, `StoriesController#index`, `Stories::TaggedArticlesController#index`, `CollectionsController#show`), ActionView partial dispatch (`render partial: "articles/single_story"` or `comments/_comment` x50–60 per page) plus per-element Rails tag/route/color helpers (`ApplicationHelper#render_tag_link`) dominate pure-Ruby CPU and allocate ~200,000+ transient `SafeBuffer`, `Hash`, `Addressable::URI`, and `Color::CompareHex` objects per uncached page.

To move hot ERB collection trees/lists into Rust with 100% byte-for-byte HTML parity and zero Ruby VM callbacks inside the loop:
1. **Memoized Static View Context**: Cache locale-dependent `I18n.t(...)` templates (using placeholder sentinels such as `__FOREM_USER__`, `__FOREM_TITLE__`, `__FOREM_COUNT__`) and static `crayons_icon_tag` / `inline_svg_tag` fragments once per `(I18n.locale, feature_flags, brand_color)` tuple on the view helper.
2. **Deduplicated Flat Stride Buffers**: Extract authors, organizations, preloaded tag colors, and per-item scalar/string attributes into reusable flat Ruby `Array` buffers (`RArray::as_slice` + `RString::test_as_str`), borrowing UTF-8 slices in-place inside a single `unsafe` Magnus block with zero Ruby VM calls until the full HTML buffer is returned.
3. **Composable Tier 1 + Tier 2 Reuse**: `forem_core::story_card::push_tag_link` powers both standalone `ApplicationHelper#render_tag_link` (`StoriesController#show`, `/tags`, `/videos`) and inline tag-pill rendering inside `StoryCardHelper#render_story_cards` (`551 KB` for a 60-story feed + ~224 tag pills at **20.4x throughput** and **94.9% fewer Ruby allocations**).

---

## 7. Fourth Iteration Pattern: Zero-Subprocess Image & Avatar Manipulation (`forem_core::image_ops` & `forem_core::social_image`)

Spawning external ImageMagick CLI subprocesses (`identify`, `mogrify`, `convert`, `composite`) via `mini_magick` paid `fork`/`exec` latency on every upload and avatar signup, exposed ImageMagick's broad delegate/coder surface on untrusted uploads, and required the ~120+ MB `imagemagick` system package + `libfftw`/`liblqr`/`ghostscript` libraries in `Containerfile.base` and CI runners.

All image inspection, metadata stripping, CarrierWave resizing, SVG conversion, social card generation, and signup mascot rendering now run 100% in-process in memory-safe pure Rust with **zero new Cargo dependencies**:

- **Header Inspection & Frame Counting (`ForemNative.image_inspect` / `image_frame_count`)**: Parses JPEG, PNG/APNG, GIF, WebP (lossy/lossless/animated `VP8X`/`ANMF`), BMP, ICO, and SVG headers and animation frames directly from byte slices without decompressing pixels.
- **Lossless Container Stripping & EXIF Auto-Orientation (`ForemNative.image_strip_and_auto_orient`)**: Strips JPEG `APP1..APP13`/`APP15`/`COM` and trailing bytes after `EOI` (preserving progressive multi-`SOS` entropy scans losslessly when EXIF orientation is `1`, or pixel-orienting `2..8`), PNG/APNG `tEXt`/`zTXt`/`iTXt`/`tIME`/`eXIf` chunks, GIF Comment/XMP extensions (preserving `NETSCAPE2.0` loop counts), and WebP/Animated WebP `EXIF`/`XMP ` RIFF chunks.
- **CarrierWave Processors & SVG Rasterizer (`ForemNative.image_resize_to_fill`, `image_resize_to_limit`, `image_convert_to_png`)**: Premultiplied-alpha Lanczos3 resizing, 9-gravity cropping, pure-Rust baseline JPEG/BMP/ICO codecs, and W3C SVG 1.1 vector/gradient/`<text>` rasterization.
- **Procedural Signup Mascots & Subforem Social Cards (`ForemNative.render_profile_image_png`, `subforem_resize_png`, `subforem_social_image_png`)**: Anti-aliased scanline rasterization replacing `MiniMagick::Tool::Convert` and `Image#composite`.

| Operation | Legacy `MiniMagick` (CLI subprocess) | Rust (`magnus` + `forem_core`) | Speedup & Ruby Allocations (per call) |
| :--- | :--- | :--- | :--- |
| **`ProfileImageGenerator` (`400x400` PNG)** | `9.9 i/s` (`100.6 ms`) | `106.4 i/s` (`9.4 ms`) | **10.71x faster** (`16 objects`) |
| **Animated GIF `frame_count`** | `62.7 i/s` (`16.0 ms`) | `53,736.7 i/s` (`18.6 µs`) | **857.51x faster** (`3 objects`) |
| **CarrierWave `resize_to_fill` (`128x128`)** | `33.8 i/s` (`29.6 ms`) | `189.6 i/s` (`5.3 ms`) | **5.60x faster** (`6 objects`) |
| **SVG `convert_to_png`** | `32.9 i/s` (`30.4 ms`) | `10,007.0 i/s` (`0.10 ms`) | **304.06x faster** (`1 object`) |
| **Subforem social card composite (`1000x500`)** | `6.7 i/s` (`148.8 ms`) | `83.9 i/s` (`11.9 ms`) | **12.49x faster** (`6 objects`) |

---

## 8. Fifth Iteration Pattern: Unified Macro Rust SSR Engine (`forem_core::ssr`)

Production tracing (Better Stack) showed ActionView ERB template rendering had become the single largest pure-Ruby CPU consumer across DEV.to (~51% in `articles/show` + sub-partials, ~13% in `users/show` + `_sidebar`, ~1M/day renders of `shared/_billboard`, plus `layouts/application` wrapping 100% of HTML responses).

Rather than rewriting isolated leaf helpers, **`forem_core::ssr`** establishes a unified pure-Rust Server-Side Rendering (SSR) engine that composes existing `forem_core` primitives (`color::brightness`, `story_card::push_tag_link`, `text_html::sanitized_sidebar`, `emoji::parse_emojis`, `comment_tree` date/HTML helpers) inside single-buffer, zero-Ruby HTML renderers exposed via `app/helpers/forem_ssr_helper.rb`:

- **Shared SSR Primitives (`forem_core::ssr::writer`)**: Zero-allocation HTML, JS (`escape_javascript` + ERB `j`), and `ERB::Util.url_encode` escaping, UTF-8 char-safe truncation, localized `<time>` formatting, follow buttons, and reusable `shared/_profile_card_content`.
- **Billboard SSR (`forem_core::ssr::billboard`)**: Replaces `shared/_billboard.html.erb` + `shared/_billboard_header.html.erb` across all 6 placement layout branches (`plain`/embedded, `feed_*`, `home_hero`, `post_fixed_bottom`/`page_fixed_bottom` with persistent minimized `<template>`, `post_body_bottom` with `long_bb` Read More, and default sidebar).
- **Application Layout SSR (`forem_core::ssr::layout`)**: Replaces `layouts/application.html.erb`, `_styles`, `_top_bar`, `_logo`, `shared/_hamburger`, `articles/_reaction_category_resources`, and `_bottom_scripts` for both full document loads and InstantClick (`?i=i`) transitions, while preserving all existing fragment caches (`main-side-bar`, `footer-and-signup-modal`) and process-caching `layouts/_user_config` (eliminating per-request `themes/dark.css.squish`).
- **Article Show SSR (`forem_core::ssr::article_show`)**: Replaces `articles/show.html.erb` and its hot nested partial graph (`_actions`, `_multiple_reactions`, `_multireaction_button`, `_reaction_button`, `_multiple_engagements`, `_collection`, `_article_notice`, `_full_comment_area`, `comments/_sort_option`, `comments/_form`, `comments/_discussion_lock_reason`, `_comments_actions`, `_conduct_and_abuse_actions`, `_sticky_nav`, `_quickie_form`, and `:page_meta`). Combined with unwrapping `ArticleDecorator` in `CommentsHelper#native_nested_comments` (which previously caused `comment.commentable != commentable` to bypass `ForemNative.render_comment_tree` on `StoriesController#show`), the entire article page renders natively end-to-end.
- **User Profile SSR (`forem_core::ssr::user_profile`)**: Replaces `users/show.html.erb`, `users/_meta.html.erb`, `users/_metadata.html.erb`, `users/_sidebar.html.erb`, `users/_badges_area.html.erb`, `badges/_badge_detail.html.erb`, and `users/_github_repositories_area.html.erb` while preserving all four fragment cache boundaries and transparently deferring out-of-domain HTML5 profile fields to Loofah.

Benchmarking the verbatim pre-SSR compiled `ActionView::Template` ERB templates against the complete `ForemSsrHelper` + `forem_core::ssr` calls (including all Ruby helper input packing, `MemoryStore` caching, `Flipper.memoize = true`, and a `Nokogiri::HTML.fragment` DOM-parity check before each run via `bundle exec rake forem_native:benchmark_ssr`):

| SSR Workload (`bundle exec rake forem_native:benchmark_ssr`, 50 calls, `dom_match=true`) | Rendered HTML Size (Legacy / Native) | Compiled ActionView ERB (`i/s` / Objects / Bytes) | Complete `ForemSsrHelper` + Rust (`i/s` / Objects / Bytes) | Speedup & Allocation Reduction |
| :--- | :--- | :--- | :--- | :--- |
| **`shared/_billboard` + `_billboard_header`** | `8,194 B` / `8,191 B` | `6,011 i/s` · `15,265 objs` (`2.76 MB`) | `43,279 i/s` · `1,350 objs` (`497 KB`) | **7.20x faster** · **11.3x fewer objects** (`-82.0%` mem) |
| **`layouts/application` shell** | `11,710 B` / `11,673 B` | `108 i/s` · `1,565,078 objs` (`93.8 MB`) | `475 i/s` · `341,740 objs` (`20.8 MB`) | **4.38x–7.13x faster** · **4.58x fewer objects** (`-77.8%` mem) |
| **`articles/_actions` + reactions drawer** | `13,920 B` / `13,911 B` | `290 i/s` · `341,725 objs` (`22.9 MB`) | `5,144 i/s` · `15,958 objs` (`1.88 MB`) | **17.72x faster** · **21.4x fewer objects** (`-91.8%` mem) |
| **Full `articles/show` (header, actions, comments shell, sticky nav)** | `29,201 B` / `29,057 B` | `32.6 i/s` · `947,210 objs` (`74.2 MB`) | `343.7 i/s` · `58,705 objs` (`6.76 MB`) | **10.55x faster** · **16.1x fewer objects** (`-90.9%` mem) |
| **`users/show` header + metadata + 8 badges** | `16,802 B` / `16,496 B` | `50.3 i/s` · `847,737 objs` (`52.7 MB`) | `117.3 i/s` · `409,639 objs` (`24.5 MB`) | **2.33x faster** · **2.07x fewer objects** (`-53.6%` mem) |

> **Scope note**: These figures measure template rendering + helper input packing in isolation (in-process `ActionView::Template` vs. `ForemSsrHelper`), excluding database queries, Redis/Fastly I/O, and middleware; `layouts/application` and `users/show` include identical development-mode Sprockets lookups inside `ApplicationHelper#optimized_image_url` on both sides.

### SSR Security, Fail-Closed & Cache Isolation Invariants

Because `ForemSsrHelper` passes structured inputs across Magnus into `forem_core::ssr` and marks the rendered HTML `html_safe`, every native SSR entrypoint enforces three strict invariants (pinned in `spec/requests/forem_ssr_invariants_spec.rb`, `spec/helpers/forem_ssr_helper_spec.rb`, and `spec/lib/forem_native_spec.rb`):

1. **Contextual Escaping vs. Trusted Raw Slots**: All plain-text user/content/config fields are escaped in Rust for their exact output context (`push_html_escaped`, `push_js_then_html_escaped`, `push_url_encoded`, or read safely via HTML-escaped `data-*` attributes such as `#hero-html-wrapper[data-name]` rather than inline `<script>` string interpolation). Raw HTML slots accept **only** reviewed Rails-rendered fragments (`render(...)`, `crayons_icon_tag`, `javascript_include_tag`) or already-sanitized markup (e.g., `article.processed_html`, `billboard.processed_html`), while out-of-domain HTML5 user profile metadata returns `nil` from Rust and falls through to Rails' Loofah sanitizer via the explicit `metadata_override_html` slot (`legacy_user_profile_header_with_loofah_metadata` / `legacy_user_sidebar_profile_details`).
2. **Fail-Closed Encoding Normalization (`ForemSsrHelper::RenderError`)**: All 12 `ForemSsrHelper` entrypoints normalize convertible non-UTF-8 inputs (e.g., ASCII-only `ASCII-8BIT` strings) on retry and raise `ForemSsrHelper::RenderError` if a required native renderer still returns `nil`, preventing rejected inputs from silently producing blank `200 OK` edge-cacheable pages.
3. **Viewer-, Protocol-, Mount-, and Site-Isolated Process Caches**: Process-wide memoization in `ForemSsrHelper` (`SVG_AND_I18N_CACHE`, `USER_CONFIG_CACHE`) stores **only** viewer-independent static assets, SVGs, i18n strings, and precompiled theme CSS — never `current_user`, `session_current_user_id`, or per-request secrets — and keys every entry by all site/request inputs that affect it (`I18n.locale`, `InlineSvg::IdGenerator::Randomness`, `config.asset_host` / `ActionController::Base.asset_host`, `request.protocol`, `script_name` mount prefix, `ForemInstance.deployed_at`, `Rails.env`, and `Settings::UserExperience.primary_brand_color_hex`). On edge-cached paths (`RequestStore.store[:edge_caching_in_place]`), `render_native_application_layout` uses the site-level `Settings::UserExperience.primary_brand_color_hex` for `--profile-brand-color` instead of reading `current_user`.

---

## 9. Maintaining Embedded Static Datasets & Removed Gems

Several Ruby gems have been fully removed from `Gemfile` (or mirrored in `forem_core`) after porting their functionality into `gems/forem_native`. Because some of these libraries wrap static upstream standards or registries, contributors should be aware of which modules are pure math versus which embed static data tables that may occasionally be refreshed:

| Gem / Standard | Status in `Gemfile` | `forem_core` Module & Data File | Needs Periodic Data Updates? |
| :--- | :--- | :--- | :--- |
| **`wcag_color_contrast`** | **Removed** | `crates/forem_core/src/color.rs` (`wcag_contrast_ratio`) | **No** — Implements the fixed W3C WCAG 2.x relative luminance & contrast ratio formula. Pure math; no external data tables. |
| **`gemoji`** | **Removed** | `crates/forem_core/src/emoji.rs` & `emoji_data.rs` (`EMOJI_BLOB`, `EMOJI_ENTRIES`) | **Occasionally (Unicode releases)** — Upstream [`github/gemoji`](https://github.com/github/gemoji) (`db/emoji.json`) is a static JSON mapping of `:shortcode:` aliases to UTF-8 emoji sequences. Only changes when adopting a new Unicode Emoji release or adding custom shortcodes. |
| **`emoji_regex`** | **Removed** | `crates/forem_core/src/emoji.rs` & `emoji_data.rs` (`RGI_EMOJI_BLOB`, `RGI_EMOJI_ENTRIES`) | **Occasionally (Unicode releases)** — Upstream `emoji_regex` is a static list of Unicode `RGI_Emoji` sequences derived from Unicode's [`emoji-sequences.txt`](https://unicode.org/Public/emoji/latest/emoji-sequences.txt) and [`emoji-zwj-sequences.txt`](https://unicode.org/Public/emoji/latest/emoji-zwj-sequences.txt). Only changes when adopting a new Unicode Emoji release. |
| **`public_suffix`** | Transitive dep of `addressable` | `crates/forem_core/src/url.rs` & `psl_data.rs` (`PSL_BLOB`, `PSL_ENTRIES`) | **When `public_suffix` is bumped** — Mirrors the Mozilla Public Suffix List (`data/list.txt` inside the `public_suffix` gem). Regenerate `psl_data.rs` whenever `bundle update public_suffix` updates `Gemfile.lock`. |
| **`rouge`** | **Removed** | `crates/forem_core/src/syntax.rs` & `syntax_data.rs` (`LEXER_TAGS`, `LEXER_TITLES`, `LEXER_FAMILIES`, `REGISTRY_ENTRIES`, `MIMETYPE_ENTRIES`) | **Only when adding a new syntax language** — Embeds Rouge 4.7.0's 228 canonical lexer tags, human titles, 392 tag/alias/filename/extension entries, 296 MIME type mappings, and 34 pure-Rust Pygments/Rouge-token lexer families. |
| **`mini_magick`** (and OS **`imagemagick`**) | **Removed** (`Containerfile.base`, `Brewfile`, `ci.yml`, `Gemfile`) | `crates/forem_core/src/image_ops.rs` & `crates/forem_core/src/social_image/` (`avatar.rs`, `draw.rs`, `canvas.rs`, `font.rs`) | **No** — Implements standard container formats (JPEG, PNG/APNG, GIF, WebP, BMP, ICO, W3C SVG 1.1) and vector rasterization in pure Rust with zero external data tables. |

### How to Refresh `emoji_data.rs`, `psl_data.rs`, or `syntax_data.rs`
1. **Updating `emoji_data.rs` (Unicode Emoji / Gemoji)**:
   - `EMOJI_BLOB` and `EMOJI_ENTRIES` store all sorted `(alias, raw_utf8)` pairs from GitHub's `db/emoji.json` (`https://raw.githubusercontent.com/github/gemoji/master/db/emoji.json`), where each `u32` entry packs `(offset << 11) | (alias_len << 5) | raw_len`.
   - `RGI_EMOJI_BLOB` and `RGI_EMOJI_ENTRIES` store all unique UTF-8 `RGI_Emoji` sequences sorted by `(first_char_utf8_bytes, Reverse(byte_len), full_utf8_bytes)`, where each `u32` entry packs `(offset << 8) | (byte_len << 2) | (first_char_utf8_len - 1)`.
2. **Updating `psl_data.rs` (Mozilla Public Suffix List)**:
   - `PSL_BLOB` and `PSL_ENTRIES` store all ASCII rules from `PublicSuffix::List.default` (`Gem.loaded_specs["public_suffix"].full_gem_path + "/data/list.txt"`), sorted by rule label bytes with each `u32` entry packing `(offset << 10) | (len << 2) | kind`.
3. **Updating `syntax_data.rs` (Syntax Highlighting Language Registry)**:
   - `LEXER_TAGS`, `LEXER_TITLES`, and `LEXER_FAMILIES` store sorted canonical language tags, display titles, and `LexerFamily` mappings; `REGISTRY_ENTRIES` and `MIMETYPE_ENTRIES` store sorted `(key, tag_idx)` pairs for `O(log N)` binary search across tags, aliases, filenames, extensions, and MIME types.
4. **Rebuilding Precompiled Binaries**:
   - After updating any `.rs` data file in `crates/forem_core/src/`, run `bundle exec rake forem_native:rust_test` and recompile the committed platform binaries (`arm64-darwin/forem_native.bundle`, `x86_64-darwin/forem_native.bundle`, and `x86_64-linux/forem_native.so`).
