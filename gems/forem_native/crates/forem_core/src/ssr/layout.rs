//! Native SSR renderer for `app/views/layouts/application.html.erb` and its core shell partials:
//! - `app/views/layouts/_styles.html.erb`
//! - `app/views/layouts/_top_bar.html.erb`
//! - `app/views/layouts/_logo.html.erb`
//! - `app/views/shared/_hamburger.html.erb`
//! - `app/views/articles/_reaction_category_resources.html.erb`
//! - `app/views/layouts/_bottom_scripts.html.erb`
//!
//! Covers **100% of HTML pages** across Forem (both full document loads and InstantClick `?i=i`
//! partial page transitions).

use crate::color::brightness;
use crate::ssr::writer::{push_html_escaped, push_i64, push_js_escaped, push_js_then_html_escaped};

/// Pre-resolved static layout shell strings, asset URLs, SVG icons, and reaction category metadata
/// cached per `(locale, subforem, asset_host, flags)` tuple in Ruby.
#[derive(Debug, Clone)]
pub struct LayoutStaticContext<'a> {
    pub community_name: &'a str,
    pub app_domain: &'a str,
    pub rails_env: &'a str,
    pub is_test_env: bool,
    pub default_font_css: &'a str,
    pub primary_brand_color_hex: &'a str,
    pub brand_lighter_rgb_fallback: &'a str,
    pub brand_rgb_fallback: &'a str,
    pub brand_darker_rgb_fallback: &'a str,
    pub accent_bg_color_hex: Option<&'a str>,
    pub head_content_html: &'a str,
    pub bottom_of_body_content_html: &'a str,
    pub show_mobile_app_banner: bool,
    pub display_algolia_branding: bool,
    pub algolia_frontend_enabled: bool,
    pub algolia_app_id: &'a str,
    pub algolia_search_key: &'a str,
    pub billboard_url_component: &'a str,
    pub ga4_tracking_id: &'a str,
    pub cookie_banner_user_context: &'a str,
    pub cookie_banner_platform_context: &'a str,
    pub deployed_at: &'a str,
    pub latest_commit_id: &'a str,
    pub betterstack_js_enabled: bool,
    pub betterstack_js_dsn: &'a str,
    pub betterstack_js_env: &'a str,
    pub honeybadger_js_enabled: bool,
    pub honeybadger_js_key: &'a str,
    pub style_fingerprint: &'a str,
    pub css_minimal_href: &'a str,
    pub css_views_href: &'a str,
    pub css_crayons_href: &'a str,
    pub js_base_tags_html: &'a str,
    pub js_event_signup_tag_html: &'a str,
    pub js_comments_page_tag_html: &'a str,
    pub js_search_tag_html: &'a str,
    pub js_runtime_banner_tag_html: &'a str,
    pub js_signed_in_tags_html: &'a str,
    pub meta_search_script: &'a str,
    pub meta_mermaid_script: &'a str,
    pub meta_page_embed_sandbox_script: &'a str,
    pub meta_comment_textarea_script: &'a str,
    pub meta_emoji_picker_script: &'a str,
    pub meta_window_modal_script: &'a str,
    pub meta_postscribe_script: &'a str,
    pub meta_media_playback_script: &'a str,
    pub meta_betterstack_script: &'a str,
    pub meta_honeybadger_script: &'a str,
    pub meta_comments_page_script: &'a str,
    pub meta_event_signup_script: &'a str,
    pub meta_preact_runtime_script: &'a str,
    pub meta_apexcharts_runtime_script: &'a str,
    pub favicon_link_html: &'a str,
    pub logo_180_url: &'a str,
    pub logo_152_url: &'a str,
    pub logo_167_url: &'a str,
    pub logo_192_url: &'a str,
    pub logo_128_url: &'a str,
    pub logo_512_url: &'a str,
    pub subscription_icon_asset: &'a str,
    pub community_leader_icon_asset: &'a str,
    pub opensearch_url: &'a str,
    pub llms_txt_url: &'a str,
    pub resized_logo_url: Option<&'a str>,
    pub resized_logo_aspect_ratio: Option<&'a str>,
    pub make_sidebar_invisible_date: Option<&'a str>,
    pub make_sidebar_visible_date: Option<&'a str>,
    pub locale: &'a str,
    pub label_skip_content: &'a str,
    pub label_aria_home: &'a str,
    pub label_search_related: &'a str,
    pub label_search_placeholder: &'a str,
    pub label_search_aria: &'a str,
    pub label_powered_by: &'a str,
    pub label_create_post: &'a str,
    pub label_mod_aria: &'a str,
    pub label_manage_aria: &'a str,
    pub label_notifications_aria: &'a str,
    pub label_nav_aria: &'a str,
    pub label_login: &'a str,
    pub label_create_account: &'a str,
    pub label_hamburger_close: &'a str,
    pub icon_hamburger_html: &'a str,
    pub icon_search_input_html: &'a str,
    pub icon_search_mobile_html: &'a str,
    pub icon_algolia_html: &'a str,
    pub icon_mod_html: &'a str,
    pub icon_manage_html: &'a str,
    pub icon_bell_html: &'a str,
    pub icon_x_hamburger_html: &'a str,
    /// Flat stride-4 reaction category resources: `(img_src, name, slug, position_str)`.
    pub reaction_resources: Vec<(&'a str, &'a str, &'a str, &'a str)>,
}

/// Per-request dynamic inputs for `layouts/application.html.erb`.
#[derive(Debug, Clone)]
pub struct LayoutRequestInput<'a> {
    pub internal_navigation: bool,
    pub user_signed_in: bool,
    pub embedded_view: bool,
    pub is_home_page: bool,
    pub feed_type: &'a str,
    pub controller_name: &'a str,
    pub story_show: bool,
    pub has_article: bool,
    pub editor_context: bool,
    pub is_root_subforem: bool,
    pub article_policy_is_root_subforem: bool,
    pub side_nav_visible: bool,
    pub subforem_id: Option<i64>,
    pub enabled_global_feature_flags: &'a str,
    pub last_updated_str: &'a str,
    pub head_cached_at: i64,
    pub title: &'a str,
    pub page_meta_html: &'a str,
    pub audio_html: &'a str,
    pub body_content_html: &'a str,
    pub view_class: &'a str,
    pub current_page: &'a str,
    pub flash_global_notice: Option<&'a str>,
    pub viewable_id: Option<i64>,
    pub viewable_type: Option<&'a str>,
    pub hero_area_name: Option<&'a str>,
    pub hero_html: Option<&'a str>,
    pub i18n_translations_attr: &'a str,
    pub user_config_html: &'a str,
    pub main_side_bar_html: &'a str,
    pub nav_menu_html: &'a str,
    pub footer_and_signup_modal_html: &'a str,
    pub subforem_selection_modal_html: &'a str,
    pub current_user_darker_color: &'a str,
    pub create_post_policy_classes: &'a str,
    pub header_root_href: &'a str,
    pub header_search_href: &'a str,
    pub header_new_href: &'a str,
    pub header_mod_href: &'a str,
    pub header_manage_subforem_href: &'a str,
    pub header_notifications_href: &'a str,
    pub header_login_href: &'a str,
    pub header_signup_href: &'a str,
    pub custom_org_bg_color: Option<&'a str>,
    pub custom_org_text_color: Option<&'a str>,
    pub custom_org_accent_on_white: Option<&'a str>,
    pub render_bottom_scripts: bool,
    pub bottom_scripts_custom_redirect_url: Option<&'a str>,
    pub bottom_scripts_default_url_component: Option<&'a str>,
}

