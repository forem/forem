//! Pure-Rust SSR engine for `app/views/users/show.html.erb` and its hot sub-partials:
//! - `app/views/users/_meta.html.erb` + noindex/nofollow (`render_user_meta`)
//! - `user-profile-header-area` cached header + `users/_metadata.html.erb` + `users/_badges_area.html.erb` + `badges/_badge_detail.html.erb` (`render_user_profile_header`)
//! - `user-profile-sidebar-additional` cached card: `users/_badges_area.html.erb` + member organizations + `users/_github_repositories_area.html.erb` (`render_user_sidebar_additional`)
//! - `user-profile-sidebar-profile-details` cached card (`render_user_sidebar_profile_details`)
//! - `user-profile-sidebar-stats` cached card (`render_user_sidebar_stats`)
//! - Outer `app/views/users/show.html.erb` page shell (`render_user_profile_page`)
//!
//! Zero Ruby or `magnus` dependencies.

use crate::color;
use crate::emoji;
use crate::ssr::writer::{
    push_html_escaped, push_i64, push_local_date, push_template_replace, push_usize,
};
use crate::text_html;

pub const DATE_PLACEHOLDER: &str = "__FOREM_DATE__";

/// Input for `app/views/users/_meta.html.erb` plus the `noindex`/`nofollow` meta block.
#[derive(Debug, Clone)]
pub struct UserMetaInput<'a> {
    pub user_url: &'a str,
    pub tag_line: &'a str,
    pub meta_keywords_default_setting: &'a str,
    pub og_title: &'a str,
    pub social_image_url: &'a str,
    pub community_name: &'a str,
    pub site_twitter_handle: &'a str,
    pub user_twitter_username: &'a str,
    pub has_stories: bool,
    pub rss_feed_url: &'a str,
    pub rss_title: &'a str,
    pub noindex: bool,
}

/// Renders `content_for :page_meta` on `app/views/users/show.html.erb`.
pub fn render_user_meta(input: &UserMetaInput<'_>) -> String {
    let mut out = String::with_capacity(1200 + input.tag_line.len());
    out.push_str("<link rel=\"canonical\" href=\"");
    push_html_escaped(&mut out, input.user_url);
    out.push_str("\" />\n<meta name=\"description\" content=\"");
    push_html_escaped(&mut out, input.tag_line);
    out.push_str("\">\n");
    if !input.meta_keywords_default_setting.trim().is_empty() {
        out.push_str("<meta name=\"keywords\" content=\"");
        push_html_escaped(&mut out, input.meta_keywords_default_setting);
        out.push_str("\">");
    }
    out.push_str("\n\n<meta property=\"og:type\" content=\"website\" />\n<meta property=\"og:url\" content=\"");
    push_html_escaped(&mut out, input.user_url);
    out.push_str("\" />\n<meta property=\"og:title\" content=\"");
    push_html_escaped(&mut out, input.og_title);
    out.push_str("\" />\n<meta property=\"og:image\" content=\"");
    push_html_escaped(&mut out, input.social_image_url);
    out.push_str("\" />\n<meta property=\"og:description\" content=\"");
    push_html_escaped(&mut out, input.tag_line);
    out.push_str("\" />\n<meta property=\"og:site_name\" content=\"");
    push_html_escaped(&mut out, input.community_name);
    out.push_str("\" />\n<meta name=\"twitter:card\" content=\"summary_large_image\">\n<meta name=\"twitter:site\" content=\"@");
    push_html_escaped(&mut out, input.site_twitter_handle);
    out.push_str("\">\n<meta name=\"twitter:creator\" content=\"@");
    push_html_escaped(&mut out, input.user_twitter_username);
    out.push_str("\">\n<meta name=\"twitter:title\" content=\"");
    push_html_escaped(&mut out, input.og_title);
    out.push_str("\">\n<meta name=\"twitter:description\" content=\"");
    push_html_escaped(&mut out, input.tag_line);
    out.push_str("\">\n<meta name=\"twitter:image:src\" content=\"");
    push_html_escaped(&mut out, input.social_image_url);
    out.push_str("\" />\n");
    if input.has_stories {
        out.push_str("<link rel=\"alternate\" type=\"application/rss+xml\" title=\"");
        push_html_escaped(&mut out, input.rss_title);
        out.push_str("\" href=\"");
        push_html_escaped(&mut out, input.rss_feed_url);
        out.push_str("\" />\n");
    }
    if input.noindex {
        out.push_str("<meta name=\"robots\" content=\"noindex\">\n<meta name=\"robots\" content=\"nofollow\">\n");
    }
    out
}

/// Badge group item for `users/_badges_area.html.erb` + `badges/_badge_detail.html.erb`.
#[derive(Debug, Clone, Copy)]
pub struct BadgeGroupItem<'a> {
    pub badge_id: i64,
    pub title: &'a str,
    pub description: &'a str,
    pub optimized_image_url: &'a str,
    pub count: usize,
    pub indicator_title: &'a str,
}

