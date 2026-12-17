//! Pure-Rust core algorithms for Forem.
//!
//! This crate intentionally has **zero** dependencies on Ruby, `magnus`, or `rb-sys`.
//! Keeping core algorithms pure Rust allows the exact same code to be:
//! 1. Linked into the in-process `forem_native` Ruby C-ABI extension via `magnus` (Option A).
//! 2. Tested and benchmarked standalone with `cargo test` in milliseconds.
//! 3. Compiled to `wasm32-unknown-unknown` (Option B) or standalone Rust services in future phases.

pub mod agent_pages;
pub mod agent_pages_html;
pub mod ahoy_link;
pub mod analytics;
pub mod api_articles;
pub mod api_collections;
pub mod api_comments;
pub mod api_users;
pub mod article_activity;
pub mod article_score;
pub mod billboard_html;
pub mod calendar;
pub mod color;
pub mod comment_html;
pub mod comment_tree;
pub mod embed_html;
pub mod emoji;
pub(crate) mod emoji_data;
pub mod feed;
pub mod feed_events;
pub mod fixer;
pub mod homepage_articles;
pub mod html;
pub mod image;
pub mod image_ops;
pub mod json;
pub mod json_ld;
pub mod markdown;
pub mod metal;
pub mod notifications;
pub mod processed_html;
pub(crate) mod psl_data;
pub mod reactions;
pub mod redaction_metadata;
pub mod redcarpet;
pub mod rendered_markdown_sanitize;
pub mod rss;
pub mod rss_sanitize;
pub mod sanitize;
pub mod scrubber;
pub mod search_results;
pub mod sitemap;
pub mod social_image;
pub mod spam;
pub mod ssr;
pub mod stories_feed;
pub mod story_card;
pub mod svg;
pub mod svg_sanitize;
pub mod syntax;
pub(crate) mod syntax_data;
pub mod text;
pub mod text_html;
pub mod title;
pub mod transcript;
pub mod url;
