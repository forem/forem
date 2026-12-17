//! Native SSR renderer for `app/views/shared/_billboard.html.erb` and
//! `app/views/shared/_billboard_header.html.erb`.
//!
//! Covers DEV.to's highest-frequency template (~1M+ renders/day across `BillboardsController#show`,
//! `layouts/_footer.html.erb`, homepage sidebars, and article pages).

use crate::ssr::writer::{push_html_escaped, push_i64};

const LONG_BB_BASE_STYLE: &str = "\
<style>
  .long-bb-body {
    max-height: calc(100vh - 200px);
    overflow: hidden;
  }
  .long-bb-bottom {
    height: 180px;
    background: linear-gradient(to top, var(--card-bg), transparent);
    margin-top: -180px;
    position:relative;
    z-index: 5;
  }
";

const NON_EMBED_BILLBOARD_STYLE: &str = "\
  :where(.crayons-layout__sidebar-left, .crayons-layout__sidebar-right),
  :where(.crayons-layout__content, .crayons-layout__sidebar-left, .crayons-layout__sidebar-right, .sidebar-sticky-container) > :where(*) {
    min-width: 0;
  }
  :where(.bb-shuffle-group, .crayons-article-sticky, .crayons-layout__comments-billboard, .js-bb-c, .js-billboard-container, .new-bb-container, .sidebar-bb, .below-post-bb, .feed-bb-c),
  :where(.bb-shuffle-group, .crayons-article-sticky, .crayons-layout__comments-billboard, .js-bb-c, .js-billboard-container, .new-bb-container, .sidebar-bb, .below-post-bb, .feed-bb-c) > :where(*) {
    min-width: 0;
    max-width: 100%;
  }
  :where([data-display-unit]:not([data-context-type='embed'])) {
    min-width: 0;
    overflow-wrap: break-word;
  }
  :where(.crayons-bb--plain) {
    display: flow-root;
    position: relative;
    box-sizing: border-box;
    min-width: 0;
    max-width: 100%;
  }
  :where(.text-styles--billboard) {
    min-width: 0;
    max-width: 100%;
  }
  :where(.billboard-shadow-host) {
    display: block;
    min-width: 0;
    max-width: 100%;
    isolation: isolate;
    contain: layout style;
  }
  :where(.crayons-bb--plain, .text-styles--billboard:not(.popover-billboard__content)) {
    overflow-x: clip;
    overflow-clip-margin: 4px;
  }
  :where([data-display-unit]:not([data-context-type='embed'])) :where(img, video, canvas, iframe) {
    max-width: 100%;
  }
  :where([data-display-unit]:not([data-context-type='embed'])) :where(img[width]:not([width='']), video[width]:not([width='']), img:not([height]), video:not([height]), img[height=''], video[height='']) {
    height: auto;
  }
";

/// Static locale strings, pre-rendered SVG icons, and community defaults shared across billboard renders.
#[derive(Debug, Clone)]
pub struct BillboardStaticContext<'a> {
    pub community_name: &'a str,
    pub label_promoted: &'a str,
    pub label_menu_aria: &'a str,
    pub label_what_is: &'a str,
    pub label_manage_prefs: &'a str,
    pub label_edit_billboard: &'a str,
    pub label_report_billboard: &'a str,
    pub icon_overflow_html: &'a str,
    pub icon_info_html: &'a str,
    pub icon_setting_html: &'a str,
    pub icon_edit_html: &'a str,
    pub icon_flag_html: &'a str,
    pub icon_x_html: &'a str,
    pub icon_chevron_down_html: &'a str,
    pub survey_script: &'a str,
}

/// Per-billboard dynamic inputs for rendering `shared/_billboard.html.erb`.
#[derive(Debug, Clone)]
pub struct BillboardRenderInput<'a> {
    pub id: Option<i64>,
    pub placement_area: &'a str,
    pub is_embedded_placement: bool,
    pub template: &'a str,
    pub color: Option<&'a str>,
    pub type_of: &'a str,
    pub special_behavior: Option<&'a str>,
    pub dismissal_sku: Option<&'a str>,
    pub browser_context: Option<&'a str>,
    pub custom_display_label: Option<&'a str>,
    pub page_id: Option<i64>,
    pub article_id: Option<i64>,
    pub data_context_type: &'a str,
    pub hidden_by_default: bool,
    pub viewer_country: Option<&'a str>,
    pub anonymous_tracking_allowed: bool,
    pub user_signed_in: bool,
    pub org_path: Option<&'a str>,
    pub org_name: Option<&'a str>,
    pub org_profile_image_64: Option<&'a str>,
    pub processed_html_final: &'a str,
    pub body_html: &'a str,
    pub minimized_processed_html: Option<&'a str>,
    pub minimized_body_html: Option<&'a str>,
}

