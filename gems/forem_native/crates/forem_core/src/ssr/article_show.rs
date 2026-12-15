//! Pure-Rust SSR engine for `app/views/articles/show.html.erb` and its hot sub-partials:
//! - `content_for :page_meta` (`render_article_page_meta`)
//! - `app/views/articles/_actions.html.erb` + `_multiple_reactions` + `_multireaction_button` + `_reaction_button` (`render_article_actions`)
//! - `app/views/articles/_multiple_engagements.html.erb`
//! - `app/views/articles/_collection.html.erb`
//! - `app/views/articles/_article_notice.html.erb`
//! - `app/views/articles/_full_comment_area.html.erb` + `comments/_sort_option` + `comments/_form` + `comments/_discussion_lock_reason` + `_comments_actions` + `_conduct_and_abuse_actions`
//! - `app/views/articles/_sticky_nav.html.erb` + `shared/_profile_card_content` (`render_article_sticky_nav_articles`)
//! - `app/views/articles/_quickie_form.html.erb`
//!
//! Zero Ruby or `magnus` dependencies.

use crate::color;
use crate::comment_tree::{format_strftime_date, local_civil_date, push_utc_iso8601};
use crate::ssr::writer::{
    push_html_escaped, push_i64, push_local_date, push_profile_card_content, push_template_replace,
    push_template_replace_two, push_url_encoded, push_usize, ProfileCardInput,
};
use crate::story_card::push_tag_link_with_prefix;

pub const DATE_PLACEHOLDER: &str = "__FOREM_DATE__";
pub const ORG_PLACEHOLDER: &str = "__FOREM_ORG__";
pub const URL_PLACEHOLDER: &str = "__FOREM_URL__";
pub const ON_PLACEHOLDER: &str = "__FOREM_ON__";
pub const NUM_PLACEHOLDER: &str = "__FOREM_NUM__";
pub const ACTOR_PLACEHOLDER: &str = "__FOREM_ACTOR__";
pub const APP_PLACEHOLDER: &str = "__FOREM_APP__";
pub const SIGN_IN_PLACEHOLDER: &str = "__FOREM_SIGN_IN__";
pub const INFO_PLACEHOLDER: &str = "__FOREM_INFO__";

const WEBCOMPONENTS_LOADER_SCRIPT: &str = "<script src=\"https://unpkg.com/@webcomponents/webcomponentsjs@2.2.10/webcomponents-loader.js\"\n        integrity=\"sha384-3HK5hxQbkFqOIxMbpROlRmRtYl2LBZ52t+tqcjzsmr9NJuOWQxl8RgQSyFvq2lhy\"\n        crossorigin=\"anonymous\" defer></script>";

const ACTIONS_PREAMBLE: &str = r#"<script>
  if (/Twitter for (iPhone|iPad|Android)/i.test(navigator.userAgent)) {
    document.documentElement.classList.add('is-twitter-in-app');
  }
</script>

<style>
  .community-leader-visible-block {
    display: none !important;
  }
  .trusted-visible-block {
    display: none !important;
  }
  .only-sidebar-menu-item {
    display: none !important;
  }
  @media (min-width: 640px) {
    body.community-leader-status-true .only-sidebar-menu-item.community-leader-visible-block {
      display: block !important;
    }
    body.trusted-status-true .only-sidebar-menu-item.trusted-visible-block {
      display: block !important;
    }
  }
  .only-mobile-menu-item {
    display: none !important;
  }
  body.community-leader-status-true .only-mobile-menu-item.community-leader-visible-block {
    display: block !important;
  }
  body.trusted-status-true .only-mobile-menu-item.trusted-visible-block {
    display: block !important;
  }
  @media (min-width: 640px) {
    body.community-leader-status-true .only-mobile-menu-item.community-leader-visible-block {
      display: none !important;
    }
    body.trusted-status-true .only-mobile-menu-item.trusted-visible-block {
      display: none !important;
    }
  }
  .crayons-reaction__count {
    line-height: 18px !important;
    height: 18px !important;
    min-height: 18px !important;
    display: inline-flex !important;
    align-items: center !important;
    justify-content: center !important;
  }
  @media (min-width: 768px) {
    .crayons-reaction__count {
      display: flex !important;
    }
  }
  .crayons-reaction__count > span {
    height: 16px !important;
    width: 16px !important;
    padding: 0 !important;
    display: inline-block !important;
  }
</style>
"#;

const MODERATION_BUTTON_SVG: &str = "<svg width=\"24\" height=\"24\" class=\"crayons-icon\" viewBox=\"0 0 24 24\" xmlns=\"http://www.w3.org/2000/svg\" aria-labelledby=\"d6cd43ffbad3fe639e2e95c901ee88c8\">\n              <title id=\"d6cd43ffbad3fe639e2e95c901ee88c8\">Moderation</title>\n              <path d=\"M3.783 2.826L12 1l8.217 1.826a1 1 0 01.783.976v9.987a6 6 0 01-2.672 4.992L12 23l-6.328-4.219A6 6 0 013 13.79V3.802a1 1 0 01.783-.976zM5 4.604v9.185a4 4 0 001.781 3.328L12 20.597l5.219-3.48A4 4 0 0019 13.79V4.604L12 3.05 5 4.604zM13 10h3l-5 7v-5H8l5-7v5z\" />\n            </svg>";

const FLUIDVIDS_SNIPPET: &str = r#"if (document.getElementsByClassName('fluidvids').length === 0) {
        window.Fluidvids=function(a,b){"use strict";var c,d,e=b.head||b.head,f=".fluidvids-elem{position:absolute;top:0px;left:0px;width:100%;height:100%;border:none;}.fluidvids{width:100%;position:relative;}",g=function(a){return c=new RegExp("^(https?:)?//(?:"+d.join("|")+").*$","i"),c.test(a)},h=function(a){var c=b.createElement("div"),d=a.parentNode,attrH=a.getAttribute("height"),attrW=a.getAttribute("width"),hVal=(attrH&&!attrH.includes("%"))?parseInt(attrH,10):a.offsetHeight,wVal=(attrW&&!attrW.includes("%"))?parseInt(attrW,10):a.offsetWidth,e=(wVal&&hVal)?100*(hVal/wVal):56.25;d.insertBefore(c,a),a.className+=" fluidvids-elem",c.className+=" fluidvids",c.style.paddingTop=e+"%",c.appendChild(a)},i=function(){var a=b.createElement("div");a.innerHTML="<p>x</p><style>"+f+"</style>",e.appendChild(a.childNodes[1])},j=function(a){var c=a||{},e=c.selector||"iframe";d=c.players||["www.youtube.com","player.vimeo.com","clips.twitch.tv"];for(var f=b.querySelectorAll(e),j=0;j<f.length;j++){var k=f[j];g(k.src)&&h(k)}i()};return{init:j}}(window,document);
        Fluidvids.init({
          selector: ['iframe', 'object'], // runs querySelectorAll()
          players: ['www.youtube.com', 'player.vimeo.com', 'clips.twitch.tv'] // players to support
        });
      }"#;

const QUICKIE_MODAL_SCRIPT: &str = r#"    <script>
      (function () {
        var wrapper = document.getElementById("quickie-wrapper");

        function closeQuickieModal() {
          wrapper.classList.add("hidden");
          var trigger = document.getElementById("reaction-butt-boost");
          if (trigger) {
            trigger.focus();
          }
        }

        document.querySelectorAll(".modal-close-el").forEach((el) => {
          el.addEventListener("click", closeQuickieModal);
        });

        document.addEventListener("keydown", (event) => {
          if (event.key === "Escape" && !wrapper.classList.contains("hidden")) {
            closeQuickieModal();
          }
        });
      })();
    </script>"#;

const QUICKIE_FORM_SCRIPT_EXPANDED: &str = r#"<script defer>

  var statusForm = document.getElementById('main-status-form');
  var loopingForCSRF = setInterval(() => {
    if (window.csrfToken !== undefined) {
      statusForm.querySelector('input[name="authenticity_token"]').value = window.csrfToken;
      clearInterval(loopingForCSRF);
    }
  }, 25);

  var enterKey = 13;
  
  // Function to handle textarea auto-resize and character count
  function updateTextareaHeight(textarea) {
    textarea.style.height = 'auto'; // Reset the height
    var newHeight = Math.max(textarea.scrollHeight + 3, parseInt(textarea.style.minHeight || '40px'));
    textarea.style.height = `${newHeight}px`; // Set the new height
    document.getElementById('main-status-form-char-count').innerText = textarea.value.length;
  }
  
  document.getElementById('article_title').onkeydown = function (e) {
    // Handle Cmd+Enter (Mac) or Ctrl+Enter (other systems) to submit
    if (window.Forem.Runtime.hasOSSpecificModifier(e) && e.keyCode === enterKey) {
      document.getElementById('main-status-form').submit();
      return;
    }
    
    // Allow regular Enter for line breaks - no preventDefault needed
    // Handle textarea auto-resize after input
    setTimeout(() => {
      updateTextareaHeight(e.target);
    }, 1);
  }

  document.getElementById('article_title').oninput = function (e) {
    updateTextareaHeight(e.target);
  }

  document.getElementById('article_title').onkeyup = function (e) {
    updateTextareaHeight(e.target);
  }

  // Handle focus behavior for non-expanded forms (main feed)


</script>"#;

/// Input for `content_for :page_meta` in `app/views/articles/show.html.erb`.
#[derive(Debug, Clone)]
pub struct ArticlePageMetaInput<'a> {
    pub article_id: i64,
    pub canonical_url: &'a str,
    pub description_and_tags: &'a str,
    pub cached_tag_list: &'a str,
    pub meta_keywords_article_setting: &'a str,
    pub article_url: &'a str,
    pub title_for_metadata: &'a str,
    pub meta_description: &'a str,
    pub community_name: &'a str,
    pub site_twitter_handle: &'a str,
    pub author_twitter_username: &'a str,
    pub author_trust_score: &'a str,
    pub published: bool,
    pub social_image_url: &'a str,
    pub skip_indexing: bool,
}

/// Renders `content_for :page_meta` for `app/views/articles/show.html.erb`.
pub fn render_article_page_meta(input: &ArticlePageMetaInput<'_>) -> String {
    let mut out = String::with_capacity(1400 + input.description_and_tags.len());
    out.push_str("<link rel=\"preload\" href=\"/reactions?article_id=");
    push_i64(&mut out, input.article_id);
    out.push_str("\" as=\"fetch\" crossorigin=\"same-origin\">\n<link rel=\"canonical\" href=\"");
    push_html_escaped(&mut out, input.canonical_url);
    out.push_str("\" />\n<meta name=\"description\" content=\"");
    push_html_escaped(&mut out, input.description_and_tags);
    out.push_str("\">\n");
    push_meta_keywords_article(
        &mut out,
        input.cached_tag_list,
        input.meta_keywords_article_setting,
    );
    out.push_str("\n\n<meta property=\"og:type\" content=\"article\" />\n<meta property=\"og:url\" content=\"");
    push_html_escaped(&mut out, input.article_url);
    out.push_str("\" />\n<meta property=\"og:title\" content=\"");
    push_html_escaped(&mut out, input.title_for_metadata);
    out.push_str("\" />\n<meta property=\"og:description\" content=\"");
    push_html_escaped(&mut out, input.meta_description);
    out.push_str("\" />\n<meta property=\"og:site_name\" content=\"");
    push_html_escaped(&mut out, input.community_name);
    out.push_str("\" />\n<meta name=\"twitter:site\" content=\"@");
    push_html_escaped(&mut out, input.site_twitter_handle);
    out.push_str("\">\n<meta name=\"twitter:creator\" content=\"@");
    push_html_escaped(&mut out, input.author_twitter_username);
    out.push_str("\">\n<meta name=\"author-trust\" content=\"");
    push_html_escaped(&mut out, input.author_trust_score);
    out.push_str("\">\n<meta name=\"twitter:title\" content=\"");
    push_html_escaped(&mut out, input.title_for_metadata);
    out.push_str("\">\n<meta name=\"twitter:description\" content=\"");
    push_html_escaped(&mut out, input.meta_description);
    out.push_str("\">\n<meta name=\"twitter:card\" content=\"summary_large_image\">\n<meta name=\"twitter:widgets:new-embed-design\" content=\"on\">\n<meta name=\"robots\" content=\"max-snippet:-1, max-image-preview:large, max-video-preview:-1\">\n");
    if input.published {
        out.push_str("<meta property=\"og:image\" content=\"");
        push_html_escaped(&mut out, input.social_image_url);
        out.push_str("\" />\n<meta name=\"twitter:image:src\" content=\"");
        push_html_escaped(&mut out, input.social_image_url);
        out.push_str("\">\n");
    }
    if input.skip_indexing {
        out.push_str("<meta name=\"robots\" content=\"noindex\">\n<meta name=\"robots\" content=\"nofollow\">\n");
    }
    out
}

fn push_meta_keywords_article(out: &mut String, cached_tag_list: &str, setting: &str) {
    if setting.trim().is_empty() {
        return;
    }
    out.push_str("<meta name=\"keywords\" content=\"");
    if !cached_tag_list.trim().is_empty() {
        push_html_escaped(out, cached_tag_list);
        out.push_str(", ");
    }
    push_html_escaped(out, setting);
    out.push_str("\">");
}