/// Social authentication link item in `users/show.html.erb` header.
#[derive(Debug, Clone, Copy)]
pub struct SocialLinkItem<'a> {
    pub url: &'a str,
    pub icon_html: &'a str,
}

/// Key/value profile field (`users/_metadata.html.erb` and `user-profile-sidebar-profile-details`).
#[derive(Debug, Clone, Copy)]
pub struct ProfileFieldItem<'a> {
    pub title: &'a str,
    pub value: &'a str,
}

/// Input for the `user-profile-header-area-*` cached block in `app/views/users/show.html.erb`.
#[derive(Debug, Clone)]
pub struct UserProfileHeaderInput<'a> {
    pub user_id: i64,
    pub username: &'a str,
    pub name: &'a str,
    pub user_is_spam: bool,
    pub user_signed_in: bool,
    pub user_trusted: bool,
    pub brand_bg: &'a str,
    pub profile_image_320: &'a str,
    pub follow_data_info_json: &'a str,
    pub label_follow: &'a str,
    pub overflow_icon_html: &'a str,
    pub label_block: &'a str,
    pub label_flag: &'a str,
    pub label_spam_or_unspam: &'a str,
    pub admin_user_path: &'a str,
    pub label_view_admin_profile: &'a str,
    pub user_url: &'a str,
    pub user_json_path: &'a str,
    pub subscription_icon_html: &'a str,
    pub community_leader_icon_html: &'a str,
    pub bio_text: &'a str,
    pub location: Option<&'a str>,
    pub location_icon_html: &'a str,
    pub cake_icon_html: &'a str,
    pub joined_template: &'a str,
    pub created_at_sec: i64,
    pub created_at_offset: i32,
    pub fmt_short: &'a str,
    pub fmt_short_with_year: &'a str,
    pub abbr_months: &'a [&'a str; 12],
    pub display_email_on_profile: bool,
    pub email: &'a str,
    pub email_icon_html: &'a str,
    pub website_url: Option<&'a str>,
    pub external_link_icon_html: &'a str,
    pub social_links: Vec<SocialLinkItem<'a>>,
    pub header_fields: Vec<ProfileFieldItem<'a>>,
    pub metadata_override_html: Option<&'a str>,
    pub badge_achievements_count: usize,
    pub badges: Vec<BadgeGroupItem<'a>>,
    pub badge_close_icon_html: &'a str,
    pub label_badges_heading: &'a str,
    pub label_badges_all: &'a str,
    pub label_more_info: &'a str,
}

