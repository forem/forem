# Unified Rails view helpers delegating hot SSR templates (`layouts/application`,
# `shared/_billboard`, `articles/show`, `articles/_actions`, `articles/_sticky_nav`,
# `users/show`, `users/_sidebar`) to the pure-Rust `forem_core::ssr` engine via
# `ForemNative`.
#
# Invariant SVG icons and per-locale i18n label tuples are cached in process-wide
# `Concurrent::Map`s keyed by `(I18n.locale, InlineSvg RNG source_location)`, while
# mutable Settings, FeatureFlags, and per-request state are read dynamically so admin
# updates and test mutations take effect immediately.
#
# rubocop:disable Metrics/BlockLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity, Rails/HelperInstanceVariable, Rails/OutputSafety
module ForemSsrHelper
  class RenderError < StandardError; end

  SVG_AND_I18N_CACHE = Concurrent::Map.new
  USER_CONFIG_CACHE = Concurrent::Map.new
  MAX_SSR_CACHE_ENTRIES = 64

  DATE_PLACEHOLDER = "__FOREM_DATE__".freeze
  ORG_PLACEHOLDER = "__FOREM_ORG__".freeze
  URL_PLACEHOLDER = "__FOREM_URL__".freeze
  ON_PLACEHOLDER = "__FOREM_ON__".freeze
  NUM_PLACEHOLDER = "__FOREM_NUM__".freeze
  ACTOR_PLACEHOLDER = "__FOREM_ACTOR__".freeze
  APP_PLACEHOLDER = "__FOREM_APP__".freeze
  SIGN_IN_PLACEHOLDER = "__FOREM_SIGN_IN__".freeze
  INFO_PLACEHOLDER = "__FOREM_INFO__".freeze

  private_constant :SVG_AND_I18N_CACHE, :USER_CONFIG_CACHE, :MAX_SSR_CACHE_ENTRIES,
                   :DATE_PLACEHOLDER, :ORG_PLACEHOLDER, :URL_PLACEHOLDER, :ON_PLACEHOLDER,
                   :NUM_PLACEHOLDER, :ACTOR_PLACEHOLDER, :APP_PLACEHOLDER,
                   :SIGN_IN_PLACEHOLDER, :INFO_PLACEHOLDER

  # Renders `app/views/shared/_billboard.html.erb` + `shared/_billboard_header.html.erb`.
  def render_native_billboard(billboard, data_context_type:, hidden_by_default:,
                              viewer_country: nil, anonymous_tracking_allowed: false)
    processed_html_final = billboard.processed_html_final.to_s
    body_html = billboard_body_html(billboard, processed_html_final).to_s

    min_processed = billboard.minimized_processed_html.presence&.to_s
    min_body = if billboard.special_behavior == "persistent" && min_processed
                 billboard_body_html(billboard, min_processed).to_s
               end

    embedded_placement = Billboard::EMBEDDED_PLACEMENTS.include?(billboard.placement_area)
    load_org = !embedded_placement &&
      billboard.template != "plain" &&
      billboard.organization_id? &&
      billboard.custom_display_label.blank? &&
      (billboard.type_of == "community" || billboard.type_of == "external")
    org = load_org ? billboard.organization : nil
    org_path = org&.path&.to_s
    org_name = org&.name&.to_s
    org_img = org&.profile_image_url_for(length: 64)&.to_s

    static_ctx = ssr_billboard_static_context(has_survey: processed_html_final.include?("ltag-survey"))
    input = [
      billboard.id&.to_i,
      billboard.placement_area.to_s,
      embedded_placement,
      billboard.template.to_s,
      billboard.color&.to_s,
      billboard.type_of.to_s,
      billboard.special_behavior&.to_s,
      billboard.dismissal_sku&.to_s,
      billboard.browser_context&.to_s,
      billboard.custom_display_label&.to_s,
      billboard.page_id&.to_i,
      @article&.id&.to_i,
      data_context_type.to_s,
      hidden_by_default ? true : false,
      viewer_country&.to_s,
      anonymous_tracking_allowed ? true : false,
      user_signed_in?,
      org_path,
      org_name,
      org_img,
      processed_html_final,
      body_html,
      min_processed,
      min_body,
    ]

    ssr_call_required!(:ssr_render_billboard, static_ctx, input)
  end

  # Renders `app/views/layouts/application.html.erb` and its shell partials.
  def render_native_application_layout(title_html:, page_meta_html:, audio_html:, body_content_html:,
                                       main_side_bar_html:, nav_menu_html:,
                                       footer_and_signup_modal_html:, subforem_selection_modal_html:)
    internal_nav = internal_navigation?
    signed_in = user_signed_in?
    embedded = embedded_view?
    subforem_id = RequestStore.store[:subforem_id]
    custom_org = request.env["forem.custom_domain_org"]

    # Also needed on internal navigations: InstantClick swaps in `#page-content`,
    # and baseTracking.js reads the viewable from it.
    viewable = resolve_layout_viewable_for_tracking
    @viewable_for_tracking = viewable

    now = Time.current
    user_config_html = if !internal_nav && signed_in
                         ssr_cached_user_config_html
                       else
                         ""
                       end

    darker_color = if !internal_nav && !embedded && signed_in
                     if RequestStore.store[:edge_caching_in_place]
                       Settings::UserExperience.primary_brand_color_hex.to_s
                     else
                       current_user.decorate.darker_color.to_s
                     end
                   else
                     ""
                   end

    root_subforem_policy = !internal_nav && !embedded && signed_in ? ArticlePolicy.is_root_subforem? : false
    create_post_classes = if !internal_nav && !embedded && signed_in && !root_subforem_policy
                            ApplicationPolicy.dom_classes_for(record: Article, query: :create?).to_s
                          else
                            ""
                          end

    render_bottom = !internal_nav && (subforem_id.present? || custom_org.present?)
    custom_redirect_url, default_url_comp = if render_bottom
                                              ssr_bottom_scripts_urls(custom_org)
                                            else
                                              [nil, nil]
                                            end

    static_ctx = ssr_layout_static_context(internal_nav: internal_nav)
    req = [
      internal_nav,
      signed_in,
      embedded,
      signed_in && (current_page?(root_path) || @home_page) ? true : false,
      params[:feed_type].to_s,
      controller_name.to_s,
      @story_show ? true : false,
      @article.present?,
      @editor_context ? true : false,
      is_root_subforem?,
      root_subforem_policy,
      !embedded && Subforem.cached_discoverable_ids.size > 1,
      subforem_id.present? ? subforem_id.to_i : nil,
      internal_nav ? "" : enabled_global_feature_flags.to_s,
      internal_nav ? "" : now.to_s,
      internal_nav ? 0 : now.to_i,
      title_html.to_s,
      page_meta_html.to_s,
      audio_html.to_s,
      body_content_html.to_s,
      view_class.to_s,
      current_page.to_s,
      flash[:global_notice] ? ERB::Util.h(flash[:global_notice]).to_s : nil,
      viewable&.id&.to_i,
      viewable&.class&.name&.to_s,
      !embedded && @hero_html && @hero_billboard.blank? ? @hero_area.name.to_s : nil,
      !embedded && @hero_html && @hero_billboard.blank? ? @hero_html.to_s : nil,
      i18n_translations_data_attribute.to_s,
      user_config_html,
      main_side_bar_html.to_s,
      nav_menu_html.to_s,
      footer_and_signup_modal_html.to_s,
      subforem_selection_modal_html.to_s,
      darker_color,
      create_post_classes,
      internal_nav || embedded ? "" : header_link(root_path).to_s,
      internal_nav || embedded ? "" : header_link(search_path).to_s,
      internal_nav || embedded || !signed_in ? "" : header_link(new_path).to_s,
      internal_nav || embedded || !signed_in ? "" : header_link(mod_path).to_s,
      internal_nav || embedded || !signed_in ? "" : header_link(manage_subforem_path).to_s,
      internal_nav || embedded || !signed_in ? "" : header_link(notifications_path).to_s,
      internal_nav || embedded || signed_in ? "" : header_sign_up_link(sign_up_path(signup_subforem: subforem_id)).to_s,
      if internal_nav || embedded || signed_in
        ""
      else
        header_sign_up_link(sign_up_path(state: "new-user",
                                         signup_subforem: subforem_id)).to_s
      end,
      custom_org&.bg_color_hex.presence&.to_s,
      custom_org&.text_color_hex.presence&.to_s,
      custom_org&.bg_color_hex.present? ? org_accent_on_white(custom_org.bg_color_hex).to_s : nil,
      render_bottom ? true : false,
      custom_redirect_url,
      default_url_comp,
    ]

    ssr_call_required!(:ssr_render_application_layout, static_ctx, req)
  end

  # Renders `content_for :page_meta` for `app/views/articles/show.html.erb`.
  def render_native_article_page_meta(article, user)
    published = article.published ? true : false
    args = [
      article.id.to_i,
      article.processed_canonical_url.to_s,
      article.description_and_tags.to_s,
      article.cached_tag_list.to_s,
      Settings::General.meta_keywords[:article].to_s,
      article_url(article).to_s,
      article.title_for_metadata.to_s,
      (article.description || t("views.articles.meta.description")).to_s,
      community_name.to_s,
      Settings::General.social_media_handles["twitter"].to_s,
      user.twitter_username.to_s,
      user.author_trust_score.to_s,
      published,
      published ? article_social_image_url(article).to_s : "",
      article.skip_indexing?,
    ]
    ssr_call_required!(:ssr_render_article_page_meta, args)
  end

  # Renders `app/views/articles/_actions.html.erb`.
  def render_native_article_actions(article, comments_count:)
    published = article.published?
    signed_in = user_signed_in?
    share_url = ""
    twitter_query = ""
    can_admin_spam = false
    fav_article_html = ""
    fav_dropdown_html = ""

    if published
      share_url = article_url(article).to_s
      author_handle = article.user.twitter_username ? "@#{article.user.twitter_username}" : article.user.name
      twitter_query = t("views.actions.share.twitter.query", article: article.title.strip, author: author_handle).to_s
      if FeatureFlag.enabled?(:community_favorites)
        fav_article_html = favorite_control_tag(article).to_s
        fav_dropdown_html = signed_in ? favorite_control_tag(article, variant: :dropdown).to_s : ""
      end
    elsif signed_in
      article_policy = policy(article.respond_to?(:object) ? article.object : article)
      can_admin_spam = article_policy.admin_mark_as_spam? || article_policy.admin_unmark_as_spam?
    end

    static_ctx = ssr_article_actions_static_context
    reaction_cats = ssr_reaction_categories_flat
    dyn = [
      published,
      signed_in,
      can_admin_spam,
      article.path.to_s,
      share_url,
      article.title.to_s,
      article.description.to_s,
      community_name.to_s,
      twitter_query,
      Settings::General.twitter_hashtag.to_s,
      comments_count.to_i,
      fav_article_html,
      fav_dropdown_html,
    ]

    ssr_call_required!(:ssr_render_article_actions, static_ctx, reaction_cats, dyn)
  end

  # Renders the cached More-from / Trending card inside `app/views/articles/_sticky_nav.html.erb`.
  def render_native_sticky_nav_articles(article, actor)
    user_stickies = Articles::GetUserStickies.call(article, actor)
    if user_stickies.present?
      is_user = true
      list = user_stickies
    else
      sticky_articles = Articles::SuggestStickies.call(article)
      return "".html_safe if sticky_articles.blank?

      is_user = false
      list = sticky_articles
    end

    icons = ssr_cached_sticky_nav_i18n
    meta = [
      is_user,
      actor.name.to_s,
      actor.path.to_s,
      icons[:more_from],
      community_name.to_s,
      app_url.to_s,
      icons[:trending],
      icons[:fire_icon],
    ]
    items_flat = []
    list.each do |item|
      items_flat.push(
        item.path.to_s,
        item.title.to_s,
        item.decorate.cached_tag_list_array.map(&:to_s),
        is_user ? "" : item.cached_user.name.to_s,
        is_user ? "" : item.cached_user.profile_image_url_for(length: 90).to_s,
      )
    end
    ssr_call_required!(:ssr_render_article_sticky_nav_articles, meta, items_flat)
  end

  # Renders the entire non-fullscreen `app/views/articles/show.html.erb` view.
  def render_native_article_show(body_notices:, discussion_notices:, comment_trees_html:,
                                 sticky_nav_articles_html:, bottom_content_mode:,
                                 bottom_content_html:, moderation_modals_html:,
                                 hide_comments_modal_html:, video_player_html: nil,
                                 comment_form_override_html: nil, quickie_liquid_html: nil)
    article = @article
    user = @user
    org = @organization
    signed_in = user_signed_in?
    internal_nav = internal_navigation?
    published = article.published?
    now = Time.current

    share_url = ""
    twitter_query = ""
    can_admin_spam = false
    fav_article_html = ""
    fav_dropdown_html = ""
    if published
      share_url = article_url(article).to_s
      author_handle = article.user.twitter_username ? "@#{article.user.twitter_username}" : article.user.name
      twitter_query = t("views.actions.share.twitter.query", article: article.title.strip, author: author_handle).to_s
      if FeatureFlag.enabled?(:community_favorites)
        fav_article_html = favorite_control_tag(article).to_s
        fav_dropdown_html = signed_in ? favorite_control_tag(article, variant: :dropdown).to_s : ""
      end
    elsif signed_in
      article_policy = policy(article.respond_to?(:object) ? article.object : article)
      can_admin_spam = article_policy.admin_mark_as_spam? || article_policy.admin_unmark_as_spam?
    end

    processed_html = article.processed_html.to_s
    article_body_html = article.processed_html_final.to_s
    include_bsky = processed_html.include?("https://embed.bsky.app/static/embed.js")
    anim_script = if processed_html.include?("data-animated")
                    javascript_include_tag("articleAnimations",
                                           defer: true).to_s
                  else
                    ""
                  end
    comment_cue_enabled = FeatureFlag.enabled?(:comment_cue_popup) && !CommentPolicy.limit_comment_creation_to_admins?
    comment_cue_script = comment_cue_enabled ? javascript_include_tag("commentCuePopup", defer: true).to_s : ""

    packs = ssr_cached_article_pack_scripts
    top_packs_script = signed_in ? packs[:top_signed_in] : packs[:top_signed_out]
    bottom_packs_script = if signed_in && FeatureFlag.enabled?(:community_favorites)
                            packs[:bottom_favorites]
                          else
                            packs[:bottom_default]
                          end

    json_ld_raw = !internal_nav && !signed_in ? structured_data_json(@article_json_ld).to_s : nil

    header_kind, hm_arg1, hm_arg2, hm_arg3 = ssr_article_header_media(article, video_player_html)

    tag_pills_flat = []
    if article.type_of == "full_post"
      preload_tag_colors([article])
      primary_hex = Settings::UserExperience.primary_brand_color_hex.to_s
      article.cached_tag_list_array.each do |tag_name|
        colors = preloaded_tag_colors[tag_name] || tag_colors(tag_name)
        bg_hex = colors[:background].presence || primary_hex
        tag_pills_flat.push(tag_name.to_s, bg_hex.to_s)
      end
    end

    collection_arr = ssr_pack_collection(@collection, @collection_articles)
    body_notices_flat = ssr_pack_notices(body_notices)
    discussion_notices_flat = ssr_pack_notices(discussion_notices)

    pub_ts = article.published_timestamp.presence
    pub_time = if pub_ts
                 article.displayable_published_at&.in_time_zone || Time.zone.parse(pub_ts.to_s)
               end
    pub_sec = pub_time&.tv_sec
    pub_offset = pub_time ? pub_time.utc_offset : 0
    pub_display_year = pub_ts ? article.displayable_published_at.year : now.year
    current_state = article.current_state
    current_state_published = current_state.published?
    outline = if FeatureFlag.enabled?(:article_outline) && current_state_published && article.type_of == "full_post"
                ssr_article_outline(article_body_html)
              end
    top_packs_script += packs[:outline] if outline

    edited = should_show_updated_on?(article)
    ed_at = edited ? article.edited_at : nil

    crossposted = should_show_crossposted_on?(article)
    cp_url = crossposted ? (article.canonical_url || article.feed_source_url).to_s : nil
    cp_host = crossposted ? get_host_without_www(cp_url).to_s : nil
    cp_on_time = crossposted && article.crossposted_at ? (article.originally_published_at || article.published_at) : nil

    long_md = article.long_markdown?
    bb_body_bottom = if long_md && !article.billboard_location_hidden?(:post_body_bottom)
                       billboard_async_path(
                         :post_body_bottom, article: article
                       ).to_s
                     end
    bb_body_bottom_sec = if long_md && !article.billboard_location_hidden?(:post_body_bottom_secondary)
                           billboard_async_path(
                             :post_body_bottom_secondary, article: article
                           ).to_s
                         end
    bb_post_comments = unless article.billboard_location_hidden?(:post_comments)
                         billboard_async_path(:post_comments,
                                              article: article).to_s
                       end
    bb_post_comments_sec = unless article.billboard_location_hidden?(:post_comments_secondary)
                             billboard_async_path(
                               :post_comments_secondary, article: article
                             ).to_s
                           end
    bb_post_sidebar = unless article.billboard_location_hidden?(:post_sidebar)
                        billboard_async_path(:post_sidebar,
                                             article: article).to_s
                      end
    bb_post_sidebar_sec = unless article.billboard_location_hidden?(:post_sidebar_secondary)
                            billboard_async_path(
                              :post_sidebar_secondary, article: article
                            ).to_s
                          end
    bb_post_fixed = unless article.billboard_location_hidden?(:post_fixed_bottom)
                      billboard_async_path(:post_fixed_bottom,
                                           article: article).to_s
                    end

    actor = article.organization || article.user
    actor_colors = @actor_colors || user_colors(actor)
    profile_card_arr, profile_fields_flat = ssr_pack_profile_card(actor)

    extra_scripts = ssr_collect_article_liquid_scripts(processed_html)
    quickie_body_url = nil
    quickie_subforems_flat = []
    if signed_in
      if quickie_liquid_html
        quickie_body_url = published ? share_url : article_url(article).to_s
      end
      if !ENV["DISABLE_MAIN_SIDE_BAR"] && Subforem.cached_postable_array.any?
        cur_sf = RequestStore.store[:subforem_id]
        Subforem.cached_postable_array.each do |arr|
          quickie_subforems_flat.push(arr.first.to_i, arr.second.to_s, cur_sf == arr.first)
        end
      end
    end

    display_title_val = article.type_of == "status" ? article.title_finalized : article.title
    comments_order = @comments_order.to_s
    comments_count = @comments_count.to_i
    comments_limit = @comments_to_show_count&.to_i
    admin_only_comments = @comment.new_record? && CommentPolicy.limit_comment_creation_to_admins?
    policy_classes = if admin_only_comments
                       ApplicationPolicy.dom_classes_for(record: Comment,
                                                         query: :create?).to_s
                     end

    dyn = [
      signed_in,                                                                     # 0
      internal_nav,                                                                  # 1
      @warm_only ? true : false,                                                     # 2
      now.year,                                                                      # 3
      now.to_s,                                                                      # 4
      article.id.to_i,                                                               # 5
      article.path.to_s,                                                             # 6
      article.title.to_s,                                                            # 7
      article.slug.to_s,                                                             # 8
      article.type_of.to_s,                                                          # 9
      display_title_val.to_s,                                                        # 10
      published,                                                                     # 11
      article.type_of == "status" && display_title_val.html_safe?, # 12
      article.search_optimized_title_preamble.presence&.to_s,                        # 13
      article.cached_tag_list.to_s,                                                  # 14
      article.cached_tag_list_array.join(","),                                       # 15
      article.co_author_ids.join(","),                                               # 16
      article.scheduled?, # 17
      current_state_published, # 18
      current_state_published ? "" : t("views.articles.#{current_state}.subtitle").to_s, # 19
      current_state_published ? "" : t("views.articles.#{current_state}.text").to_s,     # 20
      current_state_published ? "" : t("views.articles.#{current_state}.edit").to_s,     # 21
      article.video_state == "PROGRESSING",                                          # 22
      article.language? ? article.language.to_s : nil,                               # 23
      @pinned_article_id&.to_i,                                                      # 24
      article.public_reactions_count.to_i,                                           # 25
      long_md,                                                                       # 26
      can_admin_spam,                                                                # 27
      share_url,                                                                     # 28
      article.description.to_s,                                                      # 29
      twitter_query,                                                                 # 30
      fav_article_html,                                                              # 31
      fav_dropdown_html,                                                             # 32
      header_kind,                                                                   # 33
      hm_arg1,                                                                       # 34
      hm_arg2,                                                                       # 35
      hm_arg3,                                                                       # 36
      article.show_comments ? true : false,                                          # 37
      article.has_recent_comment_activity?, # 38
      article.any_comments_hidden ? true : false, # 39
      article.show_comments ? any_hidden_negative_comments?(article) : false, # 40
      include_bsky ? true : false,                                                   # 41
      anim_script,                                                                   # 42
      top_packs_script,                                                              # 43
      comment_cue_script,                                                            # 44
      json_ld_raw,                                                                   # 45
      internal_nav ? article.processed_canonical_url.to_s : "",                      # 46
      internal_nav ? article.description_and_tags.to_s : "",                         # 47
      article.user_id.to_i,                                                          # 48
      article.cached_user_name.to_s,                                                 # 49
      user.username.to_s,                                                            # 50
      user.name.to_s,                                                                # 51
      user.profile_image_url_for(length: 50).to_s,                                   # 52
      if defined?(@user_is_spam)
        @user_is_spam
      else
        user.spam?
      end, # 53
      subscription_icon(user).to_s,                                                  # 54
      community_leader_icon(user).to_s,                                              # 55
      org&.name&.to_s,                                                               # 56
      org&.path&.to_s,                                                               # 57
      org&.profile_image_url_for(length: 50)&.to_s,                                  # 58
      pub_sec,                                                                       # 59
      comments_count,                                                                # 60
      pub_offset,                                                                    # 61
      pub_display_year,                                                              # 62
      pub_sec ? t("views.articles.#{current_state}_html", date: DATE_PLACEHOLDER).to_s : "", # 63
      if article.co_author_ids.present?
        t("views.articles.co_authors_html", names: article.co_author_name_and_path).to_s
      end, # 64
      ed_at&.tv_sec,                                                                 # 65
      ed_at ? ed_at.utc_offset : 0,                                                  # 66
      ed_at ? ed_at.year : now.year,                                                 # 67
      cp_host,                                                                       # 68
      cp_url,                                                                        # 69
      bottom_content_mode,                                                           # 70
      cp_on_time&.tv_sec,                                                            # 71
      cp_on_time ? cp_on_time.utc_offset : 0,                                        # 72
      cp_on_time ? cp_on_time.year : now.year,                                       # 73
      article.ai_disclosed?, # 74
      if article.ai_disclosed?
        t("views.articles.ai_disclosure.#{article.ai_disclosure_level}_description").to_s
      else
        ""
      end, # 75
      article.ai_disclosed? ? article.ai_disclosure_label.to_s : "",                 # 76
      @context_note&.processed_html&.to_s,                                           # 77
      article_body_html,                                                             # 78
      comment_cue_enabled ? true : false,                                            # 79
      comment_cue_enabled ? comment_cue_message(comments_count).to_s : "",           # 80
      bb_body_bottom,                                                                # 81
      bb_body_bottom_sec,                                                            # 82
      bb_post_comments,                                                              # 83
      bb_post_comments_sec,                                                          # 84
      bb_post_sidebar,                                                               # 85
      bb_post_sidebar_sec,                                                           # 86
      bb_post_fixed,                                                                 # 87
      comments_limit,                                                                # 88
      comments_order,                                                                # 89
      if article.show_comments
        t("views.articles.comments.subtitle.#{comments_order}_html", num: NUM_PLACEHOLDER).to_s
      else
        ""
      end, # 90
      article.show_comments ? t("views.articles.comments.num", num: comments_count).to_s : "", # 91
      @discussion_lock ? true : false,                                               # 92
      @discussion_lock&.reason&.to_s,                                                # 93
      comment_form_override_html&.to_s,                                              # 94
      article.comment_template.present? && @comment.new_record?, # 95
      @comment.body_markdown.to_s,                                                   # 96
      @comment.path.to_s,                                                            # 97
      policy_classes,                                                                # 98
      comment_trees_html.to_s,                                                       # 99
      hide_comments_modal_html.to_s,                                                 # 100
      if comments_limit && comments_count > comments_limit
        t("views.comments.parent.view_full", count: comments_count).to_s
      else
        ""
      end, # 101
      bottom_content_html.to_s,                                                      # 102
      [actor_colors[:bg].to_s, actor_colors[:text].to_s].min,                        # 103
      actor_colors[:text].to_s,                                                      # 104
      sticky_nav_articles_html.to_s,                                                 # 105
      moderation_modals_html.to_s,                                                   # 106
      bottom_packs_script,                                                           # 107
      has_vid?(article), # 108
      quickie_liquid_html&.to_s,                                                     # 109
      quickie_body_url,                                                              # 110
      article.username.to_s,                                                         # 111
    ]

    html = ssr_call_required!(
      :ssr_render_article_show,
      ssr_article_actions_static_context,
      ssr_article_show_static_context,
      ssr_reaction_categories_flat,
      dyn,
      profile_card_arr,
      profile_fields_flat,
      tag_pills_flat,
      collection_arr,
      body_notices_flat,
      discussion_notices_flat,
      extra_scripts,
      quickie_subforems_flat,
    )
    # The native renderer has no slot between body notices and the article body.
    if outline && (offset = html.index(/<div\b[^>]*\sid="article-body"/))
      html.insert(offset, outline)
    end
    html
  end

  # Renders `content_for :page_meta` for `app/views/users/show.html.erb`.
  def render_native_user_meta(user, has_stories:, noindex:)
    url = user_url(user).to_s
    social_img = user_social_image_url(user).to_s
    og_title = t("views.users.meta.og.title", user: user.name, community: community_name).to_s
    args = [
      url,
      user.tag_line.to_s,
      Settings::General.meta_keywords[:default].to_s,
      og_title,
      social_img,
      community_name.to_s,
      Settings::General.social_media_handles["twitter"].to_s,
      user.twitter_username.to_s,
      has_stories ? true : false,
      has_stories ? app_url("/feed/#{user.username}").to_s : "",
      has_stories ? t("views.stories.meta.rss", name: community_name).to_s : "",
      noindex ? true : false,
    ]
    ssr_call_required!(:ssr_render_user_meta, args)
  end

  # Renders the cached `user-profile-header-area` block in `app/views/users/show.html.erb`.
  def render_native_user_profile_header(user, profile, grouped_badges:)
    user_is_spam = if defined?(@user_is_spam)
                     @user_is_spam
                   else
                     user.spam?
                   end
    signed_in = user_signed_in?
    colors = user_colors(user)
    smallest_hex = [colors[:bg].to_s, colors[:text].to_s].min

    social_links_flat = []
    social_authentication_links_for(user).each do |provider_name, url|
      social_links_flat.push(
        url.to_s,
        crayons_icon_tag(provider_name, class: "shrink-0", title: t("views.users.social", service: provider_name)).to_s,
      )
    end

    header_fields_flat = []
    if (header_fields = profile.ui_attributes_for(area: :header)).present?
      header_fields.sort.each do |title, value|
        header_fields_flat.push(
          t("views.users.profile_fields.#{title.downcase}", default: title.titleize).to_s,
          value.to_s,
        )
      end
    end

    badge_count = user.badge_achievements_count.to_i
    badges_flat = badge_count >= 7 ? ssr_pack_badges(user, grouped_badges) : []
    website_url = user.profile&.website_url.presence&.to_s

    u_ca = user.created_at
    static_ctx = ssr_user_header_static_context
    dyn = [
      user.id.to_i,
      user.username.to_s,
      user.name.to_s,
      user_is_spam,
      signed_in,
      website_url.present? && user.trusted?,
      smallest_hex,
      user.profile_image_url_for(length: 320).to_s,
      DataInfo.to_json(object: user).to_s,
      signed_in ? t("views.users.block", user: user.username).to_s : "",
      signed_in ? t("views.users.flag", user: user.username).to_s : "",
      if signed_in
        t("views.users.#{user_is_spam ? 'unspam' : 'spam'}", user: user.username).to_s
      else
        ""
      end,
      signed_in ? admin_user_path(user).to_s : "",
      user_url(user).to_s,
      user_path(user, format: "json").to_s,
      subscription_icon(user).to_s,
      community_leader_icon(user).to_s,
      (user.tag_line.presence || t("views.users.empty")).to_s,
      user.profile.location.presence&.to_s,
      u_ca ? u_ca.tv_sec : 0,
      u_ca ? u_ca.utc_offset : 0,
      user.setting.display_email_on_profile ? true : false,
      user.setting.display_email_on_profile ? user.email.to_s : "",
      website_url,
      badge_count,
      badge_count >= 7 ? t("views.badges.all", count: badge_count).to_s : "",
      t("views.users.more", user: user.username).to_s,
      nil,
    ]

    html = ssr_call_with_utf8_retry(
      :ssr_render_user_profile_header, static_ctx, dyn, social_links_flat, header_fields_flat, badges_flat
    )
    return html.html_safe if html

    legacy_user_profile_header_with_loofah_metadata(static_ctx, dyn, social_links_flat, badges_flat)
  end

  # Returns the fragment-cached user profile sections in one `read_multi` round-trip,
  # batch-writing matching-TTL misses. Shared by `users/show.html.erb` (`include_header: true`)
  # and `users/_sidebar.html.erb`.
  def render_native_user_sidebar_fragments(user, profile:, grouped_badges:, repositories:, comments_count:,
                                           include_header: false)
    published_count = user.articles_count.positive? ? user.articles.published.from_subforem.size : 0
    last_article = user.last_article_at.respond_to?(:rfc3339) ? user.last_article_at.rfc3339 : user.last_article_at.to_s
    last_comment = user.last_comment_at.respond_to?(:rfc3339) ? user.last_comment_at.rfc3339 : user.last_comment_at.to_s
    specs = []
    if include_header
      profile_key = (user.profile || profile).cache_key_with_version
      header_key = "user-profile-header-area-#{user.id}-#{profile_key}-#{user.cache_key_with_version}-" \
                   "#{user_signed_in?}-#{user.badge_achievements_count}"
      specs << [header_key, 10.days,
                -> { render_native_user_profile_header(user, profile, grouped_badges: grouped_badges) }]
    end
    add_key = "user-profile-sidebar-additional-#{user.id}-#{user.github_repos_updated_at}-" \
              "#{user.badge_achievements_count}-#{user.organization_info_updated_at}"
    stats_key = "user-profile-sidebar-stats-#{user.id}-#{last_article}-#{last_comment}-" \
                "#{user.following_tags_count}-#{user.formatted_last_followed_at}-#{published_count}-#{comments_count}"
    specs.push(
      [add_key, 2.days,
       -> { render_native_user_sidebar_additional(user, grouped_badges: grouped_badges, repositories: repositories) }],
      ["user-profile-sidebar-profile-details-#{user.id}-#{user.profile_updated_at}", 10.days,
       -> { render_native_user_sidebar_profile_details(profile) }],
      [stats_key, 10.days, lambda {
        render_native_user_sidebar_stats(user, published_articles_count: published_count,
                                               comments_count: comments_count)
      }],
    )
    ssr_fetch_batched_fragments(specs)
  end

  # Renders the cached `user-profile-sidebar-additional` block in `app/views/users/_sidebar.html.erb`.
  def render_native_user_sidebar_additional(user, grouped_badges:, repositories:)
    badge_count = user.badge_achievements_count.to_i
    badges_flat = badge_count.positive? && badge_count <= 6 ? ssr_pack_badges(user, grouped_badges) : []

    member_orgs = user.member_organizations.select(:id, :name, :slug, :profile_image).to_a
    orgs_flat = []
    member_orgs.each do |org|
      orgs_flat.push(org.slug.to_s, org.name.to_s, org.profile_image_url_for(length: 90).to_s)
    end

    repos_flat = []
    Array(repositories).each do |repo|
      stars = repo.stargazers_count.to_i
      repos_flat.push(
        repo.url.to_s,
        repo.name.to_s,
        repo.description.presence&.to_s,
        repo.fork ? true : false,
        repo.language.presence&.to_s,
        stars,
        stars.positive? ? t("views.users.github.stars", count: stars).to_s : "",
      )
    end

    static_ctx = ssr_user_sidebar_additional_static_context(badge_count: badge_count)
    ssr_call_required!(:ssr_render_user_sidebar_additional, static_ctx, badge_count, badges_flat, orgs_flat, repos_flat)
  end

  # Renders the cached `user-profile-sidebar-profile-details` block.
  def render_native_user_sidebar_profile_details(profile)
    fields_flat = []
    profile.ui_attributes_for(area: :left_sidebar).each do |title, value|
      fields_flat.push(
        t("views.users.profile_fields.#{title.downcase}", default: title.titleize).to_s,
        value.to_s,
      )
    end
    html = ssr_call_with_utf8_retry(:ssr_render_user_sidebar_profile_details, fields_flat)
    return html.html_safe if html

    legacy_user_sidebar_profile_details(fields_flat)
  end

  # Renders the cached `user-profile-sidebar-stats` block.
  def render_native_user_sidebar_stats(user, published_articles_count:, comments_count:)
    icons = ssr_cached_user_stats_icons
    tags_count = user.following_tags_count.positive? ? user.decorate.cached_followed_tags.size : 0
    args = [
      icons[:post],
      t("views.users.side.post.text", count: published_articles_count).to_s,
      icons[:comment],
      t("views.users.side.comment.text", count: comments_count || 0).to_s,
      icons[:tag],
      t("views.users.side.tag.text", count: tags_count).to_s,
    ]
    ssr_call_required!(:ssr_render_user_sidebar_stats, args)
  end

  # Renders the outer `app/views/users/show.html.erb` shell.
  def render_native_user_profile_page(header_html:, sidebar_additional_html:,
                                      sidebar_profile_details_html:, sidebar_stats_html:,
                                      main_feed_html:)
    internal_nav = internal_navigation?
    signed_in = user_signed_in?
    json_ld = !internal_nav && !signed_in ? structured_data_json(@user_json_ld).to_s : nil
    data_params = params.merge(
      user_id: @user.id,
      class_name: "Article",
      sort_by: "published_at",
      sort_direction: "desc",
    ).to_json(only: %i[tag user_id q class_name sort_by sort_direction])

    packs = ssr_cached_user_pack_scripts
    args = [
      internal_nav,
      signed_in,
      json_ld,
      header_html.to_s,
      data_params,
      @list_of.to_s,
      (params[:timeframe] || "base-feed").to_s,
      sidebar_additional_html.to_s,
      sidebar_profile_details_html.to_s,
      sidebar_stats_html.to_s,
      main_feed_html.to_s,
      t("core.loading").to_s,
      signed_in ? packs[:signed_in] : packs[:signed_out],
    ]
    ssr_call_required!(:ssr_render_user_profile_page, args)
  end

  private

  def ssr_normalize_utf8_tree(obj)
    case obj
    when String
      if obj.encoding == Encoding::UTF_8 && obj.valid_encoding?
        [obj, false]
      elsif obj.ascii_only?
        [obj.dup.force_encoding(Encoding::UTF_8), true]
      else
        [obj.encode(Encoding::UTF_8), true]
      end
    when Array
      changed = false
      normalized = obj.map do |item|
        norm_item, item_changed = ssr_normalize_utf8_tree(item)
        changed = true if item_changed
        norm_item
      end
      [changed ? normalized : obj, changed]
    else
      [obj, false]
    end
  end

  def ssr_call_with_utf8_retry(entrypoint, *args)
    html = ForemNative.public_send(entrypoint, *args)
    return html unless html.nil?

    normalized_args, changed = ssr_normalize_utf8_tree(args)
    return unless changed

    ForemNative.public_send(entrypoint, *normalized_args)
  end

  def ssr_call_required!(entrypoint, *args)
    html = ssr_call_with_utf8_retry(entrypoint, *args)
    raise RenderError, "ForemNative.#{entrypoint} returned nil" if html.nil?

    html.html_safe
  end

  def ssr_cache_fetch(key, &block)
    cached = SVG_AND_I18N_CACHE[key]
    return cached if cached

    SVG_AND_I18N_CACHE.clear if SVG_AND_I18N_CACHE.size >= MAX_SSR_CACHE_ENTRIES
    SVG_AND_I18N_CACHE.fetch_or_store(key, &block)
  end

  def ssr_svg_cache_key_parts
    [I18n.locale, InlineSvg::IdGenerator::Randomness.method(:call).source_location]
  end

  def ssr_mount_prefix
    if respond_to?(:request) && request && !request.script_name.empty?
      request.script_name.to_s
    elsif respond_to?(:controller) && controller && controller.default_url_options[:script_name].present?
      controller.default_url_options[:script_name].to_s
    elsif respond_to?(:url_options) && url_options[:script_name].present?
      url_options[:script_name].to_s
    else
      ""
    end
  end

  def ssr_request_protocol
    respond_to?(:request) && request ? request.protocol.to_s : ""
  end

  def ssr_asset_host
    if respond_to?(:config) && config.respond_to?(:asset_host)
      config.asset_host
    else
      ActionController::Base.asset_host
    end
  end

  def ssr_asset_cache_key_parts
    [ssr_asset_host, ssr_request_protocol, ssr_mount_prefix, ForemInstance.deployed_at, Rails.env]
  end

  def ssr_abbr_months_and_formats
    ssr_cache_fetch([:date_meta, I18n.locale]) do
      months = I18n.t("date.abbr_month_names")[1, 12].map(&:to_s).freeze
      [I18n.t("time.formats.short").to_s, I18n.t("time.formats.short_with_year").to_s, months].freeze
    end
  end

  def ssr_billboard_static_context(has_survey:)
    base = ssr_cache_fetch([:billboard_icons, *ssr_svg_cache_key_parts]) do
      {
        promoted: I18n.t("billboard.promoted").to_s,
        menu_aria: t("billboard.menu.aria_label").to_s,
        what_is: I18n.t("billboard.menu.what_is_a_billboard").to_s,
        manage_prefs: I18n.t("billboard.menu.manage_preferences").to_s,
        edit: I18n.t("billboard.menu.edit_billboard").to_s,
        report: I18n.t("billboard.menu.report_billboard").to_s,
        overflow: crayons_icon_tag(
          "small-overflow-horizontal",
          class: "pointer-events-none",
          title: t("billboard.menu.icon"),
        ).to_s,
        info: crayons_icon_tag("info", width: 16, height: 16, aria_hidden: true, class: "c-btn__icon").to_s,
        setting: crayons_icon_tag("setting", width: 16, height: 16, aria_hidden: true, class: "c-btn__icon").to_s,
        edit_icon: crayons_icon_tag("edit", width: 16, height: 16, aria_hidden: true, class: "c-btn__icon").to_s,
        flag: crayons_icon_tag("flag", width: 16, height: 16, aria_hidden: true, class: "c-btn__icon").to_s,
        x_icon: crayons_icon_tag("x", class: "pointer-events-none", title: "x").to_s,
        chevron: crayons_icon_tag("chevron-down", class: "pointer-events-none", title: "Minimize").to_s
      }.freeze
    end

    [
      community_name.to_s,
      base[:promoted],
      base[:menu_aria],
      base[:what_is],
      base[:manage_prefs],
      base[:edit],
      base[:report],
      base[:overflow],
      base[:info],
      base[:setting],
      base[:edit_icon],
      base[:flag],
      base[:x_icon],
      base[:chevron],
      has_survey ? SurveyTag.script.to_s : "",
    ]
  end

  def ssr_cached_user_config_html
    primary_hex = Settings::UserExperience.primary_brand_color_hex.to_s
    key = [primary_hex, *ssr_asset_cache_key_parts]
    cached = USER_CONFIG_CACHE[key]
    return cached if cached

    USER_CONFIG_CACHE.clear if USER_CONFIG_CACHE.size >= MAX_SSR_CACHE_ENTRIES
    USER_CONFIG_CACHE.fetch_or_store(key) { render("layouts/user_config").to_s.freeze }
  end

  def resolve_layout_viewable_for_tracking
    candidate = [@article, @podcast_episode, @episode, @page, @organization, @feed_config].detect do |obj|
      rec = obj.respond_to?(:object) ? obj.object : obj
      rec.respond_to?(:persisted?) && rec.persisted?
    end
    candidate.respond_to?(:object) ? candidate.object : candidate
  end

  def ssr_bottom_scripts_urls(custom_org)
    custom_redirect_url = if custom_org.present?
                            custom_domain_main_app_url(
                              custom_org,
                              page_suffix: request.env["forem.custom_domain_page_suffix"],
                            )&.to_s
                          end
    target_subforem_domain = if Subforem.disabled_by_env?
                               nil
                             elsif RequestStore.store[:subforem_id] == RequestStore.store[:default_subforem_id]
                               RequestStore.store[:root_subforem_domain]
                             else
                               RequestStore.store[:default_subforem_domain]
                             end
    default_url_comp = if custom_org.present?
                         URL.url(nil).to_s
                       elsif target_subforem_domain.present?
                         "#{URL.protocol}#{target_subforem_domain}"
                       end
    [custom_redirect_url, default_url_comp]
  end

  def ssr_layout_static_context(internal_nav:)
    assets = ssr_cache_fetch([:layout_assets, *ssr_asset_cache_key_parts]) do
      css_minimal = stylesheet_path("minimal").to_s
      css_views = stylesheet_path("views").to_s
      css_crayons = stylesheet_path("crayons").to_s
      style_preload_links = [css_minimal, css_views, css_crayons].filter_map do |href|
        next if href.blank? || href.start_with?("data:")

        "<#{href}>; rel=preload; as=style; nopush".freeze
      end.freeze
      {
        css_minimal: css_minimal,
        css_views: css_views,
        css_crayons: css_crayons,
        style_preload_links: style_preload_links,
        js_base: javascript_include_tag("base", "application", "baseInitializers", "baseTracking", "followButtons",
                                        defer: true).to_s,
        js_event_signup: javascript_include_tag("eventSignupButtons", defer: true, onerror: "this.remove()").to_s,
        js_comments_page: javascript_include_tag("commentsPage", defer: true, onerror: "this.remove()").to_s,
        js_search: javascript_include_tag("Search", defer: true, onerror: "this.remove()").to_s,
        js_runtime_banner: javascript_include_tag("runtimeBanner", defer: true).to_s,
        js_signed_in: javascript_include_tag("onboardingRedirectCheck", "contentDisplayPolicy", defer: true).to_s,
        meta_search: asset_path("Search.js").to_s,
        meta_mermaid: asset_path("mermaidRenderer.js").to_s,
        meta_page_embed: asset_path("pageEmbedSandbox.js").to_s,
        meta_comment_ta: asset_path("CommentTextArea/CommentTextArea.js").to_s,
        meta_emoji: asset_path("emojiPicker.js").to_s,
        meta_modal: asset_path("windowModal.js").to_s,
        meta_postscribe: asset_path("postscribeLoader.js").to_s,
        meta_media: asset_path("mediaPlayback.js").to_s,
        meta_bs: asset_path("betterstackErrorsClient.js").to_s,
        meta_hb: asset_path("honeybadgerClient.js").to_s,
        meta_comments_page: asset_path("commentsPage.js").to_s,
        meta_event_signup: asset_path("eventSignupButtons.js").to_s,
        meta_preact: asset_path("preactRuntime.js").to_s,
        meta_apex: asset_path("apexChartsRuntime.js").to_s,
        sub_icon: asset_path("subscription-icon.png").to_s,
        leader_icon: asset_path("community-leader-icon.svg").to_s,
        reaction_resources: ReactionCategory.for_view.flat_map do |cat|
          [asset_path("#{cat.icon}.svg").to_s, cat.name.to_s, cat.slug.to_s, cat.position.to_s]
        end.freeze
      }.freeze
    end

    if !internal_nav && respond_to?(:preload_links_header) && preload_links_header
      send_preload_links_header(assets[:style_preload_links])
    end

    i18n_icons = ssr_cache_fetch([:layout_i18n_icons, *ssr_svg_cache_key_parts]) do
      {
        skip: t("views.main.header.skip").to_s,
        search_related: t("views.search.find_related_posts").to_s,
        search_placeholder: t("views.search.placeholder").to_s,
        search_aria: t("views.search.icon.aria_label").to_s,
        powered_by: t("views.search.powered_by").to_s,
        create_post: t("views.main.create_post").to_s,
        mod_aria: t("views.main.header.moderation.aria_label").to_s,
        manage_aria: t("views.main.header.manage.aria_label").to_s,
        notifications_aria: t("views.main.header.notifications.aria_label").to_s,
        nav_aria: t("views.main.header.nav.aria_label").to_s,
        login: t("views.main.header.login").to_s,
        create_account: t("views.main.header.create_account").to_s,
        hamburger_close: t("views.hamburger.icon_close").to_s,
        icon_hamburger: crayons_icon_tag(:hamburger, title: t("views.hamburger.icon")).to_s,
        icon_search_input: crayons_icon_tag(:search, aria_hidden: true, title: t("views.search.icon.title")).to_s,
        icon_search_mobile: crayons_icon_tag(:search, title: t("views.search.icon.title")).to_s,
        icon_algolia: crayons_icon_tag(:algolia, aria_hidden: true, title: t("views.search.icon.title")).to_s,
        icon_mod: crayons_icon_tag(:mod, title: t("views.main.header.moderation.icon")).to_s,
        icon_manage: crayons_icon_tag(:"tools-line", title: t("views.main.header.manage.icon")).to_s,
        icon_bell: crayons_icon_tag(:bell, title: t("views.main.header.notifications.icon")).to_s,
        icon_x_hamburger: crayons_icon_tag(:x, class: "c-btn__icon", aria_hidden: true,
                                               title: t("views.hamburger.icon_close")).to_s
      }.freeze
    end

    comm = community_name.to_s
    primary_hex = Settings::UserExperience.primary_brand_color_hex.to_s
    brand_light = brand_mid = brand_dark = ""
    if !internal_nav && ForemNative.color_brightness(primary_hex, 1, only_values: true).nil?
      cmp = Color::CompareHex.new([primary_hex])
      brand_light = cmp.brightness(1.35, only_values: true).to_s
      brand_mid = cmp.brightness(1, only_values: true).to_s
      brand_dark = cmp.brightness(0.8, only_values: true).to_s
    end

    logo_png = Settings::General.logo_png
    fav_html = if internal_nav
                 ""
               else
                 favicon_link_tag(Images::Optimizer.call(Settings::General.favicon_url,
                                                         width: 32)).to_s
               end
    l180 = internal_nav ? "" : optimized_image_url(logo_png, width: 180, fetch_format: "png").to_s
    l152 = internal_nav ? "" : optimized_image_url(logo_png, width: 152, fetch_format: "png").to_s
    l167 = internal_nav ? "" : optimized_image_url(logo_png, width: 167, fetch_format: "png").to_s
    l192 = internal_nav ? "" : optimized_image_url(logo_png, width: 192, fetch_format: "png").to_s
    l128 = internal_nav ? "" : optimized_image_url(logo_png, width: 128, fetch_format: "png").to_s
    l512 = internal_nav ? "" : optimized_image_url(logo_png, width: 512, fetch_format: "png").to_s

    algolia_on = !internal_nav && feature_flag_enabled?(:algolia_frontend)
    bs_on = !internal_nav && betterstack_js_errors_enabled?
    hb_on = !internal_nav && !bs_on && honeybadger_js_enabled?

    [
      comm,                                                                     # 0
      Settings::General.app_domain.to_s,                                        # 1
      Rails.env.to_s,                                                           # 2
      Rails.env.test?, # 3
      Settings::UserExperience.default_font.to_s.tr("_", "-"),                  # 4
      primary_hex,                                                              # 5
      brand_light,                                                              # 6
      brand_mid,                                                                # 7
      brand_dark,                                                               # 8
      Settings::UserExperience.accent_background_color_hex.presence&.to_s,      # 9
      Settings::UserExperience.head_content.to_s,                               # 10
      Settings::UserExperience.bottom_of_body_content.to_s,                     # 11
      Settings::UserExperience.show_mobile_app_banner ? true : false,           # 12
      Settings::General.display_algolia_branding ? true : false,                # 13
      algolia_on ? true : false,                                                # 14
      algolia_on ? Settings::General.algolia_application_id.to_s : "",          # 15
      algolia_on ? Settings::General.algolia_search_only_api_key.to_s : "",     # 16
      ENV.fetch("BILLBOARD_URL_COMPONENT", "bb").to_s,                          # 17
      Settings::General.ga_analytics_4_id.to_s,                                 # 18
      Settings::General.cookie_banner_user_context.to_s,                        # 19
      Settings::General.coolie_banner_platform_context.to_s,                    # 20
      ForemInstance.deployed_at.to_s,                                           # 21
      ForemInstance.latest_commit_id.to_s,                                      # 22
      bs_on ? true : false,                                                     # 23
      bs_on ? betterstack_js_errors_dsn.to_s : "",                              # 24
      bs_on ? betterstack_js_errors_environment.to_s : "",                      # 25
      hb_on ? true : false,                                                     # 26
      hb_on ? honeybadger_js_api_key.to_s : "",                                 # 27
      internal_nav ? "" : main_stylesheets_fingerprint.to_s,                    # 28
      assets[:css_minimal],                                                     # 29
      assets[:css_views],                                                       # 30
      assets[:css_crayons],                                                     # 31
      assets[:js_base],                                                         # 32
      assets[:js_event_signup],                                                 # 33
      assets[:js_comments_page],                                                # 34
      assets[:js_search],                                                       # 35
      assets[:js_runtime_banner],                                               # 36
      assets[:js_signed_in],                                                    # 37
      assets[:meta_search],                                                     # 38
      assets[:meta_mermaid],                                                    # 39
      assets[:meta_page_embed],                                                 # 40
      assets[:meta_comment_ta],                                                 # 41
      assets[:meta_emoji],                                                      # 42
      assets[:meta_modal],                                                      # 43
      assets[:meta_postscribe],                                                 # 44
      assets[:meta_media],                                                      # 45
      assets[:meta_bs],                                                         # 46
      assets[:meta_hb],                                                         # 47
      assets[:meta_comments_page],                                              # 48
      assets[:meta_event_signup],                                               # 49
      assets[:meta_preact],                                                     # 50
      assets[:meta_apex],                                                       # 51
      fav_html,                                                                 # 52
      l180,                                                                     # 53
      l152,                                                                     # 54
      l167,                                                                     # 55
      l192,                                                                     # 56
      l128,                                                                     # 57
      l512,                                                                     # 58
      assets[:sub_icon],                                                        # 59
      assets[:leader_icon],                                                     # 60
      internal_nav ? "" : URL.url("open-search.xml").to_s,                      # 61
      internal_nav ? "" : app_url("llms.txt").to_s,                             # 62
      Settings::General.resized_logo.presence&.to_s,                            # 63
      Settings::General.resized_logo_aspect_ratio.presence&.to_s,               # 64
      ENV["MAKE_SIDEBAR_INVISIBLE_DATE"].presence&.to_s,                        # 65
      ENV["MAKE_SIDEBAR_VISIBLE_DATE"].presence&.to_s,                          # 66
      I18n.locale.to_s,                                                         # 67
      i18n_icons[:skip],                                                        # 68
      t("views.main.aria_home", community: comm).to_s,                          # 69
      i18n_icons[:search_related],                                              # 70
      i18n_icons[:search_placeholder],                                          # 71
      i18n_icons[:search_aria],                                                 # 72
      i18n_icons[:powered_by],                                                  # 73
      i18n_icons[:create_post],                                                 # 74
      i18n_icons[:mod_aria],                                                    # 75
      i18n_icons[:manage_aria],                                                 # 76
      i18n_icons[:notifications_aria],                                          # 77
      i18n_icons[:nav_aria],                                                    # 78
      i18n_icons[:login],                                                       # 79
      i18n_icons[:create_account],                                              # 80
      i18n_icons[:hamburger_close],                                             # 81
      i18n_icons[:icon_hamburger],                                              # 82
      i18n_icons[:icon_search_input],                                           # 83
      i18n_icons[:icon_search_mobile],                                          # 84
      i18n_icons[:icon_algolia],                                                # 85
      i18n_icons[:icon_mod],                                                    # 86
      i18n_icons[:icon_manage],                                                 # 87
      i18n_icons[:icon_bell],                                                   # 88
      i18n_icons[:icon_x_hamburger],                                            # 89
      assets[:reaction_resources],                                              # 90
    ]
  end

  def ssr_reaction_categories_flat
    ssr_cache_fetch([:reaction_cats, *ssr_asset_cache_key_parts]) do
      ReactionCategory.for_view.flat_map do |rc|
        img = "#{rc.icon}.svg"
        [
          rc.slug.to_s,
          rc.name.to_s,
          image_tag(img, aria_hidden: true, height: 32, width: 32).to_s,
          image_tag(img, size: "24x24").to_s,
        ]
      end.freeze
    end
  end

  def ssr_article_actions_static_context
    ssr_cache_fetch([:article_actions_static, *ssr_svg_cache_key_parts, *ssr_asset_cache_key_parts]) do
      [
        crayons_icon_tag("heart-plus.svg", aria_hidden: true, height: 24, width: 24).to_s,
        image_tag("heart-plus-active.svg", aria_hidden: true, height: 24, width: 24).to_s,
        crayons_icon_tag("comment.svg", aria_hidden: true).to_s,
        crayons_icon_tag("save.svg", aria_hidden: true).to_s,
        crayons_icon_tag("save-filled.svg", aria_hidden: true).to_s,
        crayons_icon_tag("boost.svg", aria_hidden: true).to_s,
        crayons_icon_tag("overflow-horizontal", class: "dropdown-icon", aria_hidden: true,
                                                title: t("views.actions.more.title")).to_s,
        crayons_icon_tag(:copy, class: "mx-2 shrink-0", id: "article-copy-icon", aria_hidden: true,
                                title: t("views.actions.copy.button")).to_s,
        t("views.reactions.drawer_button").to_s,
        t("views.articles.jump_to_comments.aria_label").to_s,
        t("views.articles.jump_to_comments.label").to_s,
        t("views.reactions.readingList.title").to_s,
        t("views.reactions.readingList.aria_label").to_s,
        t("views.articles.boost.label").to_s,
        t("views.actions.more.aria_label").to_s,
        t("views.actions.copy.button").to_s,
        t("views.actions.copy.text").to_s,
        t("views.actions.share.twitter.text").to_s,
        t("views.actions.share.linkedin.text").to_s,
        t("views.actions.share.facebook.text").to_s,
        t("views.actions.share.mastodon.text").to_s,
        t("views.actions.share.link").to_s,
        t("views.actions.share.report").to_s,
      ].freeze
    end
  end

  def ssr_article_show_static_context
    base = ssr_cache_fetch([:article_show_static, *ssr_svg_cache_key_parts, *ssr_asset_cache_key_parts]) do
      fmt_short, fmt_short_year, abbr_months = ssr_abbr_months_and_formats
      {
        label_actions_aria: t("views.articles.actions.aria_label").to_s,
        label_video_progressing: t("views.editor.video.progress.heading").to_s,
        pin_path: stories_feed_pinned_article_path.to_s,
        for_org_tpl: t("views.articles.for_org_html", start: '<span class="color-base-60">'.html_safe,
                                                      end: "</span>".html_safe, org: ORG_PLACEHOLDER.html_safe).to_s,
        edited_tpl: t("views.articles.edited_html", date: DATE_PLACEHOLDER.html_safe).to_s,
        cp_text_tpl: t("views.articles.crossposted.text_html", url: URL_PLACEHOLDER.html_safe,
                                                               on: ON_PLACEHOLDER.html_safe).to_s,
        cp_on_tpl: t("views.articles.crossposted.on_html", date: DATE_PLACEHOLDER.html_safe).to_s,
        robot_icon: crayons_icon_tag("robot", width: 14, height: 14, class: "mr-1 shrink-0").to_s,
        fmt_short: fmt_short,
        fmt_short_year: fmt_short_year,
        abbr_months: abbr_months,
        cue_close: t("views.articles.comment_cue.close").to_s,
        sort_aria: t("views.articles.comments.sort_button.aria_label").to_s,
        sort_expand_svg: inline_svg_tag(
          "expand.svg",
          aria_hidden: true,
          title: t("views.moderations.actions.admin.icon"),
          class: "mt-2",
        ).to_s,
        sort_heading: t("views.articles.comments.sort.heading").to_s,
        sort_check_svg: crayons_icon_tag(:checkmark, title: "Selected Sort Option", aria_hidden: true).to_s,
        sort_top_t: t("views.articles.comments.sort.title.top").to_s,
        sort_top_d: t("views.articles.comments.sort.desc.top").to_s,
        sort_lat_t: t("views.articles.comments.sort.title.latest").to_s,
        sort_lat_d: t("views.articles.comments.sort.desc.latest").to_s,
        sort_old_t: t("views.articles.comments.sort.title.oldest").to_s,
        sort_old_d: t("views.articles.comments.sort.desc.oldest").to_s,
        subscribe: t("views.articles.comments.subscribe").to_s,
        locked: t("views.comments.locked").to_s,
        cf_scripts: javascript_include_tag(
          "validateFileInputs",
          "CommentTextArea/CommentTextArea",
          defer: true,
          onerror: "this.remove()",
        ).to_s,
        cf_preamble: t("views.comments.write.template.article").to_s,
        cf_placeholder: t("views.comments.write.field.placeholder").to_s,
        cf_aria: t("views.comments.write.field.aria_label").to_s,
        cf_personal: t("views.comments.write.template.personal").to_s,
        cf_mod: t("views.comments.write.template.moderator").to_s,
        cf_settings: user_settings_path(tab: "response-templates").to_s,
        cf_create_sub: t("views.comments.write.template.create.subtitle").to_s,
        cf_create_desc: t("views.comments.write.template.create.desc").to_s,
        cf_submit: t("views.comments.write.submit").to_s,
        cf_preview: t("views.comments.write.preview").to_s,
        cf_cancel: t("views.comments.write.cancel").to_s,
        vis_signed_in_tpl: t("views.comments.visible_signed_in.text_html", sign_in: SIGN_IN_PLACEHOLDER.html_safe).to_s,
        vis_signed_in_link: t("views.comments.visible_signed_in.sign_in").to_s,
        hidden_tpl: t("views.comments.hidden.text_html", info: INFO_PLACEHOLDER.html_safe).to_s,
        hidden_info: t("views.comments.hidden.info").to_s,
        conduct_aria: t("views.articles.conduct.aria_label").to_s,
        conduct_code: t("views.articles.conduct.code").to_s,
        conduct_report: t("views.articles.conduct.report").to_s,
        right_nav_aria: t("views.articles.right_nav").to_s,
        q_placeholder: t("views.stories.status_expanded_placeholder").to_s,
        q_aria: t("views.stories.status_placeholder").to_s,
        q_submit: t("views.stories.submit").to_s,
        tag_path_prefix: tag_path("x").delete_suffix("x").to_s,
        comments_action: comments_path.to_s
      }.freeze
    end

    [
      community_name.to_s,                                                            # 0
      Settings::General.twitter_hashtag.to_s,                                         # 1
      Settings::General.meta_keywords[:article].to_s,                                 # 2
      base[:label_actions_aria],                                                      # 3
      base[:label_video_progressing],                                                 # 4
      base[:pin_path],                                                                # 5
      base[:for_org_tpl],                                                             # 6
      base[:edited_tpl],                                                              # 7
      base[:cp_text_tpl],                                                             # 8
      base[:cp_on_tpl],                                                               # 9
      base[:robot_icon],                                                              # 10
      base[:fmt_short],                                                               # 11
      base[:fmt_short_year],                                                          # 12
      base[:cue_close],                                                               # 13
      base[:sort_aria],                                                               # 14
      base[:sort_expand_svg],                                                         # 15
      base[:sort_heading],                                                            # 16
      base[:sort_check_svg],                                                          # 17
      base[:sort_top_t],                                                              # 18
      base[:sort_top_d],                                                              # 19
      base[:sort_lat_t],                                                              # 20
      base[:sort_lat_d],                                                              # 21
      base[:sort_old_t],                                                              # 22
      base[:sort_old_d],                                                              # 23
      base[:subscribe],                                                               # 24
      base[:locked],                                                                  # 25
      base[:cf_scripts],                                                              # 26
      base[:cf_preamble],                                                             # 27
      Images::Optimizer.call(Settings::General.logo_png, width: 256).to_s,            # 28
      base[:cf_placeholder],                                                          # 29
      base[:cf_aria],                                                                 # 30
      base[:cf_personal],                                                             # 31
      base[:cf_mod],                                                                  # 32
      base[:cf_settings],                                                             # 33
      base[:cf_create_sub],                                                           # 34
      base[:cf_create_desc],                                                          # 35
      base[:cf_submit],                                                               # 36
      base[:cf_preview],                                                              # 37
      base[:cf_cancel],                                                               # 38
      base[:vis_signed_in_tpl],                                                       # 39
      base[:vis_signed_in_link],                                                      # 40
      base[:hidden_tpl],                                                              # 41
      base[:hidden_info],                                                             # 42
      base[:conduct_aria],                                                            # 43
      base[:conduct_code],                                                            # 44
      base[:conduct_report],                                                          # 45
      base[:right_nav_aria],                                                          # 46
      base[:q_placeholder],                                                           # 47
      base[:q_aria],                                                                  # 48
      base[:q_submit],                                                                # 49
      base[:abbr_months],                                                             # 50
      base[:tag_path_prefix],                                                         # 51
      base[:comments_action],                                                         # 52
    ]
  end

  def ssr_article_outline(body)
    heading = /<h[1-6]\b/i
    first = body.index(heading)
    return unless first && body.match?(heading, first + 1)

    count = MemoryFirstCache.fetch("article_outline/v1/#{Digest::SHA256.hexdigest(body)}", redis_expires_in: 1.day) do
      ssr_article_heading_count(body)
    end
    return if count < 2

    label = t("views.articles.outline")
    tag.nav(class: "print-hidden", aria: { label: label }, data: { article_outline: "" }) do
      tag.details(class: "crayons-card mb-4 fs-s") do
        tag.summary("#{label} (#{count})", class: "cursor-pointer fw-bold px-3 py-2")
      end
    end
  end

  def ssr_article_heading_count(body)
    # Match articleOutline's direct-child filter and JavaScript String.trim whitespace.
    Nokogiri::HTML5.fragment(body).element_children.count do |node|
      node.name.match?(/\Ah[1-6]\z/) && !node.key?("hidden") && node["aria-hidden"] != "true" &&
        node.text.match?(/[^\p{Z}\t-\r\uFEFF]/)
    end
  rescue ArgumentError # HTML5 parser limits should never prevent reading an article.
    0
  end

  def ssr_cached_article_pack_scripts
    ssr_cache_fetch([:article_pack_scripts, *ssr_asset_cache_key_parts]) do
      {
        outline: javascript_include_tag("articleOutline", defer: true).to_s,
        top_signed_in: javascript_include_tag("webShare", "articlePage", "articleSignedIn", "articleModerationTools",
                                              "commentDropdowns", defer: true).to_s,
        top_signed_out: javascript_include_tag("webShare", "articlePage", "commentDropdowns", defer: true).to_s,
        bottom_favorites: javascript_include_tag("billboard", "localizeArticleDates", "articleReactions",
                                                 "favoriteControls", defer: true).to_s,
        bottom_default: javascript_include_tag("billboard", "localizeArticleDates", "articleReactions",
                                               defer: true).to_s
      }.freeze
    end
  end

  def ssr_cached_sticky_nav_i18n
    ssr_cache_fetch([:sticky_nav_i18n, *ssr_svg_cache_key_parts]) do
      {
        more_from: t("views.sticky.more_from_html", actor: ACTOR_PLACEHOLDER.html_safe).to_s,
        trending: t("views.sticky.trending_html", app: APP_PLACEHOLDER.html_safe).to_s,
        fire_icon: crayons_icon_tag("twemoji/fire", native: true, title: t("views.sticky.hot")).to_s
      }.freeze
    end
  end

  def ssr_article_header_media(article, video_player_html)
    vid = article.video
    if vid&.include?("youtube.com") || vid&.include?("player.mux.com") || vid&.include?("player.twitch.tv")
      [1, vid.to_s, article.title_for_metadata.to_s, ""]
    elsif vid.present?
      [2, video_player_html.to_s, "", ""]
    elsif article.main_image.present?
      [3, cloud_cover_url(article.main_image).to_s, article.main_image_height.to_s, article.title.to_s]
    else
      [0, "", "", ""]
    end
  end

  def ssr_pack_collection(collection, collection_articles)
    return unless collection

    articles = collection_articles.to_a
    size = articles.size
    return unless size > 1

    flat = []
    articles.each do |art|
      flat.push(
        art.id.to_i,
        art.slug.to_s,
        art.path.to_s,
        art.title.to_s,
        cloud_cover_url(art.main_image).to_s,
        t("views.articles.series.published", date: art.readable_publish_date).to_s,
      )
    end
    [
      collection_link(collection, size: size).to_s,
      size > 5 ? t("views.articles.series.inbetween.title").to_s : "",
      size > 5 ? t("views.articles.series.inbetween.num").to_s : "",
      size > 5 ? t("views.articles.series.inbetween.text", count: size - 4).to_s : "",
      flat,
    ]
  end

  def ssr_pack_notices(notices)
    flat = []
    comm = community_name
    locale = I18n.locale.to_s
    notices.each do |notice|
      ca = notice.created_at
      flat.push(
        notice.id.to_i,
        notice.owner_kind.to_s,
        locale,
        t("views.article_notices.heading", owner_name: notice.attribution_name(default_site_name: comm)).to_s,
        ca.tv_sec,
        ca.utc_offset,
        notice.processed_html.to_s,
      )
    end
    flat
  end

  def ssr_pack_profile_card(actor)
    is_user = actor.is_a?(User) || actor.is_a?(UserDecorator)
    is_org = actor.is_a?(Organization) || actor.is_a?(OrganizationDecorator)
    followable_type = actor.class_name
    follow_text = I18n.t("helpers.application_helper.follow.text.#{followable_type}",
                         default: I18n.t("helpers.application_helper.follow.text.default")).to_s
    follow_aria = I18n.t("helpers.application_helper.follow.aria_label.#{followable_type}",
                         name: actor.name,
                         default: I18n.t("helpers.application_helper.follow.aria_label.default",
                                         type: followable_type, name: actor.name)).to_s
    follow_json = DataInfo.to_json(object: actor, className: followable_type, style: "").to_s

    fields_flat = []
    show_email = false
    email = ""
    location = nil
    ca_sec = nil
    ca_offset = 0
    org_cta_html = nil
    org_cta_btn_text = nil
    org_cta_btn_url = nil
    tag_line = actor.tag_line.presence&.to_s

    if is_user
      location = actor.profile.location.presence&.to_s
      if (header_fields = actor.profile.decorate.ui_attributes_for(area: :header)).present?
        header_fields.sort.each do |title, value|
          fields_flat.push(
            t("views.users.profile_fields.#{title.downcase}", default: title.titleize).to_s,
            value.to_s,
          )
        end
      end
      if (ca = actor.created_at)
        ca_sec = ca.tv_sec
        ca_offset = ca.utc_offset
      end
    elsif is_org && actor.approved_and_filled_out_cta?
      org_cta_html = sanitize_rendered_markdown(actor.cta_processed_html).to_s
      org_cta_btn_text = actor.cta_button_text.presence&.to_s
      org_cta_btn_url = actor.cta_button_url.presence&.to_s
    end

    fmt_short, fmt_short_year, = ssr_abbr_months_and_formats
    labels = ssr_cache_fetch([:profile_card_labels, I18n.locale]) do
      [
        t("views.sticky.email").to_s,
        t("views.sticky.location").to_s,
        t("views.sticky.joined").to_s,
      ].freeze
    end

    card = [
      is_user,
      is_org,
      actor.path.to_s,
      actor.profile_image_url_for(length: 90).to_s,
      actor.name.to_s,
      subscription_icon(actor, "no_link").to_s,
      community_leader_icon(actor).to_s,
      follow_text,
      follow_json,
      follow_aria,
      tag_line,
      "",
      show_email,
      email,
      location,
      ca_sec,
      ca_offset,
      org_cta_html,
      org_cta_btn_text,
      org_cta_btn_url,
      labels[0],
      labels[1],
      labels[2],
      fmt_short,
      fmt_short_year,
    ]
    [card, fields_flat]
  end

  def ssr_collect_article_liquid_scripts(processed_html)
    scripts = []
    scripts << PodcastTag.script.to_s if processed_html.include?("podcastliquidtag")
    scripts << PollTag.script.to_s if processed_html.include?("ltag-poll")
    scripts << SurveyTag.script.to_s if processed_html.include?("ltag-survey")
    scripts << TweetTag.script.to_s if processed_html.include?("tweet-embed")
    scripts << AgentSessionTag.script.to_s if processed_html.include?("ltag-agent-session")
    scripts << EventTag.script.to_s if processed_html.include?("ltag__event")
    scripts
  end

  def ssr_pack_badges(user, grouped_badges)
    badges = grouped_badges || user.badge_achievements
      .select(:id, :badge_id).order(id: :desc).includes(:badge).group_by(&:badge_id)
    flat = []
    badges.each_value do |achievements|
      ach = achievements.first
      badge = ach.badge
      count = achievements.length
      flat.push(
        ach.badge_id.to_i,
        badge.title.to_s,
        badge.description.to_s,
        optimized_image_url(badge.badge_image_url, width: 192).to_s,
        count,
        count > 1 ? t("views.badges.indicator", user: user.name, number: count).to_s : "",
      )
    end
    flat
  end

  def ssr_user_header_static_context
    ssr_cache_fetch([:user_header_static, *ssr_svg_cache_key_parts]) do
      fmt_short, fmt_short_year, abbr_months = ssr_abbr_months_and_formats
      [
        t("views.users.follow").to_s,
        crayons_icon_tag("overflow-horizontal", class: "dropdown-icon", title: t("views.users.dropdown")).to_s,
        t("views.users.view_admin_profile").to_s,
        crayons_icon_tag(:location, class: "mr-2 shrink-0", title: t("views.users.location_icon")).to_s,
        crayons_icon_tag(:cake, class: "mr-2 shrink-0", title: t("views.users.joined.icon")).to_s,
        t("views.users.joined.text_html", date: DATE_PLACEHOLDER.html_safe).to_s,
        crayons_icon_tag(:email, class: "mr-2 shrink-0", title: t("views.users.email_icon")).to_s,
        crayons_icon_tag("external-link", class: "mr-2 shrink-0", title: t("views.users.website")).to_s,
        fmt_short,
        fmt_short_year,
        abbr_months,
        inline_svg_tag("x.svg", aria_hidden: true, title: t("views.badges.icon_close"), class: "close_icon").to_s,
      ].freeze
    end
  end

  def ssr_user_sidebar_additional_static_context(badge_count:)
    base = ssr_cache_fetch([:user_sidebar_add_static, *ssr_svg_cache_key_parts]) do
      {
        close_icon: inline_svg_tag("x.svg", aria_hidden: true, title: t("views.badges.icon_close"),
                                            class: "close_icon").to_s,
        badges_heading: t("views.badges.heading").to_s,
        orgs_heading: t("views.users.side.org").to_s,
        github_heading: t("views.users.github.heading").to_s,
        github_fork: t("views.users.github.fork").to_s
      }.freeze
    end
    [
      base[:close_icon],
      base[:badges_heading],
      badge_count.positive? && badge_count <= 6 ? t("views.badges.all", count: badge_count).to_s : "",
      base[:orgs_heading],
      base[:github_heading],
      base[:github_fork],
    ]
  end

  def ssr_cached_user_stats_icons
    ssr_cache_fetch([:user_stats_icons, *ssr_svg_cache_key_parts]) do
      {
        post: crayons_icon_tag(:post, class: "mr-3 color-base-50", title: t("views.users.side.post.icon")).to_s,
        comment: crayons_icon_tag(:comment, class: "mr-3 color-base-50",
                                            title: t("views.users.side.comment.icon")).to_s,
        tag: crayons_icon_tag(:tag, class: "mr-3 color-base-50", title: t("views.users.side.tag.icon")).to_s
      }.freeze
    end
  end

  def legacy_user_profile_header_with_loofah_metadata(static_ctx, dyn, social_links_flat, badges_flat)
    override_dyn = dyn.dup
    override_dyn[27] = render("users/metadata").to_s
    ssr_call_required!(:ssr_render_user_profile_header, static_ctx, override_dyn, social_links_flat, [], badges_flat)
  end

  def legacy_user_sidebar_profile_details(fields_flat)
    safe_join(fields_flat.each_slice(2).map do |title, value|
      tag.div(class: "crayons-card crayons-card--secondary") do
        concat(tag.header(class: "crayons-card__header") do
          tag.h3(sanitized_sidebar(title), class: "crayons-subtitle-3")
        end)
        concat(tag.div(sanitized_sidebar(value), class: "crayons-card__body"))
      end
    end)
  end

  def ssr_fetch_batched_fragments(specs)
    cache_store = controller.cache_store if controller.respond_to?(:perform_caching) && controller.perform_caching
    return specs.map { |*, renderer| ERB::Util.html_escape(renderer.call.to_s) } unless cache_store

    digest_path = @current_template&.virtual_path ? digest_path_from_template(@current_template) : nil
    store_keys = specs.map do |name, *|
      controller.combined_fragment_cache_key(cache_fragment_name(name, digest_path: digest_path))
    end
    cached = cache_store.read_multi(*store_keys)
    writes_by_ttl = {}

    fragments = ActionView::Helpers::CacheHelper::CachingRegistry.track_caching do
      specs.each_with_index.map do |(_name, expires_in, renderer), index|
        key = store_keys[index]
        next cached[key].html_safe unless cached[key].nil?

        rendered = ERB::Util.html_escape(renderer.call.to_s)
        (writes_by_ttl[expires_in] ||= {})[key] = rendered.to_str
        rendered
      end
    end

    writes_by_ttl.each do |expires_in, entries|
      if entries.size == 1
        cache_store.write(*entries.first, expires_in: expires_in)
      else
        cache_store.write_multi(entries, expires_in: expires_in)
      end
    end
    fragments
  end

  def ssr_cached_user_pack_scripts
    ssr_cache_fetch([:user_pack_scripts, *ssr_asset_cache_key_parts]) do
      {
        signed_in: javascript_include_tag(
          "storiesList", "feedPreviewCards", "profileDropdown", "users/profilePage",
          "articleModerationTools", "localizeArticleDates", "asyncUserStatusCheck", defer: true
        ).to_s,
        signed_out: javascript_include_tag(
          "storiesList", "feedPreviewCards", "profileDropdown", "users/profilePage",
          "localizeArticleDates", defer: true
        ).to_s
      }.freeze
    end
  end
end
# rubocop:enable Metrics/BlockLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity, Rails/HelperInstanceVariable, Rails/OutputSafety