/// Reaction category tuple for `_multireaction_button` and `_multiple_engagements`.
#[derive(Debug, Clone, Copy)]
pub struct ReactionCategorySpec<'a> {
    pub slug: &'a str,
    pub name: &'a str,
    pub image_tag_32_html: &'a str,
    pub image_tag_24_html: &'a str,
}

/// Input for `app/views/articles/_actions.html.erb`.
#[derive(Debug, Clone)]
pub struct ArticleActionsInput<'a> {
    pub published: bool,
    pub user_signed_in: bool,
    pub can_admin_spam: bool,
    pub article_path: &'a str,
    pub share_url: &'a str,
    pub article_title: &'a str,
    pub article_description: &'a str,
    pub community_name: &'a str,
    pub twitter_share_query: &'a str,
    pub twitter_hashtag: &'a str,
    pub comments_count: i64,
    pub reaction_categories: Vec<ReactionCategorySpec<'a>>,
    // Pre-rendered icon / static HTML fragments (cached once per locale/deploy in Ruby)
    pub heart_plus_icon_html: &'a str,
    pub heart_plus_active_img_html: &'a str,
    pub comment_icon_html: &'a str,
    pub save_icon_html: &'a str,
    pub save_filled_icon_html: &'a str,
    pub boost_icon_html: &'a str,
    pub overflow_icon_html: &'a str,
    pub copy_icon_html: &'a str,
    pub favorite_article_html: &'a str,
    pub favorite_dropdown_html: &'a str,
    // Translations
    pub label_drawer_button: &'a str,
    pub label_jump_comments_aria: &'a str,
    pub label_jump_comments: &'a str,
    pub label_reading_list_title: &'a str,
    pub label_reading_list_aria: &'a str,
    pub label_boost: &'a str,
    pub label_more_aria: &'a str,
    pub label_copy_button: &'a str,
    pub label_copy_text: &'a str,
    pub label_share_twitter: &'a str,
    pub label_share_linkedin: &'a str,
    pub label_share_facebook: &'a str,
    pub label_share_mastodon: &'a str,
    pub label_share_link: &'a str,
    pub label_share_report: &'a str,
}

/// Renders `app/views/articles/_actions.html.erb`.
pub fn render_article_actions(input: &ArticleActionsInput<'_>) -> String {
    let mut out = String::with_capacity(8192);
    push_article_actions(&mut out, input);
    out
}

pub fn push_article_actions(out: &mut String, input: &ArticleActionsInput<'_>) {
    out.push_str(ACTIONS_PREAMBLE);

    if input.published {
        out.push_str("\n  <div class=\"crayons-article-actions print-hidden\">\n    <div class=\"crayons-article-actions__inner\">\n\n      \n<div class=\"reaction-drawer__outer hoverdown\" style=\"\">\n  <button\n    id=\"reaction-drawer-trigger\"\n    aria-label=\"reaction-drawer-trigger\"\n    aria-pressed=\"false\"\n    class=\"hoverdown-trigger crayons-reaction pseudo-reaction crayons-tooltip__activator relative\">\n      <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless crayons-reaction--like crayons-reaction__icon--inactive\" style=\"width: 40px; height: 40px\">\n        ");
        out.push_str(input.heart_plus_icon_html);
        out.push_str("\n      </span>\n      <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless crayons-reaction__icon--active\" style=\"width: 40px; height: 40px\">\n        ");
        out.push_str(input.heart_plus_active_img_html);
        out.push_str("\n      </span>\n      <span class=\"crayons-reaction__count\" id=\"reaction_total_count\">\n        <span class=\"bg-base-40 opacity-25 inline-block radius-default\" style=\"height: 16px; width: 16px;\"></span>\n      </span>\n      <span class=\"crayons-tooltip__content\">\n        ");
        push_html_escaped(out, input.label_drawer_button);
        out.push_str("\n      </span>\n  </button>\n\n  <div class=\"reaction-drawer\" aria-expanded=\"false\">\n    <div class=\"reaction-drawer__container\">\n");

        for rc in &input.reaction_categories {
            out.push_str("<button\n  id=\"reaction-butt-");
            push_html_escaped(out, rc.slug);
            out.push_str("\"\n  name=\"");
            push_html_escaped(out, rc.name);
            out.push_str("\"\n  aria-label=\"");
            push_html_escaped(out, rc.name);
            out.push_str("\"\n  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-tooltip__activator relative pt-2 pr-2 pb-1 pl-2\"\n  data-category=\"");
            push_html_escaped(out, rc.slug);
            out.push_str("\">\n    <span class=\"crayons-reaction__icon crayons-reaction__icon--inactive p-0\">\n      ");
            out.push_str(rc.image_tag_32_html);
            out.push_str("\n    </span>\n");
            if input.user_signed_in {
                out.push_str("      <span class=\"crayons-reaction__icon crayons-reaction__icon--active p-0\">\n        ");
                out.push_str(rc.image_tag_32_html);
                out.push_str("\n      </span>\n");
            }
            out.push_str("    <span class=\"crayons-reaction__count\" id=\"reaction-number-");
            push_html_escaped(out, rc.slug);
            out.push_str("\"><span class=\"bg-base-40 opacity-25 p-2 inline-block radius-default\"></span></span>\n\n    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      ");
            push_html_escaped(out, rc.name);
            out.push_str("\n    </span>\n</button>\n");
        }

        out.push_str("    </div>\n  </div>\n</div>\n\n<button\n  id=\"reaction-butt-comment\"\n  aria-label=\"");
        push_html_escaped(out, input.label_jump_comments_aria);
        out.push_str("\"\n  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-reaction--comment crayons-tooltip__activator relative\"\n  data-category=\"comment\">\n    <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless crayons-reaction__icon--inactive\">\n      ");
        out.push_str(input.comment_icon_html);
        out.push_str("\n    </span>\n    <span class=\"crayons-reaction__count\" id=\"reaction-number-comment\" data-count=\"");
        push_i64(out, input.comments_count);
        out.push_str("\">\n      <span class=\"bg-base-40 opacity-25 inline-block radius-default\" style=\"height: 16px; width: 16px;\"></span>\n    </span>\n\n    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      ");
        push_html_escaped(out, input.label_jump_comments);
        out.push_str("\n    </span>\n</button>\n\n<button\n  id=\"reaction-butt-readinglist\"\n  aria-label=\"");
        push_html_escaped(out, input.label_reading_list_aria);
        out.push_str("\"\n  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-reaction--readinglist crayons-tooltip__activator relative\"\n  data-category=\"readinglist\">\n    <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless crayons-reaction__icon--inactive\">\n      ");
        out.push_str(input.save_icon_html);
        out.push_str("\n    </span>\n");
        if input.user_signed_in {
            out.push_str("      <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless crayons-reaction__icon--active\">\n        ");
            out.push_str(input.save_filled_icon_html);
            out.push_str("\n      </span>\n");
        }
        out.push_str("    <span class=\"crayons-reaction__count\" id=\"reaction-number-readinglist\"><span class=\"bg-base-40 opacity-25 inline-block radius-default\" style=\"height: 16px; width: 16px;\"></span></span>\n\n    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      ");
        push_html_escaped(out, input.label_reading_list_title);
        out.push_str(
            "\n    </span>\n</button>\n\n<button\n  id=\"reaction-butt-boost\"\n  aria-label=\"",
        );
        push_html_escaped(out, input.label_boost);
        out.push_str("\"\n  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-reaction--boost crayons-tooltip__activator relative\">\n    <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless crayons-reaction__icon--inactive\">\n      ");
        out.push_str(input.boost_icon_html);
        out.push_str("\n    </span>\n    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      ");
        push_html_escaped(out, input.label_boost);
        out.push_str("\n    </span>\n</button>\n\n      <div class=\"only-sidebar-menu-item community-leader-visible-block align-center\">\n        ");
        out.push_str(input.favorite_article_html);
        out.push_str("\n      </div>\n\n      <div id=\"mod-actions-menu-btn-area\" class=\"only-sidebar-menu-item trusted-visible-block align-center\">\n");
        if input.user_signed_in {
            out.push_str("          <button class=\"crayons-btn crayons-btn--ghost crayons-btn--icon-rounded mod-actions-menu-btn\" data-article-path=\"");
            push_html_escaped(out, input.article_path);
            out.push_str("\">\n            ");
            out.push_str(MODERATION_BUTTON_SVG);
            out.push_str("\n          </button>\n");
        }
        out.push_str("      </div>\n      <div class=\"align-center m:relative\">\n        <button id=\"article-show-more-button\" aria-controls=\"article-show-more-dropdown\" aria-expanded=\"false\" aria-haspopup=\"true\" class=\"dropbtn crayons-btn crayons-btn--ghost-dimmed crayons-btn--icon-rounded\" aria-label=\"");
        push_html_escaped(out, input.label_more_aria);
        out.push_str("\">\n          ");
        out.push_str(input.overflow_icon_html);
        out.push_str("\n        </button>\n\n        <div id=\"article-show-more-dropdown\" class=\"crayons-dropdown side-bar left-2 right-2 m:right-auto m:left-100 s:left-auto mb-1 m:mb-0 top-unset bottom-100 m:top-0 m:bottom-unset\">\n");
        if input.user_signed_in {
            out.push_str("            <div class=\"only-mobile-menu-item community-leader-visible-block\">\n              ");
            out.push_str(input.favorite_dropdown_html);
            out.push_str("\n            </div>\n            <div class=\"only-mobile-menu-item trusted-visible-block\">\n              <button class=\"mod-actions-menu-btn crayons-link crayons-link--block w-100 bg-transparent border-0 fw-bold\" data-article-path=\"");
            push_html_escaped(out, input.article_path);
            out.push_str(
                "\">\n                Moderate\n              </button>\n            </div>\n",
            );
        }
        out.push_str("          <div>\n            <button\n              id=\"copy-post-url-button\"\n              class=\"flex justify-between crayons-link crayons-link--block w-100 bg-transparent border-0\"\n              data-postUrl=\"");
        push_html_escaped(out, input.share_url);
        out.push_str("\">\n              <span class=\"fw-bold\">");
        push_html_escaped(out, input.label_copy_button);
        out.push_str("</span>\n              ");
        out.push_str(input.copy_icon_html);
        out.push_str("\n            </button>\n            <div id=\"article-copy-link-announcer\" aria-live=\"polite\" class=\"crayons-notice crayons-notice--success my-2 p-1\" aria-live=\"polite\" hidden>");
        push_html_escaped(out, input.label_copy_text);
        out.push_str("</div>\n          </div>\n\n          <div class=\"Desktop-only\">\n            <a\n              target=\"_blank\"\n              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n              href='https://twitter.com/intent/tweet?text=");
        push_url_encoded(out, input.twitter_share_query);
        out.push_str("%20");
        push_url_encoded(out, input.twitter_hashtag);
        out.push_str("%20");
        push_url_encoded(out, input.share_url);
        out.push_str("'>\n              ");
        push_html_escaped(out, input.label_share_twitter);
        out.push_str("\n            </a>\n            <a\n              target=\"_blank\"\n              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n              href=\"https://www.linkedin.com/shareArticle?mini=true&url=");
        push_url_encoded(out, input.share_url);
        out.push_str("&title=");
        push_url_encoded(out, input.article_title);
        out.push_str("&summary=");
        push_url_encoded(out, input.article_description);
        out.push_str("&source=");
        push_url_encoded(out, input.community_name);
        out.push_str("\">\n              ");
        push_html_escaped(out, input.label_share_linkedin);
        out.push_str("\n            </a>\n            <a\n              target=\"_blank\"\n              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n              href=\"https://www.facebook.com/sharer.php?u=");
        push_url_encoded(out, input.share_url);
        out.push_str("\">\n              ");
        push_html_escaped(out, input.label_share_facebook);
        out.push_str("\n            </a>\n            <a\n              target=\"_blank\"\n              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n              href=\"https://s2f.kytta.dev/?text=");
        push_url_encoded(out, input.share_url);
        out.push_str("\">\n              ");
        push_html_escaped(out, input.label_share_mastodon);
        out.push_str(
            "\n            </a>\n          </div>\n\n          <web-share-wrapper shareurl=\"",
        );
        push_html_escaped(out, input.share_url);
        out.push_str("\" sharetitle=\"");
        push_html_escaped(out, input.article_title);
        out.push_str("\" sharetext=\"");
        push_html_escaped(out, input.article_description);
        out.push_str("\" template=\"web-share-button\">\n          </web-share-wrapper>\n          <template id=\"web-share-button\">\n            <a href=\"#\" class=\"dropdown-link-row crayons-link crayons-link--block\">");
        push_html_escaped(out, input.label_share_link);
        out.push_str("</a>\n          </template>\n\n          <a href=\"/report-abuse\" class=\"crayons-link crayons-link--block\" id=\"ReportButtonAuthor\">");
        push_html_escaped(out, input.label_share_report);
        out.push_str("</a>\n        </div>\n      </div>\n    </div>\n  </div>\n");
    } else if input.user_signed_in && input.can_admin_spam {
        out.push_str("    <div class=\"crayons-article-actions print-hidden\">\n      <div class=\"crayons-article-actions__inner\">\n        <div id=\"mod-actions-menu-btn-area\" class=\"align-center\">\n          <button class=\"crayons-btn crayons-btn--ghost crayons-btn--icon-rounded mod-actions-menu-btn\" data-article-path=\"");
        push_html_escaped(out, input.article_path);
        out.push_str("\">\n            ");
        out.push_str(MODERATION_BUTTON_SVG);
        out.push_str("\n          </button>\n        </div>\n      </div>\n    </div>\n");
    }
}

