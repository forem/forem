//! Thin zero-copy `magnus` C-ABI bindings for [`forem_core::ssr`].
//!
//! Every binding borrows Ruby `RArray` / `RString` buffers in-place inside an inner block,
//! delegates to pure-Rust `forem_core::ssr::*`, drops all Ruby borrows, and allocates a single
//! UTF-8 `RString` for the rendered HTML output.

use magnus::{function, prelude::*, RArray, RModule, RString, Ruby, Value};

use crate::{
    borrow_opt_utf8_rstr, borrow_utf8_rstr, exact_stride_chunks, extract_i64_val,
    extract_opt_i64_val,
};

const BILLBOARD_CTX_LEN: usize = 15;
const BILLBOARD_INPUT_LEN: usize = 24;

const LAYOUT_CTX_LEN: usize = 91;
const LAYOUT_REQ_LEN: usize = 49;

const ARTICLE_PAGE_META_LEN: usize = 15;
const ARTICLE_ACTIONS_STATIC_LEN: usize = 23;
const ARTICLE_ACTIONS_DYN_LEN: usize = 13;
const STICKY_NAV_ARTICLES_LEN: usize = 8;

const ARTICLE_SHOW_STATIC_LEN: usize = 53;
const ARTICLE_SHOW_DYN_LEN: usize = 112;
const PROFILE_CARD_LEN: usize = 25;

const USER_META_LEN: usize = 12;
const USER_HEADER_STATIC_LEN: usize = 12;
const USER_HEADER_DYN_LEN: usize = 28;
const USER_SIDEBAR_ADDITIONAL_STATIC_LEN: usize = 6;
const USER_SIDEBAR_STATS_LEN: usize = 6;
const USER_PROFILE_PAGE_LEN: usize = 13;

#[inline]
unsafe fn borrow_abbr_months<'a>(val: Value) -> Option<[&'a str; 12]> {
    let arr = RArray::from_value(val)?;
    let slice = arr.as_slice();
    if slice.len() != 12 {
        return None;
    }
    let mut months = [""; 12];
    for (i, &v) in slice.iter().enumerate() {
        months[i] = borrow_utf8_rstr(v)?;
    }
    Some(months)
}

#[inline]
unsafe fn borrow_reaction_categories<'a>(
    arr: RArray,
) -> Option<Vec<forem_core::ssr::article_show::ReactionCategorySpec<'a>>> {
    let slice = arr.as_slice();
    let chunks = exact_stride_chunks(slice, 4)?;
    let mut out = Vec::with_capacity(chunks.len());
    for c in chunks {
        out.push(forem_core::ssr::article_show::ReactionCategorySpec {
            slug: borrow_utf8_rstr(c[0])?,
            name: borrow_utf8_rstr(c[1])?,
            image_tag_32_html: borrow_utf8_rstr(c[2])?,
            image_tag_24_html: borrow_utf8_rstr(c[3])?,
        });
    }
    Some(out)
}

#[inline]
unsafe fn borrow_notices<'a>(
    arr: RArray,
) -> Option<Vec<forem_core::ssr::article_show::ArticleNoticeItem<'a>>> {
    let slice = arr.as_slice();
    let chunks = exact_stride_chunks(slice, 7)?;
    let mut out = Vec::with_capacity(chunks.len());
    for c in chunks {
        out.push(forem_core::ssr::article_show::ArticleNoticeItem {
            id: extract_i64_val(c[0])?,
            owner_kind: borrow_utf8_rstr(c[1])?,
            locale: borrow_utf8_rstr(c[2])?,
            heading_text: borrow_utf8_rstr(c[3])?,
            created_at_sec: extract_i64_val(c[4])?,
            created_at_offset: i32::try_from(extract_i64_val(c[5])?).ok()?,
            processed_html: borrow_utf8_rstr(c[6])?,
        });
    }
    Some(out)
}

#[inline]
unsafe fn borrow_badges<'a>(
    arr: RArray,
) -> Option<Vec<forem_core::ssr::user_profile::BadgeGroupItem<'a>>> {
    let slice = arr.as_slice();
    let chunks = exact_stride_chunks(slice, 6)?;
    let mut out = Vec::with_capacity(chunks.len());
    for c in chunks {
        let count_i64 = extract_i64_val(c[4])?;
        let count = usize::try_from(count_i64).ok()?;
        out.push(forem_core::ssr::user_profile::BadgeGroupItem {
            badge_id: extract_i64_val(c[0])?,
            title: borrow_utf8_rstr(c[1])?,
            description: borrow_utf8_rstr(c[2])?,
            optimized_image_url: borrow_utf8_rstr(c[3])?,
            count,
            indicator_title: borrow_utf8_rstr(c[5])?,
        });
    }
    Some(out)
}

#[inline]
unsafe fn borrow_profile_fields<'a>(
    arr: RArray,
) -> Option<Vec<forem_core::ssr::user_profile::ProfileFieldItem<'a>>> {
    let slice = arr.as_slice();
    let chunks = exact_stride_chunks(slice, 2)?;
    let mut out = Vec::with_capacity(chunks.len());
    for c in chunks {
        out.push(forem_core::ssr::user_profile::ProfileFieldItem {
            title: borrow_utf8_rstr(c[0])?,
            value: borrow_utf8_rstr(c[1])?,
        });
    }
    Some(out)
}