/// Renders the cached `user-profile-header-area` block.
///
/// Returns `None` if any `header_fields` entry contains out-of-domain HTML5 that
/// `crate::text_html::sanitized_sidebar` defers to Ruby/Loofah.
pub fn render_user_profile_header(input: &UserProfileHeaderInput<'_>) -> Option<String> {
    let brand_color = color::brightness(input.brand_bg.as_bytes(), 0.88, false)
        .unwrap_or_else(|| input.brand_bg.to_string());
    let mut out = String::with_capacity(4096 + input.badges.len() * 512);

    out.push_str("<style>\n  :root {\n    --profile-brand-color: ");
    push_html_escaped(&mut out, &brand_color);
    out.push_str(";\n  }\n</style>\n<div class=\"brand-bg\">\n  <div class=\"crayons-layout crayons-layout--limited-l pt-7 m:pt-9\">\n    <header class=\"profile-header crayons-card mt-2\">\n      <div class=\"relative profile-header__top\">\n        <span class=\"crayons-avatar crayons-avatar--3xl\">\n          <img src=\"");
    push_html_escaped(&mut out, input.profile_image_320);
    out.push_str("\" width=\"128\" height=\"128\" alt=\"");
    push_html_escaped(&mut out, input.name);
    out.push_str(" profile picture\" class=\"crayons-avatar__image\">\n        </span>\n\n        <div class=\"profile-header__actions\">\n          <button id=\"user-follow-butt\" class=\"crayons-btn whitespace-nowrap follow-action-button follow-user\" data-info='");
    push_html_escaped(&mut out, input.follow_data_info_json);
    out.push_str("'>");
    push_html_escaped(&mut out, input.label_follow);
    out.push_str("</button>\n          <div class=\"profile-dropdown ml-2 s:relative hide-if-belongs-to-current-user-");
    push_i64(&mut out, input.user_id);
    out.push_str("\" data-username=\"");
    push_html_escaped(&mut out, input.username);
    out.push_str("\">\n            <button id=\"user-profile-dropdown\" aria-expanded=\"false\" aria-controls=\"user-profile-dropdownmenu\" aria-haspopup=\"true\" class=\"crayons-btn crayons-btn--ghost-dimmed crayons-btn--icon\">\n              ");
    out.push_str(input.overflow_icon_html);
    out.push_str("\n            </button>\n\n            <div id=\"user-profile-dropdownmenu\" class=\"crayons-dropdown left-2 right-2 s:right-0 s:left-auto top-100 mt-1\">\n");
    if input.user_signed_in {
        out.push_str("                <a href=\"javascript:void(0);\" id=\"user-profile-dropdownmenu-block-button\" data-profile-user-id=\"");
        push_i64(&mut out, input.user_id);
        out.push_str("\" class=\"border-none crayons-link crayons-link--block\">");
        push_html_escaped(&mut out, input.label_block);
        out.push_str("</a>\n                <a\n                  href=\"javascript:void(0);\"\n                  id=\"user-profile-dropdownmenu-flag-button\"\n                  data-profile-user-id=\"");
        push_i64(&mut out, input.user_id);
        out.push_str("\"\n                  data-profile-user-name=\"@");
        push_html_escaped(&mut out, input.username);
        out.push_str("\"\n                  class=\"border-none crayons-link crayons-link--block\">\n                  ");
        push_html_escaped(&mut out, input.label_flag);
        out.push_str("\n                </a>\n                <a\n                  href=\"javascript:void(0);\"\n                  id=\"user-profile-dropdownmenu-spam-button\"\n                  data-profile-user-id=\"");
        push_i64(&mut out, input.user_id);
        out.push_str("\"\n                  data-profile-user-name=\"@");
        push_html_escaped(&mut out, input.username);
        out.push_str("\"\n                  data-is-user-spam=\"");
        out.push_str(if input.user_is_spam { "true" } else { "false" });
        out.push_str("\"\n                  class=\"border-none crayons-link crayons-link--block\">\n                  ");
        push_html_escaped(&mut out, input.label_spam_or_unspam);
        out.push_str("\n                </a>\n                <span\n                  class=\"admin-actions hidden\"\n                  data-path=\"");
        push_html_escaped(&mut out, input.admin_user_path);
        out.push_str("\"\n                  data-text=\"");
        push_html_escaped(&mut out, input.label_view_admin_profile);
        out.push_str("\"></span>\n");
    }
    out.push_str(
        "              <span class=\"report-abuse-link-wrapper\" data-path=\"/report-abuse?url=",
    );
    push_html_escaped(&mut out, input.user_url);
    out.push_str("\"></span>\n            </div>\n          </div>\n        </div>\n      </div>\n\n      <div class=\"profile-header__details\" data-url=\"");
    push_html_escaped(&mut out, input.user_json_path);
    out.push_str("\">\n        <div class=\"items-center js-username-container mb-2\">\n          <h1 class=\"crayons-title lh-tight\">\n            ");
    push_html_escaped(&mut out, input.name);
    out.push('\n');
    let has_sub = !input.subscription_icon_html.trim().is_empty();
    let has_leader = !input.community_leader_icon_html.trim().is_empty();
    if has_sub || has_leader {
        out.push_str("              <span class=\"ml-2\">");
        if has_sub {
            out.push_str(input.subscription_icon_html);
        }
        if has_sub && has_leader {
            out.push(' ');
        }
        if has_leader {
            out.push_str(input.community_leader_icon_html);
        }
        out.push_str("</span>\n");
    }
    if input.user_is_spam {
        out.push_str(
            "              &nbsp;<span class=\"c-indicator c-indicator--danger\">Spam</span>\n",
        );
    }
    out.push_str("          </h1>\n        </div>\n\n        <p class=\"fs-base profile-header__bio m:fs-l color-base-90 mb-4 mx-auto max-w-100 m:max-w-75\">");
    push_html_escaped(&mut out, input.bio_text);
    out.push_str("</p>\n\n        <div class=\"profile-header__meta\">\n");

    if let Some(loc) = input.location {
        if !loc.trim().is_empty() {
            out.push_str("            <span class=\"profile-header__meta__item\">\n              ");
            out.push_str(input.location_icon_html);
            out.push_str("\n              <span>\n                ");
            push_html_escaped(&mut out, loc);
            out.push_str("\n              </span>\n            </span>\n");
        }
    }

    out.push_str("          <span class=\"profile-header__meta__item\">\n            ");
    out.push_str(input.cake_icon_html);
    out.push_str("\n            <span>\n              ");
    let mut joined_date = String::with_capacity(64);
    push_local_date(
        &mut joined_date,
        input.created_at_sec,
        input.created_at_offset,
        true,
        input.fmt_short,
        input.fmt_short_with_year,
        input.abbr_months,
    );
    push_template_replace(
        &mut out,
        input.joined_template,
        DATE_PLACEHOLDER,
        &joined_date,
        false,
    );
    out.push_str("\n            </span>\n          </span>\n");

    if input.display_email_on_profile {
        out.push_str("\n            <a href=\"mailto:");
        push_html_escaped(&mut out, input.email);
        out.push_str("\" class=\"profile-header__meta__item\">\n              ");
        out.push_str(input.email_icon_html);
        out.push_str("\n              <span>\n                ");
        push_html_escaped(&mut out, input.email);
        out.push_str("\n              </span>\n            </a>\n");
    }

    if let Some(website) = input.website_url {
        if !website.trim().is_empty() {
            out.push_str("\n            <a href=\"");
            push_html_escaped(&mut out, website);
            out.push_str("\" target=\"_blank\" rel=\"noopener me ");
            if !input.user_trusted {
                out.push_str("ugc");
            }
            out.push_str("\" class=\"profile-header__meta__item\">\n              ");
            out.push_str(input.external_link_icon_html);
            out.push_str("\n              <span>\n                ");
            push_html_escaped(&mut out, website);
            out.push_str("\n              </span>\n            </a>\n");
        }
    }

    for link in &input.social_links {
        out.push_str("\n            <a href=\"");
        push_html_escaped(&mut out, link.url);
        out.push_str("\" target=\"_blank\" rel=\"noopener me\" class=\"profile-header__meta__item p-1\">\n              ");
        out.push_str(link.icon_html);
        out.push_str("\n            </a>\n");
    }

    out.push_str("        </div>\n      </div>\n\n");

    // users/_metadata.html.erb
    if let Some(override_html) = input.metadata_override_html {
        out.push_str(override_html);
    } else if !input.header_fields.is_empty() {
        out.push_str("  <div class=\"profile-header__bottom fs-base\">\n");
        for field in &input.header_fields {
            let title_html = text_html::sanitized_sidebar(field.title)?;
            let value_html = text_html::sanitized_sidebar(field.value)?;
            out.push_str("      <div class=\"crayons-definition\">\n        <strong class=\"crayons-definition__title\">\n          ");
            out.push_str(&title_html);
            out.push_str(
                "\n        </strong>\n        <p class=\"crayons-definition__value\">\n        ",
            );
            out.push_str(&value_html);
            out.push_str("\n        </p>\n      </div>\n");
        }
        out.push_str("  </div>\n");
    }

    // >= 7 badges in header
    if input.badge_achievements_count >= 7 {
        let c = input.badge_achievements_count;
        let mut grid_class = String::with_capacity(48);
        grid_class.push_str("grid-cols-");
        push_usize(&mut grid_class, c.min(6));
        grid_class.push_str(" s:grid-cols-");
        push_usize(&mut grid_class, c.min(8));
        grid_class.push_str(" m:grid-cols-");
        push_usize(&mut grid_class, c.min(12));
        push_badges_area(
            &mut out,
            &input.badges,
            12,
            false,
            &grid_class,
            input.label_badges_heading,
            input.label_badges_all,
            input.badge_close_icon_html,
        );
    }

    out.push_str("\n      <div class=\"p-3 block m:hidden js-user-info-trigger-wrapper\">\n        <button type=\"button\" class=\"my-3 crayons-btn crayons-btn--outlined w-100 js-user-info-trigger\">");
    push_html_escaped(&mut out, input.label_more_info);
    out.push_str("</button>\n      </div>\n\n    </header>\n  </div>\n</div>\n");

    Some(out)
}