#[inline]
fn push_opt_i64(out: &mut String, value: Option<i64>) {
    if let Some(id) = value {
        push_i64(out, id);
    }
}

#[inline]
fn is_present(opt: Option<&str>) -> Option<&str> {
    opt.filter(|s| !s.trim().is_empty())
}

fn push_style_string(
    out: &mut String,
    color: Option<&str>,
    placement_area: &str,
    strip_bottom: bool,
) {
    if let Some(c) = is_present(color) {
        out.push_str("border: 1px solid ");
        push_html_escaped(out, c);
        out.push(';');
        if placement_area.contains("fixed_") && !strip_bottom {
            out.push_str(" border-bottom: none;");
        }
    }
}

fn push_type_of_display(out: &mut String, type_of: &str) {
    if type_of == "external" {
        out.push_str("partner");
    } else if type_of.contains("external") {
        push_html_escaped(out, &type_of.replace("external", "partner"));
    } else {
        push_html_escaped(out, type_of);
    }
}

fn push_billboard_data_attributes(out: &mut String, input: &BillboardRenderInput<'_>) {
    out.push_str("data-placement-area=\"");
    push_html_escaped(out, input.placement_area);
    out.push('"');
    if input.hidden_by_default {
        out.push_str(" data-placement-hidden=\"true\"");
    }
    if let Some(country) = input.viewer_country {
        out.push_str(" data-viewer-country=\"");
        push_html_escaped(out, country);
        out.push('"');
    }
    if input.anonymous_tracking_allowed {
        out.push_str(" data-anonymous-tracking-allowed=\"true\"");
    }
}