fn push_styles(out: &mut String, ctx: &LayoutStaticContext<'_>, qualifier: &str) {
    out.push_str("<link rel=\"stylesheet\" href=\"");
    push_html_escaped(out, ctx.css_minimal_href);
    out.push_str("\" media=\"all\" id=\"");
    out.push_str(qualifier);
    out.push_str("-minimal-stylesheet\" />\n<link rel=\"stylesheet\" href=\"");
    push_html_escaped(out, ctx.css_views_href);
    out.push_str("\" media=\"all\" id=\"");
    out.push_str(qualifier);
    out.push_str("-views-stylesheet\" />\n<link rel=\"stylesheet\" href=\"");
    push_html_escaped(out, ctx.css_crayons_href);
    out.push_str("\" media=\"all\" id=\"");
    out.push_str(qualifier);
    out.push_str("-crayons-stylesheet\" />");
}

fn push_top_bar(out: &mut String, ctx: &LayoutStaticContext<'_>, req: &LayoutRequestInput<'_>) {
    out.push_str("<div class=\"navigation-progress\" id=\"navigation-progress\"></div>\n");
    if let Some(accent) = ctx.accent_bg_color_hex {
        if !accent.trim().is_empty() && accent != "#ffffff" {
            out.push_str("  <style>\n    body:not(.dark-theme) #topbar {background: ");
            push_html_escaped(out, accent);
            out.push_str(" }\n    body:not(.dark-theme) #topbar .c-link, body:not(.dark-theme) #topbar .c-cta, body:not(.dark-theme) #topbar .c-btn {color: white !important; border-color: white !important}\n    body:not(.dark-theme) #topbar .crayons-header--search .c-btn { color: ");
            push_html_escaped(out, accent);
            out.push_str(" !important; }\n    body:not(.dark-theme) #topbar .c-link[aria-current='page'], body:not(.dark-theme) #topbar .c-link.c-link--current { background-color: rgba(255,255,255,0.1) !important; }\n    body:not(.dark-theme) #topbar .crayons-dropdown .c-link { color: #333 !important; }\n    </style>\n");
        }
    }

    if let Some(bg) = req.custom_org_bg_color {
        if !bg.trim().is_empty() {
            let text_col = req
                .custom_org_text_color
                .filter(|s| !s.trim().is_empty())
                .unwrap_or("#ffffff");
            let accent_white = req.custom_org_accent_on_white.unwrap_or(bg);
            out.push_str("  <style>\n    #topbar { background: ");
            push_html_escaped(out, bg);
            out.push_str(" !important; }\n    #topbar .c-link, #topbar .c-cta, #topbar .c-btn {\n      color: ");
            push_html_escaped(out, text_col);
            out.push_str(" !important;\n      border-color: ");
            push_html_escaped(out, text_col);
            out.push_str(" !important;\n    }\n    body:not(.dark-theme) #topbar .crayons-header--search .c-btn {\n      color: ");
            push_html_escaped(out, accent_white);
            out.push_str(" !important;\n    }\n    body.dark-theme #topbar .crayons-header--search .c-btn {\n      color: ");
            push_html_escaped(out, bg);
            out.push_str(" !important;\n    }\n    #topbar .c-link[aria-current='page'], #topbar .c-link.c-link--current {\n      background-color: rgba(255,255,255,0.1) !important;\n    }\n    #topbar .crayons-dropdown .c-link {\n      color: #333333 !important;\n    }\n  </style>\n");
        }
    }

    out.push_str("\n<header id=\"topbar\" class=\"crayons-header topbar print-hidden\">\n  <span id=\"route-change-target\" tabindex=\"-1\"></span>\n  <a href=\"#main-content\" class=\"skip-content-link\">");
    push_html_escaped(out, ctx.label_skip_content);
    out.push_str("</a>\n  <div class=\"crayons-header__container\">\n    <span class=\"inline-block m:hidden \">\n      <button class=\"c-btn c-btn--icon-alone js-hamburger-trigger mx-2\">\n        ");
    out.push_str(ctx.icon_hamburger_html);
    out.push_str("\n      </button>\n    </span>\n    <a href=\"");
    push_html_escaped(out, req.header_root_href);
    out.push_str("\" class=\"site-logo\" aria-label=\"");
    push_html_escaped(out, ctx.label_aria_home);
    out.push('"');
    if req.editor_context {
        out.push_str(" data-no-instant");
    }
    out.push_str(">\n");
    if let Some(logo) = ctx.resized_logo_url.filter(|s| !s.trim().is_empty()) {
        out.push_str("    <img class=\"site-logo__img\"\n         src=\"");
        push_html_escaped(out, logo);
        out.push_str("\"\n         style=\"");
        if let Some(ar) = ctx
            .resized_logo_aspect_ratio
            .filter(|s| !s.trim().is_empty())
        {
            out.push_str("aspect-ratio: ");
            push_html_escaped(out, ar);
        }
        out.push_str("\"\n         alt=\"");
        push_html_escaped(out, ctx.community_name);
        out.push_str("\">\n");
    } else {
        out.push_str("    <span class=\"site-logo__community-name truncate-at-2\">\n      ");
        push_html_escaped(out, ctx.community_name);
        out.push_str("\n    </span>\n");
    }
    out.push_str("</a>\n\n    <div class=\"crayons-header--search js-search-form\" id=\"header-search\">\n      <form accept-charset=\"UTF-8\" method=\"get\" action=\"");
    push_html_escaped(out, req.header_search_href);
    out.push_str("\" role=\"search\">\n        <div class=\"crayons-fields crayons-fields--horizontal\">\n          <div class=\"crayons-field flex-1 relative\">\n            <input id=\"search-input\" class=\"crayons-header--search-input crayons-textfield js-search-input\" type=\"text\" id=\"nav-search\" name=\"q\" placeholder=\"");
    push_html_escaped(
        out,
        if req.has_article {
            ctx.label_search_related
        } else {
            ctx.label_search_placeholder
        },
    );
    out.push_str("\" autocomplete=\"off\" />\n            <button type=\"submit\" aria-label=\"");
    push_html_escaped(out, ctx.label_search_aria);
    out.push_str("\" class=\"c-btn c-btn--icon-alone absolute inset-px right-auto mt-0 py-0\">\n              ");
    out.push_str(ctx.icon_search_input_html);
    out.push_str("\n            </button>\n\n            <a class=\"crayons-header--search-brand-indicator\" href=\"https://www.algolia.com/developers/?utm_source=devto&utm_medium=referral\" target=\"_blank\" rel=\"noopener noreferrer\">\n");
    if ctx.display_algolia_branding {
        out.push_str("                ");
        push_html_escaped(out, ctx.label_powered_by);
        out.push_str("\n                ");
        out.push_str(ctx.icon_algolia_html);
        out.push('\n');
    }
    out.push_str("            </a>\n          </div>\n        </div>\n      </form>\n    </div>\n\n    <div class=\"flex items-center h-100 ml-auto\">\n");

    if req.user_signed_in {
        out.push_str("        <a class=\"c-link c-link--icon-alone c-link--block m:hidden \" id=\"search-link\" aria-label=\"");
        push_html_escaped(out, ctx.label_search_aria);
        out.push_str("\" href=\"");
        push_html_escaped(out, req.header_search_href);
        out.push_str("\">\n          ");
        out.push_str(ctx.icon_search_mobile_html);
        out.push_str("\n        </a>\n        <span class=\"hidden m:flex ml-auto\">\n");
        if req.article_policy_is_root_subforem {
            out.push_str("            <button \n              class=\"c-cta c-cta--branded mr-2 whitespace-nowrap\" \n              onclick=\"window.openSubforemModal()\">\n              ");
            push_html_escaped(out, ctx.label_create_post);
            out.push_str("\n            </button>\n");
        } else {
            out.push_str("            <a class=\"c-cta c-cta--branded mr-2 whitespace-nowrap ");
            push_html_escaped(out, req.create_post_policy_classes);
            out.push_str("\" href=\"");
            push_html_escaped(out, req.header_new_href);
            out.push_str("\">");
            push_html_escaped(out, ctx.label_create_post);
            out.push_str("</a>\n");
        }
        out.push_str("\n          <span class=\"trusted-visible-block\">\n            <a id=\"moderation-link\" class=\"c-link c-link--icon-alone c-link--block mx-1\" aria-label=\"");
        push_html_escaped(out, ctx.label_mod_aria);
        out.push_str("\" href=\"");
        push_html_escaped(out, req.header_mod_href);
        out.push_str("\">\n              ");
        out.push_str(ctx.icon_mod_html);
        out.push_str("\n            </a>\n          </span>\n          <style>\n            .subforem-moderator-visible-block {\n                display: none !important;\n            }\n            body.subforem-moderator-status-true .subforem-moderator-visible-block {\n              display: block !important;\n            }\n          </style>\n          <span class=\"subforem-moderator-visible-block\">\n            <a id=\"manage-subforem-link\" class=\"c-link c-link--icon-alone c-link--block mx-1\" aria-label=\"");
        push_html_escaped(out, ctx.label_manage_aria);
        out.push_str("\" href=\"");
        push_html_escaped(out, req.header_manage_subforem_href);
        out.push_str("\">\n              ");
        out.push_str(ctx.icon_manage_html);
        out.push_str(
            "\n            </a>\n          </span>\n        </span>\n\n        <a href=\"",
        );
        push_html_escaped(out, req.header_notifications_href);
        out.push_str("\" id=\"notifications-link\" class=\"c-link c-link--icon-alone c-link--block mx-1\" aria-label=\"");
        push_html_escaped(out, ctx.label_notifications_aria);
        out.push_str("\">\n          ");
        out.push_str(ctx.icon_bell_html);
        out.push_str("\n          <span class=\"c-indicator c-indicator--danger hidden\" id=\"notifications-number\"></span>\n        </a>\n\n        <div class=\"crayons-header__menu mx-1\" id=\"crayons-header__menu\">\n          <button type=\"button\" class=\"c-btn c-btn--icon-alone radius-full p-1\" id=\"member-menu-button\" aria-label=\"");
        push_html_escaped(out, ctx.label_nav_aria);
        out.push_str("\" aria-expanded=\"false\">\n            <span class=\"crayons-avatar crayons-avatar--l\" style=\"--profile-brand-color: ");
        push_html_escaped(out, req.current_user_darker_color);
        out.push_str(";\"><img class=\"crayons-avatar__image\" alt=\"\" id=\"nav-profile-image\" /></span>\n          </button>\n          ");
        out.push_str(req.nav_menu_html);
        out.push_str("\n        </div>\n");
    } else {
        out.push_str("        <div class=\"flex\" id=\"authentication-top-nav-actions\">\n          <span class=\"hidden m:block\">\n            <a href=\"");
        push_html_escaped(out, req.header_login_href);
        out.push_str("\" class=\"c-link c-link--block mr-2 whitespace-nowrap ml-auto\" data-no-instant>\n              ");
        push_html_escaped(out, ctx.label_login);
        out.push_str("\n            </a>\n          </span>\n\n          <a href=\"");
        push_html_escaped(out, req.header_signup_href);
        out.push_str("\" data-tracking-id=\"ca_top_nav\" data-tracking-source=\"top_navbar\" class=\"c-cta c-cta--branded whitespace-nowrap mr-2\" data-no-instant>\n            ");
        push_html_escaped(out, ctx.label_create_account);
        out.push_str("\n          </a>\n        </div>\n");
    }

    out.push_str("    </div>\n  </div>\n");

    if req.user_signed_in {
        out.push_str(TOPBAR_SIGNED_IN_SCRIPT);
    }

    out.push_str("</header>\n\n<div class=\"hamburger\">\n  <div class=\"hamburger__content\">\n    <header class=\"hamburger__content__header\">\n      <h2 class=\"fs-l fw-bold flex-1 break-word lh-tight\">");
    push_html_escaped(out, ctx.community_name);
    out.push_str("</h2>\n\n      <button class=\"c-btn c-btn--icon-alone js-hamburger-trigger shrink-0\" aria-label=\"");
    push_html_escaped(out, ctx.label_hamburger_close);
    out.push_str("\">\n        ");
    out.push_str(ctx.icon_x_hamburger_html);
    out.push_str("\n      </button>\n    </header>\n\n    <div class=\"p-2 js-navigation-links-container\" id=\"authentication-hamburger-actions\">\n    </div>\n  </div>\n  <div class=\"hamburger__overlay js-hamburger-trigger\"></div>\n</div>");
}