#[allow(clippy::too_many_arguments)]
fn push_badges_area(
    out: &mut String,
    badges: &[BadgeGroupItem<'_>],
    limit: usize,
    show_heading: bool,
    grid_class: &str,
    heading_text: &str,
    all_button_text: &str,
    close_icon_html: &str,
) {
    out.push_str("<div class=\"crayons-card crayons-card--secondary\">\n");
    if show_heading {
        out.push_str(
            "    <header class=\"crayons-card__header\">\n      <h3 class=\"crayons-subtitle-3\">",
        );
        push_html_escaped(out, heading_text);
        out.push_str("</h3>\n    </header>\n");
    }
    out.push_str("\n  <div class=\"crayons-card__body\">\n    <div class=\"grid gap-4 ");
    push_html_escaped(out, grid_class);
    out.push_str(" align-center items-center js-profile-badges\">\n");
    for (i, badge) in badges.iter().enumerate() {
        out.push_str("        <div role=\"button\" onclick=\"window.Forem.showModal({size: 'medium', showHeader: false, contentSelector: '#badge-");
        push_i64(out, badge.badge_id);
        out.push_str("', overlay: true, backdropDismissible: true})\"\n           title=\"");
        push_html_escaped(out, badge.title);
        out.push_str("\"\n           class=\"js-profile-badge ");
        if i >= limit {
            out.push_str("hidden");
        }
        out.push_str(" relative\">\n          <img src=\"");
        push_html_escaped(out, badge.optimized_image_url);
        out.push_str("\"\n               alt=\"");
        push_html_escaped(out, badge.title);
        out.push_str("\"\n               class=\"mx-auto w-75 h-auto align-middle\"\n               style=\"object-fit: contain; cursor: pointer; width: 100%; aspect-ratio: 1 / 1; max-width: 80px;\"\n               loading=\"lazy\" />\n");
        if badge.count > 1 {
            out.push_str("          <div class=\"badge-indicator\" title=\"");
            push_html_escaped(out, badge.indicator_title);
            out.push_str("\">");
            push_usize(out, badge.count);
            out.push_str("</div>\n");
        }
        out.push_str("        </div>\n\n        <template id=\"badge-");
        push_i64(out, badge.badge_id);
        out.push_str("\">\n<div class=\"badge_details\">\n  <div class=\"badge-image-container p-3\">\n    <img\n      class=\"badge-image\"\n      src=\"");
        push_html_escaped(out, badge.optimized_image_url);
        out.push_str("\"\n      alt=\"");
        push_html_escaped(out, badge.title);
        out.push_str(" badge\"\n      title=\"");
        push_html_escaped(out, badge.title);
        out.push_str("\"\n      loading=\"lazy\" />\n  </div>\n\n  <div class=\"badge_text_content\">\n    <h4 class=\"title fw-800 fs-l\">");
        push_html_escaped(out, badge.title);
        out.push_str("</h4>\n    <p class=\"description\">");
        push_html_escaped(out, badge.description);
        out.push_str(
            "</p>\n  </div>\n  <div class=\"close\" onclick=\"window.Forem.closeModal()\">\n    ",
        );
        out.push_str(close_icon_html);
        out.push_str("\n  </div>\n</div>\n        </template>\n");
    }
    out.push_str("    </div>\n");
    if limit > 1 && badges.len() > limit {
        out.push_str("\n      <button type=\"button\"\n              class=\"crayons-btn crayons-btn--ghost-brand crayons-btn--s w-100 mt-3 js-profile-badges-trigger\">\n        ");
        push_html_escaped(out, all_button_text);
        out.push_str("\n      </button>\n");
    }
    out.push_str("  </div>\n</div>\n");
}

/// Organization card item in `users/_sidebar.html.erb`.
#[derive(Debug, Clone, Copy)]
pub struct MemberOrgItem<'a> {
    pub slug: &'a str,
    pub name: &'a str,
    pub profile_image_90: &'a str,
}