/// A single sticky nav article item (either `user_stickies` or `sticky_articles`).
#[derive(Debug, Clone)]
pub struct StickyArticleItem<'a> {
    pub path: &'a str,
    pub title: &'a str,
    pub tags: Vec<&'a str>,
    pub author_name: &'a str,
    pub author_profile_image_90: &'a str,
}

/// Input for the cached card inside `app/views/articles/_sticky_nav.html.erb`.
#[derive(Debug, Clone)]
pub struct StickyNavArticlesInput<'a> {
    /// `true` => "More from actor", `false` => "Trending on community 🔥"
    pub is_user_stickies: bool,
    pub actor_name: &'a str,
    pub actor_path: &'a str,
    pub more_from_template: &'a str,
    pub community_name: &'a str,
    pub app_url: &'a str,
    pub trending_template: &'a str,
    pub fire_icon_html: &'a str,
    pub articles: Vec<StickyArticleItem<'a>>,
}

/// Renders the fragment-cached More-from / Trending card for `app/views/articles/_sticky_nav.html.erb`.
pub fn render_article_sticky_nav_articles(input: &StickyNavArticlesInput<'_>) -> String {
    if input.articles.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(512 + input.articles.len() * 280);
    if input.is_user_stickies {
        out.push_str("<div class=\"crayons-card crayons-card--secondary\">\n  <header class=\"crayons-card__header\">\n    <h3 class=\"crayons-subtitle-3\">\n      ");
        let mut actor_link =
            String::with_capacity(32 + input.actor_path.len() + input.actor_name.len());
        actor_link.push_str("<a href=\"");
        push_html_escaped(&mut actor_link, input.actor_path);
        actor_link.push_str("\">");
        push_html_escaped(&mut actor_link, input.actor_name);
        actor_link.push_str("</a>");
        push_template_replace(
            &mut out,
            input.more_from_template,
            ACTOR_PLACEHOLDER,
            &actor_link,
            false,
        );
        out.push_str("\n    </h3>\n  </header>\n  <div>\n");
        for item in &input.articles {
            out.push_str("      <a class=\"crayons-link crayons-link--contentful\" href=\"");
            push_html_escaped(&mut out, item.path);
            out.push_str("\">\n        ");
            push_html_escaped(&mut out, item.title);
            out.push_str("\n        <div class=\"crayons-link__secondary -ml-1\">\n");
            for tag in &item.tags {
                out.push_str(
                    "            <span class=\"mr-1\"><span class=\"opacity-50\">#</span>",
                );
                push_html_escaped(&mut out, tag);
                out.push_str("</span>\n");
            }
            out.push_str("        </div>\n      </a>\n");
        }
        out.push_str("  </div>\n</div>\n");
    } else {
        out.push_str("<div class=\"crayons-card crayons-card--secondary\">\n  <header class=\"crayons-card__header\">\n    <h3 class=\"crayons-subtitle-2\">\n      ");
        let mut app_link =
            String::with_capacity(32 + input.app_url.len() + input.community_name.len());
        app_link.push_str("<a href=\"");
        push_html_escaped(&mut app_link, input.app_url);
        app_link.push_str("\">");
        push_html_escaped(&mut app_link, input.community_name);
        app_link.push_str("</a>");
        push_template_replace(
            &mut out,
            input.trending_template,
            APP_PLACEHOLDER,
            &app_link,
            false,
        );
        out.push_str("\n      ");
        out.push_str(input.fire_icon_html);
        out.push_str("\n    </h3>\n  </header>\n  <div>\n");
        for item in &input.articles {
            out.push_str("      <a class=\"crayons-link crayons-link--contentful flex\" href=\"");
            push_html_escaped(&mut out, item.path);
            out.push_str(
                "\">\n        <span class=\"crayons-avatar mr-2 shrink-0\">\n          <img src=\"",
            );
            push_html_escaped(&mut out, item.author_profile_image_90);
            out.push_str("\" class=\"crayons-avatar__image\" loading=\"lazy\" alt=\"");
            push_html_escaped(&mut out, item.author_name);
            out.push_str(" profile image\">\n        </span>\n        <div>\n          ");
            push_html_escaped(&mut out, item.title);
            out.push_str("\n          <div class=\"crayons-link__secondary -ml-1\">\n");
            for tag in &item.tags {
                out.push_str(
                    "              <span class=\"mr-1\"><span class=\"opacity-50\">#</span>",
                );
                push_html_escaped(&mut out, tag);
                out.push_str("</span>\n");
            }
            out.push_str("          </div>\n        </div>\n      </a>\n");
        }
        out.push_str("  </div>\n</div>\n");
    }
    out
}

/// Tag pill data for `render_article_show`.
#[derive(Debug, Clone, Copy)]
pub struct ArticleTagPill<'a> {
    pub name: &'a str,
    pub bg_color_hex: &'a str,
}

/// Collection / series entry for `articles/_collection.html.erb`.
#[derive(Debug, Clone, Copy)]
pub struct CollectionArticleItem<'a> {
    pub id: i64,
    pub slug: &'a str,
    pub path: &'a str,
    pub title: &'a str,
    pub cover_url: &'a str,
    pub published_tooltip: &'a str,
}

/// Collection / series nav metadata.
#[derive(Debug, Clone)]
pub struct ArticleCollectionInput<'a> {
    pub link_html: &'a str,
    pub inbetween_title: &'a str,
    pub inbetween_num: &'a str,
    pub inbetween_text: &'a str,
    pub articles: Vec<CollectionArticleItem<'a>>,
}

/// Article notice for `articles/_article_notice.html.erb`.
#[derive(Debug, Clone, Copy)]
pub struct ArticleNoticeItem<'a> {
    pub id: i64,
    pub owner_kind: &'a str,
    pub locale: &'a str,
    pub heading_text: &'a str,
    pub created_at_sec: i64,
    pub created_at_offset: i32,
    pub processed_html: &'a str,
}

/// Subforem option for `_quickie_form.html.erb`.
#[derive(Debug, Clone, Copy)]
pub struct SubforemOption<'a> {
    pub id: i64,
    pub label: &'a str,
    pub selected: bool,
}

/// Bottom content mode on `articles/show.html.erb` lines 318-327.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BottomContentMode {
    Skipped,
    Async,
    InlineHtml,
}

/// Cover / video header variant on `articles/show.html.erb` lines 138-158.
#[derive(Debug, Clone, Copy)]
pub enum ArticleHeaderMedia<'a> {
    None,
    IframeVideo {
        src: &'a str,
        title: &'a str,
    },
    CustomVideoHtml(&'a str),
    CoverImage {
        url: &'a str,
        height: &'a str,
        alt_title: &'a str,
    },
}

/// Complete input for `app/views/articles/show.html.erb` (non-`fullscreen_embed`).
#[derive(Debug, Clone)]
pub struct ArticleShowInput<'a> {
    // Request / user state
    pub user_signed_in: bool,
    pub internal_navigation: bool,
    pub warm_only: bool,
    pub current_year: i32,
    pub current_time_str: &'a str,

    // Article core attributes
    pub id: i64,
    pub slug: &'a str,
    pub type_of: &'a str,
    pub path: &'a str,
    pub title: &'a str,
    pub display_title: &'a str,
    pub display_title_is_raw_html: bool,
    pub title_preamble: Option<&'a str>,
    pub cached_tag_list: &'a str,
    pub cached_tag_list_csv: &'a str,
    pub co_author_ids_csv: &'a str,
    pub published: bool,
    pub scheduled: bool,
    pub current_state_published: bool,
    pub unpublished_subtitle: &'a str,
    pub unpublished_text: &'a str,
    pub unpublished_edit: &'a str,
    pub video_progressing: bool,
    pub label_video_progressing: &'a str,
    pub language: Option<&'a str>,
    pub pin_path: &'a str,
    pub pinned_article_id: Option<i64>,
    pub public_reactions_count: i64,
    pub long_markdown: bool,
    pub show_comments: bool,
    pub has_recent_comment_activity: bool,
    pub any_comments_hidden: bool,
    pub hidden_negative_comments: bool,

    // Preload / top-level scripts & JSON-LD
    pub include_bsky_preload: bool,
    pub article_animations_script_html: &'a str,
    pub top_packs_script_html: &'a str,
    pub comment_cue_script_html: &'a str,
    pub json_ld_raw: Option<&'a str>,

    // InstantClick body canonical/meta (only used when internal_navigation == true)
    pub canonical_url: &'a str,
    pub description_and_tags: &'a str,
    pub meta_keywords_article_setting: &'a str,

    // Left sidebar actions
    pub actions: ArticleActionsInput<'a>,
    pub label_actions_aria: &'a str,

    // Header media
    pub header_media: ArticleHeaderMedia<'a>,

    // Author & Organization header
    pub author_id: i64,
    pub author_cached_name: &'a str,
    pub article_owner_username: &'a str,
    pub author_username: &'a str,
    pub author_name: &'a str,
    pub author_profile_image_50: &'a str,
    pub author_is_spam: bool,
    pub author_subscription_icon_html: &'a str,
    pub author_community_leader_icon_html: &'a str,
    pub org_name: Option<&'a str>,
    pub org_path: Option<&'a str>,
    pub org_profile_image_50: Option<&'a str>,
    pub for_org_template: &'a str,

    // Dates, co-authors, crosspost, AI disclosure
    pub published_timestamp_sec: Option<i64>,
    pub published_timestamp_offset: i32,
    pub published_display_year: i32,
    pub published_state_template: &'a str,
    pub co_authors_html: Option<&'a str>,
    pub edited_at_sec: Option<i64>,
    pub edited_at_offset: i32,
    pub edited_year: i32,
    pub edited_template: &'a str,
    pub crosspost_host: Option<&'a str>,
    pub crosspost_url: Option<&'a str>,
    pub crosspost_on_sec: Option<i64>,
    pub crosspost_on_offset: i32,
    pub crosspost_on_year: i32,
    pub crosspost_text_template: &'a str,
    pub crosspost_on_template: &'a str,
    pub ai_disclosed: bool,
    pub ai_disclosure_description: &'a str,
    pub ai_disclosure_label: &'a str,
    pub robot_icon_html: &'a str,

    // Date formatting
    pub fmt_short: &'a str,
    pub fmt_short_with_year: &'a str,
    pub abbr_months: &'a [&'a str; 12],

    // Tags (full_post)
    pub tag_path_prefix: &'a str,
    pub tag_pills: Vec<ArticleTagPill<'a>>,

    // Series / Collection, Context Note, Body Notices, Article Body
    pub collection: Option<ArticleCollectionInput<'a>>,
    pub context_note_html: Option<&'a str>,
    pub body_notices: Vec<ArticleNoticeItem<'a>>,
    pub article_body_html: &'a str,
    pub comment_cue_enabled: bool,
    pub comment_cue_message: &'a str,
    pub comment_cue_close_label: &'a str,

    // Billboards
    pub bb_body_bottom_url: Option<&'a str>,
    pub bb_body_bottom_secondary_url: Option<&'a str>,
    pub bb_post_comments_url: Option<&'a str>,
    pub bb_post_comments_secondary_url: Option<&'a str>,
    pub bb_post_sidebar_url: Option<&'a str>,
    pub bb_post_sidebar_secondary_url: Option<&'a str>,
    pub bb_post_fixed_bottom_url: Option<&'a str>,

    // Comments area
    pub comments_action: &'a str,
    pub discussion_notices: Vec<ArticleNoticeItem<'a>>,
    pub comments_count: i64,
    pub comments_to_show_count: Option<i64>,
    pub comments_order: &'a str,
    pub comments_subtitle_template: &'a str,
    pub comments_num_text: &'a str,
    pub comments_sort_button_aria: &'a str,
    pub comments_sort_expand_svg_html: &'a str,
    pub comments_sort_heading: &'a str,
    pub comments_sort_checkmark_svg_html: &'a str,
    pub comments_sort_top_title: &'a str,
    pub comments_sort_top_desc: &'a str,
    pub comments_sort_latest_title: &'a str,
    pub comments_sort_latest_desc: &'a str,
    pub comments_sort_oldest_title: &'a str,
    pub comments_sort_oldest_desc: &'a str,
    pub comments_subscribe_label: &'a str,
    pub discussion_locked: bool,
    pub discussion_locked_text: &'a str,
    pub discussion_lock_reason: Option<&'a str>,
    // Comment form
    pub comment_form_override_html: Option<&'a str>,
    pub comment_form_signed_in_scripts_html: &'a str,
    pub comment_form_has_template_preamble: bool,
    pub comment_form_template_preamble: &'a str,
    pub comment_form_avatar_src: &'a str,
    pub comment_form_body_markdown: &'a str,
    pub comment_form_placeholder: &'a str,
    pub comment_form_aria_label: &'a str,
    pub comment_form_tpl_personal: &'a str,
    pub comment_form_tpl_moderator: &'a str,
    pub comment_form_tpl_settings_path: &'a str,
    pub comment_form_tpl_create_subtitle: &'a str,
    pub comment_form_tpl_create_desc: &'a str,
    pub comment_form_submit: &'a str,
    pub comment_form_preview: &'a str,
    pub comment_form_cancel: &'a str,
    pub comment_form_cancel_path: &'a str,
    pub comment_form_admin_only_policy_classes: Option<&'a str>,
    // Pre-rendered comment trees + hide modal
    pub comment_trees_html: &'a str,
    pub hide_comments_modal_html: &'a str,
    // Comments actions + conduct
    pub view_full_comments_label: &'a str,
    pub visible_signed_in_template: &'a str,
    pub visible_signed_in_link_text: &'a str,
    pub hidden_comments_template: &'a str,
    pub hidden_comments_info_text: &'a str,
    pub conduct_aria_label: &'a str,
    pub conduct_code_label: &'a str,
    pub conduct_report_label: &'a str,

    // Bottom content
    pub bottom_content_mode: BottomContentMode,
    pub bottom_content_html: &'a str,

    // Right sidebar sticky nav
    pub label_right_nav_aria: &'a str,
    pub actor_brand_bg: &'a str,
    pub actor_brand_text: &'a str,
    pub profile_card: ProfileCardInput<'a>,
    pub sticky_nav_articles_html: &'a str,

    // Moderation modals + bottom scripts + inline scripts
    pub moderation_modals_html: &'a str,
    pub bottom_packs_script_html: &'a str,
    pub has_vid: bool,
    pub extra_inline_scripts: Vec<&'a str>,

    // Quickie modal (signed-in only)
    pub quickie_placeholder: &'a str,
    pub quickie_aria_label: &'a str,
    pub quickie_submit_label: &'a str,
    pub quickie_liquid_html: Option<&'a str>,
    pub quickie_body_url: Option<&'a str>,
    pub quickie_subforems: Vec<SubforemOption<'a>>,
}