fn ssr_render_billboard(ruby: &Ruby, ctx_arr: RArray, input_arr: RArray) -> Option<RString> {
    // SAFETY: All borrowed `RArray` / `RString` slices stay inside this block while pure-Rust
    // `forem_core::ssr::billboard::render_billboard_html` executes with zero Ruby VM calls.
    let html = unsafe {
        let c = ctx_arr.as_slice();
        let d = input_arr.as_slice();
        if c.len() != BILLBOARD_CTX_LEN || d.len() != BILLBOARD_INPUT_LEN {
            return None;
        }
        let ctx = forem_core::ssr::billboard::BillboardStaticContext {
            community_name: borrow_utf8_rstr(c[0])?,
            label_promoted: borrow_utf8_rstr(c[1])?,
            label_menu_aria: borrow_utf8_rstr(c[2])?,
            label_what_is: borrow_utf8_rstr(c[3])?,
            label_manage_prefs: borrow_utf8_rstr(c[4])?,
            label_edit_billboard: borrow_utf8_rstr(c[5])?,
            label_report_billboard: borrow_utf8_rstr(c[6])?,
            icon_overflow_html: borrow_utf8_rstr(c[7])?,
            icon_info_html: borrow_utf8_rstr(c[8])?,
            icon_setting_html: borrow_utf8_rstr(c[9])?,
            icon_edit_html: borrow_utf8_rstr(c[10])?,
            icon_flag_html: borrow_utf8_rstr(c[11])?,
            icon_x_html: borrow_utf8_rstr(c[12])?,
            icon_chevron_down_html: borrow_utf8_rstr(c[13])?,
            survey_script: borrow_utf8_rstr(c[14])?,
        };
        let input = forem_core::ssr::billboard::BillboardRenderInput {
            id: extract_opt_i64_val(d[0])?,
            placement_area: borrow_utf8_rstr(d[1])?,
            is_embedded_placement: d[2].to_bool(),
            template: borrow_utf8_rstr(d[3])?,
            color: borrow_opt_utf8_rstr(d[4])?,
            type_of: borrow_utf8_rstr(d[5])?,
            special_behavior: borrow_opt_utf8_rstr(d[6])?,
            dismissal_sku: borrow_opt_utf8_rstr(d[7])?,
            browser_context: borrow_opt_utf8_rstr(d[8])?,
            custom_display_label: borrow_opt_utf8_rstr(d[9])?,
            page_id: extract_opt_i64_val(d[10])?,
            article_id: extract_opt_i64_val(d[11])?,
            data_context_type: borrow_utf8_rstr(d[12])?,
            hidden_by_default: d[13].to_bool(),
            viewer_country: borrow_opt_utf8_rstr(d[14])?,
            anonymous_tracking_allowed: d[15].to_bool(),
            user_signed_in: d[16].to_bool(),
            org_path: borrow_opt_utf8_rstr(d[17])?,
            org_name: borrow_opt_utf8_rstr(d[18])?,
            org_profile_image_64: borrow_opt_utf8_rstr(d[19])?,
            processed_html_final: borrow_utf8_rstr(d[20])?,
            body_html: borrow_utf8_rstr(d[21])?,
            minimized_processed_html: borrow_opt_utf8_rstr(d[22])?,
            minimized_body_html: borrow_opt_utf8_rstr(d[23])?,
        };
        forem_core::ssr::billboard::render_billboard_html(&ctx, &input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_application_layout(ruby: &Ruby, ctx_arr: RArray, req_arr: RArray) -> Option<RString> {
    // SAFETY: Pure-Rust SSR rendering; all Ruby borrows drop before allocating the return RString.
    let html = unsafe {
        let c = ctx_arr.as_slice();
        let r = req_arr.as_slice();
        if c.len() != LAYOUT_CTX_LEN || r.len() != LAYOUT_REQ_LEN {
            return None;
        }
        let rr_arr = RArray::from_value(c[90])?;
        let rr_chunks = exact_stride_chunks(rr_arr.as_slice(), 4)?;
        let mut reaction_resources = Vec::with_capacity(rr_chunks.len());
        for ch in rr_chunks {
            reaction_resources.push((
                borrow_utf8_rstr(ch[0])?,
                borrow_utf8_rstr(ch[1])?,
                borrow_utf8_rstr(ch[2])?,
                borrow_utf8_rstr(ch[3])?,
            ));
        }
        let ctx = forem_core::ssr::layout::LayoutStaticContext {
            community_name: borrow_utf8_rstr(c[0])?,
            app_domain: borrow_utf8_rstr(c[1])?,
            rails_env: borrow_utf8_rstr(c[2])?,
            is_test_env: c[3].to_bool(),
            default_font_css: borrow_utf8_rstr(c[4])?,
            primary_brand_color_hex: borrow_utf8_rstr(c[5])?,
            brand_lighter_rgb_fallback: borrow_utf8_rstr(c[6])?,
            brand_rgb_fallback: borrow_utf8_rstr(c[7])?,
            brand_darker_rgb_fallback: borrow_utf8_rstr(c[8])?,
            accent_bg_color_hex: borrow_opt_utf8_rstr(c[9])?,
            head_content_html: borrow_utf8_rstr(c[10])?,
            bottom_of_body_content_html: borrow_utf8_rstr(c[11])?,
            show_mobile_app_banner: c[12].to_bool(),
            display_algolia_branding: c[13].to_bool(),
            algolia_frontend_enabled: c[14].to_bool(),
            algolia_app_id: borrow_utf8_rstr(c[15])?,
            algolia_search_key: borrow_utf8_rstr(c[16])?,
            billboard_url_component: borrow_utf8_rstr(c[17])?,
            ga4_tracking_id: borrow_utf8_rstr(c[18])?,
            cookie_banner_user_context: borrow_utf8_rstr(c[19])?,
            cookie_banner_platform_context: borrow_utf8_rstr(c[20])?,
            deployed_at: borrow_utf8_rstr(c[21])?,
            latest_commit_id: borrow_utf8_rstr(c[22])?,
            betterstack_js_enabled: c[23].to_bool(),
            betterstack_js_dsn: borrow_utf8_rstr(c[24])?,
            betterstack_js_env: borrow_utf8_rstr(c[25])?,
            honeybadger_js_enabled: c[26].to_bool(),
            honeybadger_js_key: borrow_utf8_rstr(c[27])?,
            style_fingerprint: borrow_utf8_rstr(c[28])?,
            css_minimal_href: borrow_utf8_rstr(c[29])?,
            css_views_href: borrow_utf8_rstr(c[30])?,
            css_crayons_href: borrow_utf8_rstr(c[31])?,
            js_base_tags_html: borrow_utf8_rstr(c[32])?,
            js_event_signup_tag_html: borrow_utf8_rstr(c[33])?,
            js_comments_page_tag_html: borrow_utf8_rstr(c[34])?,
            js_search_tag_html: borrow_utf8_rstr(c[35])?,
            js_runtime_banner_tag_html: borrow_utf8_rstr(c[36])?,
            js_signed_in_tags_html: borrow_utf8_rstr(c[37])?,
            meta_search_script: borrow_utf8_rstr(c[38])?,
            meta_mermaid_script: borrow_utf8_rstr(c[39])?,
            meta_page_embed_sandbox_script: borrow_utf8_rstr(c[40])?,
            meta_comment_textarea_script: borrow_utf8_rstr(c[41])?,
            meta_emoji_picker_script: borrow_utf8_rstr(c[42])?,
            meta_window_modal_script: borrow_utf8_rstr(c[43])?,
            meta_postscribe_script: borrow_utf8_rstr(c[44])?,
            meta_media_playback_script: borrow_utf8_rstr(c[45])?,
            meta_betterstack_script: borrow_utf8_rstr(c[46])?,
            meta_honeybadger_script: borrow_utf8_rstr(c[47])?,
            meta_comments_page_script: borrow_utf8_rstr(c[48])?,
            meta_event_signup_script: borrow_utf8_rstr(c[49])?,
            meta_preact_runtime_script: borrow_utf8_rstr(c[50])?,
            meta_apexcharts_runtime_script: borrow_utf8_rstr(c[51])?,
            favicon_link_html: borrow_utf8_rstr(c[52])?,
            logo_180_url: borrow_utf8_rstr(c[53])?,
            logo_152_url: borrow_utf8_rstr(c[54])?,
            logo_167_url: borrow_utf8_rstr(c[55])?,
            logo_192_url: borrow_utf8_rstr(c[56])?,
            logo_128_url: borrow_utf8_rstr(c[57])?,
            logo_512_url: borrow_utf8_rstr(c[58])?,
            subscription_icon_asset: borrow_utf8_rstr(c[59])?,
            community_leader_icon_asset: borrow_utf8_rstr(c[60])?,
            opensearch_url: borrow_utf8_rstr(c[61])?,
            llms_txt_url: borrow_utf8_rstr(c[62])?,
            resized_logo_url: borrow_opt_utf8_rstr(c[63])?,
            resized_logo_aspect_ratio: borrow_opt_utf8_rstr(c[64])?,
            make_sidebar_invisible_date: borrow_opt_utf8_rstr(c[65])?,
            make_sidebar_visible_date: borrow_opt_utf8_rstr(c[66])?,
            locale: borrow_utf8_rstr(c[67])?,
            label_skip_content: borrow_utf8_rstr(c[68])?,
            label_aria_home: borrow_utf8_rstr(c[69])?,
            label_search_related: borrow_utf8_rstr(c[70])?,
            label_search_placeholder: borrow_utf8_rstr(c[71])?,
            label_search_aria: borrow_utf8_rstr(c[72])?,
            label_powered_by: borrow_utf8_rstr(c[73])?,
            label_create_post: borrow_utf8_rstr(c[74])?,
            label_mod_aria: borrow_utf8_rstr(c[75])?,
            label_manage_aria: borrow_utf8_rstr(c[76])?,
            label_notifications_aria: borrow_utf8_rstr(c[77])?,
            label_nav_aria: borrow_utf8_rstr(c[78])?,
            label_login: borrow_utf8_rstr(c[79])?,
            label_create_account: borrow_utf8_rstr(c[80])?,
            label_hamburger_close: borrow_utf8_rstr(c[81])?,
            icon_hamburger_html: borrow_utf8_rstr(c[82])?,
            icon_search_input_html: borrow_utf8_rstr(c[83])?,
            icon_search_mobile_html: borrow_utf8_rstr(c[84])?,
            icon_algolia_html: borrow_utf8_rstr(c[85])?,
            icon_mod_html: borrow_utf8_rstr(c[86])?,
            icon_manage_html: borrow_utf8_rstr(c[87])?,
            icon_bell_html: borrow_utf8_rstr(c[88])?,
            icon_x_hamburger_html: borrow_utf8_rstr(c[89])?,
            reaction_resources,
        };
        let req = forem_core::ssr::layout::LayoutRequestInput {
            internal_navigation: r[0].to_bool(),
            user_signed_in: r[1].to_bool(),
            embedded_view: r[2].to_bool(),
            is_home_page: r[3].to_bool(),
            feed_type: borrow_utf8_rstr(r[4])?,
            controller_name: borrow_utf8_rstr(r[5])?,
            story_show: r[6].to_bool(),
            has_article: r[7].to_bool(),
            editor_context: r[8].to_bool(),
            is_root_subforem: r[9].to_bool(),
            article_policy_is_root_subforem: r[10].to_bool(),
            side_nav_visible: r[11].to_bool(),
            subforem_id: extract_opt_i64_val(r[12])?,
            enabled_global_feature_flags: borrow_utf8_rstr(r[13])?,
            last_updated_str: borrow_utf8_rstr(r[14])?,
            head_cached_at: extract_i64_val(r[15])?,
            title: borrow_utf8_rstr(r[16])?,
            page_meta_html: borrow_utf8_rstr(r[17])?,
            audio_html: borrow_utf8_rstr(r[18])?,
            body_content_html: borrow_utf8_rstr(r[19])?,
            view_class: borrow_utf8_rstr(r[20])?,
            current_page: borrow_utf8_rstr(r[21])?,
            flash_global_notice: borrow_opt_utf8_rstr(r[22])?,
            viewable_id: extract_opt_i64_val(r[23])?,
            viewable_type: borrow_opt_utf8_rstr(r[24])?,
            hero_area_name: borrow_opt_utf8_rstr(r[25])?,
            hero_html: borrow_opt_utf8_rstr(r[26])?,
            i18n_translations_attr: borrow_utf8_rstr(r[27])?,
            user_config_html: borrow_utf8_rstr(r[28])?,
            main_side_bar_html: borrow_utf8_rstr(r[29])?,
            nav_menu_html: borrow_utf8_rstr(r[30])?,
            footer_and_signup_modal_html: borrow_utf8_rstr(r[31])?,
            subforem_selection_modal_html: borrow_utf8_rstr(r[32])?,
            current_user_darker_color: borrow_utf8_rstr(r[33])?,
            create_post_policy_classes: borrow_utf8_rstr(r[34])?,
            header_root_href: borrow_utf8_rstr(r[35])?,
            header_search_href: borrow_utf8_rstr(r[36])?,
            header_new_href: borrow_utf8_rstr(r[37])?,
            header_mod_href: borrow_utf8_rstr(r[38])?,
            header_manage_subforem_href: borrow_utf8_rstr(r[39])?,
            header_notifications_href: borrow_utf8_rstr(r[40])?,
            header_login_href: borrow_utf8_rstr(r[41])?,
            header_signup_href: borrow_utf8_rstr(r[42])?,
            custom_org_bg_color: borrow_opt_utf8_rstr(r[43])?,
            custom_org_text_color: borrow_opt_utf8_rstr(r[44])?,
            custom_org_accent_on_white: borrow_opt_utf8_rstr(r[45])?,
            render_bottom_scripts: r[46].to_bool(),
            bottom_scripts_custom_redirect_url: borrow_opt_utf8_rstr(r[47])?,
            bottom_scripts_default_url_component: borrow_opt_utf8_rstr(r[48])?,
        };
        forem_core::ssr::layout::render_application_layout(&ctx, &req)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_article_page_meta(ruby: &Ruby, arr: RArray) -> Option<RString> {
    let html = unsafe {
        let a = arr.as_slice();
        if a.len() != ARTICLE_PAGE_META_LEN {
            return None;
        }
        let input = forem_core::ssr::article_show::ArticlePageMetaInput {
            article_id: extract_i64_val(a[0])?,
            canonical_url: borrow_utf8_rstr(a[1])?,
            description_and_tags: borrow_utf8_rstr(a[2])?,
            cached_tag_list: borrow_utf8_rstr(a[3])?,
            meta_keywords_article_setting: borrow_utf8_rstr(a[4])?,
            article_url: borrow_utf8_rstr(a[5])?,
            title_for_metadata: borrow_utf8_rstr(a[6])?,
            meta_description: borrow_utf8_rstr(a[7])?,
            community_name: borrow_utf8_rstr(a[8])?,
            site_twitter_handle: borrow_utf8_rstr(a[9])?,
            author_twitter_username: borrow_utf8_rstr(a[10])?,
            author_trust_score: borrow_utf8_rstr(a[11])?,
            published: a[12].to_bool(),
            social_image_url: borrow_utf8_rstr(a[13])?,
            skip_indexing: a[14].to_bool(),
        };
        forem_core::ssr::article_show::render_article_page_meta(&input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_article_actions(
    ruby: &Ruby,
    static_arr: RArray,
    reaction_cats_flat: RArray,
    dyn_arr: RArray,
) -> Option<RString> {
    let html = unsafe {
        let s = static_arr.as_slice();
        let d = dyn_arr.as_slice();
        if s.len() != ARTICLE_ACTIONS_STATIC_LEN || d.len() != ARTICLE_ACTIONS_DYN_LEN {
            return None;
        }
        let reaction_categories = borrow_reaction_categories(reaction_cats_flat)?;
        let input = forem_core::ssr::article_show::ArticleActionsInput {
            published: d[0].to_bool(),
            user_signed_in: d[1].to_bool(),
            can_admin_spam: d[2].to_bool(),
            article_path: borrow_utf8_rstr(d[3])?,
            share_url: borrow_utf8_rstr(d[4])?,
            article_title: borrow_utf8_rstr(d[5])?,
            article_description: borrow_utf8_rstr(d[6])?,
            community_name: borrow_utf8_rstr(d[7])?,
            twitter_share_query: borrow_utf8_rstr(d[8])?,
            twitter_hashtag: borrow_utf8_rstr(d[9])?,
            comments_count: extract_i64_val(d[10])?,
            favorite_article_html: borrow_utf8_rstr(d[11])?,
            favorite_dropdown_html: borrow_utf8_rstr(d[12])?,
            reaction_categories,
            heart_plus_icon_html: borrow_utf8_rstr(s[0])?,
            heart_plus_active_img_html: borrow_utf8_rstr(s[1])?,
            comment_icon_html: borrow_utf8_rstr(s[2])?,
            save_icon_html: borrow_utf8_rstr(s[3])?,
            save_filled_icon_html: borrow_utf8_rstr(s[4])?,
            boost_icon_html: borrow_utf8_rstr(s[5])?,
            overflow_icon_html: borrow_utf8_rstr(s[6])?,
            copy_icon_html: borrow_utf8_rstr(s[7])?,
            label_drawer_button: borrow_utf8_rstr(s[8])?,
            label_jump_comments_aria: borrow_utf8_rstr(s[9])?,
            label_jump_comments: borrow_utf8_rstr(s[10])?,
            label_reading_list_title: borrow_utf8_rstr(s[11])?,
            label_reading_list_aria: borrow_utf8_rstr(s[12])?,
            label_boost: borrow_utf8_rstr(s[13])?,
            label_more_aria: borrow_utf8_rstr(s[14])?,
            label_copy_button: borrow_utf8_rstr(s[15])?,
            label_copy_text: borrow_utf8_rstr(s[16])?,
            label_share_twitter: borrow_utf8_rstr(s[17])?,
            label_share_linkedin: borrow_utf8_rstr(s[18])?,
            label_share_facebook: borrow_utf8_rstr(s[19])?,
            label_share_mastodon: borrow_utf8_rstr(s[20])?,
            label_share_link: borrow_utf8_rstr(s[21])?,
            label_share_report: borrow_utf8_rstr(s[22])?,
        };
        forem_core::ssr::article_show::render_article_actions(&input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_article_sticky_nav_articles(
    ruby: &Ruby,
    meta_arr: RArray,
    items_flat: RArray,
) -> Option<RString> {
    let html = unsafe {
        let m = meta_arr.as_slice();
        if m.len() != STICKY_NAV_ARTICLES_LEN {
            return None;
        }
        let item_chunks = exact_stride_chunks(items_flat.as_slice(), 5)?;
        let mut articles = Vec::with_capacity(item_chunks.len());
        for c in item_chunks {
            let tags_arr = RArray::from_value(c[2])?;
            let tags_slice = tags_arr.as_slice();
            let mut tags = Vec::with_capacity(tags_slice.len());
            for &tv in tags_slice {
                tags.push(borrow_utf8_rstr(tv)?);
            }
            articles.push(forem_core::ssr::article_show::StickyArticleItem {
                path: borrow_utf8_rstr(c[0])?,
                title: borrow_utf8_rstr(c[1])?,
                tags,
                author_name: borrow_utf8_rstr(c[3])?,
                author_profile_image_90: borrow_utf8_rstr(c[4])?,
            });
        }
        let input = forem_core::ssr::article_show::StickyNavArticlesInput {
            is_user_stickies: m[0].to_bool(),
            actor_name: borrow_utf8_rstr(m[1])?,
            actor_path: borrow_utf8_rstr(m[2])?,
            more_from_template: borrow_utf8_rstr(m[3])?,
            community_name: borrow_utf8_rstr(m[4])?,
            app_url: borrow_utf8_rstr(m[5])?,
            trending_template: borrow_utf8_rstr(m[6])?,
            fire_icon_html: borrow_utf8_rstr(m[7])?,
            articles,
        };
        forem_core::ssr::article_show::render_article_sticky_nav_articles(&input)
    };
    Some(ruby.str_new(&html))
}

#[allow(clippy::too_many_arguments)]
fn ssr_render_article_show(
    ruby: &Ruby,
    actions_static_arr: RArray,
    show_static_arr: RArray,
    reaction_cats_flat: RArray,
    dyn_arr: RArray,
    profile_card_arr: RArray,
    profile_fields_flat: RArray,
    tag_pills_flat: RArray,
    collection_val: Value,
    body_notices_flat: RArray,
    discussion_notices_flat: RArray,
    extra_scripts_arr: RArray,
    quickie_subforems_flat: RArray,
) -> Option<RString> {
    // SAFETY: All borrowed Ruby slices live strictly within this block while pure-Rust
    // `forem_core::ssr::article_show::render_article_show` executes.
    let html = unsafe {
        let a_s = actions_static_arr.as_slice();
        let s = show_static_arr.as_slice();
        let d = dyn_arr.as_slice();
        let pc = profile_card_arr.as_slice();
        if a_s.len() != ARTICLE_ACTIONS_STATIC_LEN
            || s.len() != ARTICLE_SHOW_STATIC_LEN
            || d.len() != ARTICLE_SHOW_DYN_LEN
            || pc.len() != PROFILE_CARD_LEN
        {
            return None;
        }

        let abbr_months = borrow_abbr_months(s[50])?;
        let reaction_categories = borrow_reaction_categories(reaction_cats_flat)?;

        let actions = forem_core::ssr::article_show::ArticleActionsInput {
            published: d[11].to_bool(),
            user_signed_in: d[0].to_bool(),
            can_admin_spam: d[27].to_bool(),
            article_path: borrow_utf8_rstr(d[6])?,
            share_url: borrow_utf8_rstr(d[28])?,
            article_title: borrow_utf8_rstr(d[7])?,
            article_description: borrow_utf8_rstr(d[29])?,
            community_name: borrow_utf8_rstr(s[0])?,
            twitter_share_query: borrow_utf8_rstr(d[30])?,
            twitter_hashtag: borrow_utf8_rstr(s[1])?,
            comments_count: extract_i64_val(d[60])?,
            favorite_article_html: borrow_utf8_rstr(d[31])?,
            favorite_dropdown_html: borrow_utf8_rstr(d[32])?,
            reaction_categories,
            heart_plus_icon_html: borrow_utf8_rstr(a_s[0])?,
            heart_plus_active_img_html: borrow_utf8_rstr(a_s[1])?,
            comment_icon_html: borrow_utf8_rstr(a_s[2])?,
            save_icon_html: borrow_utf8_rstr(a_s[3])?,
            save_filled_icon_html: borrow_utf8_rstr(a_s[4])?,
            boost_icon_html: borrow_utf8_rstr(a_s[5])?,
            overflow_icon_html: borrow_utf8_rstr(a_s[6])?,
            copy_icon_html: borrow_utf8_rstr(a_s[7])?,
            label_drawer_button: borrow_utf8_rstr(a_s[8])?,
            label_jump_comments_aria: borrow_utf8_rstr(a_s[9])?,
            label_jump_comments: borrow_utf8_rstr(a_s[10])?,
            label_reading_list_title: borrow_utf8_rstr(a_s[11])?,
            label_reading_list_aria: borrow_utf8_rstr(a_s[12])?,
            label_boost: borrow_utf8_rstr(a_s[13])?,
            label_more_aria: borrow_utf8_rstr(a_s[14])?,
            label_copy_button: borrow_utf8_rstr(a_s[15])?,
            label_copy_text: borrow_utf8_rstr(a_s[16])?,
            label_share_twitter: borrow_utf8_rstr(a_s[17])?,
            label_share_linkedin: borrow_utf8_rstr(a_s[18])?,
            label_share_facebook: borrow_utf8_rstr(a_s[19])?,
            label_share_mastodon: borrow_utf8_rstr(a_s[20])?,
            label_share_link: borrow_utf8_rstr(a_s[21])?,
            label_share_report: borrow_utf8_rstr(a_s[22])?,
        };

        // Header media: d[33] = kind (0=none, 1=iframe, 2=custom_html, 3=cover_img)
        let header_media = match extract_i64_val(d[33])? {
            1 => forem_core::ssr::article_show::ArticleHeaderMedia::IframeVideo {
                src: borrow_utf8_rstr(d[34])?,
                title: borrow_utf8_rstr(d[35])?,
            },
            2 => forem_core::ssr::article_show::ArticleHeaderMedia::CustomVideoHtml(
                borrow_utf8_rstr(d[34])?,
            ),
            3 => forem_core::ssr::article_show::ArticleHeaderMedia::CoverImage {
                url: borrow_utf8_rstr(d[34])?,
                height: borrow_utf8_rstr(d[35])?,
                alt_title: borrow_utf8_rstr(d[36])?,
            },
            _ => forem_core::ssr::article_show::ArticleHeaderMedia::None,
        };

        // Tag pills (stride 2: name, bg_color_hex)
        let tag_chunks = exact_stride_chunks(tag_pills_flat.as_slice(), 2)?;
        let mut tag_pills = Vec::with_capacity(tag_chunks.len());
        for c in tag_chunks {
            tag_pills.push(forem_core::ssr::article_show::ArticleTagPill {
                name: borrow_utf8_rstr(c[0])?,
                bg_color_hex: borrow_utf8_rstr(c[1])?,
            });
        }

        // Optional collection: nil or [link_html, inbetween_title, inbetween_num, inbetween_text, flat_articles(stride 6)]
        let collection = if collection_val.is_nil() {
            None
        } else {
            let ca = RArray::from_value(collection_val)?;
            let cs = ca.as_slice();
            if cs.len() != 5 {
                return None;
            }
            let flat_arr = RArray::from_value(cs[4])?;
            let flat_chunks = exact_stride_chunks(flat_arr.as_slice(), 6)?;
            let mut items = Vec::with_capacity(flat_chunks.len());
            for fc in flat_chunks {
                items.push(forem_core::ssr::article_show::CollectionArticleItem {
                    id: extract_i64_val(fc[0])?,
                    slug: borrow_utf8_rstr(fc[1])?,
                    path: borrow_utf8_rstr(fc[2])?,
                    title: borrow_utf8_rstr(fc[3])?,
                    cover_url: borrow_utf8_rstr(fc[4])?,
                    published_tooltip: borrow_utf8_rstr(fc[5])?,
                });
            }
            Some(forem_core::ssr::article_show::ArticleCollectionInput {
                link_html: borrow_utf8_rstr(cs[0])?,
                inbetween_title: borrow_utf8_rstr(cs[1])?,
                inbetween_num: borrow_utf8_rstr(cs[2])?,
                inbetween_text: borrow_utf8_rstr(cs[3])?,
                articles: items,
            })
        };

        let body_notices = borrow_notices(body_notices_flat)?;
        let discussion_notices = borrow_notices(discussion_notices_flat)?;

        let pf_chunks = exact_stride_chunks(profile_fields_flat.as_slice(), 2)?;
        let mut profile_header_fields = Vec::with_capacity(pf_chunks.len());
        for c in pf_chunks {
            profile_header_fields.push((borrow_utf8_rstr(c[0])?, borrow_utf8_rstr(c[1])?));
        }
        let profile_card = forem_core::ssr::writer::ProfileCardInput {
            is_user: pc[0].to_bool(),
            is_organization: pc[1].to_bool(),
            path: borrow_utf8_rstr(pc[2])?,
            profile_image_90: borrow_utf8_rstr(pc[3])?,
            name: borrow_utf8_rstr(pc[4])?,
            subscription_icon_html: borrow_utf8_rstr(pc[5])?,
            community_leader_icon_html: borrow_utf8_rstr(pc[6])?,
            follow_button_text: borrow_utf8_rstr(pc[7])?,
            follow_data_info_json: borrow_utf8_rstr(pc[8])?,
            follow_aria_label: borrow_utf8_rstr(pc[9])?,
            tag_line: borrow_opt_utf8_rstr(pc[10])?,
            summary_fallback: borrow_utf8_rstr(pc[11])?,
            show_email: pc[12].to_bool(),
            email: borrow_utf8_rstr(pc[13])?,
            location: borrow_opt_utf8_rstr(pc[14])?,
            header_fields: profile_header_fields,
            created_at_sec: extract_opt_i64_val(pc[15])?,
            created_at_offset: i32::try_from(extract_i64_val(pc[16])?).ok()?,
            org_cta_sanitized_html: borrow_opt_utf8_rstr(pc[17])?,
            org_cta_button_text: borrow_opt_utf8_rstr(pc[18])?,
            org_cta_button_url: borrow_opt_utf8_rstr(pc[19])?,
            label_email: borrow_utf8_rstr(pc[20])?,
            label_location: borrow_utf8_rstr(pc[21])?,
            label_joined: borrow_utf8_rstr(pc[22])?,
            fmt_short: borrow_utf8_rstr(pc[23])?,
            fmt_short_with_year: borrow_utf8_rstr(pc[24])?,
            abbr_months: &abbr_months,
        };

        let extra_slice = extra_scripts_arr.as_slice();
        let mut extra_inline_scripts = Vec::with_capacity(extra_slice.len());
        for &sv in extra_slice {
            extra_inline_scripts.push(borrow_utf8_rstr(sv)?);
        }

        let sf_chunks = exact_stride_chunks(quickie_subforems_flat.as_slice(), 3)?;
        let mut quickie_subforems = Vec::with_capacity(sf_chunks.len());
        for c in sf_chunks {
            quickie_subforems.push(forem_core::ssr::article_show::SubforemOption {
                id: extract_i64_val(c[0])?,
                label: borrow_utf8_rstr(c[1])?,
                selected: c[2].to_bool(),
            });
        }

        let bottom_content_mode = match extract_i64_val(d[70])? {
            0 => forem_core::ssr::article_show::BottomContentMode::Skipped,
            1 => forem_core::ssr::article_show::BottomContentMode::Async,
            _ => forem_core::ssr::article_show::BottomContentMode::InlineHtml,
        };

        let input = forem_core::ssr::article_show::ArticleShowInput {
            user_signed_in: d[0].to_bool(),
            internal_navigation: d[1].to_bool(),
            warm_only: d[2].to_bool(),
            current_year: i32::try_from(extract_i64_val(d[3])?).ok()?,
            current_time_str: borrow_utf8_rstr(d[4])?,
            id: extract_i64_val(d[5])?,
            path: borrow_utf8_rstr(d[6])?,
            title: borrow_utf8_rstr(d[7])?,
            slug: borrow_utf8_rstr(d[8])?,
            type_of: borrow_utf8_rstr(d[9])?,
            display_title: borrow_utf8_rstr(d[10])?,
            published: d[11].to_bool(),
            display_title_is_raw_html: d[12].to_bool(),
            title_preamble: borrow_opt_utf8_rstr(d[13])?,
            cached_tag_list: borrow_utf8_rstr(d[14])?,
            cached_tag_list_csv: borrow_utf8_rstr(d[15])?,
            co_author_ids_csv: borrow_utf8_rstr(d[16])?,
            scheduled: d[17].to_bool(),
            current_state_published: d[18].to_bool(),
            unpublished_subtitle: borrow_utf8_rstr(d[19])?,
            unpublished_text: borrow_utf8_rstr(d[20])?,
            unpublished_edit: borrow_utf8_rstr(d[21])?,
            video_progressing: d[22].to_bool(),
            language: borrow_opt_utf8_rstr(d[23])?,
            pinned_article_id: extract_opt_i64_val(d[24])?,
            public_reactions_count: extract_i64_val(d[25])?,
            long_markdown: d[26].to_bool(),
            show_comments: d[37].to_bool(),
            has_recent_comment_activity: d[38].to_bool(),
            any_comments_hidden: d[39].to_bool(),
            hidden_negative_comments: d[40].to_bool(),
            include_bsky_preload: d[41].to_bool(),
            article_animations_script_html: borrow_utf8_rstr(d[42])?,
            top_packs_script_html: borrow_utf8_rstr(d[43])?,
            comment_cue_script_html: borrow_utf8_rstr(d[44])?,
            json_ld_raw: borrow_opt_utf8_rstr(d[45])?,
            canonical_url: borrow_utf8_rstr(d[46])?,
            description_and_tags: borrow_utf8_rstr(d[47])?,
            author_id: extract_i64_val(d[48])?,
            author_cached_name: borrow_utf8_rstr(d[49])?,
            author_username: borrow_utf8_rstr(d[50])?,
            article_owner_username: borrow_utf8_rstr(d[111])?,
            author_name: borrow_utf8_rstr(d[51])?,
            author_profile_image_50: borrow_utf8_rstr(d[52])?,
            author_is_spam: d[53].to_bool(),
            author_subscription_icon_html: borrow_utf8_rstr(d[54])?,
            author_community_leader_icon_html: borrow_utf8_rstr(d[55])?,
            org_name: borrow_opt_utf8_rstr(d[56])?,
            org_path: borrow_opt_utf8_rstr(d[57])?,
            org_profile_image_50: borrow_opt_utf8_rstr(d[58])?,
            published_timestamp_sec: extract_opt_i64_val(d[59])?,
            comments_count: extract_i64_val(d[60])?,
            published_timestamp_offset: i32::try_from(extract_i64_val(d[61])?).ok()?,
            published_display_year: i32::try_from(extract_i64_val(d[62])?).ok()?,
            published_state_template: borrow_utf8_rstr(d[63])?,
            co_authors_html: borrow_opt_utf8_rstr(d[64])?,
            edited_at_sec: extract_opt_i64_val(d[65])?,
            edited_at_offset: i32::try_from(extract_i64_val(d[66])?).ok()?,
            edited_year: i32::try_from(extract_i64_val(d[67])?).ok()?,
            crosspost_host: borrow_opt_utf8_rstr(d[68])?,
            crosspost_url: borrow_opt_utf8_rstr(d[69])?,
            bottom_content_mode,
            crosspost_on_sec: extract_opt_i64_val(d[71])?,
            crosspost_on_offset: i32::try_from(extract_i64_val(d[72])?).ok()?,
            crosspost_on_year: i32::try_from(extract_i64_val(d[73])?).ok()?,
            ai_disclosed: d[74].to_bool(),
            ai_disclosure_description: borrow_utf8_rstr(d[75])?,
            ai_disclosure_label: borrow_utf8_rstr(d[76])?,
            context_note_html: borrow_opt_utf8_rstr(d[77])?,
            article_body_html: borrow_utf8_rstr(d[78])?,
            comment_cue_enabled: d[79].to_bool(),
            comment_cue_message: borrow_utf8_rstr(d[80])?,

            // Static strings from `s[2..50]` + `abbr_months` at `s[50]`
            meta_keywords_article_setting: borrow_utf8_rstr(s[2])?,
            label_actions_aria: borrow_utf8_rstr(s[3])?,
            label_video_progressing: borrow_utf8_rstr(s[4])?,
            pin_path: borrow_utf8_rstr(s[5])?,
            for_org_template: borrow_utf8_rstr(s[6])?,
            edited_template: borrow_utf8_rstr(s[7])?,
            crosspost_text_template: borrow_utf8_rstr(s[8])?,
            crosspost_on_template: borrow_utf8_rstr(s[9])?,
            robot_icon_html: borrow_utf8_rstr(s[10])?,
            fmt_short: borrow_utf8_rstr(s[11])?,
            fmt_short_with_year: borrow_utf8_rstr(s[12])?,
            abbr_months: &abbr_months,
            comment_cue_close_label: borrow_utf8_rstr(s[13])?,
            comments_sort_button_aria: borrow_utf8_rstr(s[14])?,
            comments_sort_expand_svg_html: borrow_utf8_rstr(s[15])?,
            comments_sort_heading: borrow_utf8_rstr(s[16])?,
            comments_sort_checkmark_svg_html: borrow_utf8_rstr(s[17])?,
            comments_sort_top_title: borrow_utf8_rstr(s[18])?,
            comments_sort_top_desc: borrow_utf8_rstr(s[19])?,
            comments_sort_latest_title: borrow_utf8_rstr(s[20])?,
            comments_sort_latest_desc: borrow_utf8_rstr(s[21])?,
            comments_sort_oldest_title: borrow_utf8_rstr(s[22])?,
            comments_sort_oldest_desc: borrow_utf8_rstr(s[23])?,
            comments_subscribe_label: borrow_utf8_rstr(s[24])?,
            discussion_locked_text: borrow_utf8_rstr(s[25])?,
            comment_form_signed_in_scripts_html: borrow_utf8_rstr(s[26])?,
            comment_form_template_preamble: borrow_utf8_rstr(s[27])?,
            comment_form_avatar_src: borrow_utf8_rstr(s[28])?,
            comment_form_placeholder: borrow_utf8_rstr(s[29])?,
            comment_form_aria_label: borrow_utf8_rstr(s[30])?,
            comment_form_tpl_personal: borrow_utf8_rstr(s[31])?,
            comment_form_tpl_moderator: borrow_utf8_rstr(s[32])?,
            comment_form_tpl_settings_path: borrow_utf8_rstr(s[33])?,
            comment_form_tpl_create_subtitle: borrow_utf8_rstr(s[34])?,
            comment_form_tpl_create_desc: borrow_utf8_rstr(s[35])?,
            comment_form_submit: borrow_utf8_rstr(s[36])?,
            comment_form_preview: borrow_utf8_rstr(s[37])?,
            comment_form_cancel: borrow_utf8_rstr(s[38])?,
            visible_signed_in_template: borrow_utf8_rstr(s[39])?,
            visible_signed_in_link_text: borrow_utf8_rstr(s[40])?,
            hidden_comments_template: borrow_utf8_rstr(s[41])?,
            hidden_comments_info_text: borrow_utf8_rstr(s[42])?,
            conduct_aria_label: borrow_utf8_rstr(s[43])?,
            conduct_code_label: borrow_utf8_rstr(s[44])?,
            conduct_report_label: borrow_utf8_rstr(s[45])?,
            label_right_nav_aria: borrow_utf8_rstr(s[46])?,
            quickie_placeholder: borrow_utf8_rstr(s[47])?,
            quickie_aria_label: borrow_utf8_rstr(s[48])?,
            quickie_submit_label: borrow_utf8_rstr(s[49])?,
            tag_path_prefix: borrow_utf8_rstr(s[51])?,
            comments_action: borrow_utf8_rstr(s[52])?,

            // Remaining per-request dynamic slots `d[81..111]`
            bb_body_bottom_url: borrow_opt_utf8_rstr(d[81])?,
            bb_body_bottom_secondary_url: borrow_opt_utf8_rstr(d[82])?,
            bb_post_comments_url: borrow_opt_utf8_rstr(d[83])?,
            bb_post_comments_secondary_url: borrow_opt_utf8_rstr(d[84])?,
            bb_post_sidebar_url: borrow_opt_utf8_rstr(d[85])?,
            bb_post_sidebar_secondary_url: borrow_opt_utf8_rstr(d[86])?,
            bb_post_fixed_bottom_url: borrow_opt_utf8_rstr(d[87])?,
            comments_to_show_count: extract_opt_i64_val(d[88])?,
            comments_order: borrow_utf8_rstr(d[89])?,
            comments_subtitle_template: borrow_utf8_rstr(d[90])?,
            comments_num_text: borrow_utf8_rstr(d[91])?,
            discussion_locked: d[92].to_bool(),
            discussion_lock_reason: borrow_opt_utf8_rstr(d[93])?,
            comment_form_override_html: borrow_opt_utf8_rstr(d[94])?,
            comment_form_has_template_preamble: d[95].to_bool(),
            comment_form_body_markdown: borrow_utf8_rstr(d[96])?,
            comment_form_cancel_path: borrow_utf8_rstr(d[97])?,
            comment_form_admin_only_policy_classes: borrow_opt_utf8_rstr(d[98])?,
            comment_trees_html: borrow_utf8_rstr(d[99])?,
            hide_comments_modal_html: borrow_utf8_rstr(d[100])?,
            view_full_comments_label: borrow_utf8_rstr(d[101])?,
            bottom_content_html: borrow_utf8_rstr(d[102])?,
            actor_brand_bg: borrow_utf8_rstr(d[103])?,
            actor_brand_text: borrow_utf8_rstr(d[104])?,
            sticky_nav_articles_html: borrow_utf8_rstr(d[105])?,
            moderation_modals_html: borrow_utf8_rstr(d[106])?,
            bottom_packs_script_html: borrow_utf8_rstr(d[107])?,
            has_vid: d[108].to_bool(),
            quickie_liquid_html: borrow_opt_utf8_rstr(d[109])?,
            quickie_body_url: borrow_opt_utf8_rstr(d[110])?,

            actions,
            header_media,
            tag_pills,
            collection,
            body_notices,
            discussion_notices,
            profile_card,
            extra_inline_scripts,
            quickie_subforems,
        };

        forem_core::ssr::article_show::render_article_show(&input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_user_meta(ruby: &Ruby, arr: RArray) -> Option<RString> {
    let html = unsafe {
        let a = arr.as_slice();
        if a.len() != USER_META_LEN {
            return None;
        }
        let input = forem_core::ssr::user_profile::UserMetaInput {
            user_url: borrow_utf8_rstr(a[0])?,
            tag_line: borrow_utf8_rstr(a[1])?,
            meta_keywords_default_setting: borrow_utf8_rstr(a[2])?,
            og_title: borrow_utf8_rstr(a[3])?,
            social_image_url: borrow_utf8_rstr(a[4])?,
            community_name: borrow_utf8_rstr(a[5])?,
            site_twitter_handle: borrow_utf8_rstr(a[6])?,
            user_twitter_username: borrow_utf8_rstr(a[7])?,
            has_stories: a[8].to_bool(),
            rss_feed_url: borrow_utf8_rstr(a[9])?,
            rss_title: borrow_utf8_rstr(a[10])?,
            noindex: a[11].to_bool(),
        };
        forem_core::ssr::user_profile::render_user_meta(&input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_user_profile_header(
    ruby: &Ruby,
    static_arr: RArray,
    dyn_arr: RArray,
    social_links_flat: RArray,
    header_fields_flat: RArray,
    badges_flat: RArray,
) -> Option<RString> {
    let html = unsafe {
        let s = static_arr.as_slice();
        let d = dyn_arr.as_slice();
        if s.len() != USER_HEADER_STATIC_LEN || d.len() != USER_HEADER_DYN_LEN {
            return None;
        }
        let abbr_months = borrow_abbr_months(s[10])?;
        let sl_chunks = exact_stride_chunks(social_links_flat.as_slice(), 2)?;
        let mut social_links = Vec::with_capacity(sl_chunks.len());
        for c in sl_chunks {
            social_links.push(forem_core::ssr::user_profile::SocialLinkItem {
                url: borrow_utf8_rstr(c[0])?,
                icon_html: borrow_utf8_rstr(c[1])?,
            });
        }
        let header_fields = borrow_profile_fields(header_fields_flat)?;
        let badges = borrow_badges(badges_flat)?;
        let badge_achievements_count = usize::try_from(extract_i64_val(d[24])?).ok()?;

        let input = forem_core::ssr::user_profile::UserProfileHeaderInput {
            user_id: extract_i64_val(d[0])?,
            username: borrow_utf8_rstr(d[1])?,
            name: borrow_utf8_rstr(d[2])?,
            user_is_spam: d[3].to_bool(),
            user_signed_in: d[4].to_bool(),
            user_trusted: d[5].to_bool(),
            brand_bg: borrow_utf8_rstr(d[6])?,
            profile_image_320: borrow_utf8_rstr(d[7])?,
            follow_data_info_json: borrow_utf8_rstr(d[8])?,
            label_follow: borrow_utf8_rstr(s[0])?,
            overflow_icon_html: borrow_utf8_rstr(s[1])?,
            label_block: borrow_utf8_rstr(d[9])?,
            label_flag: borrow_utf8_rstr(d[10])?,
            label_spam_or_unspam: borrow_utf8_rstr(d[11])?,
            admin_user_path: borrow_utf8_rstr(d[12])?,
            label_view_admin_profile: borrow_utf8_rstr(s[2])?,
            user_url: borrow_utf8_rstr(d[13])?,
            user_json_path: borrow_utf8_rstr(d[14])?,
            subscription_icon_html: borrow_utf8_rstr(d[15])?,
            community_leader_icon_html: borrow_utf8_rstr(d[16])?,
            bio_text: borrow_utf8_rstr(d[17])?,
            location: borrow_opt_utf8_rstr(d[18])?,
            location_icon_html: borrow_utf8_rstr(s[3])?,
            cake_icon_html: borrow_utf8_rstr(s[4])?,
            joined_template: borrow_utf8_rstr(s[5])?,
            created_at_sec: extract_i64_val(d[19])?,
            created_at_offset: i32::try_from(extract_i64_val(d[20])?).ok()?,
            fmt_short: borrow_utf8_rstr(s[8])?,
            fmt_short_with_year: borrow_utf8_rstr(s[9])?,
            abbr_months: &abbr_months,
            display_email_on_profile: d[21].to_bool(),
            email: borrow_utf8_rstr(d[22])?,
            email_icon_html: borrow_utf8_rstr(s[6])?,
            website_url: borrow_opt_utf8_rstr(d[23])?,
            external_link_icon_html: borrow_utf8_rstr(s[7])?,
            social_links,
            header_fields,
            metadata_override_html: borrow_opt_utf8_rstr(d[27])?,
            badge_achievements_count,
            badges,
            badge_close_icon_html: borrow_utf8_rstr(s[11])?,
            label_badges_heading: "",
            label_badges_all: borrow_utf8_rstr(d[25])?,
            label_more_info: borrow_utf8_rstr(d[26])?,
        };
        forem_core::ssr::user_profile::render_user_profile_header(&input)?
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_user_sidebar_additional(
    ruby: &Ruby,
    static_arr: RArray,
    badge_count: usize,
    badges_flat: RArray,
    orgs_flat: RArray,
    repos_flat: RArray,
) -> Option<RString> {
    let html = unsafe {
        let s = static_arr.as_slice();
        if s.len() != USER_SIDEBAR_ADDITIONAL_STATIC_LEN {
            return None;
        }
        let badges = borrow_badges(badges_flat)?;
        let org_chunks = exact_stride_chunks(orgs_flat.as_slice(), 3)?;
        let mut member_orgs = Vec::with_capacity(org_chunks.len());
        for c in org_chunks {
            member_orgs.push(forem_core::ssr::user_profile::MemberOrgItem {
                slug: borrow_utf8_rstr(c[0])?,
                name: borrow_utf8_rstr(c[1])?,
                profile_image_90: borrow_utf8_rstr(c[2])?,
            });
        }
        let repo_chunks = exact_stride_chunks(repos_flat.as_slice(), 7)?;
        let mut repos = Vec::with_capacity(repo_chunks.len());
        for c in repo_chunks {
            repos.push(forem_core::ssr::user_profile::GithubRepoItem {
                url: borrow_utf8_rstr(c[0])?,
                name: borrow_utf8_rstr(c[1])?,
                description: borrow_opt_utf8_rstr(c[2])?,
                fork: c[3].to_bool(),
                language: borrow_opt_utf8_rstr(c[4])?,
                stargazers_count: extract_i64_val(c[5])?,
                stars_label: borrow_utf8_rstr(c[6])?,
            });
        }
        let input = forem_core::ssr::user_profile::UserSidebarAdditionalInput {
            badge_achievements_count: badge_count,
            badges,
            badge_close_icon_html: borrow_utf8_rstr(s[0])?,
            label_badges_heading: borrow_utf8_rstr(s[1])?,
            label_badges_all: borrow_utf8_rstr(s[2])?,
            member_orgs,
            label_orgs_heading: borrow_utf8_rstr(s[3])?,
            repos,
            label_github_heading: borrow_utf8_rstr(s[4])?,
            label_github_fork: borrow_utf8_rstr(s[5])?,
        };
        forem_core::ssr::user_profile::render_user_sidebar_additional(&input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_user_sidebar_profile_details(ruby: &Ruby, fields_flat: RArray) -> Option<RString> {
    let html = unsafe {
        let fields = borrow_profile_fields(fields_flat)?;
        forem_core::ssr::user_profile::render_user_sidebar_profile_details(&fields)?
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_user_sidebar_stats(ruby: &Ruby, arr: RArray) -> Option<RString> {
    let html = unsafe {
        let a = arr.as_slice();
        if a.len() != USER_SIDEBAR_STATS_LEN {
            return None;
        }
        let input = forem_core::ssr::user_profile::UserSidebarStatsInput {
            post_icon_html: borrow_utf8_rstr(a[0])?,
            post_text: borrow_utf8_rstr(a[1])?,
            comment_icon_html: borrow_utf8_rstr(a[2])?,
            comment_text: borrow_utf8_rstr(a[3])?,
            tag_icon_html: borrow_utf8_rstr(a[4])?,
            tag_text: borrow_utf8_rstr(a[5])?,
        };
        forem_core::ssr::user_profile::render_user_sidebar_stats(&input)
    };
    Some(ruby.str_new(&html))
}

fn ssr_render_user_profile_page(ruby: &Ruby, arr: RArray) -> Option<RString> {
    let html = unsafe {
        let a = arr.as_slice();
        if a.len() != USER_PROFILE_PAGE_LEN {
            return None;
        }
        let input = forem_core::ssr::user_profile::UserProfilePageInput {
            internal_navigation: a[0].to_bool(),
            user_signed_in: a[1].to_bool(),
            json_ld_raw: borrow_opt_utf8_rstr(a[2])?,
            header_html: borrow_utf8_rstr(a[3])?,
            data_params_json: borrow_utf8_rstr(a[4])?,
            list_of: borrow_utf8_rstr(a[5])?,
            feed_timeframe: borrow_utf8_rstr(a[6])?,
            sidebar_additional_html: borrow_utf8_rstr(a[7])?,
            sidebar_profile_details_html: borrow_utf8_rstr(a[8])?,
            sidebar_stats_html: borrow_utf8_rstr(a[9])?,
            main_feed_html: borrow_utf8_rstr(a[10])?,
            label_loading: borrow_utf8_rstr(a[11])?,
            scripts_html: borrow_utf8_rstr(a[12])?,
        };
        forem_core::ssr::user_profile::render_user_profile_page(&input)
    };
    Some(ruby.str_new(&html))
}

pub(crate) fn register(native_mod: RModule) -> Result<(), magnus::Error> {
    native_mod
        .define_singleton_method("ssr_render_billboard", function!(ssr_render_billboard, 2))?;
    native_mod.define_singleton_method(
        "ssr_render_application_layout",
        function!(ssr_render_application_layout, 2),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_article_page_meta",
        function!(ssr_render_article_page_meta, 1),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_article_actions",
        function!(ssr_render_article_actions, 3),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_article_sticky_nav_articles",
        function!(ssr_render_article_sticky_nav_articles, 2),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_article_show",
        function!(ssr_render_article_show, 12),
    )?;
    native_mod
        .define_singleton_method("ssr_render_user_meta", function!(ssr_render_user_meta, 1))?;
    native_mod.define_singleton_method(
        "ssr_render_user_profile_header",
        function!(ssr_render_user_profile_header, 5),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_user_sidebar_additional",
        function!(ssr_render_user_sidebar_additional, 5),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_user_sidebar_profile_details",
        function!(ssr_render_user_sidebar_profile_details, 1),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_user_sidebar_stats",
        function!(ssr_render_user_sidebar_stats, 1),
    )?;
    native_mod.define_singleton_method(
        "ssr_render_user_profile_page",
        function!(ssr_render_user_profile_page, 1),
    )?;
    Ok(())
}