/// GitHub repository item in `users/_github_repositories_area.html.erb`.
#[derive(Debug, Clone, Copy)]
pub struct GithubRepoItem<'a> {
    pub url: &'a str,
    pub name: &'a str,
    pub description: Option<&'a str>,
    pub fork: bool,
    pub language: Option<&'a str>,
    pub stargazers_count: i64,
    pub stars_label: &'a str,
}

/// Input for `user-profile-sidebar-additional-*` cached block in `app/views/users/_sidebar.html.erb`.
#[derive(Debug, Clone)]
pub struct UserSidebarAdditionalInput<'a> {
    pub badge_achievements_count: usize,
    pub badges: Vec<BadgeGroupItem<'a>>,
    pub badge_close_icon_html: &'a str,
    pub label_badges_heading: &'a str,
    pub label_badges_all: &'a str,
    pub member_orgs: Vec<MemberOrgItem<'a>>,
    pub label_orgs_heading: &'a str,
    pub repos: Vec<GithubRepoItem<'a>>,
    pub label_github_heading: &'a str,
    pub label_github_fork: &'a str,
}

/// Renders the cached `user-profile-sidebar-additional` block.
pub fn render_user_sidebar_additional(input: &UserSidebarAdditionalInput<'_>) -> String {
    let mut out = String::with_capacity(
        512 + input.badges.len() * 512 + input.member_orgs.len() * 256 + input.repos.len() * 320,
    );

    if input.badge_achievements_count > 0 && input.badge_achievements_count <= 6 {
        push_badges_area(
            &mut out,
            &input.badges,
            6,
            true,
            "grid-cols-3 s:grid-cols-4 m:grid-cols-2",
            input.label_badges_heading,
            input.label_badges_all,
            input.badge_close_icon_html,
        );
    }

    if !input.member_orgs.is_empty() {
        out.push_str("  <div class=\"crayons-card crayons-card--secondary crayons-layout__content\">\n    <header class=\"crayons-card__header\">\n      <h3 class=\"crayons-subtitle-3 spec-org-titles\">");
        push_html_escaped(&mut out, input.label_orgs_heading);
        out.push_str("</h3>\n    </header>\n    <div>\n");
        for org in &input.member_orgs {
            out.push_str("        <a href=\"/");
            push_html_escaped(&mut out, org.slug);
            out.push_str("\" class=\"flex items-center crayons-link crayons-link--contentful\">\n          <span class=\"crayons-logo crayons-logo--l mr-2 shrink-0\">\n            <img src=\"");
            push_html_escaped(&mut out, org.profile_image_90);
            out.push_str("\" alt=\"");
            push_html_escaped(&mut out, org.name);
            out.push_str(" profile image\" class=\"crayons-logo__image\" loading=\"lazy\" />\n          </span>\n          <h4 class=\"fs-base fw-medium\">");
            push_html_escaped(&mut out, org.name);
            out.push_str("</h4>\n        </a>\n");
        }
        out.push_str("    </div>\n  </div>\n");
    }

    if !input.repos.is_empty() {
        out.push_str("  <div class=\"crayons-card crayons-card--secondary\">\n    <header class=\"crayons-card__header\">\n      <h3 class=\"crayons-subtitle-3 flex items-center\">");
        push_html_escaped(&mut out, input.label_github_heading);
        out.push_str("</h3>\n    </header>\n\n    <div>\n");
        for repo in &input.repos {
            out.push_str("        <a href=\"");
            push_html_escaped(&mut out, repo.url);
            out.push_str("\" target=\"_blank\" rel=\"noopener\" class=\"crayons-link crayons-link--contentful\">\n          <p class=\"fw-bold flex items-center\">\n            ");
            push_html_escaped(&mut out, repo.name);
            out.push_str("\n          </p>\n");
            if let Some(desc) = repo.description {
                if !desc.trim().is_empty() {
                    out.push_str("            <p class=\"fs-s color-base-80 mb-1\">");
                    let parsed = emoji::parse_emojis(desc);
                    push_html_escaped(&mut out, &parsed);
                    out.push_str("</p>\n");
                }
            }
            out.push_str("          <p class=\"fs-s color-base-60 flex items-center\">\n");
            if repo.fork {
                out.push_str("              <span class=\"c-indicator mr-3\">");
                push_html_escaped(&mut out, input.label_github_fork);
                out.push_str("</span>\n");
            }
            if let Some(lang) = repo.language {
                out.push_str("              ");
                push_html_escaped(&mut out, lang);
                out.push('\n');
            }
            if repo.language.is_some() && repo.stargazers_count > 0 {
                out.push_str(
                    "              <span class=\"opacity-50 inline-block px-1\">&bull;</span>\n",
                );
            }
            if repo.stargazers_count > 0 {
                out.push_str("              ");
                push_html_escaped(&mut out, repo.stars_label);
                out.push('\n');
            }
            out.push_str("          </p>\n        </a>\n");
        }
        out.push_str("    </div>\n  </div>\n");
    }

    out
}