/// Renders the entire `app/views/articles/show.html.erb` body into a single contiguous `String`.
pub fn render_article_show(input: &ArticleShowInput<'_>) -> String {
    let estimated = 16_384
        + input.article_body_html.len()
        + input.comment_trees_html.len()
        + input.sticky_nav_articles_html.len()
        + input.bottom_content_html.len()
        + input.moderation_modals_html.len();
    let mut out = String::with_capacity(estimated);

    out.push_str("<style>\n  .html-variant-wrapper { display: none}\n</style>\n\n");

    if input.include_bsky_preload {
        out.push_str("<link rel=\"preload\" href=\"https://embed.bsky.app/static/embed.js\" as=\"script\">\n\n");
    }

    if !input.article_animations_script_html.is_empty() {
        out.push_str(input.article_animations_script_html);
        out.push('\n');
    }

    out.push_str(WEBCOMPONENTS_LOADER_SCRIPT);
    out.push('\n');
    if !input.top_packs_script_html.is_empty() {
        out.push_str(input.top_packs_script_html);
        out.push('\n');
    }
    if !input.comment_cue_script_html.is_empty() {
        out.push_str(input.comment_cue_script_html);
        out.push('\n');
    }

    if let Some(json_ld) = input.json_ld_raw {
        if !input.internal_navigation && !input.user_signed_in {
            out.push_str("\n<script type=\"application/ld+json\">\n  ");
            out.push_str(json_ld);
            out.push_str("\n</script>\n");
        }
    }

    if input.internal_navigation {
        out.push_str("\n<!-- You may be seeing the canonical URL in the body for human inspection -->\n<!-- This is because of navigation via InstantClick, instantclick.io -->\n<!-- However, the crawled version of the page has the canonical in the head. -->\n<!-- This is confirmed by the canonical url inspector. See https://github.com/forem/forem/issues/9509#issuecomment-732259221. -->\n<link rel=\"canonical\" href=\"");
        push_html_escaped(&mut out, input.canonical_url);
        out.push_str("\" />\n<meta name=\"description\" content=\"");
        push_html_escaped(&mut out, input.description_and_tags);
        out.push_str("\">\n");
        push_meta_keywords_article(
            &mut out,
            input.cached_tag_list,
            input.meta_keywords_article_setting,
        );
        out.push('\n');
    }

    // 3-column layout
    out.push_str("\n  <div class=\"crayons-layout crayons-layout--3-cols crayons-layout--article\">\n    <aside class=\"crayons-layout__sidebar-left\" aria-label=\"");
    push_html_escaped(&mut out, input.label_actions_aria);
    out.push_str("\">\n");
    push_article_actions(&mut out, &input.actions);
    out.push_str("    </aside>\n\n    <main id=\"main-content\" class=\"crayons-layout__content grid gap-4\">\n      <div class=\"article-wrapper\">\n");

    if !input.current_state_published {
        out.push_str("          <div class=\"crayons-notice crayons-notice--danger mb-4\" aria-live=\"polite\">\n            <strong>");
        push_html_escaped(&mut out, input.unpublished_subtitle);
        out.push_str("</strong>");
        push_html_escaped(&mut out, input.unpublished_text);
        out.push('\n');
        if input.user_signed_in {
            out.push_str("              <a id=\"author-click-to-edit\" href=\"");
            push_html_escaped(&mut out, input.path);
            out.push_str("/edit\" class=\"fw-bold\" style=\"display: none;\">");
            push_html_escaped(&mut out, input.unpublished_edit);
            out.push_str("</a>\n");
        }
        out.push_str("          </div>\n");
    }

    if input.video_progressing {
        out.push_str("          <div class=\"crayons-notice crayons-notice--warning mb-4\" aria-live=\"polite\">");
        push_html_escaped(&mut out, input.label_video_progressing);
        out.push_str("</div>\n");
    }

    // <article id="article-show-container" ...>
    out.push_str("        <article class=\"crayons-card crayons-article mb-4\"\n          id=\"article-show-container\"\n          data-article-id=\"");
    push_i64(&mut out, input.id);
    out.push_str("\"\n          data-article-slug=\"");
    push_html_escaped(&mut out, input.slug);
    out.push_str("\"\n          data-article-tags=\"");
    push_html_escaped(&mut out, input.cached_tag_list_csv);
    out.push_str("\"\n          data-author-id=\"");
    push_i64(&mut out, input.author_id);
    out.push_str("\"\n          data-author-name=\"");
    push_html_escaped(&mut out, input.author_cached_name);
    out.push_str("\"\n          data-author-username=\"");
    push_html_escaped(&mut out, input.article_owner_username);
    out.push_str("\"\n          data-co-author-ids=\"");
    push_html_escaped(&mut out, input.co_author_ids_csv);
    out.push_str("\"\n          data-path=\"");
    push_html_escaped(&mut out, input.path);
    out.push_str("\"\n          data-pin-path=\"");
    push_html_escaped(&mut out, input.pin_path);
    out.push_str("\"\n          data-pinned-article-id=\"");
    if let Some(pid) = input.pinned_article_id {
        push_i64(&mut out, pid);
    }
    out.push_str("\"\n          data-published=\"");
    out.push_str(if input.published { "true" } else { "false" });
    out.push_str("\"\n          data-scheduled=\"");
    out.push_str(if input.scheduled { "true" } else { "false" });
    out.push_str("\"\n          ");
    if let Some(lang) = input.language {
        if !lang.trim().is_empty() {
            out.push_str("lang=");
            push_html_escaped(&mut out, lang);
        } else {
            out.push(' ');
        }
    } else {
        out.push(' ');
    }
    out.push_str("\n          ");
    if input.pinned_article_id == Some(input.id) {
        out.push_str("data-pinned");
    } else {
        out.push(' ');
    }
    out.push_str(">\n          <script>\n            try {\n              if(localStorage) {\n                let currentUser = localStorage.getItem('current_user');\n\n                if (currentUser) {\n                  currentUser = JSON.parse(currentUser);\n                  if (currentUser.id === ");
    push_i64(&mut out, input.author_id);
    out.push_str(") {\n                    document.getElementById('article-show-container').classList.add('current-user-is-article-author');\n                  }\n                }\n              }\n            } catch (e) {\n              console.error(e);\n            }\n          </script>\n          <header class=\"crayons-article__header\" id=\"main-title\">\n");

    match input.header_media {
        ArticleHeaderMedia::None => {}
        ArticleHeaderMedia::IframeVideo { src, title } => {
            out.push_str("              <div class=\"crayons-article__cover\" style=\"width:100%; aspect-ratio:16/9; position:relative;\">\n                <iframe\n                  src=\"");
            push_html_escaped(&mut out, src);
            out.push_str("\"\n                  style=\"border:0; position:absolute; top:0; left:0; width:100%; height:100%;\"\n                  allow=\"accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture\"\n                  allowfullscreen\n                  title=\"");
            push_html_escaped(&mut out, title);
            out.push_str("\"\n                ></iframe>\n              </div>\n");
        }
        ArticleHeaderMedia::CustomVideoHtml(html) => {
            out.push_str(html);
            out.push('\n');
        }
        ArticleHeaderMedia::CoverImage {
            url,
            height,
            alt_title,
        } => {
            out.push_str("              <a class=\"crayons-article__cover\" href=\"");
            push_html_escaped(&mut out, url);
            out.push_str("\">\n                <img\n                  src=\"");
            push_html_escaped(&mut out, url);
            out.push_str("\"\n                  style=\"aspect-ratio: auto 1000 / ");
            push_html_escaped(&mut out, height);
            out.push_str(";\"\n                  width=\"1000\" height=\"");
            push_html_escaped(&mut out, height);
            out.push_str("\"\n                  class=\"crayons-article__cover__image\" alt=\"Cover image for ");
            push_html_escaped(&mut out, alt_title);
            out.push_str("\">\n              </a>\n");
        }
    }

    let stack_mobile = input.org_name.is_some() || input.author_name.chars().count() > 18;
    out.push_str("\n            <div class=\"crayons-article__header__meta\">\n              <div class=\"crayons-article__header__top ");
    if stack_mobile {
        out.push_str("crayons-article__header__top--stacked-mobile");
    }
    out.push_str("\">\n                <div id=\"action-space\" class=\"crayons-article__actions\"></div>\n                <div class=\"crayons-article__header__author flex flex-1 items-start\">\n                  <div class=\"relative shrink-0\">\n");
    if let (Some(org_name), Some(org_path), Some(org_img)) =
        (input.org_name, input.org_path, input.org_profile_image_50)
    {
        out.push_str("                      <a href=\"");
        push_html_escaped(&mut out, org_path);
        out.push_str("\"><img src=\"");
        push_html_escaped(&mut out, org_img);
        out.push_str("\" class=\"radius-default align-middle\" width=\"40\" height=\"40\" alt=\"");
        push_html_escaped(&mut out, org_name);
        out.push_str(" profile image\"></a>\n                      <a href=\"/");
        push_html_escaped(&mut out, input.author_username);
        out.push_str("\" class=\"absolute -right-2 -bottom-2 radius-full border border-solid border-2 border-base-inverted inline-flex\">\n                        <img class=\"radius-full align-middle\" src=\"");
        push_html_escaped(&mut out, input.author_profile_image_50);
        out.push_str("\" width=\"24\" height=\"24\" alt=\"");
        push_html_escaped(&mut out, input.author_name);
        out.push_str("\" />\n                      </a>\n");
    } else {
        out.push_str("                      <a href=\"/");
        push_html_escaped(&mut out, input.author_username);
        out.push_str("\"><img class=\"radius-full align-middle\" src=\"");
        push_html_escaped(&mut out, input.author_profile_image_50);
        out.push_str("\" width=\"40\" height=\"40\" alt=\"");
        push_html_escaped(&mut out, input.author_name);
        out.push_str("\" /></a>\n");
    }
    out.push_str("                  </div>\n                  <div class=\"pl-3 flex-1\">\n                    <a href=\"/");
    push_html_escaped(&mut out, input.author_username);
    out.push_str("\" class=\"crayons-link fw-bold\">");
    push_html_escaped(&mut out, input.author_name);
    out.push_str("</a>\n                    ");
    out.push_str(input.author_subscription_icon_html);
    out.push_str("\n                    ");
    out.push_str(input.author_community_leader_icon_html);
    out.push('\n');
    if input.author_is_spam {
        out.push_str(
            "                      <span class=\"c-indicator c-indicator--danger\">Spam</span>\n",
        );
    }
    if let (Some(org_name), Some(org_path)) = (input.org_name, input.org_path) {
        out.push_str("                      ");
        let mut org_link = String::with_capacity(48 + org_path.len() + org_name.len());
        org_link.push_str("<a href=\"");
        push_html_escaped(&mut org_link, org_path);
        org_link.push_str("\" class=\"crayons-link\">");
        push_html_escaped(&mut org_link, org_name);
        org_link.push_str("</a>");
        push_template_replace(
            &mut out,
            input.for_org_template,
            ORG_PLACEHOLDER,
            &org_link,
            false,
        );
        out.push('\n');
    }

    // Metadata date / coauthors / edited / crossposted / AI disclosure line
    out.push_str(
        "                    <p class=\"fs-xs color-base-60 flex flex-wrap items-center gap-1\">\n",
    );
    if let Some(pub_sec) = input.published_timestamp_sec {
        out.push_str("                        <span>");
        let mut date_html = String::with_capacity(64);
        push_local_date(
            &mut date_html,
            pub_sec,
            input.published_timestamp_offset,
            input.published_display_year != input.current_year,
            input.fmt_short,
            input.fmt_short_with_year,
            input.abbr_months,
        );
        push_template_replace(
            &mut out,
            input.published_state_template,
            DATE_PLACEHOLDER,
            &date_html,
            false,
        );
        out.push_str("</span>\n");
    }
    if let Some(co_authors) = input.co_authors_html {
        out.push_str("                        <span>");
        out.push_str(co_authors);
        out.push_str("</span>\n");
    }
    if let Some(ed_sec) = input.edited_at_sec {
        out.push_str("                        <span class=\"mx-0.5 opacity-60\" aria-hidden=\"true\">&bull;</span>\n                        <span>");
        let mut date_html = String::with_capacity(64);
        push_local_date(
            &mut date_html,
            ed_sec,
            input.edited_at_offset,
            input.edited_year != input.current_year,
            input.fmt_short,
            input.fmt_short_with_year,
            input.abbr_months,
        );
        push_template_replace(
            &mut out,
            input.edited_template,
            DATE_PLACEHOLDER,
            &date_html,
            false,
        );
        out.push_str("</span>\n");
    }
    if let (Some(cp_host), Some(cp_url)) = (input.crosspost_host, input.crosspost_url) {
        out.push_str("                        <span class=\"mx-0.5 opacity-60\" aria-hidden=\"true\">&bull;</span>\n                        <span>");
        let mut link_html = String::with_capacity(64 + cp_url.len() + cp_host.len());
        link_html.push_str("<a style=\"color:#1395b8\" href=\"");
        push_html_escaped(&mut link_html, cp_url);
        link_html.push_str("\">");
        push_html_escaped(&mut link_html, cp_host);
        link_html.push_str("</a>");
        let mut on_html = String::new();
        if let Some(cp_sec) = input.crosspost_on_sec {
            let mut date_html = String::with_capacity(64);
            push_local_date(
                &mut date_html,
                cp_sec,
                input.crosspost_on_offset,
                input.crosspost_on_year != input.current_year,
                input.fmt_short,
                input.fmt_short_with_year,
                input.abbr_months,
            );
            push_template_replace(
                &mut on_html,
                input.crosspost_on_template,
                DATE_PLACEHOLDER,
                &date_html,
                false,
            );
        }
        push_template_replace_two(
            &mut out,
            input.crosspost_text_template,
            (URL_PLACEHOLDER, &link_html, false),
            (ON_PLACEHOLDER, &on_html, false),
        );
        out.push_str("</span>\n");
    }
    if input.ai_disclosed {
        out.push_str("                        <span class=\"mx-0.5 opacity-60\" aria-hidden=\"true\">&bull;</span>\n                        <span class=\"crayons-hover-tooltip inline-flex items-center ai-disclosure-tag fs-xs color-base-60 cursor-help\" data-tooltip=\"");
        push_html_escaped(&mut out, input.ai_disclosure_description);
        out.push_str("\">\n                          ");
        out.push_str(input.robot_icon_html);
        out.push_str("\n                          <span>");
        push_html_escaped(&mut out, input.ai_disclosure_label);
        out.push_str("</span>\n                        </span>\n");
    }
    out.push_str("                    </p>\n                  </div>\n                </div>\n              </div>\n\n");

    // Multiple engagements
    if input.public_reactions_count != 0 {
        push_multiple_engagements(
            &mut out,
            &input.actions.reaction_categories,
            input.user_signed_in,
        );
        out.push('\n');
    }

    // <h1> title
    out.push_str("              <h1 class=\" ");
    if input.type_of == "full_post" {
        out.push_str("fs-3xl m:fs-4xl l:fs-5xl fw-bold s:fw-heavy");
    } else {
        out.push_str("fs-xl m:fs-2xl l:fs-3xl fw-normal");
    }
    out.push_str(" lh-tight mb-2 ");
    out.push_str(title_length_classification(input.title));
    out.push_str("\">\n");
    if let Some(preamble) = input.title_preamble {
        if !preamble.trim().is_empty() && !input.user_signed_in {
            out.push_str("                  <span class=\"fs-xl color-base-70 block\">");
            push_html_escaped(&mut out, preamble);
            out.push_str("</span>\n");
        }
    }
    out.push_str("                ");
    if input.display_title_is_raw_html {
        out.push_str(input.display_title);
    } else {
        push_html_escaped(&mut out, input.display_title);
    }
    out.push_str("\n              </h1>\n\n");

    // Tag pills for full_post
    if input.type_of == "full_post" {
        out.push_str("                  <div class=\"spec__tags flex flex-wrap\">\n");
        for pill in &input.tag_pills {
            out.push_str("                      ");
            if push_tag_link_with_prefix(
                &mut out,
                pill.name,
                pill.name,
                pill.bg_color_hex,
                false,
                false,
                "",
                "",
                input.tag_path_prefix,
            )
            .is_none()
            {
                // Fallback neutral tag pill when bg_color_hex is non-standard
                let _ = push_tag_link_with_prefix(
                    &mut out,
                    pill.name,
                    pill.name,
                    "#d6d9e0",
                    false,
                    false,
                    "",
                    "",
                    input.tag_path_prefix,
                );
            }
            out.push('\n');
        }
        out.push_str("                  </div>\n");
    }
    out.push_str(
        "            </div>\n          </header>\n\n          <div class=\"crayons-article__main ",
    );
    if input.type_of == "status" {
        out.push_str("pt-0");
    }
    out.push_str("\">\n");

    // Series navigation (reused at bottom if long_markdown)
    let series_nav_html = input.collection.as_ref().map(|col| {
        let mut s = String::new();
        push_collection(&mut s, col, input.id, input.slug);
        s
    });
    if let Some(ref s) = series_nav_html {
        out.push_str(s);
    }

    if let Some(ctx_note) = input.context_note_html {
        out.push_str(
            "              <div class=\"crayons-article__context-note\">\n                ",
        );
        out.push_str(ctx_note);
        out.push_str("\n              </div>\n");
    }

    for notice in &input.body_notices {
        push_article_notice(
            &mut out,
            notice,
            "h2",
            input.fmt_short_with_year,
            input.abbr_months,
        );
    }

    // Article body
    out.push_str("            <div class=\"crayons-article__body text-styles spec__body\" data-article-id=\"");
    push_i64(&mut out, input.id);
    out.push('"');
    if input.comment_cue_enabled {
        out.push_str("\n                data-cue-message=\"");
        push_html_escaped(&mut out, input.comment_cue_message);
        out.push_str("\"\n                data-cue-close-label=\"");
        push_html_escaped(&mut out, input.comment_cue_close_label);
        out.push('"');
    }
    out.push_str("\n              id=\"article-body\">\n");
    if input.type_of == "status" && !input.article_body_html.trim().is_empty() {
        if input.user_signed_in {
            out.push_str("                  <div class=\"pt-2\">\n                    ");
            out.push_str(input.article_body_html);
            out.push_str("\n                  </div>\n");
        } else {
            out.push_str("                  <a href=\"/enter?state=new-user\" class=\"crayons-card p-4 fs-s block mt-2\">\n                    Sign in to view linked content\n                  </a>\n");
        }
    } else {
        out.push_str("                ");
        out.push_str(input.article_body_html);
        out.push('\n');
    }
    out.push_str("            </div>\n\n");

    if input.long_markdown {
        if let Some(ref s) = series_nav_html {
            out.push_str(s);
        }
        if input.bb_body_bottom_url.is_some() || input.bb_body_bottom_secondary_url.is_some() {
            out.push_str("                <div class=\"bb-shuffle-group js-bb-shuffle-group\">\n");
            if let Some(url) = input.bb_body_bottom_url {
                out.push_str("                    <div class=\"below-post-bb body-billboard-container\" data-async-url=\"");
                push_html_escaped(&mut out, url);
                out.push_str("\"></div>\n");
            }
            if let Some(url) = input.bb_body_bottom_secondary_url {
                out.push_str("                    <div class=\"below-post-bb body-billboard-container\" data-async-url=\"");
                push_html_escaped(&mut out, url);
                out.push_str("\"></div>\n");
            }
            out.push_str("                </div>\n");
        }
    }

    out.push_str("          </div>\n");

    // Full comment area
    push_full_comment_area(&mut out, input);

    out.push_str("\n        </article>\n\n");

    // Post-comments billboards
    if input.bb_post_comments_url.is_some() || input.bb_post_comments_secondary_url.is_some() {
        out.push_str("          <div class=\"pb-4 crayons-layout__comments-billboard bb-shuffle-group js-bb-shuffle-group\">\n");
        if let Some(url) = input.bb_post_comments_url {
            out.push_str("              <div class=\"new-bb-container pb-4 crayons-layout__comments-billboard\" data-async-url=\"");
            push_html_escaped(&mut out, url);
            out.push_str("\"></div>\n");
        }
        if let Some(url) = input.bb_post_comments_secondary_url {
            out.push_str("              <div class=\"new-bb-container pb-4 crayons-layout__comments-billboard\" data-async-url=\"");
            push_html_escaped(&mut out, url);
            out.push_str("\"></div>\n");
        }
        out.push_str("          </div>\n");
    }

    // Bottom content
    match input.bottom_content_mode {
        BottomContentMode::Skipped => {
            out.push_str(
                "          <!-- Bottom content skipped via SKIP_BOTTOM_CONTENT config -->\n",
            );
        }
        BottomContentMode::Async => {
            out.push_str("          <div id=\"aync-bottom-content\" class=\"pb-4\"></div>\n");
        }
        BottomContentMode::InlineHtml => {
            out.push_str(input.bottom_content_html);
            out.push('\n');
        }
    }

    out.push_str("      </div>\n    </main>\n\n    <aside class=\"crayons-layout__sidebar-right\" aria-label=\"");
    push_html_escaped(&mut out, input.label_right_nav_aria);
    out.push_str("\">\n");
    push_sticky_nav(&mut out, input);
    out.push_str("    </aside>\n  </div>\n\n  <div class=\"mod-actions-menu print-hidden\"></div>\n  <div data-testid=\"unpublish-post-modal-container\" class=\"unpublish-post-modal-container hidden\"></div>\n");

    if input.user_signed_in && !input.moderation_modals_html.is_empty() {
        out.push_str(input.moderation_modals_html);
        out.push('\n');
    }

    out.push_str("  <div class=\"fullscreen-code js-fullscreen-code\"></div>\n  ");
    out.push_str(input.bottom_packs_script_html);
    out.push_str("\n\n  <script>\n");
    if input.has_vid {
        out.push_str("      ");
        out.push_str(FLUIDVIDS_SNIPPET);
        out.push('\n');
    }
    for script in &input.extra_inline_scripts {
        out.push_str("      ");
        out.push_str(script);
        out.push('\n');
    }
    out.push_str("  </script>\n");

    if let Some(url) = input.bb_post_fixed_bottom_url {
        out.push_str("    <div class=\"js-billboard-container pb-4 crayons-layout__comments-billboard\" data-async-url=\"");
        push_html_escaped(&mut out, url);
        out.push_str("\"></div>\n");
    }

    if input.user_signed_in {
        out.push_str("\n    <div id=\"quickie-wrapper\" class=\"hidden\">\n      <div class=\"crayons-modal\">\n        <div role=\"dialog\" aria-modal=\"true\" aria-label=\"modal\" class=\"crayons-modal__box\" style=\"max-width:800px\">\n          <header class=\"crayons-modal__box__header\">\n            <h2 class=\"crayons-subtitle-2\">Boost Post to the Feed</h2>\n            <button id=\"quickie-modal-close\" type=\"button\" aria-label=\"Close\" class=\"c-btn c-btn--icon-alone crayons-modal__dismiss modal-close-el\">\n              <svg width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" xmlns=\"http://www.w3.org/2000/svg\" aria-hidden=\"true\" focusable=\"false\" class=\"crayons-icon c-btn__icon\"><path d=\"M12 10.586l4.95-4.95 1.414 1.414-4.95 4.95 4.95 4.95-1.414 1.414-4.95-4.95-4.95 4.95-1.414-1.414 4.95-4.95-4.95-4.95L7.05 5.636l4.95 4.95z\"></path></svg>\n            </button>\n          </header><div class=\"crayons-modal__box__body\">\n          <div class=\"h-100 w-100\">\n");
        push_quickie_form_expanded(&mut out, input);
        out.push_str("\n          </div>\n        </div>\n      </div>\n      <div class=\"crayons-modal__backdrop modal-close-el\"></div></div>\n    </div>\n");
        out.push_str(QUICKIE_MODAL_SCRIPT);
        out.push('\n');
    }

    out
}

