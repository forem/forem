//! Unified, composable Rust SSR (Server-Side Rendering) engine for Forem's hottest HTML views.
//!
//! This subsystem consolidates Forem's highest-leverage SSR rendering pipelines into pure Rust
//! with **zero** Ruby, `magnus`, or `rb-sys` dependencies:
//! - [`writer`]: Shared zero-allocation HTML/attribute/JS/URL escaping, date formatting,
//!   placeholder interpolation, follow buttons, and profile card rendering.
//! - [`billboard`]: Full `shared/_billboard.html.erb` + `shared/_billboard_header.html.erb`
//!   renderer covering all 6 placement layout variants (~1M+ renders/day).
//! - [`layout`]: Full `layouts/application.html.erb` application shell renderer covering
//!   100% of HTML pages (both full loads and InstantClick `?i=i` partial transitions).
//! - [`article_show`]: Full `articles/show.html.erb` page renderer + `<head>` metadata +
//!   `_actions` + `_multiple_reactions` + `_sticky_nav` + `_collection` + `_full_comment_area`.
//! - [`user_profile`]: Full `users/show.html.erb` profile page, `<head>` metadata, header,
//!   sidebar, badges, and GitHub repositories renderer.

pub mod article_show;
pub mod billboard;
pub mod layout;
pub mod user_profile;
pub mod writer;