/// Renders the cached `user-profile-sidebar-profile-details-*` block.
///
/// Returns `None` if any field contains out-of-domain HTML5 that
/// `crate::text_html::sanitized_sidebar` defers to Ruby/Loofah.
pub fn render_user_sidebar_profile_details(fields: &[ProfileFieldItem<'_>]) -> Option<String> {
    if fields.is_empty() {
        return Some(String::new());
    }
    let mut out = String::with_capacity(fields.len() * 256);
    for field in fields {
        let title_html = text_html::sanitized_sidebar(field.title)?;
        let value_html = text_html::sanitized_sidebar(field.value)?;
        out.push_str("  <div class=\"crayons-card crayons-card--secondary\">\n    <header class=\"crayons-card__header\">\n      <h3 class=\"crayons-subtitle-3\">\n        ");
        out.push_str(&title_html);
        out.push_str(
            "\n      </h3>\n    </header>\n\n    <div class=\"crayons-card__body\">\n      ",
        );
        out.push_str(&value_html);
        out.push_str("\n    </div>\n  </div>\n");
    }
    Some(out)
}

/// Input for `user-profile-sidebar-stats-*` cached block.
#[derive(Debug, Clone, Copy)]
pub struct UserSidebarStatsInput<'a> {
    pub post_icon_html: &'a str,
    pub post_text: &'a str,
    pub comment_icon_html: &'a str,
    pub comment_text: &'a str,
    pub tag_icon_html: &'a str,
    pub tag_text: &'a str,
}

/// Renders the cached `user-profile-sidebar-stats` block.
pub fn render_user_sidebar_stats(input: &UserSidebarStatsInput<'_>) -> String {
    let mut out = String::with_capacity(768);
    out.push_str("<div class=\"crayons-card crayons-card--secondary p-4\">\n  <div class=\"flex items-center mb-4\">\n    ");
    out.push_str(input.post_icon_html);
    out.push_str("\n    ");
    push_html_escaped(&mut out, input.post_text);
    out.push_str("\n  </div>\n  <div class=\"flex items-center mb-4\">\n    ");
    out.push_str(input.comment_icon_html);
    out.push_str("\n    ");
    push_html_escaped(&mut out, input.comment_text);
    out.push_str("\n  </div>\n  <div class=\"flex items-center\">\n    ");
    out.push_str(input.tag_icon_html);
    out.push_str("\n    ");
    push_html_escaped(&mut out, input.tag_text);
    out.push_str("\n  </div>\n</div>\n");
    out
}

/// Input for the outer `app/views/users/show.html.erb` shell.
#[derive(Debug, Clone, Copy)]
pub struct UserProfilePageInput<'a> {
    pub internal_navigation: bool,
    pub user_signed_in: bool,
    pub json_ld_raw: Option<&'a str>,
    pub header_html: &'a str,
    pub data_params_json: &'a str,
    pub list_of: &'a str,
    pub feed_timeframe: &'a str,
    pub sidebar_additional_html: &'a str,
    pub sidebar_profile_details_html: &'a str,
    pub sidebar_stats_html: &'a str,
    pub main_feed_html: &'a str,
    pub label_loading: &'a str,
    pub scripts_html: &'a str,
}