fn push_billboard_header(
    out: &mut String,
    ctx: &BillboardStaticContext<'_>,
    input: &BillboardRenderInput<'_>,
) {
    out.push_str("<div class=\"crayons-bb__header relative\">\n");
    let custom_label = is_present(input.custom_display_label);
    let has_org = input.org_path.is_some();
    let is_community_or_external = input.type_of == "community" || input.type_of == "external";

    if (has_org || custom_label.is_some()) && is_community_or_external {
        out.push_str("    <div class=\"flex\">\n");
        if let Some(label) = custom_label {
            out.push_str("        <div class=\"crayons-bb__title\">");
            push_html_escaped(out, label);
            out.push_str("</div>\n");
        } else if let (Some(org_path), Some(org_name), Some(org_img)) =
            (input.org_path, input.org_name, input.org_profile_image_64)
        {
            out.push_str("        <a href=\"");
            push_html_escaped(out, org_path);
            out.push_str("\" target=\"_blank\" rel=\"noopener\" class=\"flex\" style=\"align-items: center;\">\n          <img width=\"20\" height=\"20\" class=\"radius-default crayons-bb__image\" src=\"");
            push_html_escaped(out, org_img);
            out.push_str("\" alt=\"profile\" loading=\"lazy\" />\n          <div class=\"crayons-bb__title ml-2\">");
            push_html_escaped(out, org_name);
            out.push_str("</div>\n        </a>\n");
        }
        if input.type_of == "external" {
            out.push_str("        <span class=\"crayons-bb__indicator c-indicator c-indicator--subtle c-indicator--round fs-2xs fw-medium ml-2 py-1 px-2\">");
            push_html_escaped(out, ctx.label_promoted);
            out.push_str("</span>\n");
        }
        out.push_str("    </div>\n");
    } else {
        out.push_str("    <div class=\"crayons-bb__title\">");
        push_html_escaped(out, custom_label.unwrap_or(ctx.community_name));
        out.push_str("</div>\n");
    }

    out.push_str("\n  <button id=\"sponsorship-dropdown-trigger-");
    push_opt_i64(out, input.id);
    out.push_str("\" aria-controls=\"sponsorship-dropdown-");
    push_opt_i64(out, input.id);
    out.push_str("\" aria-expanded=\"false\" aria-haspopup=\"true\"\n    class=\"dropBtn crayons-bb__dropdown crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\"\n    aria-label=\"");
    push_html_escaped(out, ctx.label_menu_aria);
    out.push_str("\">\n      ");
    out.push_str(ctx.icon_overflow_html);
    out.push_str("\n  </button>\n\n  <div id=\"sponsorship-dropdown-");
    push_opt_i64(out, input.id);
    out.push_str("\" class=\"crayons-dropdown bb-dropdown right-0\">\n    <ul class=\"list-none m-0\">\n        <li>\n          <a class=\"crayons-link crayons-link--block\" href='/billboards'>\n            ");
    out.push_str(ctx.icon_info_html);
    out.push_str("\n            ");
    push_html_escaped(out, ctx.label_what_is);
    out.push_str("\n          </a>\n        </li>\n      <li>\n        <a class=\"crayons-link crayons-link--block\" href='/settings/customization#sponsors'>\n          ");
    out.push_str(ctx.icon_setting_html);
    out.push_str("\n          ");
    push_html_escaped(out, ctx.label_manage_prefs);
    out.push_str("\n        </a>\n      </li>\n");

    if input.user_signed_in {
        out.push_str("        <li class=\"js-admin-billboard-link hidden\">\n          <a class=\"crayons-link crayons-link--block\" href=\"/admin/customization/billboards/");
        push_opt_i64(out, input.id);
        out.push_str("/edit\" data-no-instant>\n            ");
        out.push_str(ctx.icon_edit_html);
        out.push_str("\n            ");
        push_html_escaped(out, ctx.label_edit_billboard);
        out.push_str("\n          </a>\n        </li>\n");
    }

    out.push_str("      <hr />\n      <li>\n        <a class=\"crayons-link crayons-link--block\" href=\"/report-abuse?billboard=");
    push_opt_i64(out, input.id);
    out.push_str("\">\n          ");
    out.push_str(ctx.icon_flag_html);
    out.push_str("\n          ");
    push_html_escaped(out, ctx.label_report_billboard);
    out.push_str("\n        </a>\n      </li>\n    </ul>\n  </div>\n</div>");
}

/// Renders the complete `shared/_billboard.html.erb` + `shared/_billboard_header.html.erb` HTML.
pub fn render_billboard_html(
    ctx: &BillboardStaticContext<'_>,
    input: &BillboardRenderInput<'_>,
) -> String {
    let mut out = String::with_capacity(
        2600 + input.body_html.len() + input.minimized_body_html.map_or(0, str::len),
    );
    push_billboard_html(&mut out, ctx, input);
    out
}