const TOPBAR_SIGNED_IN_SCRIPT: &str = "\
    <script>
      var currentUser = localStorage.getItem('current_user')
      var navProfilePic = document.getElementById('nav-profile-image')
      if (currentUser && navProfilePic) {
        navProfilePic.src = JSON.parse(currentUser).profile_image_90;
      }

      if (
        window.location.pathname !== '/notifications'
      ) {
        var xmlhttp;

        xmlhttp = new XMLHttpRequest();
        xmlhttp.onreadystatechange = function() {
          if (xmlhttp.readyState == XMLHttpRequest.DONE) {
            var count = xmlhttp.response;
            if (isNaN(count)) {
              document
                .getElementById('notifications-number')
                .classList.add('hidden');
                if (window && window.ReactNativeWebView) {
                  window.ReactNativeWebView.postMessage(JSON.stringify({ action: \"update_notification_count\", count: 0 }));
                }
            } else if (count != '0' && count != undefined && count != '') {
              var displayCount = parseInt(count) > 50 ? '50+' : count;
              document.getElementById('notifications-number').innerHTML = displayCount;
              document
                .getElementById('notifications-number')
                .classList.remove('hidden');
                if (window && window.ReactNativeWebView) {
                  window.ReactNativeWebView.postMessage(JSON.stringify({ action: \"update_notification_count\", count: count }));
                }
            } else {
              document
                .getElementById('notifications-number')
                .classList.add('hidden');
              if (window && window.ReactNativeWebView) {
                window.ReactNativeWebView.postMessage(JSON.stringify({ action: \"update_notification_count\", count: 0 }));
              }

            }
          }
        };

        xmlhttp.open('GET', '/notifications/counts', true);
        xmlhttp.send();
      }
    </script>
";

fn push_bottom_scripts(out: &mut String, req: &LayoutRequestInput<'_>) {
    let default_url = req.bottom_scripts_default_url_component.unwrap_or("");
    out.push_str("<script data-no-instant>\n  var userSignedIn = ");
    out.push_str(if req.user_signed_in { "true" } else { "false" });
    out.push_str(";\n  if (document.readyState === 'complete' || document.readyState === 'interactive') {\n    initAuth();\n  } else {\n    document.addEventListener('DOMContentLoaded', initAuth);\n  }\n\n  function initAuth() {\n");
    if let Some(redirect_url) = req
        .bottom_scripts_custom_redirect_url
        .filter(|s| !s.trim().is_empty())
    {
        out.push_str("      var iframe = document.createElement('iframe');\n      iframe.style.display = 'none';\n      iframe.src = '");
        if !req.user_signed_in {
            push_html_escaped(out, default_url);
        }
        out.push_str("/auth_pass/iframe?passed_domain=' + encodeURIComponent(window.location.origin || (window.location.protocol + '//' + window.location.host));\n\n      document.body.appendChild(iframe);\n\n      window.addEventListener('message', function(event) {\n        if (event.origin !== '");
        push_html_escaped(out, default_url);
        out.push_str("' && event.origin !== window.location.origin) {\n          return;\n        }\n\n        var data = event.data;\n\n        if (data.authenticated && !userSignedIn) {\n          var redirectUrl = '");
        push_js_escaped(out, redirect_url);
        out.push_str("';\n          if (window.location.hash) {\n            redirectUrl += window.location.hash;\n          }\n          window.location.replace(redirectUrl);\n        } else if (data.authenticated && data.mobileToken && window.ReactNativeWebView && window.ReactNativeWebView.postMessage) {\n          window.ReactNativeWebView.postMessage(JSON.stringify({\n            action: 'login',\n            token: data.mobileToken,\n          }));\n        }\n      });\n");
    } else {
        if req.user_signed_in || !default_url.trim().is_empty() {
            out.push_str("        var iframe = document.createElement('iframe');\n        iframe.style.display = 'none';\n        iframe.src = '");
            if !req.user_signed_in {
                push_html_escaped(out, default_url);
            }
            out.push_str("/auth_pass/iframe?passed_domain=' + encodeURIComponent(window.location.origin || (window.location.protocol + '//' + window.location.host));\n\n        document.body.appendChild(iframe);\n\n        window.addEventListener('message', function(event) {\n          if (event.origin !== '");
            push_html_escaped(out, default_url);
            out.push_str("' && event.origin !== window.location.origin) {\n            return;\n          }\n\n          var data = event.data;\n\n          if (data.authenticated && !userSignedIn) {\n            authenticateUser(data.token);\n          } else if (data.authenticated && data.mobileToken && window.ReactNativeWebView && window.ReactNativeWebView.postMessage) {\n            window.ReactNativeWebView.postMessage(JSON.stringify({\n              action: 'login',\n              token: data.mobileToken,\n            }));\n          }\n        });\n");
        }
        out.push_str(BOTTOM_SCRIPTS_AUTH_HELPERS);
    }
    out.push_str("  }\n</script>");
}

const BOTTOM_SCRIPTS_AUTH_HELPERS: &str = "\n      function authenticateUser(token) {
        fetch('/auth_pass/token_login', {
          method: 'POST',
          credentials: 'include',
          headers: {
            'Content-Type': 'application/json',
            'X-CSRF-Token': getMetaContent('csrf-token'),
          },
          body: JSON.stringify({ token: token }),
        })
        .then(function(response) {
          return response.json();
        })
        .then(function(data) {
          if (data.success) {
            if (document.head.querySelector('meta[name=\"user-signed-in\"][content=\"false\"]')) {
              location.reload();
            }
          }
        })
        .catch(function(error) {
          console.error('Error during authentication:', error);
        });
      }

      function getMetaContent(name) {
        var element = document.querySelector('meta[name=\"' + name + '\"]');
        return element ? element.getAttribute('content') : '';
      }
";

fn push_reaction_category_resources(out: &mut String, ctx: &LayoutStaticContext<'_>) {
    out.push_str(
        "<div id=\"reaction-category-resources\" class=\"hidden\" aria-hidden=\"true\">\n",
    );
    for &(img_src, name, slug, position) in &ctx.reaction_resources {
        out.push_str("    <img data-name=\"");
        push_html_escaped(out, name);
        out.push_str("\" data-slug=\"");
        push_html_escaped(out, slug);
        out.push_str("\" data-position=\"");
        push_html_escaped(out, position);
        out.push_str("\" src=\"");
        push_html_escaped(out, img_src);
        out.push_str("\" width=\"18\" height=\"18\" />\n");
    }
    out.push_str("</div>");
}

/// Renders the entire `app/views/layouts/application.html.erb` document (or InstantClick `?i=i`
/// partial document) in a single pre-sized buffer.
pub fn render_application_layout(
    ctx: &LayoutStaticContext<'_>,
    req: &LayoutRequestInput<'_>,
) -> String {
    let est = 8192
        + req.page_meta_html.len()
        + req.body_content_html.len()
        + req.footer_and_signup_modal_html.len()
        + req.main_side_bar_html.len()
        + req.nav_menu_html.len()
        + req.user_config_html.len()
        + req.i18n_translations_attr.len();
    let mut out = String::with_capacity(est);

    out.push_str("<!DOCTYPE html>\n<html lang=\"en\">\n  <head>\n");

    if req.user_signed_in && req.is_home_page {
        if req.feed_type.trim().is_empty() || req.feed_type == "discover" {
            out.push_str("        <link rel=\"preload\" href=\"/stories/feed/?page=1&type_of=discover\" as=\"fetch\" crossorigin=\"same-origin\">\n");
        } else if req.feed_type == "following" {
            out.push_str("        <link rel=\"preload\" href=\"/stories/feed/?page=1&type_of=following\" as=\"fetch\" crossorigin=\"same-origin\">\n");
        } else if req.feed_type == "curated" {
            out.push_str("        <link rel=\"preload\" href=\"/stories/feed/?page=1&type_of=curated\" as=\"fetch\" crossorigin=\"same-origin\">\n");
        }
        for area in ["feed_first", "feed_second", "feed_third"] {
            out.push_str("      <link rel=\"preload\" href=\"/");
            push_html_escaped(&mut out, ctx.billboard_url_component);
            out.push('/');
            out.push_str(area);
            out.push_str("\" as=\"fetch\" crossorigin=\"same-origin\">\n");
        }
        out.push_str(
            "      <link rel=\"preload\" href=\"/sidebars/home\" as=\"fetch\" crossorigin=\"same-origin\">\n",
        );
    }

    out.push_str("    <meta charset=\"utf-8\">\n    <title>");
    out.push_str(req.title);
    out.push_str("</title>\n    ");
    out.push_str(req.page_meta_html);
    out.push('\n');

    if !req.internal_navigation {
        out.push_str("      <meta name=\"last-updated\" content=\"");
        push_html_escaped(&mut out, req.last_updated_str);
        out.push_str("\">\n      <meta name=\"user-signed-in\" content=\"");
        out.push_str(if req.user_signed_in { "true" } else { "false" });
        out.push_str("\">\n      <meta name=\"head-cached-at\" content=\"");
        push_i64(&mut out, req.head_cached_at);
        out.push_str("\">\n      <meta name=\"environment\" content=\"");
        push_html_escaped(&mut out, ctx.rails_env);
        out.push_str("\">\n      ");
        push_styles(&mut out, ctx, "main");
        out.push_str("\n      ");
        out.push_str(ctx.js_base_tags_html);
        out.push('\n');

        if req.controller_name == "events" {
            out.push_str("        ");
            out.push_str(ctx.js_event_signup_tag_html);
            out.push('\n');
        }
        if req.story_show
            || matches!(
                req.controller_name,
                "comments" | "podcast_episodes" | "notifications"
            )
        {
            out.push_str("        ");
            out.push_str(ctx.js_comments_page_tag_html);
            out.push('\n');
        }
        if req.controller_name == "articles_search" || ctx.is_test_env {
            out.push_str("        ");
            out.push_str(ctx.js_search_tag_html);
            out.push('\n');
        }

        let script_metas = [
            ("search-script", ctx.meta_search_script),
            ("mermaid-script", ctx.meta_mermaid_script),
            (
                "page-embed-sandbox-script",
                ctx.meta_page_embed_sandbox_script,
            ),
            ("comment-textarea-script", ctx.meta_comment_textarea_script),
            ("emoji-picker-script", ctx.meta_emoji_picker_script),
            ("window-modal-script", ctx.meta_window_modal_script),
            ("postscribe-script", ctx.meta_postscribe_script),
            ("media-playback-script", ctx.meta_media_playback_script),
        ];
        for (name, val) in script_metas {
            out.push_str("      <meta name=\"");
            out.push_str(name);
            out.push_str("\" content=\"");
            push_html_escaped(&mut out, val);
            out.push_str("\">\n");
        }
        if ctx.betterstack_js_enabled {
            out.push_str("        <meta name=\"betterstack-errors-script\" content=\"");
            push_html_escaped(&mut out, ctx.meta_betterstack_script);
            out.push_str("\">\n");
        } else if ctx.honeybadger_js_enabled {
            out.push_str("        <meta name=\"honeybadger-script\" content=\"");
            push_html_escaped(&mut out, ctx.meta_honeybadger_script);
            out.push_str("\">\n");
        }
        for (name, val) in [
            ("comments-page-script", ctx.meta_comments_page_script),
            ("event-signup-buttons-script", ctx.meta_event_signup_script),
            ("preact-runtime-script", ctx.meta_preact_runtime_script),
            (
                "apexcharts-runtime-script",
                ctx.meta_apexcharts_runtime_script,
            ),
        ] {
            out.push_str("      <meta name=\"");
            out.push_str(name);
            out.push_str("\" content=\"");
            push_html_escaped(&mut out, val);
            out.push_str("\">\n");
        }

        if ctx.show_mobile_app_banner {
            out.push_str("        ");
            out.push_str(ctx.js_runtime_banner_tag_html);
            out.push('\n');
        }
        if req.user_signed_in {
            out.push_str("        ");
            out.push_str(ctx.js_signed_in_tags_html);
            out.push('\n');
        }

        out.push_str("      <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0, viewport-fit=cover\">\n      ");
        out.push_str(ctx.favicon_link_html);
        out.push_str("\n      <link rel=\"apple-touch-icon\" href=\"");
        push_html_escaped(&mut out, ctx.logo_180_url);
        out.push_str("\">\n      <link rel=\"apple-touch-icon\" sizes=\"152x152\" href=\"");
        push_html_escaped(&mut out, ctx.logo_152_url);
        out.push_str("\">\n      <link rel=\"apple-touch-icon\" sizes=\"180x180\" href=\"");
        push_html_escaped(&mut out, ctx.logo_180_url);
        out.push_str("\">\n      <link rel=\"apple-touch-icon\" sizes=\"167x167\" href=\"");
        push_html_escaped(&mut out, ctx.logo_167_url);
        out.push_str("\">\n      <link href=\"");
        push_html_escaped(&mut out, ctx.logo_192_url);
        out.push_str("\" rel=\"icon\" sizes=\"192x192\" />\n      <link href=\"");
        push_html_escaped(&mut out, ctx.logo_128_url);
        out.push_str("\" rel=\"icon\" sizes=\"128x128\" />\n      <meta name=\"apple-mobile-web-app-title\" content=\"");
        push_html_escaped(&mut out, ctx.app_domain);
        out.push_str("\">\n      <meta name=\"application-name\" content=\"");
        push_html_escaped(&mut out, ctx.app_domain);
        out.push_str("\">\n      <meta name=\"theme-color\" content=\"#ffffff\" media=\"(prefers-color-scheme: light)\">\n      <meta name=\"theme-color\" content=\"#000000\" media=\"(prefers-color-scheme: dark)\">\n      <link rel=\"search\" href=\"");
        push_html_escaped(&mut out, ctx.opensearch_url);
        out.push_str("\" type=\"application/opensearchdescription+xml\" title=\"");
        push_html_escaped(&mut out, ctx.community_name);
        out.push_str("\" />\n\n      <link rel=\"describedby\" href=\"");
        push_html_escaped(&mut out, ctx.llms_txt_url);
        out.push_str("\" type=\"text/plain\" title=\"Guidance for AI agents\" />\n\n      <meta property=\"forem:name\" content=\"");
        push_html_escaped(&mut out, ctx.community_name);
        out.push_str("\" />\n      <meta property=\"forem:logo\" content=\"");
        push_html_escaped(&mut out, ctx.logo_512_url);
        out.push_str("\" />\n      <meta property=\"forem:domain\" content=\"");
        push_html_escaped(&mut out, ctx.app_domain);
        out.push_str("\" />\n");
    }

    out.push_str("    ");
    out.push_str(ctx.head_content_html);
    out.push_str("\n  </head>\n");

    if !req.internal_navigation {
        out.push_str("    <body\n      class=\"");
        push_html_escaped(&mut out, ctx.default_font_css);
        out.push_str("-article-body default-header");
        if req.embedded_view {
            out.push_str(" hidden-shell");
        }
        out.push_str("\"\n      data-user-status=\"");
        out.push_str(if req.user_signed_in {
            "logged-in"
        } else {
            "logged-out"
        });
        out.push_str("\"\n      data-is-root-subforem=\"");
        out.push_str(if req.is_root_subforem {
            "true"
        } else {
            "false"
        });
        out.push_str("\"\n");
        if let Some(sid) = req.subforem_id {
            out.push_str("        data-subforem-id=\"");
            push_i64(&mut out, sid);
            out.push_str("\"\n");
        }
        out.push_str("      data-side-nav-visible=\"");
        out.push_str(if req.side_nav_visible {
            "true"
        } else {
            "false"
        });
        out.push_str("\"\n      data-community-name=\"");
        push_js_then_html_escaped(&mut out, ctx.community_name);
        out.push_str("\"\n      data-subscription-icon=\"");
        push_html_escaped(&mut out, ctx.subscription_icon_asset);
        out.push_str("\"\n      data-community-leader-icon=\"");
        push_html_escaped(&mut out, ctx.community_leader_icon_asset);
        out.push_str("\"\n      data-locale=\"");
        push_js_then_html_escaped(&mut out, ctx.locale);
        out.push_str("\"\n");
        if ctx.betterstack_js_enabled {
            out.push_str("        data-betterstack-errors-dsn=\"");
            push_js_then_html_escaped(&mut out, ctx.betterstack_js_dsn);
            out.push_str("\"\n");
            if !ctx.betterstack_js_env.trim().is_empty() {
                out.push_str("          data-betterstack-errors-environment=\"");
                push_js_then_html_escaped(&mut out, ctx.betterstack_js_env);
                out.push_str("\"\n");
            }
        } else if ctx.honeybadger_js_enabled {
            out.push_str("        data-honeybadger-key=\"");
            push_js_then_html_escaped(&mut out, ctx.honeybadger_js_key);
            out.push_str("\"\n");
        }
        out.push_str("      data-deployed-at=\"");
        push_js_then_html_escaped(&mut out, ctx.deployed_at);
        out.push_str("\"\n      data-latest-commit-id=\"");
        push_js_then_html_escaped(&mut out, ctx.latest_commit_id);
        out.push_str("\"\n      data-cookie-banner-user-context=\"");
        push_js_then_html_escaped(&mut out, ctx.cookie_banner_user_context);
        out.push_str("\"\n      data-cookie-banner-platform-context=\"");
        push_js_then_html_escaped(&mut out, ctx.cookie_banner_platform_context);
        out.push_str("\"\n      data-algolia-id=\"");
        if ctx.algolia_frontend_enabled {
            push_js_then_html_escaped(&mut out, ctx.algolia_app_id);
        }
        out.push_str("\"\n      data-algolia-search-key=\"");
        if ctx.algolia_frontend_enabled {
            push_js_then_html_escaped(&mut out, ctx.algolia_search_key);
        }
        out.push_str("\"\n      data-algolia-display=\"");
        out.push_str(if ctx.display_algolia_branding {
            "true"
        } else {
            "false"
        });
        out.push_str("\"\n      data-dynamic-url-component=\"");
        push_html_escaped(&mut out, ctx.billboard_url_component);
        out.push_str("\"\n      data-ga4-tracking-id=\"");
        push_js_then_html_escaped(&mut out, ctx.ga4_tracking_id);
        out.push_str("\"\n      data-global-feature-flags-enabled=\"");
        push_js_then_html_escaped(&mut out, req.enabled_global_feature_flags);
        out.push_str("\"\n      data-style-fingerprint=\"");
        push_html_escaped(&mut out, ctx.style_fingerprint);
        out.push_str("\">\n      <script data-no-instant>\n        (function() {\n          const isEmbeddedFrame = window.frameElement || (function() { try { return window.self !== window.top; } catch (e) { return true; } })() || new URLSearchParams(window.location.search).get('mode') === 'embed';\n          if (navigator.userAgent === 'ForemWebView/1' || isEmbeddedFrame) {\n            document.body.classList.add(\"hidden-shell\");\n          }\n          window.Forem = window.Forem || {};\n          window.Forem.revealBillboardPlacement = window.Forem.revealBillboardPlacement || function (placementArea) {\n            (window.Forem.queuedBillboardPlacementReveals = window.Forem.queuedBillboardPlacementReveals || []).push(placementArea);\n          };\n");
        if let Some(inv_date) = ctx
            .make_sidebar_invisible_date
            .filter(|s| !s.trim().is_empty())
        {
            out.push_str("            if (new Date() > new Date(\"");
            push_html_escaped(&mut out, inv_date);
            out.push_str("\")) {\n              document.body.dataset.sideNavVisible = \"false\";\n            }\n");
        }
        if !req.embedded_view {
            if let Some(vis_date) = ctx
                .make_sidebar_visible_date
                .filter(|s| !s.trim().is_empty())
            {
                out.push_str("            if (new Date() > new Date(\"");
                push_html_escaped(&mut out, vis_date);
                out.push_str("\")) {\n              document.body.dataset.sideNavVisible = \"true\";\n            }\n");
            }
        }
        out.push_str("        })();\n      </script>\n\n      ");
        push_styles(&mut out, ctx, "secondary");
        out.push_str("\n      <div id=\"body-styles\">\n        <style>\n          :root {\n            --accent-brand-lighter-rgb: ");
        let hex_bytes = ctx.primary_brand_color_hex.as_bytes();
        if let Some(rgb) = brightness(hex_bytes, 1.35, true) {
            out.push_str(&rgb);
        } else {
            push_html_escaped(&mut out, ctx.brand_lighter_rgb_fallback);
        }
        out.push_str(";\n            --accent-brand-rgb: ");
        if let Some(rgb) = brightness(hex_bytes, 1.0, true) {
            out.push_str(&rgb);
        } else {
            push_html_escaped(&mut out, ctx.brand_rgb_fallback);
        }
        out.push_str(";\n            --accent-brand-darker-rgb: ");
        if let Some(rgb) = brightness(hex_bytes, 0.8, true) {
            out.push_str(&rgb);
        } else {
            push_html_escaped(&mut out, ctx.brand_darker_rgb_fallback);
        }
        out.push_str(";\n          }\n        </style>\n      </div>\n");

        if req.user_signed_in && !req.user_config_html.is_empty() {
            out.push_str("        ");
            out.push_str(req.user_config_html);
            out.push('\n');
        }
        out.push_str("      <div id=\"audiocontent\" data-podcast=\"\">\n        ");
        out.push_str(req.audio_html);
        out.push_str("\n      </div>\n");

        if !req.embedded_view {
            if !req.main_side_bar_html.is_empty() {
                out.push_str("          ");
                out.push_str(req.main_side_bar_html);
                out.push('\n');
            }
            out.push_str("        ");
            push_top_bar(&mut out, ctx, req);
            out.push_str(
                "\n        <div id=\"active-broadcast\" class=\"broadcast-wrapper\"></div>\n",
            );
        }
    }

    out.push_str("<div id=\"page-content\" class=\"wrapper ");
    push_html_escaped(&mut out, req.view_class);
    out.push_str("\" data-current-page=\"");
    push_html_escaped(&mut out, req.current_page);
    out.push_str("\" data-preact-runtime-src=\"");
    push_html_escaped(&mut out, ctx.meta_preact_runtime_script);
    out.push_str("\" data-apexcharts-runtime-src=\"");
    push_html_escaped(&mut out, ctx.meta_apexcharts_runtime_script);
    out.push_str("\">\n");

    if let Some(notice) = req.flash_global_notice {
        out.push_str(
            "    <div class=\"crayons-banner\" id=\"setup-banner\" aria-live=\"polite\">\n      ",
        );
        out.push_str(notice);
        out.push_str("\n    </div>\n");
    }

    out.push_str("  <div id=\"page-content-inner\" data-internal-nav=\"");
    out.push_str(if req.internal_navigation {
        "true"
    } else {
        "false"
    });
    out.push_str("\" data-viewable-id=\"");
    if let Some(vid) = req.viewable_id {
        push_i64(&mut out, vid);
    }
    out.push_str("\" data-viewable-type=\"");
    if let Some(vtype) = req.viewable_type {
        push_html_escaped(&mut out, vtype);
    }
    out.push_str("\">\n    <div id=\"page-route-change\" class=\"screen-reader-only\" aria-live=\"polite\" aria-atomic=\"true\"></div>\n\n");

    if !req.embedded_view {
        if let (Some(hero_name), Some(hero_html)) = (req.hero_area_name, req.hero_html) {
            out.push_str("      <aside id=\"hero-html-wrapper\" aria-label=\"Campaign banner\" class=\"overflow-x-hidden\" data-name=\"");
            push_html_escaped(&mut out, hero_name);
            out.push_str(
                "\">\n        <script>\n          (function() {\n            var el = document.getElementById('hero-html-wrapper');\n            if (el && localStorage.getItem('exited_hero') === el.dataset.name) {\n              el.style.display = 'none';\n            }\n          })();\n        </script>\n        ",
            );
            out.push_str(hero_html);
            out.push_str("\n      </aside>\n");
        }
    }

    out.push_str("    ");
    out.push_str(req.body_content_html);
    out.push_str("\n    <div id=\"runtime-banner-container\"></div>\n    <div id=\"i18n-translations\" data-locale=\"");
    push_html_escaped(&mut out, ctx.locale);
    out.push_str("\" data-translations=\"");
    out.push_str(req.i18n_translations_attr);
    out.push_str("\"></div>\n  </div>\n</div>\n");

    if !req.internal_navigation {
        if !req.embedded_view && !req.footer_and_signup_modal_html.is_empty() {
            out.push_str(req.footer_and_signup_modal_html);
            out.push('\n');
        }
        out.push_str("  ");
        push_reaction_category_resources(&mut out, ctx);
        out.push('\n');
        if req.render_bottom_scripts {
            out.push_str("    ");
            push_bottom_scripts(&mut out, req);
            out.push('\n');
        }
        out.push_str("  ");
        out.push_str(ctx.bottom_of_body_content_html);
        out.push('\n');
        if !req.embedded_view
            && req.user_signed_in
            && req.article_policy_is_root_subforem
            && !req.subforem_selection_modal_html.is_empty()
        {
            out.push_str("    ");
            out.push_str(req.subforem_selection_modal_html);
            out.push('\n');
        }
        out.push_str("  \n  </body>\n  </html>\n");
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_ctx() -> LayoutStaticContext<'static> {
        LayoutStaticContext {
            community_name: "DEV Community",
            app_domain: "dev.to",
            rails_env: "production",
            is_test_env: false,
            default_font_css: "sans-serif",
            primary_brand_color_hex: "#3b49df",
            brand_lighter_rgb_fallback: "79, 98, 255",
            brand_rgb_fallback: "59, 73, 223",
            brand_darker_rgb_fallback: "47, 58, 178",
            accent_bg_color_hex: None,
            head_content_html: "",
            bottom_of_body_content_html: "",
            show_mobile_app_banner: false,
            display_algolia_branding: true,
            algolia_frontend_enabled: false,
            algolia_app_id: "",
            algolia_search_key: "",
            billboard_url_component: "bb",
            ga4_tracking_id: "G-123",
            cookie_banner_user_context: "global",
            cookie_banner_platform_context: "web",
            deployed_at: "2026-12-14",
            latest_commit_id: "abc123",
            betterstack_js_enabled: true,
            betterstack_js_dsn: "https://dsn.example/1",
            betterstack_js_env: "production",
            honeybadger_js_enabled: false,
            honeybadger_js_key: "",
            style_fingerprint: "0123456789",
            css_minimal_href: "/assets/minimal.css",
            css_views_href: "/assets/views.css",
            css_crayons_href: "/assets/crayons.css",
            js_base_tags_html: "<script src=\"/assets/base.js\" defer=\"defer\"></script>",
            js_event_signup_tag_html: "<script src=\"/assets/eventSignupButtons.js\" defer=\"defer\" onerror=\"this.remove()\"></script>",
            js_comments_page_tag_html: "<script src=\"/assets/commentsPage.js\" defer=\"defer\" onerror=\"this.remove()\"></script>",
            js_search_tag_html: "<script src=\"/assets/Search.js\" defer=\"defer\" onerror=\"this.remove()\"></script>",
            js_runtime_banner_tag_html: "<script src=\"/assets/runtimeBanner.js\" defer=\"defer\"></script>",
            js_signed_in_tags_html: "<script src=\"/assets/onboardingRedirectCheck.js\" defer=\"defer\"></script>",
            meta_search_script: "/assets/Search.js",
            meta_mermaid_script: "/assets/mermaidRenderer.js",
            meta_page_embed_sandbox_script: "/assets/pageEmbedSandbox.js",
            meta_comment_textarea_script: "/assets/CommentTextArea.js",
            meta_emoji_picker_script: "/assets/emojiPicker.js",
            meta_window_modal_script: "/assets/windowModal.js",
            meta_postscribe_script: "/assets/postscribeLoader.js",
            meta_media_playback_script: "/assets/mediaPlayback.js",
            meta_betterstack_script: "/assets/betterstackErrorsClient.js",
            meta_honeybadger_script: "/assets/honeybadgerClient.js",
            meta_comments_page_script: "/assets/commentsPage.js",
            meta_event_signup_script: "/assets/eventSignupButtons.js",
            meta_preact_runtime_script: "/assets/preactRuntime.js",
            meta_apexcharts_runtime_script: "/assets/apexChartsRuntime.js",
            favicon_link_html: "<link rel=\"icon\" type=\"image/x-icon\" href=\"/fav.ico\" />",
            logo_180_url: "/logo180.png",
            logo_152_url: "/logo152.png",
            logo_167_url: "/logo167.png",
            logo_192_url: "/logo192.png",
            logo_128_url: "/logo128.png",
            logo_512_url: "/logo512.png",
            subscription_icon_asset: "/sub.png",
            community_leader_icon_asset: "/leader.svg",
            opensearch_url: "https://dev.to/open-search.xml",
            llms_txt_url: "https://dev.to/llms.txt",
            resized_logo_url: Some("/resized_logo.png"),
            resized_logo_aspect_ratio: Some("10 / 8"),
            make_sidebar_invisible_date: None,
            make_sidebar_visible_date: None,
            locale: "en",
            label_skip_content: "Skip to content",
            label_aria_home: "DEV Community Home",
            label_search_related: "Find related posts...",
            label_search_placeholder: "Search...",
            label_search_aria: "Search",
            label_powered_by: "Powered by",
            label_create_post: "Create Post",
            label_mod_aria: "Moderation",
            label_manage_aria: "Manage",
            label_notifications_aria: "Notifications",
            label_nav_aria: "Navigation menu",
            label_login: "Log in",
            label_create_account: "Create account",
            label_hamburger_close: "Close",
            icon_hamburger_html: "<svg id=\"ham\"/>",
            icon_search_input_html: "<svg id=\"s1\"/>",
            icon_search_mobile_html: "<svg id=\"s2\"/>",
            icon_algolia_html: "<svg id=\"alg\"/>",
            icon_mod_html: "<svg id=\"mod\"/>",
            icon_manage_html: "<svg id=\"mng\"/>",
            icon_bell_html: "<svg id=\"bell\"/>",
            icon_x_hamburger_html: "<svg id=\"xh\"/>",
            reaction_resources: vec![("/assets/heart.svg", "Like", "like", "1")],
        }
    }

    fn base_req() -> LayoutRequestInput<'static> {
        LayoutRequestInput {
            internal_navigation: false,
            user_signed_in: false,
            embedded_view: false,
            is_home_page: false,
            feed_type: "",
            controller_name: "stories",
            story_show: true,
            has_article: true,
            editor_context: false,
            is_root_subforem: true,
            article_policy_is_root_subforem: false,
            side_nav_visible: true,
            subforem_id: Some(1),
            enabled_global_feature_flags: "flag_a",
            last_updated_str: "2026-12-14 20:00:00 UTC",
            head_cached_at: 1_797_278_400,
            title: "My Post - DEV Community",
            page_meta_html: "<link rel=\"canonical\" href=\"https://dev.to/a/b\" />",
            audio_html: "",
            body_content_html: "<main>Hello</main>",
            view_class: "stories stories-show",
            current_page: "stories-show",
            flash_global_notice: None,
            viewable_id: Some(77),
            viewable_type: Some("Article"),
            hero_area_name: None,
            hero_html: None,
            i18n_translations_attr: "{&quot;en&quot;:{}}",
            user_config_html: "",
            main_side_bar_html: "<aside id=\"msb\"></aside>",
            nav_menu_html: "",
            footer_and_signup_modal_html: "<footer id=\"footer\"></footer>",
            subforem_selection_modal_html: "",
            current_user_darker_color: "#000000",
            create_post_policy_classes: "",
            header_root_href: "/",
            header_search_href: "/search",
            header_new_href: "/new",
            header_mod_href: "/mod",
            header_manage_subforem_href: "/manage",
            header_notifications_href: "/notifications",
            header_login_href: "/enter",
            header_signup_href: "/enter?state=new-user",
            custom_org_bg_color: None,
            custom_org_text_color: None,
            custom_org_accent_on_white: None,
            render_bottom_scripts: true,
            bottom_scripts_custom_redirect_url: None,
            bottom_scripts_default_url_component: Some("https://dev.to"),
        }
    }

    #[test]
    fn renders_full_layout_with_brand_rgb_and_no_instant_script() {
        let html = render_application_layout(&sample_ctx(), &base_req());
        assert!(html.starts_with("<!DOCTYPE html>\n<html lang=\"en\">"));
        assert!(html.contains("<title>My Post - DEV Community</title>"));
        assert!(html.contains("--accent-brand-rgb: 59, 73, 223;"));
        assert!(html.contains("<script data-no-instant>"));
        assert!(html.contains("data-user-status=\"logged-out\""));
        assert!(html.contains("data-viewable-id=\"77\" data-viewable-type=\"Article\""));
        assert!(html.contains("<main>Hello</main>"));
        assert!(html.contains("id=\"reaction-category-resources\""));
        assert!(html.contains("function authenticateUser(token)"));
        assert!(html.contains("</body>\n  </html>"));
    }

    #[test]
    fn renders_internal_navigation_partial_shell_without_body_or_footer() {
        let mut req = base_req();
        req.internal_navigation = true;
        let html = render_application_layout(&sample_ctx(), &req);
        assert!(html.contains("<title>My Post - DEV Community</title>"));
        assert!(html.contains("data-internal-nav=\"true\""));
        assert!(html.contains("<main>Hello</main>"));
        assert!(!html.contains("<body"));
        assert!(!html.contains("<footer"));
        assert!(!html.contains("id=\"topbar\""));
    }

    #[test]
    fn escapes_campaign_hero_name_via_dataset_without_script_interpolation() {
        let mut req = base_req();
        req.hero_area_name = Some("Builder's \"Weekend\" </script> & Co");
        req.hero_html = Some("<div class=\"hero\">Banner</div>");
        let html = render_application_layout(&sample_ctx(), &req);
        assert!(html
            .contains("data-name=\"Builder&#39;s &quot;Weekend&quot; &lt;/script&gt; &amp; Co\""));
        assert!(html.contains("localStorage.getItem('exited_hero') === el.dataset.name"));
        assert!(!html.contains("=== 'Builder"));
    }

    #[test]
    fn gates_betterstack_and_honeybadger_mutually_exclusively() {
        let mut both_ctx = sample_ctx();
        both_ctx.betterstack_js_enabled = true;
        both_ctx.betterstack_js_dsn = "https://dsn.example/both";
        both_ctx.honeybadger_js_enabled = true;
        both_ctx.honeybadger_js_key = "hb-secret";
        let both_html = render_application_layout(&both_ctx, &base_req());
        assert!(both_html.contains("meta name=\"betterstack-errors-script\""));
        assert!(both_html.contains("data-betterstack-errors-dsn=\"https://dsn.example/both\""));
        assert!(!both_html.contains("meta name=\"honeybadger-script\""));
        assert!(!both_html.contains("data-honeybadger-key="));

        let mut hb_only_ctx = sample_ctx();
        hb_only_ctx.betterstack_js_enabled = false;
        hb_only_ctx.honeybadger_js_enabled = true;
        hb_only_ctx.honeybadger_js_key = "hb-only";
        let hb_html = render_application_layout(&hb_only_ctx, &base_req());
        assert!(!hb_html.contains("meta name=\"betterstack-errors-script\""));
        assert!(!hb_html.contains("data-betterstack-errors-dsn="));
        assert!(hb_html.contains("meta name=\"honeybadger-script\""));
        assert!(hb_html.contains("data-honeybadger-key=\"hb-only\""));
    }
}