/// Renders the full `app/views/users/show.html.erb` view.
pub fn render_user_profile_page(input: &UserProfilePageInput<'_>) -> String {
    let estimated = 2048
        + input.header_html.len()
        + input.sidebar_additional_html.len()
        + input.sidebar_profile_details_html.len()
        + input.sidebar_stats_html.len()
        + input.main_feed_html.len()
        + input.scripts_html.len();
    let mut out = String::with_capacity(estimated);

    out.push_str("<main id=\"main-content\">\n");
    if let Some(json_ld) = input.json_ld_raw {
        if !input.internal_navigation && !input.user_signed_in {
            out.push_str("<script type=\"application/ld+json\">\n  ");
            out.push_str(json_ld);
            out.push_str("\n</script>\n\n");
        }
    }
    out.push_str(input.header_html);
    out.push_str("\n<div\n  class=\"crayons-layout crayons-layout--limited-l crayons-layout--2-cols crayons-layout--2-cols--1-2 pt-4 m:pt-0\"\n  id=\"index-container\"\n  data-params=\"");
    push_html_escaped(&mut out, input.data_params_json);
    out.push_str("\" data-which=\"");
    push_html_escaped(&mut out, input.list_of);
    out.push_str("\"\n  data-tag=\"\"\n  data-feed=\"");
    push_html_escaped(&mut out, input.feed_timeframe);
    out.push_str("\"\n  data-articles-since=\"0\">\n\n  <div class=\"crayons-layout__sidebar-left crayons-layout__content\">\n    <div class=\"m:gap-4 hidden m:grid js-user-info\">\n");
    out.push_str(input.sidebar_additional_html);
    out.push_str(input.sidebar_profile_details_html);
    out.push_str(input.sidebar_stats_html);
    out.push_str("    </div>\n  </div>\n\n  <main class=\"crayons-layout__content articles-list\" id=\"articles-list\" data-follow-button-container=\"true\">\n    <div class=\"substories\" id=\"substories\">\n");
    out.push_str(input.main_feed_html);
    out.push_str(
        "    </div>\n    <div class=\"loading-articles\" id=\"loading-articles\">\n      ",
    );
    push_html_escaped(&mut out, input.label_loading);
    out.push_str("\n    </div>\n  </main>\n</div>\n</main>\n\n");
    out.push_str(input.scripts_html);
    out.push('\n');
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const EN_MONTHS: [&str; 12] = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];

    #[test]
    fn renders_user_meta_with_rss_and_noindex() {
        let html = render_user_meta(&UserMetaInput {
            user_url: "https://dev.to/alice",
            tag_line: "Rust & Ruby <dev>",
            meta_keywords_default_setting: "coding, software",
            og_title: "Alice - DEV Community",
            social_image_url: "https://dev.to/alice.png",
            community_name: "DEV Community",
            site_twitter_handle: "thepracticaldev",
            user_twitter_username: "alice",
            has_stories: true,
            rss_feed_url: "https://dev.to/feed/alice",
            rss_title: "DEV Community",
            noindex: true,
        });
        assert!(html.contains("<link rel=\"canonical\" href=\"https://dev.to/alice\" />"));
        assert!(
            html.contains("<meta name=\"description\" content=\"Rust &amp; Ruby &lt;dev&gt;\">")
        );
        assert!(html.contains("<meta name=\"keywords\" content=\"coding, software\">"));
        assert!(html.contains("<link rel=\"alternate\" type=\"application/rss+xml\" title=\"DEV Community\" href=\"https://dev.to/feed/alice\" />"));
        assert!(html.contains("<meta name=\"robots\" content=\"noindex\">"));
    }

    #[test]
    fn renders_user_profile_header_with_metadata_and_badges() {
        let html = render_user_profile_header(&UserProfileHeaderInput {
            user_id: 7,
            username: "alice",
            name: "Alice <Dev>",
            user_is_spam: false,
            user_signed_in: true,
            user_trusted: false,
            brand_bg: "#123456",
            profile_image_320: "/alice-320.png",
            follow_data_info_json: "{\"id\":7,\"name\":\"Alice's\"}",
            label_follow: "Follow",
            overflow_icon_html: "<svg/>",
            label_block: "Block @alice",
            label_flag: "Flag @alice",
            label_spam_or_unspam: "Mark as spam",
            admin_user_path: "/admin/member_manager/users/7",
            label_view_admin_profile: "View Admin Profile",
            user_url: "https://dev.to/alice",
            user_json_path: "/alice.json",
            subscription_icon_html: "<img class=\"sub\"/>",
            community_leader_icon_html: "",
            bio_text: "Building fast Rust SSR",
            location: Some("NYC"),
            location_icon_html: "<svg id=\"loc\"/>",
            cake_icon_html: "<svg id=\"cake\"/>",
            joined_template: "Joined on __FOREM_DATE__",
            created_at_sec: 1_704_067_200,
            created_at_offset: 0,
            fmt_short: "%b %-d",
            fmt_short_with_year: "%b %-d, %Y",
            abbr_months: &EN_MONTHS,
            display_email_on_profile: true,
            email: "alice@example.com",
            email_icon_html: "<svg id=\"mail\"/>",
            website_url: Some("https://alice.dev"),
            external_link_icon_html: "<svg id=\"ext\"/>",
            social_links: vec![SocialLinkItem {
                url: "https://github.com/alice",
                icon_html: "<svg id=\"gh\"/>",
            }],
            header_fields: vec![ProfileFieldItem {
                title: "Work",
                value: "Staff Engineer",
            }],
            metadata_override_html: None,
            badge_achievements_count: 8,
            badges: vec![BadgeGroupItem {
                badge_id: 1,
                title: "4 Week Streak",
                description: "Posted 4 weeks in a row",
                optimized_image_url: "/badge.png",
                count: 2,
                indicator_title: "Alice earned 2",
            }],
            badge_close_icon_html: "<svg id=\"x\"/>",
            label_badges_heading: "Badges",
            label_badges_all: "View all 8 badges",
            label_more_info: "More info about @alice",
        })
        .expect("plain text fields succeed");

        assert!(html.contains("--profile-brand-color: #102e4c;"));
        assert!(html
            .contains("data-info='{&quot;id&quot;:7,&quot;name&quot;:&quot;Alice&#39;s&quot;}'"));
        assert!(html.contains("rel=\"noopener me ugc\""));
        assert!(html.contains("<p>Staff Engineer</p>"));
        assert!(html.contains("grid-cols-6 s:grid-cols-8 m:grid-cols-8"));
        assert!(html.contains("<div class=\"badge-indicator\" title=\"Alice earned 2\">2</div>"));
    }

    #[test]
    fn renders_metadata_override_slot_after_profile_details_with_multibyte_name() {
        let html = render_user_profile_header(&UserProfileHeaderInput {
            user_id: 8,
            username: "jose",
            name: "José García",
            user_is_spam: false,
            user_signed_in: false,
            user_trusted: true,
            brand_bg: "#123456",
            profile_image_320: "/jose.png",
            follow_data_info_json: r#"{"id":8}"#,
            label_follow: "Follow",
            overflow_icon_html: "<svg/>",
            label_block: "",
            label_flag: "",
            label_spam_or_unspam: "",
            admin_user_path: "",
            label_view_admin_profile: "",
            user_url: "https://dev.to/jose",
            user_json_path: "/jose.json",
            subscription_icon_html: "",
            community_leader_icon_html: "",
            bio_text: "Builder",
            location: None,
            location_icon_html: "",
            cake_icon_html: "",
            joined_template: "Joined __FOREM_DATE__",
            created_at_sec: 1_704_067_200,
            created_at_offset: 0,
            fmt_short: "%b %-d",
            fmt_short_with_year: "%b %-d, %Y",
            abbr_months: &EN_MONTHS,
            display_email_on_profile: false,
            email: "",
            email_icon_html: "",
            website_url: None,
            external_link_icon_html: "",
            social_links: vec![],
            header_fields: vec![],
            metadata_override_html: Some(
                "  <div class=\"profile-header__bottom fs-base\"><p>Legacy Metadata</p></div>\n",
            ),
            badge_achievements_count: 0,
            badges: vec![],
            badge_close_icon_html: "",
            label_badges_heading: "",
            label_badges_all: "",
            label_more_info: "More info",
        })
        .expect("override renders cleanly");

        let details_pos = html.find("profile-header__details").expect("details");
        let name_pos = html.rfind("José García").expect("heading name");
        let meta_pos = html.find("Legacy Metadata").expect("override metadata");
        assert!(details_pos < name_pos && name_pos < meta_pos);
    }

    #[test]
    fn renders_sidebar_additional_with_emoji_github_repos() {
        let html = render_user_sidebar_additional(&UserSidebarAdditionalInput {
            badge_achievements_count: 1,
            badges: vec![BadgeGroupItem {
                badge_id: 10,
                title: "Helper",
                description: "Helped out",
                optimized_image_url: "/b.png",
                count: 1,
                indicator_title: "",
            }],
            badge_close_icon_html: "<svg/>",
            label_badges_heading: "Badges",
            label_badges_all: "All",
            member_orgs: vec![MemberOrgItem {
                slug: "forem",
                name: "Forem",
                profile_image_90: "/org.png",
            }],
            label_orgs_heading: "Organizations",
            repos: vec![GithubRepoItem {
                url: "https://github.com/forem/forem",
                name: "forem",
                description: Some("Community :rocket: <fast>"),
                fork: true,
                language: Some("Ruby"),
                stargazers_count: 22000,
                stars_label: "22000 stars",
            }],
            label_github_heading: "GitHub Repositories",
            label_github_fork: "Fork",
        });
        assert!(html.contains("Badges"));
        assert!(html.contains("Forem"));
        assert!(html.contains("Community 🚀 &lt;fast&gt;"));
        assert!(html.contains("22000 stars"));
    }

    #[test]
    fn renders_user_profile_page_with_follow_button_container_on_articles_list() {
        let html = render_user_profile_page(&UserProfilePageInput {
            internal_navigation: false,
            user_signed_in: true,
            json_ld_raw: None,
            header_html: "<header/>",
            data_params_json: r#"{"user_id":1}"#,
            list_of: "articles",
            feed_timeframe: "base-feed",
            sidebar_additional_html: "",
            sidebar_profile_details_html: "",
            sidebar_stats_html: "",
            main_feed_html: "<article/>",
            label_loading: "Loading...",
            scripts_html: "",
        });
        assert!(html.contains(
            "<main class=\"crayons-layout__content articles-list\" id=\"articles-list\" data-follow-button-container=\"true\">"
        ));
    }
}