fn title_length_classification(title: &str) -> &'static str {
    let n = title.chars().count();
    if n > 105 {
        "longest"
    } else if n > 80 {
        "longer"
    } else if n > 60 {
        "long"
    } else if n > 22 {
        "medium"
    } else {
        "short"
    }
}

fn push_multiple_engagements(
    out: &mut String,
    reaction_categories: &[ReactionCategorySpec<'_>],
    user_signed_in: bool,
) {
    out.push_str("<div class=\"multiple_reactions_engagement\">\n");
    for rc in reaction_categories {
        out.push_str("    <button\n      class=\"reaction_engagement_");
        push_html_escaped(out, rc.slug);
        out.push_str(" hidden crayons-reaction crayons-reaction--");
        push_html_escaped(out, rc.slug);
        out.push_str("\"\n      data-category=\"");
        push_html_escaped(out, rc.slug);
        out.push_str("\"\n      aria-label=\"");
        push_html_escaped(out, rc.name);
        out.push_str("\"\n      type=\"button\"\n    ><span class=\"crayons-reaction__icon crayons-reaction__icon--inactive p-1\">");
        out.push_str(rc.image_tag_24_html);
        out.push_str("</span>");
        if user_signed_in {
            out.push_str("        <span class=\"crayons-reaction__icon crayons-reaction__icon--active p-1\">");
            out.push_str(rc.image_tag_24_html);
            out.push_str("</span>");
        }
        out.push_str("      <span class=\"crayons-reaction__count\" id=\"reaction_engagement_");
        push_html_escaped(out, rc.slug);
        out.push_str("_count\">&nbsp;</span>\n    </button>");
    }
    out.push_str("\n</div>");
}

fn push_collection(
    out: &mut String,
    col: &ArticleCollectionInput<'_>,
    rendered_id: i64,
    rendered_slug: &str,
) {
    let size = col.articles.len();
    if size <= 1 {
        return;
    }
    let inbetween_active = size > 5
        && col.articles[2..size - 2]
            .iter()
            .any(|a| a.slug == rendered_slug);

    out.push_str("  <nav class=\"series-switcher crayons-card crayons-card--secondary\">\n    <header class=\"crayons-card__header\">\n      <h2 class=\"crayons-subtitle-2\">\n        ");
    out.push_str(col.link_html);
    out.push_str("\n      </h2>\n    </header>\n\n    <div class=\"series-switcher__list\">\n");
    for (i, article) in col.articles.iter().enumerate() {
        if size > 5 && i == 2 {
            out.push_str("            <a\n              href=\"");
            push_html_escaped(out, article.path);
            out.push_str("\"\n              class=\"crayons-link crayons-link--contentful series-switcher__link ");
            if inbetween_active {
                out.push_str("series-switcher__link--active");
            }
            out.push_str(
                " series-switcher__link--inbetween\"\n              data-preload-image=\"",
            );
            push_html_escaped(out, article.cover_url);
            out.push_str("\"\n              data-no-instant\n              title=\"");
            push_html_escaped(out, col.inbetween_title);
            out.push_str("\">\n              <span class=\"series-switcher__num\">");
            push_html_escaped(out, col.inbetween_num);
            out.push_str("</span>\n              <span class=\"series-switcher__title\">");
            push_html_escaped(out, col.inbetween_text);
            out.push_str("</span>\n            </a>\n");
        }
        out.push_str("          <a\n            href=\"");
        push_html_escaped(out, article.path);
        out.push_str(
            "\"\n            class=\"crayons-link crayons-link--contentful series-switcher__link ",
        );
        if rendered_id == article.id {
            out.push_str("series-switcher__link--active");
        }
        out.push(' ');
        if size > 5 && i > 1 && i < size - 2 && rendered_id != article.id {
            out.push_str("series-switcher__link--hidden");
        }
        out.push_str("\"\n            data-preload-image=\"");
        push_html_escaped(out, article.cover_url);
        out.push_str("\"\n            title=\"");
        push_html_escaped(out, article.published_tooltip);
        out.push_str("\">\n            <span class=\"series-switcher__num\">");
        push_usize(out, i + 1);
        out.push_str("</span>\n            <span class=\"series-switcher__title\">");
        push_html_escaped(out, article.title);
        out.push_str("</span>\n          </a>\n");
    }
    out.push_str("    </div>\n  </nav>\n");
}

fn push_article_notice(
    out: &mut String,
    notice: &ArticleNoticeItem<'_>,
    heading_tag: &str,
    fmt_short_with_year: &str,
    abbr_months: &[&str; 12],
) {
    out.push_str("<aside class=\"crayons-notice crayons-notice--info article-site-notice article-notice article-notice--");
    push_html_escaped(out, notice.owner_kind);
    out.push_str(" mb-4 border-1 border-solid border-accent-brand\"\n  aria-labelledby=\"article-notice-heading-");
    push_i64(out, notice.id);
    out.push_str("\" lang=\"");
    push_html_escaped(out, notice.locale);
    out.push_str("\"\n  data-notice-id=\"");
    push_i64(out, notice.id);
    out.push_str("\" data-owner-type=\"");
    push_html_escaped(out, notice.owner_kind);
    out.push_str("\">\n  <");
    out.push_str(heading_tag);
    out.push_str(" id=\"article-notice-heading-");
    push_i64(out, notice.id);
    out.push_str("\" class=\"fs-base fw-bold\">");
    push_html_escaped(out, notice.heading_text);
    out.push_str("</");
    out.push_str(heading_tag);
    out.push_str(">\n  <p class=\"fs-s color-base-70 mb-2\"><time datetime=\"");
    let _ = push_utc_iso8601(out, notice.created_at_sec);
    out.push_str("\" data-localized=\"true\">");
    if let Some((year, month, day)) =
        local_civil_date(notice.created_at_sec, i64::from(notice.created_at_offset))
    {
        if let Some(formatted) =
            format_strftime_date(fmt_short_with_year, year, month, day, abbr_months)
        {
            push_html_escaped(out, &formatted);
        }
    }
    out.push_str("</time></p>\n  <div class=\"article-notice__body text-styles fs-base\">\n    ");
    out.push_str(notice.processed_html);
    out.push_str("\n  </div>\n</aside>\n");
}

fn push_full_comment_area(out: &mut String, input: &ArticleShowInput<'_>) {
    out.push_str(
        "<section id=\"comments\" data-follow-button-container=\"true\" data-updated-at=\"",
    );
    push_html_escaped(out, input.current_time_str);
    out.push_str(
        "\" class=\"text-padding mb-4 border-t-1 border-0 border-solid border-base-10\">\n",
    );
    if input.show_comments {
        out.push_str("    <header class=\"relative flex justify-between items-center mb-6\">\n      <div class=\"flex items-center\">\n        <h2 class=\"crayons-subtitle-1\">\n          ");
        let mut count_span = String::with_capacity(80);
        count_span.push_str("<span class=\"js-comments-count\" data-comments-count=\"");
        push_i64(&mut count_span, input.comments_count);
        count_span.push_str("\">");
        push_html_escaped(&mut count_span, input.comments_num_text);
        count_span.push_str("</span>");
        push_template_replace(
            out,
            input.comments_subtitle_template,
            NUM_PLACEHOLDER,
            &count_span,
            false,
        );
        out.push_str("\n        </h2>\n");
        if input.user_signed_in {
            out.push_str("          <button class=\"c-btn c-btn--ghost crayons-btn--icon-left\" id=\"toggle-comments-sort-dropdown\" aria-controls=\"comments-sort-dropdown-container\" aria-expanded=\"false\" aria-label=\"");
            push_html_escaped(out, input.comments_sort_button_aria);
            out.push_str("\" aria-haspopup=\"true\">\n            ");
            out.push_str(input.comments_sort_expand_svg_html);
            out.push_str("\n          </button>\n");
        }
        out.push_str("      </div>\n\n");
        if input.user_signed_in {
            out.push_str("        <nav class=\"crayons-dropdown p-4\" id=\"comments-sort-dropdown-container\" aria-labelledby=\"comments-sort-title\">\n            <h3 id=\"comments-sort-title\" class=\"mb-3\">");
            push_html_escaped(out, input.comments_sort_heading);
            out.push_str("</h3>\n            <ul class=\"comments-sort-dropdown__list\">\n");
            push_comment_sort_option(
                out,
                input.path,
                "top",
                input.comments_sort_top_title,
                input.comments_sort_top_desc,
                input.comments_order == "top",
                input.comments_sort_checkmark_svg_html,
            );
            push_comment_sort_option(
                out,
                input.path,
                "latest",
                input.comments_sort_latest_title,
                input.comments_sort_latest_desc,
                input.comments_order == "latest",
                input.comments_sort_checkmark_svg_html,
            );
            push_comment_sort_option(
                out,
                input.path,
                "oldest",
                input.comments_sort_oldest_title,
                input.comments_sort_oldest_desc,
                input.comments_order == "oldest",
                input.comments_sort_checkmark_svg_html,
            );
            out.push_str("            </ul>\n        </nav>\n");
        }
        out.push_str("\n      <div id=\"comment-subscription\" class=\"print-hidden\">\n        <div class=\"crayons-btn-group\">\n          <span class=\"crayons-btn crayons-btn--outlined\">");
        push_html_escaped(out, input.comments_subscribe_label);
        out.push_str("</span>\n        </div>\n      </div>\n    </header>\n    <div id=\"billboard_delay_trigger\"></div>\n    <div\n      id=\"comments-container\"\n      data-testid=\"comments-container\"\n      data-commentable-id=\"");
        push_i64(out, input.id);
        out.push_str("\"\n      data-commentable-type=\"Article\"\n      data-has-recent-comment-activity=\"");
        out.push_str(if input.has_recent_comment_activity {
            "true"
        } else {
            "false"
        });
        out.push_str("\">\n\n");

        for notice in &input.discussion_notices {
            push_article_notice(
                out,
                notice,
                "h3",
                input.fmt_short_with_year,
                input.abbr_months,
            );
        }

        if input.discussion_locked {
            out.push_str("<div id=\"discussion-lock\" class=\"crayons-notice crayons-notice--warning mb-5\" aria-live=\"polite\">\n  ");
            push_html_escaped(out, input.discussion_locked_text);
            out.push('\n');
            if let Some(reason) = input.discussion_lock_reason {
                out.push_str("    <div>\n      <em>\n        ");
                push_html_escaped(out, reason);
                out.push_str("\n      </em>\n    </div>\n");
            }
            out.push_str("</div>\n");
        } else if let Some(override_html) = input.comment_form_override_html {
            out.push_str(override_html);
            out.push('\n');
        } else {
            push_new_comment_form(out, input);
        }

        out.push_str("\n      <div class=\"comments\" id=\"comment-trees-container\">\n");
        out.push_str(input.comment_trees_html);
        out.push_str("      </div>\n    </div>\n\n");

        // _comments_actions + _conduct_and_abuse_actions
        out.push_str("<div class=\"align-center\">\n");
        if let Some(limit) = input.comments_to_show_count {
            if input.comments_count > limit {
                out.push_str("    <div class=\"mb-4\">\n      <a class=\"crayons-btn crayons-btn--secondary w-100\" href=\"");
                push_html_escaped(out, input.path);
                out.push_str("/comments\">\n        ");
                push_html_escaped(out, input.view_full_comments_label);
                out.push_str("\n      </a>\n    </div>\n");
            }
        }
        if input.hidden_negative_comments || input.any_comments_hidden {
            out.push_str("    <p class=\"fs-s color-base-60 mb-4\">\n      ");
            if input.hidden_negative_comments {
                let mut sign_in_link =
                    String::with_capacity(32 + input.visible_signed_in_link_text.len());
                sign_in_link.push_str("<a href=\"/enter\">");
                push_html_escaped(&mut sign_in_link, input.visible_signed_in_link_text);
                sign_in_link.push_str("</a>");
                push_template_replace(
                    out,
                    input.visible_signed_in_template,
                    SIGN_IN_PLACEHOLDER,
                    &sign_in_link,
                    false,
                );
            }
            out.push_str("\n      ");
            if input.any_comments_hidden {
                let mut info_link =
                    String::with_capacity(32 + input.hidden_comments_info_text.len());
                info_link.push_str("<a href=\"/faq\">");
                push_html_escaped(&mut info_link, input.hidden_comments_info_text);
                info_link.push_str("</a>");
                push_template_replace(
                    out,
                    input.hidden_comments_template,
                    INFO_PLACEHOLDER,
                    &info_link,
                    false,
                );
            }
            out.push_str("\n    </p>\n");
        }
        out.push_str("\n  <nav class=\"fs-s align-center block\" aria-label=\"");
        push_html_escaped(out, input.conduct_aria_label);
        out.push_str(
            "\">\n  <a href=\"/code-of-conduct\" class=\"crayons-link crayons-link--secondary\">",
        );
        push_html_escaped(out, input.conduct_code_label);
        out.push_str("</a>\n  <span class=\"opacity-25 px-2\" role=\"presentation\">&bull;</span>\n  <a href=\"/report-abuse\" class=\"crayons-link crayons-link--secondary\">");
        push_html_escaped(out, input.conduct_report_label);
        out.push_str("</a>\n</nav>\n</div>\n");
    }
    out.push_str("</section>\n");
    if input.user_signed_in && !input.hide_comments_modal_html.is_empty() {
        out.push_str(input.hide_comments_modal_html);
        out.push('\n');
    }
}

fn push_comment_sort_option(
    out: &mut String,
    article_path: &str,
    sort_order: &str,
    sort_title: &str,
    sort_description: &str,
    show_selected: bool,
    checkmark_svg_html: &str,
) {
    out.push_str("<li class=\"comment-sort-option\">\n  <a\n    href=\"");
    push_html_escaped(out, article_path);
    out.push_str("?comments_sort=");
    out.push_str(sort_order);
    out.push_str("#toggle-comments-sort-dropdown\"\n    class=\"comment-sort-option__header pl-7 pb-0 crayons-link--block block\"\n    aria-describedby=\"");
    out.push_str(sort_order);
    out.push_str("-description-text\"\n    aria-current=\"");
    if show_selected {
        out.push_str("page");
    }
    out.push_str("\">\n    <div>\n      ");
    if show_selected {
        out.push_str(checkmark_svg_html);
    }
    out.push_str("\n       ");
    push_html_escaped(out, sort_title);
    out.push_str("\n    </div>\n     <div id=\"");
    out.push_str(sort_order);
    out.push_str("-description-text\" class=\"crayons-field__description\">\n      ");
    push_html_escaped(out, sort_description);
    out.push_str("\n    </div>\n  </a>\n</li>\n");
}

fn push_new_comment_form(out: &mut String, input: &ArticleShowInput<'_>) {
    if input.user_signed_in {
        out.push_str("  <div id=\"response-templates-data\" class=\"hidden\"></div>\n  ");
        out.push_str(input.comment_form_signed_in_scripts_html);
        out.push('\n');
    }

    if let Some(policy_classes) = input.comment_form_admin_only_policy_classes {
        out.push_str("<div class=\" ");
        push_html_escaped(out, policy_classes);
        out.push_str("\">");
    }

    out.push_str("<form class=\"comment-form print-hidden\" id=\"new_comment\" action=\"");
    push_html_escaped(out, input.comments_action);
    out.push_str("\" accept-charset=\"UTF-8\" method=\"post\">\n");
    if input.comment_form_has_template_preamble {
        out.push_str("    <div class=\"article-comment-form-preamble\">\n      ");
        push_html_escaped(out, input.comment_form_template_preamble);
        out.push_str("\n    </div>\n");
    }
    out.push_str("\n  <input type=\"hidden\" name=\"authenticity_token\" value=\"NOTHING\" id=\"new_comment_authenticity_token\">\n\n    <input value=\"");
    push_i64(out, input.id);
    out.push_str("\" autocomplete=\"off\" type=\"hidden\" name=\"comment[commentable_id]\" id=\"comment_commentable_id\" />\n    <input value=\"Article\" autocomplete=\"off\" type=\"hidden\" name=\"comment[commentable_type]\" id=\"comment_commentable_type\" />\n\n  <span class=\"crayons-avatar m:crayons-avatar--l mr-2 shrink-0\">\n    <img src=\"");
    push_html_escaped(out, input.comment_form_avatar_src);
    out.push_str("\" width=\"32\" height=\"32\" alt=\"pic\" class=\"crayons-avatar__image overflow-hidden\" id=\"comment-primary-user-profile--avatar\" loading=\"lazy\" />\n  </span>\n  <div class=\"comment-form__inner\">\n    <div class=\"comment-form__field\" data-tracking-name=\"comment_form_textfield\">\n      <textarea placeholder=\"");
    push_html_escaped(out, input.comment_form_placeholder);
    out.push_str("\" onfocus=\"handleFocus(event)\" onkeyup=\"handleKeyUp(event)\" onkeydown=\"handleKeyDown(event)\" oninput=\"handleChange(event)\" id=\"text-area\" required=\"required\" class=\"crayons-textfield comment-textarea crayons-textfield--ghost\" aria-label=\"");
    push_html_escaped(out, input.comment_form_aria_label);
    out.push_str("\" name=\"comment[body_markdown]\">\n");
    push_html_escaped(out, input.comment_form_body_markdown);
    out.push_str("</textarea>\n\n    </div>\n\n");

    if input.user_signed_in {
        out.push_str("      <div class=\"response-templates-container crayons-card crayons-card--secondary p-4 mb-4 comment-form__templates fs-base hidden\">\n        <header class=\"mb-3\">\n          <button type=\"button\" class=\"crayons-btn personal-template-button active\" data-target-type=\"personal\" data-form-id=\"new_comment\">");
        push_html_escaped(out, input.comment_form_tpl_personal);
        out.push_str("</button>\n          <button type=\"button\" class=\"crayons-btn moderator-template-button hidden\" data-target-type=\"moderator\" data-form-id=\"new_comment\">");
        push_html_escaped(out, input.comment_form_tpl_moderator);
        out.push_str("</button>\n        </header>\n\n        <div class=\"personal-responses-container\">\n        </div>\n        <div class=\"moderator-responses-container hidden\">\n        </div>\n\n        <a target=\"_blank\" rel=\"noopener nofollow\" href=\"");
        push_html_escaped(out, input.comment_form_tpl_settings_path);
        out.push_str("\">\n          ");
        push_html_escaped(out, input.comment_form_tpl_create_subtitle);
        out.push_str("\n        </a>\n        <p>");
        push_html_escaped(out, input.comment_form_tpl_create_desc);
        out.push_str("</p>\n      </div>\n");
    }

    out.push_str("\n    <div class=\"comment-form__preview text-styles text-styles--secondary\" id=\"preview-div\"></div>\n\n    <div class=\"comment-form__buttons mb-4 flex items-center flex-wrap gap-2\">\n      <button type=\"submit\" class=\"crayons-btn mr-2 js-btn-enable\" onclick=\"validateField(event)\" data-tracking-name=\"comment_submit_button\" disabled>");
    push_html_escaped(out, input.comment_form_submit);
    out.push_str("</button>\n      <button type=\"button\" class=\"preview-toggle crayons-btn crayons-btn--secondary comment-action-preview js-btn-enable mr-2\" data-tracking-name=\"comment_preview_button\" disabled>");
    push_html_escaped(out, input.comment_form_preview);
    out.push_str("</button>\n      <a href=\"");
    push_html_escaped(out, input.comment_form_cancel_path);
    out.push_str(
        "\" class=\"dismiss-edit-comment crayons-btn crayons-btn--ghost js-btn-dismiss hidden\">",
    );
    push_html_escaped(out, input.comment_form_cancel);
    out.push_str("</a>\n    </div>\n  </div>\n\n  <div class=\"code-of-conduct\" id=\"toggle-code-of-conduct-checkbox\"></div>\n</form>");

    if input.comment_form_admin_only_policy_classes.is_some() {
        out.push_str("</div>");
    }
    out.push('\n');
}

fn push_sticky_nav(out: &mut String, input: &ArticleShowInput<'_>) {
    let border_color = color::brightness(input.actor_brand_bg.as_bytes(), 0.88, false)
        .unwrap_or_else(|| input.actor_brand_bg.to_string());
    out.push_str("<div class=\"crayons-article-sticky grid gap-4 pb-4 break-word\" id=\"article-show-primary-sticky-nav\">\n  <div class=\"crayons-card crayons-card--secondary branded-7 p-4 pt-0 gap-4 grid\" style=\"border-top-color: ");
    push_html_escaped(out, &border_color);
    out.push_str(";\">\n");
    push_profile_card_content(out, &input.profile_card);
    out.push_str("  </div>\n\n");
    out.push_str(input.sticky_nav_articles_html);
    out.push_str("</div>\n\n");

    if input.bb_post_sidebar_url.is_some() || input.bb_post_sidebar_secondary_url.is_some() {
        out.push_str("  <div class=\"crayons-article-sticky grid gap-4 break-word bb-shuffle-group js-bb-shuffle-group\">\n");
        if let Some(url) = input.bb_post_sidebar_url {
            out.push_str("      <div class=\"grid gap-4 sidebar-bb\" data-async-url=\"");
            push_html_escaped(out, url);
            out.push_str("\"></div>\n");
        }
        if let Some(url) = input.bb_post_sidebar_secondary_url {
            out.push_str("      <div class=\"grid gap-4 sidebar-bb\" data-async-url=\"");
            push_html_escaped(out, url);
            out.push_str("\"></div>\n");
        }
        out.push_str("  </div>\n");
    }
}

fn push_quickie_form_expanded(out: &mut String, input: &ArticleShowInput<'_>) {
    out.push_str("<form id=\"main-status-form\" action=\"/articles\" accept-charset=\"UTF-8\" data-remote=\"true\" method=\"post\">\n<input name=\"utf8\" type=\"hidden\" value=\"✓\" autocomplete=\"off\">\n<input type=\"hidden\" name=\"authenticity_token\" value=\"NOTHING\" autocomplete=\"off\">\n<div class=\"\">\n  <textarea class=\"crayons-textfield element-focused\"\n    placeholder=\"");
    push_html_escaped(out, input.quickie_placeholder);
    out.push_str("\" aria-label=\"");
    push_html_escaped(out, input.quickie_aria_label);
    out.push_str("\" maxlength=\"256\" rows=\"4\" name=\"article[title]\" id=\"article_title\" style=\"height: 120px;\"></textarea>\n  <input value=\"status\" autocomplete=\"off\" type=\"hidden\" name=\"article[type_of]\" id=\"article_type_of\">\n  <input value=\"1\" autocomplete=\"off\" type=\"hidden\" name=\"article[published]\" id=\"article_published\">\n");
    if let (Some(liquid_html), Some(body_url)) = (input.quickie_liquid_html, input.quickie_body_url)
    {
        out.push_str("    ");
        out.push_str(liquid_html);
        out.push_str("\n    <input value=\"");
        push_html_escaped(out, body_url);
        out.push_str("\" autocomplete=\"off\" type=\"hidden\" name=\"article[body_url]\" id=\"article_body_url\">\n");
    } else {
        out.push_str("    <input value=\"\" autocomplete=\"off\" type=\"hidden\" name=\"article[body_markdown]\" id=\"article_body_markdown\">\n");
    }
    out.push_str("  <div id=\"main-status-form-controls\" class=\"justify-between items-center pt-2 flex \">\n");
    if !input.quickie_subforems.is_empty() {
        out.push_str("      <input value=\"");
        push_html_escaped(out, input.cached_tag_list);
        out.push_str("\" autocomplete=\"off\" type=\"hidden\" name=\"article[tag_list]\" id=\"article_tag_list\">\n      <div>\n        <select name=\"article[subforem_id]\" id=\"article_subforem_id\" class=\"crayons-select\">\n");
        for sf in &input.quickie_subforems {
            out.push_str("            <option value=\"");
            push_i64(out, sf.id);
            out.push('"');
            if sf.selected {
                out.push_str(" selected");
            } else {
                out.push(' ');
            }
            out.push('>');
            push_html_escaped(out, sf.label);
            out.push_str("</option>\n");
        }
        out.push_str("        </select>\n      </div>\n");
    }
    out.push_str("    <div class=\"flex items-center\">\n      <div class=\"fs-s color-base-60 pr-2 align-right pr-1\" style=\"min-width:65px\">\n        <span id=\"main-status-form-char-count\">0</span>/256\n      </div>\n      <input type=\"submit\" name=\"commit\" value=\"");
    push_html_escaped(out, input.quickie_submit_label);
    out.push_str("\" class=\"crayons-btn crayons-btn--primary py-1\" data-disable-with=\"");
    push_html_escaped(out, input.quickie_submit_label);
    out.push_str("\">\n    </div>\n  </div>\n</div>\n</form>\n\n");
    out.push_str(QUICKIE_FORM_SCRIPT_EXPANDED);
}

#[cfg(test)]
mod tests {
    use super::*;

    const EN_MONTHS: [&str; 12] = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];

    #[test]
    fn renders_article_page_meta_with_keywords_and_robots() {
        let html = render_article_page_meta(&ArticlePageMetaInput {
            article_id: 42,
            canonical_url: "https://dev.to/alice/hello",
            description_and_tags: "Hello <world>.",
            cached_tag_list: "rust, ruby",
            meta_keywords_article_setting: "software, coding",
            article_url: "https://dev.to/alice/hello",
            title_for_metadata: "Hello & World",
            meta_description: "Desc \"quoted\"",
            community_name: "DEV Community",
            site_twitter_handle: "thepracticaldev",
            author_twitter_username: "alice",
            author_trust_score: "9",
            published: true,
            social_image_url: "https://dev.to/social.png",
            skip_indexing: true,
        });
        assert!(html.contains("href=\"/reactions?article_id=42\""));
        assert!(html.contains("<meta name=\"keywords\" content=\"rust, ruby, software, coding\">"));
        assert!(html.contains("content=\"Hello &amp; World\""));
        assert!(html.contains("content=\"Desc &quot;quoted&quot;\""));
        assert!(
            html.contains("<meta property=\"og:image\" content=\"https://dev.to/social.png\" />")
        );
        assert!(html.contains("<meta name=\"robots\" content=\"noindex\">"));
    }

    #[test]
    fn renders_article_actions_published_and_unpublished() {
        let mut actions = ArticleActionsInput {
            published: true,
            user_signed_in: false,
            can_admin_spam: false,
            article_path: "/alice/post",
            share_url: "https://dev.to/alice/post",
            article_title: "A & B",
            article_description: "Desc",
            community_name: "DEV Community",
            twitter_share_query: "A & B by @alice",
            twitter_hashtag: "#DEVCommunity",
            comments_count: 7,
            reaction_categories: vec![ReactionCategorySpec {
                slug: "like",
                name: "Heart",
                image_tag_32_html: "<img src=\"/heart.svg\" width=\"32\" height=\"32\" />",
                image_tag_24_html: "<img src=\"/heart.svg\" width=\"24\" height=\"24\" />",
            }],
            heart_plus_icon_html: "<svg id=\"hp\"/>",
            heart_plus_active_img_html: "<img id=\"hpa\"/>",
            comment_icon_html: "<svg id=\"c\"/>",
            save_icon_html: "<svg id=\"s\"/>",
            save_filled_icon_html: "<svg id=\"sf\"/>",
            boost_icon_html: "<svg id=\"b\"/>",
            overflow_icon_html: "<svg id=\"o\"/>",
            copy_icon_html: "<svg id=\"cp\"/>",
            favorite_article_html: "",
            favorite_dropdown_html: "",
            label_drawer_button: "Add reaction",
            label_jump_comments_aria: "Jump to Comments",
            label_jump_comments: "Jump to Comments",
            label_reading_list_title: "Save",
            label_reading_list_aria: "Save",
            label_boost: "Boost",
            label_more_aria: "More",
            label_copy_button: "Copy link",
            label_copy_text: "Copied!",
            label_share_twitter: "Share to X",
            label_share_linkedin: "Share to LinkedIn",
            label_share_facebook: "Share to Facebook",
            label_share_mastodon: "Share to Mastodon",
            label_share_link: "Share Post via...",
            label_share_report: "Report Abuse",
        };
        let html = render_article_actions(&actions);
        assert!(html.contains("id=\"reaction-butt-like\""));
        assert!(html.contains("data-count=\"7\""));
        assert!(html.contains("https://twitter.com/intent/tweet?text=A%20%26%20B%20by%20%40alice%20%23DEVCommunity%20https%3A%2F%2Fdev.to%2Falice%2Fpost"));
        assert!(!html.contains("crayons-reaction__icon--active p-0"));

        actions.published = false;
        actions.user_signed_in = true;
        actions.can_admin_spam = true;
        let unpub = render_article_actions(&actions);
        assert!(unpub.contains("mod-actions-menu-btn"));
        assert!(!unpub.contains("reaction-drawer-trigger"));
    }

    #[test]
    fn renders_sticky_nav_articles_both_variants() {
        let user_html = render_article_sticky_nav_articles(&StickyNavArticlesInput {
            is_user_stickies: true,
            actor_name: "Alice <Dev>",
            actor_path: "/alice",
            more_from_template: "More from __FOREM_ACTOR__",
            community_name: "DEV",
            app_url: "https://dev.to",
            trending_template: "Trending on __FOREM_APP__",
            fire_icon_html: "<svg/>",
            articles: vec![StickyArticleItem {
                path: "/alice/one",
                title: "Post One",
                tags: vec!["rust", "web"],
                author_name: "Alice",
                author_profile_image_90: "/img.png",
            }],
        });
        assert!(user_html.contains("More from <a href=\"/alice\">Alice &lt;Dev&gt;</a>"));
        assert!(user_html.contains("<span class=\"opacity-50\">#</span>rust"));

        let trending_html = render_article_sticky_nav_articles(&StickyNavArticlesInput {
            is_user_stickies: false,
            actor_name: "Alice",
            actor_path: "/alice",
            more_from_template: "More from __FOREM_ACTOR__",
            community_name: "DEV",
            app_url: "https://dev.to",
            trending_template: "Trending on __FOREM_APP__",
            fire_icon_html: "<svg id=\"fire\"/>",
            articles: vec![StickyArticleItem {
                path: "/bob/two",
                title: "Post Two",
                tags: vec!["ruby"],
                author_name: "Bob",
                author_profile_image_90: "/bob.png",
            }],
        });
        assert!(trending_html.contains("Trending on <a href=\"https://dev.to\">DEV</a>"));
        assert!(trending_html.contains("alt=\"Bob profile image\""));
    }

    #[test]
    fn title_length_classification_uses_char_count() {
        assert_eq!(title_length_classification("short"), "short");
        assert_eq!(title_length_classification(&"a".repeat(23)), "medium");
        assert_eq!(title_length_classification(&"a".repeat(61)), "long");
        assert_eq!(title_length_classification(&"a".repeat(81)), "longer");
        assert_eq!(title_length_classification(&"a".repeat(106)), "longest");
        // 20 multi-byte emojis = 20 chars (80 bytes) -> "short"
        assert_eq!(title_length_classification(&"🚀".repeat(20)), "short");
    }

    #[test]
    fn collection_inbetween_collapses_when_more_than_five() {
        let items: Vec<CollectionArticleItem<'_>> = (1..=6)
            .map(|i| CollectionArticleItem {
                id: i,
                slug: match i {
                    1 => "s1",
                    2 => "s2",
                    3 => "s3",
                    4 => "s4",
                    5 => "s5",
                    _ => "s6",
                },
                path: "/p",
                title: "T",
                cover_url: "/c.png",
                published_tooltip: "Published",
            })
            .collect();
        let col = ArticleCollectionInput {
            link_html: "<a href=\"/series\">Series</a>",
            inbetween_title: "Expand",
            inbetween_num: "...",
            inbetween_text: "2 more parts...",
            articles: items,
        };
        let mut out = String::new();
        push_collection(&mut out, &col, 3, "s3");
        assert!(out.contains("series-switcher__link--active series-switcher__link--inbetween"));
        assert!(out.contains("2 more parts..."));
        // Item 4 (index 3) is hidden, item 3 (index 2, active) is not hidden
        assert_eq!(out.matches("series-switcher__link--hidden").count(), 1);
    }

    #[test]
    fn article_notice_escapes_and_formats_date() {
        let mut out = String::new();
        push_article_notice(
            &mut out,
            &ArticleNoticeItem {
                id: 9,
                owner_kind: "site",
                locale: "en",
                heading_text: "Note from <DEV>",
                created_at_sec: 1_704_067_200, // 2024-01-01 00:00:00 UTC
                created_at_offset: 0,
                processed_html: "<p>Hello</p>",
            },
            "h2",
            "%b %-d '%y",
            &EN_MONTHS,
        );
        assert!(out.contains("<h2 id=\"article-notice-heading-9\" class=\"fs-base fw-bold\">Note from &lt;DEV&gt;</h2>"));
        assert!(out.contains(
            "<time datetime=\"2024-01-01T00:00:00Z\" data-localized=\"true\">Jan 1 &#39;24</time>"
        ));
    }

    #[test]
    fn render_article_show_respects_mounted_routes_and_org_owner_username() {
        let html = render_article_show(&ArticleShowInput {
            user_signed_in: false,
            internal_navigation: false,
            warm_only: false,
            current_year: 2026,
            current_time_str: "2026-12-15 12:00:00 UTC",
            id: 42,
            slug: "org-post",
            type_of: "full_post",
            path: "/acmeorg/org-post",
            title: "Org Post",
            display_title: "Org Post",
            display_title_is_raw_html: false,
            title_preamble: None,
            cached_tag_list: "rust",
            cached_tag_list_csv: "rust",
            co_author_ids_csv: "",
            published: true,
            scheduled: false,
            current_state_published: true,
            unpublished_subtitle: "",
            unpublished_text: "",
            unpublished_edit: "",
            video_progressing: false,
            label_video_progressing: "",
            language: Some("en"),
            pin_path: "/subpath/stories/feed/pinned_article",
            pinned_article_id: None,
            public_reactions_count: 5,
            long_markdown: false,
            show_comments: true,
            has_recent_comment_activity: false,
            any_comments_hidden: false,
            hidden_negative_comments: false,
            include_bsky_preload: false,
            article_animations_script_html: "",
            top_packs_script_html: "",
            comment_cue_script_html: "",
            json_ld_raw: None,
            canonical_url: "https://dev.to/acmeorg/org-post",
            description_and_tags: "Desc",
            meta_keywords_article_setting: "",
            actions: ArticleActionsInput {
                published: true,
                user_signed_in: false,
                can_admin_spam: false,
                article_path: "/acmeorg/org-post",
                share_url: "https://dev.to/acmeorg/org-post",
                article_title: "Org Post",
                article_description: "Desc",
                community_name: "DEV",
                twitter_share_query: "",
                twitter_hashtag: "",
                comments_count: 0,
                favorite_article_html: "",
                favorite_dropdown_html: "",
                reaction_categories: vec![],
                heart_plus_icon_html: "",
                heart_plus_active_img_html: "",
                comment_icon_html: "",
                save_icon_html: "",
                save_filled_icon_html: "",
                boost_icon_html: "",
                overflow_icon_html: "",
                copy_icon_html: "",
                label_drawer_button: "",
                label_jump_comments_aria: "",
                label_jump_comments: "",
                label_reading_list_title: "",
                label_reading_list_aria: "",
                label_boost: "",
                label_more_aria: "",
                label_copy_button: "",
                label_copy_text: "",
                label_share_twitter: "",
                label_share_linkedin: "",
                label_share_facebook: "",
                label_share_mastodon: "",
                label_share_link: "",
                label_share_report: "",
            },
            label_actions_aria: "Article actions",
            header_media: ArticleHeaderMedia::None,
            author_id: 7,
            author_cached_name: "Alice",
            article_owner_username: "acmeorg",
            author_username: "alice",
            author_name: "Alice",
            author_profile_image_50: "/alice.png",
            author_is_spam: false,
            author_subscription_icon_html: "",
            author_community_leader_icon_html: "",
            org_name: Some("Acme Org"),
            org_path: Some("/acmeorg"),
            org_profile_image_50: Some("/acme.png"),
            for_org_template: "for __FOREM_ORG__",
            published_timestamp_sec: Some(1_765_800_000),
            published_timestamp_offset: 0,
            published_display_year: 2026,
            published_state_template: "Posted on __FOREM_DATE__",
            co_authors_html: None,
            edited_at_sec: None,
            edited_at_offset: 0,
            edited_year: 2026,
            edited_template: "",
            crosspost_host: None,
            crosspost_url: None,
            crosspost_on_sec: None,
            crosspost_on_offset: 0,
            crosspost_on_year: 2026,
            crosspost_text_template: "",
            crosspost_on_template: "",
            ai_disclosed: false,
            ai_disclosure_description: "",
            ai_disclosure_label: "",
            robot_icon_html: "",
            fmt_short: "%b %-d",
            fmt_short_with_year: "%b %-d, %Y",
            abbr_months: &EN_MONTHS,
            tag_path_prefix: "/subpath/t/",
            tag_pills: vec![ArticleTagPill {
                name: "rust",
                bg_color_hex: "#dea584",
            }],
            collection: None,
            context_note_html: None,
            body_notices: vec![],
            article_body_html: "<p>Hello</p>",
            comment_cue_enabled: false,
            comment_cue_message: "",
            comment_cue_close_label: "",
            bb_body_bottom_url: None,
            bb_body_bottom_secondary_url: None,
            bb_post_comments_url: None,
            bb_post_comments_secondary_url: None,
            bb_post_sidebar_url: None,
            bb_post_sidebar_secondary_url: None,
            bb_post_fixed_bottom_url: None,
            comments_action: "/subpath/comments",
            discussion_notices: vec![],
            comments_count: 0,
            comments_to_show_count: None,
            comments_order: "top",
            comments_subtitle_template: "Comments",
            comments_num_text: "0",
            comments_sort_button_aria: "Sort",
            comments_sort_expand_svg_html: "",
            comments_sort_heading: "Sort",
            comments_sort_checkmark_svg_html: "",
            comments_sort_top_title: "Top",
            comments_sort_top_desc: "",
            comments_sort_latest_title: "Latest",
            comments_sort_latest_desc: "",
            comments_sort_oldest_title: "Oldest",
            comments_sort_oldest_desc: "",
            comments_subscribe_label: "Subscribe",
            discussion_locked: false,
            discussion_locked_text: "",
            discussion_lock_reason: None,
            comment_form_override_html: None,
            comment_form_signed_in_scripts_html: "",
            comment_form_has_template_preamble: false,
            comment_form_template_preamble: "",
            comment_form_avatar_src: "/logo.png",
            comment_form_placeholder: "Add to discussion",
            comment_form_aria_label: "Add to discussion",
            comment_form_body_markdown: "",
            comment_form_tpl_personal: "",
            comment_form_tpl_moderator: "",
            comment_form_tpl_settings_path: "/subpath/settings/response-templates",
            comment_form_tpl_create_subtitle: "",
            comment_form_tpl_create_desc: "",
            comment_form_submit: "Submit",
            comment_form_preview: "Preview",
            comment_form_cancel: "Cancel",
            comment_form_cancel_path: "",
            comment_form_admin_only_policy_classes: None,
            comment_trees_html: "",
            hide_comments_modal_html: "",
            view_full_comments_label: "",
            visible_signed_in_template: "",
            visible_signed_in_link_text: "",
            hidden_comments_template: "",
            hidden_comments_info_text: "",
            conduct_aria_label: "",
            conduct_code_label: "",
            conduct_report_label: "",
            bottom_content_mode: BottomContentMode::Skipped,
            bottom_content_html: "",
            label_right_nav_aria: "Author",
            actor_brand_bg: "#000000",
            actor_brand_text: "#ffffff",
            profile_card: ProfileCardInput {
                is_user: false,
                is_organization: true,
                path: "/acmeorg",
                profile_image_90: "/acme.png",
                name: "Acme Org",
                subscription_icon_html: "",
                community_leader_icon_html: "",
                follow_button_text: "Follow",
                follow_data_info_json: "{}",
                follow_aria_label: "Follow Acme",
                tag_line: None,
                summary_fallback: "",
                show_email: false,
                email: "",
                location: None,
                header_fields: vec![],
                created_at_sec: None,
                created_at_offset: 0,
                org_cta_sanitized_html: None,
                org_cta_button_text: None,
                org_cta_button_url: None,
                label_email: "",
                label_location: "",
                label_joined: "",
                fmt_short: "%b %-d",
                fmt_short_with_year: "%b %-d, %Y",
                abbr_months: &EN_MONTHS,
            },
            sticky_nav_articles_html: "",
            moderation_modals_html: "",
            extra_inline_scripts: vec![],
            bottom_packs_script_html: "",
            has_vid: false,
            quickie_placeholder: "",
            quickie_aria_label: "",
            quickie_submit_label: "",
            quickie_liquid_html: None,
            quickie_body_url: None,
            quickie_subforems: vec![],
        });

        assert!(html.contains("data-author-username=\"acmeorg\""));
        assert!(html.contains("href=\"/alice\" class=\"crayons-link fw-bold\">Alice</a>"));
        assert!(html.contains("href=\"/subpath/t/rust\""));
        assert!(html.contains("action=\"/subpath/comments\""));
        assert!(html.contains("data-pin-path=\"/subpath/stories/feed/pinned_article\""));
    }
}