/// Appends the rendered `shared/_billboard.html.erb` HTML into `out`.
pub fn push_billboard_html(
    out: &mut String,
    ctx: &BillboardStaticContext<'_>,
    input: &BillboardRenderInput<'_>,
) {
    out.push_str(LONG_BB_BASE_STYLE);
    if !input.is_embedded_placement {
        out.push_str(NON_EMBED_BILLBOARD_STYLE);
    }
    out.push_str("</style>\n\n");

    let has_survey = input.processed_html_final.contains("ltag-survey");
    let special = input.special_behavior.unwrap_or("");
    let dismissal = input.dismissal_sku.unwrap_or("");

    if input.template == "plain" || input.is_embedded_placement {
        out.push_str("  <div\n");
        if !input.is_embedded_placement {
            out.push_str("    class=\"crayons-bb--plain\"\n");
        }
        out.push_str("    style=\"");
        push_style_string(out, input.color, input.placement_area, false);
        out.push_str("\"\n    data-display-unit data-id=\"");
        push_opt_i64(out, input.id);
        out.push_str("\"\n    ");
        push_billboard_data_attributes(out, input);
        out.push_str("\n    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n    data-context-type=\"");
        push_html_escaped(out, input.data_context_type);
        out.push_str("\"\n    data-special=\"");
        push_html_escaped(out, special);
        out.push_str("\"\n    data-article-id=\"");
        if let Some(aid) = input.article_id {
            push_i64(out, aid);
        }
        out.push_str("\"\n    data-type-of=\"");
        push_type_of_display(out, input.type_of);
        out.push_str("\">\n      ");
        out.push_str(input.body_html);
        out.push_str("\n  </div>\n");
    } else if input.placement_area.starts_with("feed_") {
        out.push_str("  <div class=\"crayons-story crayons-story__billboard bb-placement js-billboard\"\n    style=\"");
        push_style_string(out, input.color, input.placement_area, false);
        out.push_str("\"\n    data-display-unit data-id=\"");
        push_opt_i64(out, input.id);
        out.push_str("\"\n    ");
        push_billboard_data_attributes(out, input);
        out.push_str("\n    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n    data-context-type=\"");
        push_html_escaped(out, input.data_context_type);
        out.push_str("\"\n    data-dismissal-sku=\"");
        push_html_escaped(out, dismissal);
        out.push_str("\"\n    data-special=\"");
        push_html_escaped(out, special);
        out.push_str("\"\n    data-article-id=\"");
        if let Some(aid) = input.article_id {
            push_i64(out, aid);
        }
        out.push_str("\"\n    data-type-of=\"");
        push_type_of_display(out, input.type_of);
        out.push_str("\">\n    <div class=\"crayons-story__body\">\n      <div class=\"crayons-story__top flex\">\n        ");
        push_billboard_header(out, ctx, input);
        out.push('\n');
        if is_present(input.dismissal_sku).is_some() {
            out.push_str("          <button id=\"sponsorship-close-trigger-");
            push_opt_i64(out, input.id);
            out.push_str("\" aria-controls=\"sponsorship-close-");
            push_opt_i64(out, input.id);
            out.push_str("\"\n            class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\">\n              ");
            out.push_str(ctx.icon_x_html);
            out.push_str("\n          </button>\n");
        }
        out.push_str("      </div>\n      <div class=\"crayons-story__indention-billboard\">\n        <div class=\"text-styles text-styles--billboard\">\n          ");
        out.push_str(input.body_html);
        out.push_str("\n        </div>\n      </div>\n    </div>\n  </div>\n");
    } else if input.placement_area == "home_hero" {
        out.push_str("  <div class=\"crayons-card crayons-card--secondary crayons-bb crayons-story__billboard hero-billboard js-billboard\"\n    style=\"");
        push_style_string(out, input.color, input.placement_area, false);
        out.push_str("\"\n    data-display-unit data-id=\"");
        push_opt_i64(out, input.id);
        out.push_str("\"\n    ");
        push_billboard_data_attributes(out, input);
        out.push_str("\n    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n    data-context-type=\"");
        push_html_escaped(out, input.data_context_type);
        out.push_str("\"\n    data-dismissal-sku=\"");
        push_html_escaped(out, dismissal);
        out.push_str("\"\n    data-special=\"");
        push_html_escaped(out, special);
        out.push_str("\"\n    data-article-id=\"");
        if let Some(aid) = input.article_id {
            push_i64(out, aid);
        }
        out.push_str("\"\n    data-type-of=\"");
        push_type_of_display(out, input.type_of);
        out.push_str("\">\n    <div class=\"flex\">\n      ");
        push_billboard_header(out, ctx, input);
        out.push_str("\n      <button id=\"sponsorship-close-trigger-");
        push_opt_i64(out, input.id);
        out.push_str("\" aria-controls=\"sponsorship-close-");
        push_opt_i64(out, input.id);
        out.push_str("\"\n        class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\">\n          ");
        out.push_str(ctx.icon_x_html);
        out.push_str("\n      </button>\n    </div>\n    <div class=\"p-1 text-styles text-styles--billboard\">\n      ");
        out.push_str(input.body_html);
        out.push_str("\n    </div>\n  </div>\n");
    } else if input.placement_area == "post_fixed_bottom"
        || input.placement_area == "page_fixed_bottom"
    {
        let is_persistent = special == "persistent";
        out.push_str("  <div class=\"crayons-card crayons-card--secondary crayons-bb popover-billboard crayons-story__billboard js-billboard fixed bottom-0 left-0 right-0\"\n    style=\"");
        push_style_string(out, input.color, input.placement_area, false);
        out.push_str("\"\n    data-display-unit data-id=\"");
        push_opt_i64(out, input.id);
        out.push_str("\"\n    ");
        push_billboard_data_attributes(out, input);
        out.push_str("\n    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n    data-context-type=\"");
        push_html_escaped(out, input.data_context_type);
        out.push_str("\"\n    data-dismissal-sku=\"");
        push_html_escaped(out, dismissal);
        out.push_str("\"\n    data-special=\"");
        push_html_escaped(out, special);
        out.push_str("\"\n    data-browser-context=\"");
        push_html_escaped(out, input.browser_context.unwrap_or(""));
        out.push_str("\"\n");
        if input.placement_area == "post_fixed_bottom" && input.article_id.is_some() {
            out.push_str("      data-article-id=\"");
            if let Some(aid) = input.article_id {
                push_i64(out, aid);
            }
            out.push_str("\"\n");
        } else {
            out.push_str("      data-page-id=\"");
            if let Some(pid) = input.page_id {
                push_i64(out, pid);
            }
            out.push_str("\"\n");
        }
        out.push_str("    data-type-of=\"");
        push_type_of_display(out, input.type_of);
        out.push_str("\">\n    <div class=\"popover-billboard__header flex\">\n      ");
        push_billboard_header(out, ctx, input);
        out.push_str("\n      <button id=\"sponsorship-close-trigger-");
        push_opt_i64(out, input.id);
        out.push_str("\" aria-controls=\"sponsorship-close-");
        push_opt_i64(out, input.id);
        out.push_str("\"\n        aria-label=\"");
        if is_persistent {
            out.push_str("Minimize billboard");
        } else {
            out.push_str("Dismiss billboard");
        }
        out.push_str("\"\n        class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon popover-billboard__close\">\n          ");
        if is_persistent {
            out.push_str(ctx.icon_chevron_down_html);
        } else {
            out.push_str(ctx.icon_x_html);
        }
        out.push_str("\n      </button>\n    </div>\n    <div class=\"popover-billboard__content text-styles text-styles--billboard\">\n      ");
        out.push_str(input.body_html);
        out.push_str("\n    </div>\n");
        if is_persistent && is_present(input.minimized_processed_html).is_some() {
            out.push_str("      <template class=\"js-minimized-template\">\n        <div class=\"crayons-card crayons-card--secondary crayons-bb bb-placement js-billboard\"\n          style=\"");
            push_style_string(out, input.color, input.placement_area, true);
            out.push_str("\"\n          data-display-unit data-id=\"");
            push_opt_i64(out, input.id);
            out.push_str("\"\n          ");
            push_billboard_data_attributes(out, input);
            out.push_str("\n          data-category-click=\"click\"\n          data-category-impression=\"impression\"\n          data-context-type=\"");
            push_html_escaped(out, input.data_context_type);
            out.push_str("\"\n          data-special=\"");
            push_html_escaped(out, special);
            out.push_str("\"\n          data-article-id=\"");
            if let Some(aid) = input.article_id {
                push_i64(out, aid);
            }
            out.push_str("\"\n          data-type-of=\"");
            push_type_of_display(out, input.type_of);
            out.push_str("\">\n          ");
            push_billboard_header(out, ctx, input);
            out.push_str("\n          <div class=\"p-1 pt-3 text-styles text-styles--billboard\">\n            ");
            out.push_str(input.minimized_body_html.unwrap_or(""));
            out.push_str("\n          </div>\n        </div>\n      </template>\n");
        }
        out.push_str("  </div>\n");
    } else if input.placement_area == "post_body_bottom"
        || input.placement_area == "post_body_bottom_secondary"
    {
        let long_bb = input.processed_html_final.chars().count() > 750 && !has_survey;
        out.push_str("  <div class=\"crayons-card crayons-card--secondary crayons-bb js-billboard body-billboard mb-2 mt-6\"\n    style=\"");
        push_style_string(out, input.color, input.placement_area, false);
        out.push_str("\"\n    data-display-unit data-id=\"");
        push_opt_i64(out, input.id);
        out.push_str("\"\n    ");
        push_billboard_data_attributes(out, input);
        out.push_str("\n    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n    data-context-type=\"");
        push_html_escaped(out, input.data_context_type);
        out.push_str("\"\n    data-dismissal-sku=\"");
        push_html_escaped(out, dismissal);
        out.push_str("\"\n    data-special=\"");
        push_html_escaped(out, special);
        out.push_str("\"\n    data-article-id=\"");
        if let Some(aid) = input.article_id {
            push_i64(out, aid);
        }
        out.push_str("\"\n    data-type-of=\"");
        push_type_of_display(out, input.type_of);
        out.push_str("\">\n    <div class=\"crayons-story__top flex\">\n      ");
        push_billboard_header(out, ctx, input);
        out.push('\n');
        if is_present(input.dismissal_sku).is_some() {
            out.push_str("        <button id=\"sponsorship-close-trigger-");
            push_opt_i64(out, input.id);
            out.push_str("\" aria-controls=\"sponsorship-close-");
            push_opt_i64(out, input.id);
            out.push_str("\"\n          class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\">\n            ");
            out.push_str(ctx.icon_x_html);
            out.push_str("\n        </button>\n");
        }
        out.push_str("    </div>\n    <div class=\"p-1 pt-3 text-styles text-styles--billboard ");
        if long_bb {
            out.push_str("long-bb-body");
        }
        out.push_str("\">\n      ");
        out.push_str(input.body_html);
        out.push_str("\n    </div>\n");
        if long_bb {
            out.push_str("      <div class=\"long-bb-bottom\"></div>\n      <div class=\"crayons-card__footer\">\n        <button class=\"c-cta c-cta--branded billboard-readmore-button\">\n          Read More\n        </button>\n      </div>\n");
        }
        out.push_str("  </div>\n");
    } else {
        out.push_str("  <div class=\"crayons-card crayons-card--secondary crayons-bb bb-placement js-billboard\"\n    style=\"");
        push_style_string(out, input.color, input.placement_area, false);
        out.push_str("\"\n    data-display-unit data-id=\"");
        push_opt_i64(out, input.id);
        out.push_str("\"\n    ");
        push_billboard_data_attributes(out, input);
        out.push_str("\n    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n    data-context-type=\"");
        push_html_escaped(out, input.data_context_type);
        out.push_str("\"\n    data-special=\"");
        push_html_escaped(out, special);
        out.push_str("\"\n    data-article-id=\"");
        if let Some(aid) = input.article_id {
            push_i64(out, aid);
        }
        out.push_str("\"\n    data-type-of=\"");
        push_type_of_display(out, input.type_of);
        out.push_str("\">\n    ");
        push_billboard_header(out, ctx, input);
        out.push_str("\n    <div class=\"p-1 pt-3 text-styles text-styles--billboard\">\n      ");
        out.push_str(input.body_html);
        out.push_str("\n    </div>\n  </div>\n");
    }

    if has_survey {
        out.push_str("  <script>");
        out.push_str(ctx.survey_script);
        out.push_str("</script>\n");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_ctx() -> BillboardStaticContext<'static> {
        BillboardStaticContext {
            community_name: "DEV Community",
            label_promoted: "Promoted",
            label_menu_aria: "Billboard menu",
            label_what_is: "What's a billboard?",
            label_manage_prefs: "Manage preferences",
            label_edit_billboard: "Edit billboard",
            label_report_billboard: "Report billboard",
            icon_overflow_html: "<svg id=\"ov\"/>",
            icon_info_html: "<svg id=\"in\"/>",
            icon_setting_html: "<svg id=\"se\"/>",
            icon_edit_html: "<svg id=\"ed\"/>",
            icon_flag_html: "<svg id=\"fl\"/>",
            icon_x_html: "<svg id=\"x\"/>",
            icon_chevron_down_html: "<svg id=\"ch\"/>",
            survey_script: "initSurvey();",
        }
    }

    fn base_input() -> BillboardRenderInput<'static> {
        BillboardRenderInput {
            id: Some(42),
            placement_area: "post_sidebar",
            is_embedded_placement: false,
            template: "authored",
            color: Some("#3b49df"),
            type_of: "external",
            special_behavior: Some("default"),
            dismissal_sku: Some("sku-1"),
            browser_context: Some("desktop"),
            custom_display_label: None,
            page_id: None,
            article_id: Some(99),
            data_context_type: "article",
            hidden_by_default: false,
            viewer_country: Some("US"),
            anonymous_tracking_allowed: true,
            user_signed_in: false,
            org_path: Some("/acme"),
            org_name: Some("Acme <Inc>"),
            org_profile_image_64: Some("https://cdn.example/acme.png"),
            processed_html_final: "<p>Hello</p>",
            body_html: "<p>Hello</p>",
            minimized_processed_html: None,
            minimized_body_html: None,
        }
    }

    #[test]
    fn renders_default_sidebar_billboard_with_org_header_and_geo_attrs() {
        let html = render_billboard_html(&sample_ctx(), &base_input());
        assert!(html.contains("data-id=\"42\""));
        assert!(html.contains("data-placement-area=\"post_sidebar\""));
        assert!(html.contains("data-viewer-country=\"US\""));
        assert!(html.contains("data-anonymous-tracking-allowed=\"true\""));
        assert!(html.contains("data-type-of=\"partner\""));
        assert!(html.contains("style=\"border: 1px solid #3b49df;\""));
        assert!(html.contains("Acme &lt;Inc&gt;"));
        assert!(html.contains("Promoted"));
        assert!(!html.contains("js-admin-billboard-link"));
    }

    #[test]
    fn renders_post_fixed_bottom_persistent_with_minimized_template() {
        let mut inp = base_input();
        inp.placement_area = "post_fixed_bottom";
        inp.special_behavior = Some("persistent");
        inp.user_signed_in = true;
        inp.minimized_processed_html = Some("<p>Mini</p>");
        inp.minimized_body_html = Some("<p>Mini</p>");
        let html = render_billboard_html(&sample_ctx(), &inp);
        assert!(html.contains("border: 1px solid #3b49df; border-bottom: none;"));
        assert!(html.contains("Minimize billboard"));
        assert!(html.contains("<svg id=\"ch\"/>"));
        assert!(html.contains("<template class=\"js-minimized-template\">"));
        assert!(html.contains("style=\"border: 1px solid #3b49df;\""));
        assert!(html.contains("js-admin-billboard-link"));
    }

    #[test]
    fn renders_post_body_bottom_long_read_more_and_skips_when_survey_present() {
        let long_body = format!("<p>{}</p>", "a".repeat(800));
        let mut inp = base_input();
        inp.placement_area = "post_body_bottom";
        inp.processed_html_final = &long_body;
        inp.body_html = &long_body;
        let html = render_billboard_html(&sample_ctx(), &inp);
        assert!(html.contains("text-styles--billboard long-bb-body"));
        assert!(html.contains("Read More"));
        assert!(!html.contains("initSurvey();"));

        let long_survey = format!("<div class=\"ltag-survey\">{}</div>", "a".repeat(800));
        inp.processed_html_final = &long_survey;
        inp.body_html = &long_survey;
        let html2 = render_billboard_html(&sample_ctx(), &inp);
        assert!(!html2.contains("text-styles--billboard long-bb-body"));
        assert!(!html2.contains("Read More"));
        assert!(html2.contains("<script>initSurvey();</script>"));
    }

    #[test]
    fn renders_plain_embed_without_non_embed_css() {
        let mut inp = base_input();
        inp.is_embedded_placement = true;
        inp.template = "plain";
        inp.data_context_type = "embed";
        let html = render_billboard_html(&sample_ctx(), &inp);
        assert!(!html.contains("crayons-bb--plain"));
        assert!(!html.contains(".billboard-shadow-host"));
        assert!(html.contains("data-context-type=\"embed\""));
    }

    #[test]
    fn preserves_empty_id_for_unsaved_billboard_previews() {
        let mut inp = base_input();
        inp.id = None;
        let html = render_billboard_html(&sample_ctx(), &inp);
        assert!(html.contains("data-display-unit data-id=\"\""));
        assert!(!html.contains("data-id=\"0\""));
        assert!(html.contains("id=\"sponsorship-dropdown-trigger-\""));
        assert!(html.contains("href=\"/report-abuse?billboard=\""));
    }
}
