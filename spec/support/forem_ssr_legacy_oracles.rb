# Retained pure-Ruby reference oracles for all 12 `ForemNative.ssr_render_*` entrypoints.
# Used exclusively by `spec/lib/forem_native_spec.rb` for 1,000-iteration differential
# equivalence testing against the Rust `forem_core::ssr` implementations.
# rubocop:disable Layout/LineContinuationLeadingSpace, Layout/LineLength, Layout/TrailingWhitespace, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity, Naming/MethodParameterName
module ForemSsrLegacyOracles
  LONG_BB_BASE_STYLE = <<~HTML.freeze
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
  HTML

  NON_EMBED_BILLBOARD_STYLE = <<~HTML.gsub(/^/, "  ").delete_prefix("  ").freeze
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
  HTML

  TOPBAR_SIGNED_IN_SCRIPT = <<~HTML.gsub(/^(?=.)/, "    ").delete_prefix("    ").freeze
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
                  window.ReactNativeWebView.postMessage(JSON.stringify({ action: "update_notification_count", count: 0 }));
                }
            } else if (count != '0' && count != undefined && count != '') {
              var displayCount = parseInt(count) > 50 ? '50+' : count;
              document.getElementById('notifications-number').innerHTML = displayCount;
              document
                .getElementById('notifications-number')
                .classList.remove('hidden');
                if (window && window.ReactNativeWebView) {
                  window.ReactNativeWebView.postMessage(JSON.stringify({ action: "update_notification_count", count: count }));
                }
            } else {
              document
                .getElementById('notifications-number')
                .classList.add('hidden');
              if (window && window.ReactNativeWebView) {
                window.ReactNativeWebView.postMessage(JSON.stringify({ action: "update_notification_count", count: 0 }));
              }

            }
          }
        };

        xmlhttp.open('GET', '/notifications/counts', true);
        xmlhttp.send();
      }
    </script>
  HTML

  BOTTOM_SCRIPTS_AUTH_HELPERS = "\n#{<<~JS.gsub(/^(?=.)/, '      ')}".freeze
    function authenticateUser(token) {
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
          if (document.head.querySelector('meta[name="user-signed-in"][content="false"]')) {
            location.reload();
          }
        }
      })
      .catch(function(error) {
        console.error('Error during authentication:', error);
      });
    }

    function getMetaContent(name) {
      var element = document.querySelector('meta[name="' + name + '"]');
      return element ? element.getAttribute('content') : '';
    }
  JS

  WEBCOMPONENTS_LOADER_SCRIPT = <<~HTML.chomp.freeze
    <script src="https://unpkg.com/@webcomponents/webcomponentsjs@2.2.10/webcomponents-loader.js"
            integrity="sha384-3HK5hxQbkFqOIxMbpROlRmRtYl2LBZ52t+tqcjzsmr9NJuOWQxl8RgQSyFvq2lhy"
            crossorigin="anonymous" defer></script>
  HTML

  ACTIONS_PREAMBLE = <<~HTML.freeze
    <script>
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
  HTML

  MODERATION_BUTTON_SVG = <<~HTML.chomp.freeze
    <svg width="24" height="24" class="crayons-icon" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg" aria-labelledby="d6cd43ffbad3fe639e2e95c901ee88c8">
                  <title id="d6cd43ffbad3fe639e2e95c901ee88c8">Moderation</title>
                  <path d="M3.783 2.826L12 1l8.217 1.826a1 1 0 01.783.976v9.987a6 6 0 01-2.672 4.992L12 23l-6.328-4.219A6 6 0 013 13.79V3.802a1 1 0 01.783-.976zM5 4.604v9.185a4 4 0 001.781 3.328L12 20.597l5.219-3.48A4 4 0 0019 13.79V4.604L12 3.05 5 4.604zM13 10h3l-5 7v-5H8l5-7v5z" />
                </svg>
  HTML

  FLUIDVIDS_SNIPPET = <<~JS.chomp
    if (document.getElementsByClassName('fluidvids').length === 0) {
            window.Fluidvids=function(a,b){"use strict";var c,d,e=b.head||b.head,f=".fluidvids-elem{position:absolute;top:0px;left:0px;width:100%;height:100%;border:none;}.fluidvids{width:100%;position:relative;}",g=function(a){return c=new RegExp("^(https?:)?//(?:"+d.join("|")+").*$","i"),c.test(a)},h=function(a){var c=b.createElement("div"),d=a.parentNode,attrH=a.getAttribute("height"),attrW=a.getAttribute("width"),hVal=(attrH&&!attrH.includes("%"))?parseInt(attrH,10):a.offsetHeight,wVal=(attrW&&!attrW.includes("%"))?parseInt(attrW,10):a.offsetWidth,e=(wVal&&hVal)?100*(hVal/wVal):56.25;d.insertBefore(c,a),a.className+=" fluidvids-elem",c.className+=" fluidvids",c.style.paddingTop=e+"%",c.appendChild(a)},i=function(){var a=b.createElement("div");a.innerHTML="<p>x</p><style>"+f+"</style>",e.appendChild(a.childNodes[1])},j=function(a){var c=a||{},e=c.selector||"iframe";d=c.players||["www.youtube.com","player.vimeo.com","clips.twitch.tv"];for(var f=b.querySelectorAll(e),j=0;j<f.length;j++){var k=f[j];g(k.src)&&h(k)}i()};return{init:j}}(window,document);
            Fluidvids.init({
              selector: ['iframe', 'object'], // runs querySelectorAll()
              players: ['www.youtube.com', 'player.vimeo.com', 'clips.twitch.tv'] // players to support
            });
          }
  JS

  QUICKIE_MODAL_SCRIPT = <<~HTML.chomp.gsub(/^(?=.)/, "    ")
    <script>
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
    </script>
  HTML

  QUICKIE_FORM_SCRIPT_EXPANDED = <<~HTML.chomp
    <script defer>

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


    </script>
  HTML

  module_function

  def h(str)
    ERB::Util.html_escape(str.to_s)
  end

  def u(str)
    ERB::Util.url_encode(str.to_s)
  end

  def j_raw(str)
    ActionController::Base.helpers.j(str.to_s)
  end

  def j_html(str)
    h(j_raw(str))
  end

  def legacy_brightness(hex, amount, only_values: false)
    Color::CompareHex.new([hex]).__send__(:legacy_brightness, amount, only_values)
  end

  def legacy_opacity(hex, amount)
    return unless /\A#?[0-9a-fA-F]{6}\z/.match?(hex)

    Color::CompareHex.new([hex]).__send__(:legacy_opacity, amount)
  end

  def legacy_truncate_h(text, max_chars)
    h(text.to_s.truncate(max_chars))
  end

  def legacy_format_date(unix_sec, utc_offset, fmt, abbr_months)
    t = Time.at(unix_sec).getlocal(utc_offset)
    formatted = fmt.gsub(/%b|%B|%-d|%-e|%d|%e|%Y|%y/) do |tok|
      case tok
      when "%b", "%B" then abbr_months[t.month - 1]
      when "%-d", "%-e" then t.day.to_s
      when "%d" then format("%02d", t.day)
      when "%e" then format("%2d", t.day)
      when "%Y" then format("%04d", t.year)
      when "%y" then format("%02d", t.year % 100)
      end
    end
    h(formatted)
  end

  def legacy_local_date(unix_sec, utc_offset, show_year, fmt_short, fmt_short_with_year, abbr_months)
    iso = Time.at(unix_sec).utc.strftime("%Y-%m-%dT%H:%M:%SZ")
    cls = show_year ? "date" : "date-no-year"
    fmt = show_year ? fmt_short_with_year : fmt_short
    "<time datetime=\"#{iso}\" class=\"#{cls}\">#{legacy_format_date(unix_sec, utc_offset, fmt, abbr_months)}</time>"
  end

  def legacy_sanitized_sidebar_ruby(text)
    ActionController::Base.helpers.sanitize(
      ActionController::Base.helpers.simple_format(text),
      tags: MarkdownProcessor::AllowedTags::SIDEBAR,
    )
  end

  def legacy_bb_style(color, placement_area, strip_bottom: false)
    return "" if color.nil? || color.strip.empty?

    out = +"border: 1px solid #{h(color)};"
    out << " border-bottom: none;" if placement_area.include?("fixed_") && !strip_bottom
    out
  end

  def legacy_bb_type_of(type_of)
    type_of == "external" ? "partner" : h(type_of.gsub("external", "partner"))
  end

  def legacy_bb_data_attrs(d)
    out = +"data-placement-area=\"#{h(d[1])}\""
    out << ' data-placement-hidden="true"' if d[13]
    out << " data-viewer-country=\"#{h(d[14])}\"" unless d[14].nil?
    out << ' data-anonymous-tracking-allowed="true"' if d[15]
    out
  end

  def legacy_bb_header(c, d)
    id_str = d[0].nil? ? "" : d[0].to_s
    custom_label = d[9].nil? || d[9].strip.empty? ? nil : d[9]
    has_org = !d[17].nil?
    comm_or_ext = d[5] == "community" || d[5] == "external"

    out = +"<div class=\"crayons-bb__header relative\">\n"
    if (has_org || custom_label) && comm_or_ext
      out << "    <div class=\"flex\">\n"
      if custom_label
        out << "        <div class=\"crayons-bb__title\">#{h(custom_label)}</div>\n"
      elsif d[17] && d[18] && d[19]
        out << "        <a href=\"#{h(d[17])}\" target=\"_blank\" rel=\"noopener\" class=\"flex\" " \
               "style=\"align-items: center;\">\n          <img width=\"20\" height=\"20\" " \
               "class=\"radius-default crayons-bb__image\" src=\"#{h(d[19])}\" alt=\"profile\" " \
               "loading=\"lazy\" />\n          <div class=\"crayons-bb__title ml-2\">#{h(d[18])}</div>\n" \
               "        </a>\n"
      end
      if d[5] == "external"
        out << "        <span class=\"crayons-bb__indicator c-indicator c-indicator--subtle " \
               "c-indicator--round fs-2xs fw-medium ml-2 py-1 px-2\">#{h(c[1])}</span>\n"
      end
      out << "    </div>\n"
    else
      out << "    <div class=\"crayons-bb__title\">#{h(custom_label || c[0])}</div>\n"
    end

    out << "\n  <button id=\"sponsorship-dropdown-trigger-#{id_str}\" " \
           "aria-controls=\"sponsorship-dropdown-#{id_str}\" aria-expanded=\"false\" aria-haspopup=\"true\"\n" \
           "    class=\"dropBtn crayons-bb__dropdown crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\"\n" \
           "    aria-label=\"#{h(c[2])}\">\n      #{c[7]}\n  </button>\n\n" \
           "  <div id=\"sponsorship-dropdown-#{id_str}\" class=\"crayons-dropdown bb-dropdown right-0\">\n" \
           "    <ul class=\"list-none m-0\">\n        <li>\n          " \
           "<a class=\"crayons-link crayons-link--block\" href='/billboards'>\n            #{c[8]}\n" \
           "            #{h(c[3])}\n          </a>\n        </li>\n      <li>\n        " \
           "<a class=\"crayons-link crayons-link--block\" href='/settings/customization#sponsors'>\n" \
           "          #{c[9]}\n          #{h(c[4])}\n        </a>\n      </li>\n"
    if d[16]
      out << "        <li class=\"js-admin-billboard-link hidden\">\n          " \
             "<a class=\"crayons-link crayons-link--block\" href=\"/admin/customization/billboards/#{id_str}/edit\" " \
             "data-no-instant>\n            #{c[10]}\n            #{h(c[5])}\n          </a>\n        </li>\n"
    end
    out << "      <hr />\n      <li>\n        " \
           "<a class=\"crayons-link crayons-link--block\" href=\"/report-abuse?billboard=#{id_str}\">\n" \
           "          #{c[11]}\n          #{h(c[6])}\n        </a>\n      </li>\n    </ul>\n  </div>\n</div>"
    out
  end

  # 1. `ForemNative.ssr_render_billboard`
  def legacy_ssr_billboard(c, d)
    out = +LONG_BB_BASE_STYLE
    out << NON_EMBED_BILLBOARD_STYLE unless d[2]
    out << "</style>\n\n"

    id_str = d[0].nil? ? "" : d[0].to_s
    has_survey = d[20].include?("ltag-survey")
    special = d[6] || ""
    dismissal = d[7] || ""
    art_id = d[11].nil? ? "" : d[11].to_s
    page_id = d[10].nil? ? "" : d[10].to_s

    if d[3] == "plain" || d[2]
      out << "  <div\n"
      out << "    class=\"crayons-bb--plain\"\n" unless d[2]
      out << "    style=\"#{legacy_bb_style(d[4], d[1])}\"\n" \
             "    data-display-unit data-id=\"#{id_str}\"\n    #{legacy_bb_data_attrs(d)}\n" \
             "    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n" \
             "    data-context-type=\"#{h(d[12])}\"\n    data-special=\"#{h(special)}\"\n" \
             "    data-article-id=\"#{art_id}\"\n    data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n" \
             "      #{d[21]}\n  </div>\n"
    elsif d[1].start_with?("feed_")
      out << "  <div class=\"crayons-story crayons-story__billboard bb-placement js-billboard\"\n" \
             "    style=\"#{legacy_bb_style(d[4], d[1])}\"\n" \
             "    data-display-unit data-id=\"#{id_str}\"\n    #{legacy_bb_data_attrs(d)}\n" \
             "    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n" \
             "    data-context-type=\"#{h(d[12])}\"\n    data-dismissal-sku=\"#{h(dismissal)}\"\n" \
             "    data-special=\"#{h(special)}\"\n    data-article-id=\"#{art_id}\"\n" \
             "    data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n" \
             "    <div class=\"crayons-story__body\">\n      <div class=\"crayons-story__top flex\">\n" \
             "        #{legacy_bb_header(c, d)}\n"
      if d[7] && !d[7].strip.empty?
        out << "          <button id=\"sponsorship-close-trigger-#{id_str}\" " \
               "aria-controls=\"sponsorship-close-#{id_str}\"\n" \
               "            class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\">\n" \
               "              #{c[12]}\n          </button>\n"
      end
      out << "      </div>\n      <div class=\"crayons-story__indention-billboard\">\n" \
             "        <div class=\"text-styles text-styles--billboard\">\n          #{d[21]}\n" \
             "        </div>\n      </div>\n    </div>\n  </div>\n"
    elsif d[1] == "home_hero"
      out << "  <div class=\"crayons-card crayons-card--secondary crayons-bb crayons-story__billboard " \
             "hero-billboard js-billboard\"\n    style=\"#{legacy_bb_style(d[4], d[1])}\"\n" \
             "    data-display-unit data-id=\"#{id_str}\"\n    #{legacy_bb_data_attrs(d)}\n" \
             "    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n" \
             "    data-context-type=\"#{h(d[12])}\"\n    data-dismissal-sku=\"#{h(dismissal)}\"\n" \
             "    data-special=\"#{h(special)}\"\n    data-article-id=\"#{art_id}\"\n" \
             "    data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n    <div class=\"flex\">\n" \
             "      #{legacy_bb_header(c, d)}\n      <button id=\"sponsorship-close-trigger-#{id_str}\" " \
             "aria-controls=\"sponsorship-close-#{id_str}\"\n" \
             "        class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\">\n" \
             "          #{c[12]}\n      </button>\n    </div>\n" \
             "    <div class=\"p-1 text-styles text-styles--billboard\">\n      #{d[21]}\n    </div>\n  </div>\n"
    elsif %w[post_fixed_bottom page_fixed_bottom].include?(d[1])
      is_persistent = special == "persistent"
      out << "  <div class=\"crayons-card crayons-card--secondary crayons-bb popover-billboard " \
             "crayons-story__billboard js-billboard fixed bottom-0 left-0 right-0\"\n" \
             "    style=\"#{legacy_bb_style(d[4], d[1])}\"\n" \
             "    data-display-unit data-id=\"#{id_str}\"\n    #{legacy_bb_data_attrs(d)}\n" \
             "    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n" \
             "    data-context-type=\"#{h(d[12])}\"\n    data-dismissal-sku=\"#{h(dismissal)}\"\n" \
             "    data-special=\"#{h(special)}\"\n    data-browser-context=\"#{h(d[8] || '')}\"\n"
      out << if d[1] == "post_fixed_bottom" && !d[11].nil?
               "      data-article-id=\"#{art_id}\"\n"
             else
               "      data-page-id=\"#{page_id}\"\n"
             end
      out << "    data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n" \
             "    <div class=\"popover-billboard__header flex\">\n      #{legacy_bb_header(c, d)}\n" \
             "      <button id=\"sponsorship-close-trigger-#{id_str}\" " \
             "aria-controls=\"sponsorship-close-#{id_str}\"\n" \
             "        aria-label=\"#{is_persistent ? 'Minimize billboard' : 'Dismiss billboard'}\"\n" \
             "        class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon popover-billboard__close\">\n" \
             "          #{is_persistent ? c[13] : c[12]}\n      </button>\n    </div>\n" \
             "    <div class=\"popover-billboard__content text-styles text-styles--billboard\">\n" \
             "      #{d[21]}\n    </div>\n"
      if is_persistent && d[22] && !d[22].strip.empty?
        out << "      <template class=\"js-minimized-template\">\n" \
               "        <div class=\"crayons-card crayons-card--secondary crayons-bb bb-placement js-billboard\"\n" \
               "          style=\"#{legacy_bb_style(d[4], d[1], strip_bottom: true)}\"\n" \
               "          data-display-unit data-id=\"#{id_str}\"\n          #{legacy_bb_data_attrs(d)}\n" \
               "          data-category-click=\"click\"\n          data-category-impression=\"impression\"\n" \
               "          data-context-type=\"#{h(d[12])}\"\n          data-special=\"#{h(special)}\"\n" \
               "          data-article-id=\"#{art_id}\"\n          data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n" \
               "          #{legacy_bb_header(c, d)}\n" \
               "          <div class=\"p-1 pt-3 text-styles text-styles--billboard\">\n" \
               "            #{d[23] || ''}\n          </div>\n        </div>\n      </template>\n"
      end
      out << "  </div>\n"
    elsif %w[post_body_bottom post_body_bottom_secondary].include?(d[1])
      long_bb = d[20].length > 750 && !has_survey
      out << "  <div class=\"crayons-card crayons-card--secondary crayons-bb js-billboard body-billboard mb-2 mt-6\"\n" \
             "    style=\"#{legacy_bb_style(d[4], d[1])}\"\n" \
             "    data-display-unit data-id=\"#{id_str}\"\n    #{legacy_bb_data_attrs(d)}\n" \
             "    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n" \
             "    data-context-type=\"#{h(d[12])}\"\n    data-dismissal-sku=\"#{h(dismissal)}\"\n" \
             "    data-special=\"#{h(special)}\"\n    data-article-id=\"#{art_id}\"\n" \
             "    data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n" \
             "    <div class=\"crayons-story__top flex\">\n      #{legacy_bb_header(c, d)}\n"
      if d[7] && !d[7].strip.empty?
        out << "        <button id=\"sponsorship-close-trigger-#{id_str}\" " \
               "aria-controls=\"sponsorship-close-#{id_str}\"\n" \
               "          class=\"crayons-btn crayons-btn--s crayons-btn--ghost crayons-btn--icon\">\n" \
               "            #{c[12]}\n        </button>\n"
      end
      out << "    </div>\n    <div class=\"p-1 pt-3 text-styles text-styles--billboard " \
             "#{long_bb ? 'long-bb-body' : ''}\">\n      #{d[21]}\n    </div>\n"
      if long_bb
        out << "      <div class=\"long-bb-bottom\"></div>\n      <div class=\"crayons-card__footer\">\n" \
               "        <button class=\"c-cta c-cta--branded billboard-readmore-button\">\n" \
               "          Read More\n        </button>\n      </div>\n"
      end
      out << "  </div>\n"
    else
      out << "  <div class=\"crayons-card crayons-card--secondary crayons-bb bb-placement js-billboard\"\n" \
             "    style=\"#{legacy_bb_style(d[4], d[1])}\"\n" \
             "    data-display-unit data-id=\"#{id_str}\"\n    #{legacy_bb_data_attrs(d)}\n" \
             "    data-category-click=\"click\"\n    data-category-impression=\"impression\"\n" \
             "    data-context-type=\"#{h(d[12])}\"\n    data-special=\"#{h(special)}\"\n" \
             "    data-article-id=\"#{art_id}\"\n    data-type-of=\"#{legacy_bb_type_of(d[5])}\">\n" \
             "    #{legacy_bb_header(c, d)}\n" \
             "    <div class=\"p-1 pt-3 text-styles text-styles--billboard\">\n      #{d[21]}\n    </div>\n  </div>\n"
    end

    out << "  <script>#{c[14]}</script>\n" if has_survey
    out
  end

  def legacy_layout_styles(c, qualifier)
    "<link rel=\"stylesheet\" href=\"#{h(c[29])}\" media=\"all\" id=\"#{qualifier}-minimal-stylesheet\" />\n" \
      "<link rel=\"stylesheet\" href=\"#{h(c[30])}\" media=\"all\" id=\"#{qualifier}-views-stylesheet\" />\n" \
      "<link rel=\"stylesheet\" href=\"#{h(c[31])}\" media=\"all\" id=\"#{qualifier}-crayons-stylesheet\" />"
  end

  def legacy_layout_top_bar(c, r)
    out = +"<div class=\"navigation-progress\" id=\"navigation-progress\"></div>\n"
    if c[9] && !c[9].strip.empty? && c[9] != "#ffffff"
      acc = h(c[9])
      out << "  <style>\n    body:not(.dark-theme) #topbar {background: #{acc} }\n" \
             "    body:not(.dark-theme) #topbar .c-link, body:not(.dark-theme) #topbar .c-cta, " \
             "body:not(.dark-theme) #topbar .c-btn {color: white !important; border-color: white !important}\n" \
             "    body:not(.dark-theme) #topbar .crayons-header--search .c-btn { color: #{acc} !important; }\n" \
             "    body:not(.dark-theme) #topbar .c-link[aria-current='page'], body:not(.dark-theme) " \
             "#topbar .c-link.c-link--current { background-color: rgba(255,255,255,0.1) !important; }\n" \
             "    body:not(.dark-theme) #topbar .crayons-dropdown .c-link { color: #333 !important; }\n" \
             "    </style>\n"
    end
    if r[43] && !r[43].strip.empty?
      bg = h(r[43])
      tc = h(r[44] && !r[44].strip.empty? ? r[44] : "#ffffff")
      aw = h(r[45] || r[43])
      out << "  <style>\n    #topbar { background: #{bg} !important; }\n" \
             "    #topbar .c-link, #topbar .c-cta, #topbar .c-btn {\n      color: #{tc} !important;\n" \
             "      border-color: #{tc} !important;\n    }\n" \
             "    body:not(.dark-theme) #topbar .crayons-header--search .c-btn {\n" \
             "      color: #{aw} !important;\n    }\n" \
             "    body.dark-theme #topbar .crayons-header--search .c-btn {\n" \
             "      color: #{bg} !important;\n    }\n" \
             "    #topbar .c-link[aria-current='page'], #topbar .c-link.c-link--current {\n" \
             "      background-color: rgba(255,255,255,0.1) !important;\n    }\n" \
             "    #topbar .crayons-dropdown .c-link {\n      color: #333333 !important;\n    }\n  </style>\n"
    end
    out << "\n<header id=\"topbar\" class=\"crayons-header topbar print-hidden\">\n" \
           "  <span id=\"route-change-target\" tabindex=\"-1\"></span>\n" \
           "  <a href=\"#main-content\" class=\"skip-content-link\">#{h(c[68])}</a>\n" \
           "  <div class=\"crayons-header__container\">\n    <span class=\"inline-block m:hidden \">\n" \
           "      <button class=\"c-btn c-btn--icon-alone js-hamburger-trigger mx-2\">\n" \
           "        #{c[82]}\n      </button>\n    </span>\n" \
           "    <a href=\"#{h(r[35])}\" class=\"site-logo\" aria-label=\"#{h(c[69])}\"" \
           "#{r[8] ? ' data-no-instant' : ''}>\n"
    if c[63] && !c[63].strip.empty?
      ar = c[64] && !c[64].strip.empty? ? "aspect-ratio: #{h(c[64])}" : ""
      out << "    <img class=\"site-logo__img\"\n         src=\"#{h(c[63])}\"\n" \
             "         style=\"#{ar}\"\n         alt=\"#{h(c[0])}\">\n"
    else
      out << "    <span class=\"site-logo__community-name truncate-at-2\">\n      #{h(c[0])}\n    </span>\n"
    end
    placeholder = r[7] ? c[70] : c[71]
    out << "</a>\n\n    <div class=\"crayons-header--search js-search-form\" id=\"header-search\">\n" \
           "      <form accept-charset=\"UTF-8\" method=\"get\" action=\"#{h(r[36])}\" role=\"search\">\n" \
           "        <div class=\"crayons-fields crayons-fields--horizontal\">\n" \
           "          <div class=\"crayons-field flex-1 relative\">\n" \
           "            <input id=\"search-input\" class=\"crayons-header--search-input crayons-textfield " \
           "js-search-input\" type=\"text\" id=\"nav-search\" name=\"q\" placeholder=\"#{h(placeholder)}\" " \
           "autocomplete=\"off\" />\n            <button type=\"submit\" aria-label=\"#{h(c[72])}\" " \
           "class=\"c-btn c-btn--icon-alone absolute inset-px right-auto mt-0 py-0\">\n" \
           "              #{c[83]}\n            </button>\n\n" \
           "            <a class=\"crayons-header--search-brand-indicator\" " \
           "href=\"https://www.algolia.com/developers/?utm_source=devto&utm_medium=referral\" " \
           "target=\"_blank\" rel=\"noopener noreferrer\">\n"
    out << "                #{h(c[73])}\n                #{c[85]}\n" if c[13]
    out << "            </a>\n          </div>\n        </div>\n      </form>\n    </div>\n\n" \
           "    <div class=\"flex items-center h-100 ml-auto\">\n"
    if r[1]
      out << "        <a class=\"c-link c-link--icon-alone c-link--block m:hidden \" id=\"search-link\" " \
             "aria-label=\"#{h(c[72])}\" href=\"#{h(r[36])}\">\n          #{c[84]}\n        </a>\n" \
             "        <span class=\"hidden m:flex ml-auto\">\n"
      if r[10]
        out << "            <button \n              class=\"c-cta c-cta--branded mr-2 whitespace-nowrap\" \n" \
               "              onclick=\"window.openSubforemModal()\">\n              #{h(c[74])}\n            </button>\n"
      else
        out << "            <a class=\"c-cta c-cta--branded mr-2 whitespace-nowrap #{h(r[34])}\" " \
               "href=\"#{h(r[37])}\">#{h(c[74])}</a>\n"
      end
      out << "\n          <span class=\"trusted-visible-block\">\n            " \
             "<a id=\"moderation-link\" class=\"c-link c-link--icon-alone c-link--block mx-1\" " \
             "aria-label=\"#{h(c[75])}\" href=\"#{h(r[38])}\">\n              #{c[86]}\n            </a>\n" \
             "          </span>\n          <style>\n            .subforem-moderator-visible-block {\n" \
             "                display: none !important;\n            }\n" \
             "            body.subforem-moderator-status-true .subforem-moderator-visible-block {\n" \
             "              display: block !important;\n            }\n          </style>\n" \
             "          <span class=\"subforem-moderator-visible-block\">\n            " \
             "<a id=\"manage-subforem-link\" class=\"c-link c-link--icon-alone c-link--block mx-1\" " \
             "aria-label=\"#{h(c[76])}\" href=\"#{h(r[39])}\">\n              #{c[87]}\n            </a>\n" \
             "          </span>\n        </span>\n\n        <a href=\"#{h(r[40])}\" id=\"notifications-link\" " \
             "class=\"c-link c-link--icon-alone c-link--block mx-1\" aria-label=\"#{h(c[77])}\">\n" \
             "          #{c[88]}\n          <span class=\"c-indicator c-indicator--danger hidden\" " \
             "id=\"notifications-number\"></span>\n        </a>\n\n" \
             "        <div class=\"crayons-header__menu mx-1\" id=\"crayons-header__menu\">\n" \
             "          <button type=\"button\" class=\"c-btn c-btn--icon-alone radius-full p-1\" " \
             "id=\"member-menu-button\" aria-label=\"#{h(c[78])}\" aria-expanded=\"false\">\n" \
             "            <span class=\"crayons-avatar crayons-avatar--l\" " \
             "style=\"--profile-brand-color: #{h(r[33])};\"><img class=\"crayons-avatar__image\" alt=\"\" " \
             "id=\"nav-profile-image\" /></span>\n          </button>\n          #{r[30]}\n        </div>\n"
    else
      out << "        <div class=\"flex\" id=\"authentication-top-nav-actions\">\n" \
             "          <span class=\"hidden m:block\">\n            <a href=\"#{h(r[41])}\" " \
             "class=\"c-link c-link--block mr-2 whitespace-nowrap ml-auto\" data-no-instant>\n" \
             "              #{h(c[79])}\n            </a>\n          </span>\n\n" \
             "          <a href=\"#{h(r[42])}\" data-tracking-id=\"ca_top_nav\" data-tracking-source=\"top_navbar\" " \
             "class=\"c-cta c-cta--branded whitespace-nowrap mr-2\" data-no-instant>\n" \
             "            #{h(c[80])}\n          </a>\n        </div>\n"
    end
    out << "    </div>\n  </div>\n"
    out << TOPBAR_SIGNED_IN_SCRIPT if r[1]
    out << "</header>\n\n<div class=\"hamburger\">\n  <div class=\"hamburger__content\">\n" \
           "    <header class=\"hamburger__content__header\">\n" \
           "      <h2 class=\"fs-l fw-bold flex-1 break-word lh-tight\">#{h(c[0])}</h2>\n\n" \
           "      <button class=\"c-btn c-btn--icon-alone js-hamburger-trigger shrink-0\" " \
           "aria-label=\"#{h(c[81])}\">\n        #{c[89]}\n      </button>\n    </header>\n\n" \
           "    <div class=\"p-2 js-navigation-links-container\" id=\"authentication-hamburger-actions\">\n" \
           "    </div>\n  </div>\n  <div class=\"hamburger__overlay js-hamburger-trigger\"></div>\n</div>"
    out
  end

  def legacy_bottom_scripts(r)
    default_url = r[48] || ""
    out = +"<script data-no-instant>\n  var userSignedIn = #{r[1] ? 'true' : 'false'};\n" \
           "  if (document.readyState === 'complete' || document.readyState === 'interactive') {\n" \
           "    initAuth();\n  } else {\n    document.addEventListener('DOMContentLoaded', initAuth);\n  }\n\n" \
           "  function initAuth() {\n"
    if r[47] && !r[47].strip.empty?
      out << "      var iframe = document.createElement('iframe');\n      iframe.style.display = 'none';\n" \
             "      iframe.src = '#{r[1] ? '' : h(default_url)}/auth_pass/iframe?passed_domain=' + " \
             "encodeURIComponent(window.location.origin || (window.location.protocol + '//' + window.location.host));\n\n" \
             "      document.body.appendChild(iframe);\n\n      window.addEventListener('message', function(event) {\n" \
             "        if (event.origin !== '#{h(default_url)}' && event.origin !== window.location.origin) {\n" \
             "          return;\n        }\n\n        var data = event.data;\n\n" \
             "        if (data.authenticated && !userSignedIn) {\n" \
             "          var redirectUrl = '#{j_raw(r[47])}';\n          if (window.location.hash) {\n" \
             "            redirectUrl += window.location.hash;\n          }\n" \
             "          window.location.replace(redirectUrl);\n" \
             "        } else if (data.authenticated && data.mobileToken && window.ReactNativeWebView && " \
             "window.ReactNativeWebView.postMessage) {\n" \
             "          window.ReactNativeWebView.postMessage(JSON.stringify({\n            action: 'login',\n" \
             "            token: data.mobileToken,\n          }));\n        }\n      });\n"
    else
      if r[1] || !default_url.strip.empty?
        out << "        var iframe = document.createElement('iframe');\n        iframe.style.display = 'none';\n" \
               "        iframe.src = '#{r[1] ? '' : h(default_url)}/auth_pass/iframe?passed_domain=' + " \
               "encodeURIComponent(window.location.origin || (window.location.protocol + '//' + window.location.host));\n\n" \
               "        document.body.appendChild(iframe);\n\n        window.addEventListener('message', function(event) {\n" \
               "          if (event.origin !== '#{h(default_url)}' && event.origin !== window.location.origin) {\n" \
               "            return;\n          }\n\n          var data = event.data;\n\n" \
               "          if (data.authenticated && !userSignedIn) {\n            authenticateUser(data.token);\n" \
               "          } else if (data.authenticated && data.mobileToken && window.ReactNativeWebView && " \
               "window.ReactNativeWebView.postMessage) {\n" \
               "            window.ReactNativeWebView.postMessage(JSON.stringify({\n              action: 'login',\n" \
               "              token: data.mobileToken,\n            }));\n          }\n        });\n"
      end
      out << BOTTOM_SCRIPTS_AUTH_HELPERS
    end
    out << "  }\n</script>"
    out
  end

  # 2. `ForemNative.ssr_render_application_layout`
  def legacy_ssr_application_layout(c, r)
    out = +"<!DOCTYPE html>\n<html lang=\"en\">\n  <head>\n"
    if r[1] && r[3]
      ft = r[4]
      if ft.strip.empty? || ft == "discover"
        out << "        <link rel=\"preload\" href=\"/stories/feed/?page=1&type_of=discover\" " \
               "as=\"fetch\" crossorigin=\"same-origin\">\n"
      elsif ft == "following"
        out << "        <link rel=\"preload\" href=\"/stories/feed/?page=1&type_of=following\" " \
               "as=\"fetch\" crossorigin=\"same-origin\">\n"
      elsif ft == "curated"
        out << "        <link rel=\"preload\" href=\"/stories/feed/?page=1&type_of=curated\" " \
               "as=\"fetch\" crossorigin=\"same-origin\">\n"
      end
      %w[feed_first feed_second feed_third].each do |area|
        out << "      <link rel=\"preload\" href=\"/#{h(c[17])}/#{area}\" as=\"fetch\" crossorigin=\"same-origin\">\n"
      end
      out << "      <link rel=\"preload\" href=\"/sidebars/home\" as=\"fetch\" crossorigin=\"same-origin\">\n"
    end
    out << "    <meta charset=\"utf-8\">\n    <title>#{r[16]}</title>\n    #{r[17]}\n"
    unless r[0]
      out << "      <meta name=\"last-updated\" content=\"#{h(r[14])}\">\n" \
             "      <meta name=\"user-signed-in\" content=\"#{r[1] ? 'true' : 'false'}\">\n" \
             "      <meta name=\"head-cached-at\" content=\"#{r[15]}\">\n" \
             "      <meta name=\"environment\" content=\"#{h(c[2])}\">\n" \
             "      #{legacy_layout_styles(c, 'main')}\n      #{c[32]}\n"
      out << "        #{c[33]}\n" if r[5] == "events"
      out << "        #{c[34]}\n" if r[6] || %w[comments podcast_episodes notifications].include?(r[5])
      out << "        #{c[35]}\n" if r[5] == "articles_search" || c[3]
      [
        ["search-script", c[38]], ["mermaid-script", c[39]], ["page-embed-sandbox-script", c[40]],
        ["comment-textarea-script", c[41]], ["emoji-picker-script", c[42]], ["window-modal-script", c[43]],
        ["postscribe-script", c[44]], ["media-playback-script", c[45]]
      ].each { |k, v| out << "      <meta name=\"#{k}\" content=\"#{h(v)}\">\n" }
      if c[23]
        out << "        <meta name=\"betterstack-errors-script\" content=\"#{h(c[46])}\">\n"
      elsif c[26]
        out << "        <meta name=\"honeybadger-script\" content=\"#{h(c[47])}\">\n"
      end
      [
        ["comments-page-script", c[48]], ["event-signup-buttons-script", c[49]],
        ["preact-runtime-script", c[50]], ["apexcharts-runtime-script", c[51]]
      ].each { |k, v| out << "      <meta name=\"#{k}\" content=\"#{h(v)}\">\n" }
      out << "        #{c[36]}\n" if c[12]
      out << "        #{c[37]}\n" if r[1]
      out << "      <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0, viewport-fit=cover\">\n" \
             "      #{c[52]}\n" \
             "      <link rel=\"apple-touch-icon\" href=\"#{h(c[53])}\">\n" \
             "      <link rel=\"apple-touch-icon\" sizes=\"152x152\" href=\"#{h(c[54])}\">\n" \
             "      <link rel=\"apple-touch-icon\" sizes=\"180x180\" href=\"#{h(c[53])}\">\n" \
             "      <link rel=\"apple-touch-icon\" sizes=\"167x167\" href=\"#{h(c[55])}\">\n" \
             "      <link href=\"#{h(c[56])}\" rel=\"icon\" sizes=\"192x192\" />\n" \
             "      <link href=\"#{h(c[57])}\" rel=\"icon\" sizes=\"128x128\" />\n" \
             "      <meta name=\"apple-mobile-web-app-title\" content=\"#{h(c[1])}\">\n" \
             "      <meta name=\"application-name\" content=\"#{h(c[1])}\">\n" \
             "      <meta name=\"theme-color\" content=\"#ffffff\" media=\"(prefers-color-scheme: light)\">\n" \
             "      <meta name=\"theme-color\" content=\"#000000\" media=\"(prefers-color-scheme: dark)\">\n" \
             "      <link rel=\"search\" href=\"#{h(c[61])}\" type=\"application/opensearchdescription+xml\" " \
             "title=\"#{h(c[0])}\" />\n\n" \
             "      <link rel=\"describedby\" href=\"#{h(c[62])}\" type=\"text/plain\" " \
             "title=\"Guidance for AI agents\" />\n\n" \
             "      <meta property=\"forem:name\" content=\"#{h(c[0])}\" />\n" \
             "      <meta property=\"forem:logo\" content=\"#{h(c[58])}\" />\n" \
             "      <meta property=\"forem:domain\" content=\"#{h(c[1])}\" />\n"
    end
    out << "    #{c[10]}\n  </head>\n"
    unless r[0]
      out << "    <body\n      class=\"#{h(c[4])}-article-body default-header#{r[2] ? ' hidden-shell' : ''}\"\n" \
             "      data-user-status=\"#{r[1] ? 'logged-in' : 'logged-out'}\"\n" \
             "      data-is-root-subforem=\"#{r[9] ? 'true' : 'false'}\"\n"
      out << "        data-subforem-id=\"#{r[12]}\"\n" unless r[12].nil?
      out << "      data-side-nav-visible=\"#{r[11] ? 'true' : 'false'}\"\n" \
             "      data-community-name=\"#{j_html(c[0])}\"\n" \
             "      data-subscription-icon=\"#{h(c[59])}\"\n" \
             "      data-community-leader-icon=\"#{h(c[60])}\"\n" \
             "      data-locale=\"#{j_html(c[67])}\"\n"
      if c[23]
        out << "        data-betterstack-errors-dsn=\"#{j_html(c[24])}\"\n"
        out << "          data-betterstack-errors-environment=\"#{j_html(c[25])}\"\n" unless c[25].strip.empty?
      elsif c[26]
        out << "        data-honeybadger-key=\"#{j_html(c[27])}\"\n"
      end
      out << "      data-deployed-at=\"#{j_html(c[21])}\"\n" \
             "      data-latest-commit-id=\"#{j_html(c[22])}\"\n" \
             "      data-cookie-banner-user-context=\"#{j_html(c[19])}\"\n" \
             "      data-cookie-banner-platform-context=\"#{j_html(c[20])}\"\n" \
             "      data-algolia-id=\"#{c[14] ? j_html(c[15]) : ''}\"\n" \
             "      data-algolia-search-key=\"#{c[14] ? j_html(c[16]) : ''}\"\n" \
             "      data-algolia-display=\"#{c[13] ? 'true' : 'false'}\"\n" \
             "      data-dynamic-url-component=\"#{h(c[17])}\"\n" \
             "      data-ga4-tracking-id=\"#{j_html(c[18])}\"\n" \
             "      data-global-feature-flags-enabled=\"#{j_html(r[13])}\"\n" \
             "      data-style-fingerprint=\"#{h(c[28])}\">\n" \
             "      <script data-no-instant>\n        (function() {\n" \
             "          const isEmbeddedFrame = window.frameElement || (function() { try { return window.self !== window.top; } catch (e) { return true; } })() || new URLSearchParams(window.location.search).get('mode') === 'embed';\n" \
             "          if (navigator.userAgent === 'ForemWebView/1' || isEmbeddedFrame) {\n" \
             "            document.body.classList.add(\"hidden-shell\");\n          }\n" \
             "          window.Forem = window.Forem || {};\n" \
             "          window.Forem.revealBillboardPlacement = window.Forem.revealBillboardPlacement || function (placementArea) {\n" \
             "            (window.Forem.queuedBillboardPlacementReveals = window.Forem.queuedBillboardPlacementReveals || []).push(placementArea);\n" \
             "          };\n"
      if c[65] && !c[65].strip.empty?
        out << "            if (new Date() > new Date(\"#{h(c[65])}\")) {\n" \
               "              document.body.dataset.sideNavVisible = \"false\";\n            }\n"
      end
      if !r[2] && c[66] && !c[66].strip.empty?
        out << "            if (new Date() > new Date(\"#{h(c[66])}\")) {\n" \
               "              document.body.dataset.sideNavVisible = \"true\";\n            }\n"
      end
      valid_hex = /\A#?[0-9a-fA-F]{6}\z/.match?(c[5])
      b_light = valid_hex ? legacy_brightness(c[5], 1.35, only_values: true) : h(c[6])
      b_mid = valid_hex ? legacy_brightness(c[5], 1.0, only_values: true) : h(c[7])
      b_dark = valid_hex ? legacy_brightness(c[5], 0.8, only_values: true) : h(c[8])
      out << "        })();\n      </script>\n\n      #{legacy_layout_styles(c, 'secondary')}\n" \
             "      <div id=\"body-styles\">\n        <style>\n          :root {\n" \
             "            --accent-brand-lighter-rgb: #{b_light};\n" \
             "            --accent-brand-rgb: #{b_mid};\n" \
             "            --accent-brand-darker-rgb: #{b_dark};\n          }\n        </style>\n      </div>\n"
      out << "        #{r[28]}\n" if r[1] && !r[28].empty?
      out << "      <div id=\"audiocontent\" data-podcast=\"\">\n        #{r[18]}\n      </div>\n"
      unless r[2]
        out << "          #{r[29]}\n" unless r[29].empty?
        out << "        #{legacy_layout_top_bar(c, r)}\n" \
               "        <div id=\"active-broadcast\" class=\"broadcast-wrapper\"></div>\n"
      end
    end
    out << "<div id=\"page-content\" class=\"wrapper #{h(r[20])}\" data-current-page=\"#{h(r[21])}\" " \
           "data-preact-runtime-src=\"#{h(c[50])}\" data-apexcharts-runtime-src=\"#{h(c[51])}\">\n"
    if r[22]
      out << "    <div class=\"crayons-banner\" id=\"setup-banner\" aria-live=\"polite\">\n      #{r[22]}\n    </div>\n"
    end
    out << "  <div id=\"page-content-inner\" data-internal-nav=\"#{r[0] ? 'true' : 'false'}\" " \
           "data-viewable-id=\"#{r[23].nil? ? '' : r[23]}\" data-viewable-type=\"#{r[24] ? h(r[24]) : ''}\">\n" \
           "    <div id=\"page-route-change\" class=\"screen-reader-only\" aria-live=\"polite\" " \
           "aria-atomic=\"true\"></div>\n\n"
    if !r[2] && r[25] && r[26]
      out << "      <aside id=\"hero-html-wrapper\" aria-label=\"Campaign banner\" class=\"overflow-x-hidden\" " \
             "data-name=\"#{h(r[25])}\">\n        <script>\n          (function() {\n" \
             "            var el = document.getElementById('hero-html-wrapper');\n" \
             "            if (el && localStorage.getItem('exited_hero') === el.dataset.name) {\n" \
             "              el.style.display = 'none';\n            }\n          })();\n        </script>\n" \
             "        #{r[26]}\n      </aside>\n"
    end
    out << "    #{r[19]}\n    <div id=\"runtime-banner-container\"></div>\n" \
           "    <div id=\"i18n-translations\" data-locale=\"#{h(c[67])}\" data-translations=\"#{r[27]}\"></div>\n" \
           "  </div>\n</div>\n"
    unless r[0]
      out << "#{r[31]}\n" if !r[2] && !r[31].empty?
      out << "  <div id=\"reaction-category-resources\" class=\"hidden\" aria-hidden=\"true\">\n"
      c[90].each_slice(4) do |src, nm, sl, pos|
        out << "    <img data-name=\"#{h(nm)}\" data-slug=\"#{h(sl)}\" data-position=\"#{h(pos)}\" " \
               "src=\"#{h(src)}\" width=\"18\" height=\"18\" />\n"
      end
      out << "</div>\n"
      out << "    #{legacy_bottom_scripts(r)}\n" if r[46]
      out << "  #{c[11]}\n"
      out << "    #{r[32]}\n" if !r[2] && r[1] && r[10] && !r[32].empty?
      out << "  \n  </body>\n  </html>\n"
    end
    out
  end

  def legacy_meta_keywords_article(cached_tag_list, setting)
    return "" if setting.strip.empty?

    prefix = cached_tag_list.strip.empty? ? "" : "#{h(cached_tag_list)}, "
    "<meta name=\"keywords\" content=\"#{prefix}#{h(setting)}\">"
  end

  # 3. `ForemNative.ssr_render_article_page_meta`
  def legacy_ssr_article_page_meta(a)
    out = +"<link rel=\"preload\" href=\"/reactions?article_id=#{a[0]}\" as=\"fetch\" crossorigin=\"same-origin\">\n" \
           "<link rel=\"canonical\" href=\"#{h(a[1])}\" />\n" \
           "<meta name=\"description\" content=\"#{h(a[2])}\">\n" \
           "#{legacy_meta_keywords_article(a[3], a[4])}\n\n" \
           "<meta property=\"og:type\" content=\"article\" />\n" \
           "<meta property=\"og:url\" content=\"#{h(a[5])}\" />\n" \
           "<meta property=\"og:title\" content=\"#{h(a[6])}\" />\n" \
           "<meta property=\"og:description\" content=\"#{h(a[7])}\" />\n" \
           "<meta property=\"og:site_name\" content=\"#{h(a[8])}\" />\n" \
           "<meta name=\"twitter:site\" content=\"@#{h(a[9])}\">\n" \
           "<meta name=\"twitter:creator\" content=\"@#{h(a[10])}\">\n" \
           "<meta name=\"author-trust\" content=\"#{h(a[11])}\">\n" \
           "<meta name=\"twitter:title\" content=\"#{h(a[6])}\">\n" \
           "<meta name=\"twitter:description\" content=\"#{h(a[7])}\">\n" \
           "<meta name=\"twitter:card\" content=\"summary_large_image\">\n" \
           "<meta name=\"twitter:widgets:new-embed-design\" content=\"on\">\n" \
           "<meta name=\"robots\" content=\"max-snippet:-1, max-image-preview:large, max-video-preview:-1\">\n"
    if a[12]
      out << "<meta property=\"og:image\" content=\"#{h(a[13])}\" />\n" \
             "<meta name=\"twitter:image:src\" content=\"#{h(a[13])}\">\n"
    end
    out << "<meta name=\"robots\" content=\"noindex\">\n<meta name=\"robots\" content=\"nofollow\">\n" if a[14]
    out
  end

  # 4. `ForemNative.ssr_render_article_actions`
  def legacy_ssr_article_actions(s, reaction_cats_flat, d)
    out = +ACTIONS_PREAMBLE
    if d[0]
      out << "\n  <div class=\"crayons-article-actions print-hidden\">\n" \
             "    <div class=\"crayons-article-actions__inner\">\n\n      \n" \
             "<div class=\"reaction-drawer__outer hoverdown\" style=\"\">\n  <button\n" \
             "    id=\"reaction-drawer-trigger\"\n    aria-label=\"reaction-drawer-trigger\"\n" \
             "    aria-pressed=\"false\"\n    class=\"hoverdown-trigger crayons-reaction pseudo-reaction " \
             "crayons-tooltip__activator relative\">\n      <span class=\"crayons-reaction__icon " \
             "crayons-reaction__icon--borderless crayons-reaction--like crayons-reaction__icon--inactive\" " \
             "style=\"width: 40px; height: 40px\">\n        #{s[0]}\n      </span>\n" \
             "      <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless " \
             "crayons-reaction__icon--active\" style=\"width: 40px; height: 40px\">\n        #{s[1]}\n      </span>\n" \
             "      <span class=\"crayons-reaction__count\" id=\"reaction_total_count\">\n" \
             "        <span class=\"bg-base-40 opacity-25 inline-block radius-default\" " \
             "style=\"height: 16px; width: 16px;\"></span>\n      </span>\n" \
             "      <span class=\"crayons-tooltip__content\">\n        #{h(s[8])}\n      </span>\n  </button>\n\n" \
             "  <div class=\"reaction-drawer\" aria-expanded=\"false\">\n    <div class=\"reaction-drawer__container\">\n"
      reaction_cats_flat.each_slice(4) do |slug, name, img32, _img24|
        out << "<button\n  id=\"reaction-butt-#{h(slug)}\"\n  name=\"#{h(name)}\"\n  aria-label=\"#{h(name)}\"\n" \
               "  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-tooltip__activator relative " \
               "pt-2 pr-2 pb-1 pl-2\"\n  data-category=\"#{h(slug)}\">\n" \
               "    <span class=\"crayons-reaction__icon crayons-reaction__icon--inactive p-0\">\n" \
               "      #{img32}\n    </span>\n"
        if d[1]
          out << "      <span class=\"crayons-reaction__icon crayons-reaction__icon--active p-0\">\n" \
                 "        #{img32}\n      </span>\n"
        end
        out << "    <span class=\"crayons-reaction__count\" id=\"reaction-number-#{h(slug)}\">" \
               "<span class=\"bg-base-40 opacity-25 p-2 inline-block radius-default\"></span></span>\n\n" \
               "    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n" \
               "      #{h(name)}\n    </span>\n</button>\n"
      end
      out << "    </div>\n  </div>\n</div>\n\n<button\n  id=\"reaction-butt-comment\"\n" \
             "  aria-label=\"#{h(s[9])}\"\n  aria-pressed=\"false\"\n  class=\"crayons-reaction " \
             "crayons-reaction--comment crayons-tooltip__activator relative\"\n  data-category=\"comment\">\n" \
             "    <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless " \
             "crayons-reaction__icon--inactive\">\n      #{s[2]}\n    </span>\n" \
             "    <span class=\"crayons-reaction__count\" id=\"reaction-number-comment\" data-count=\"#{d[10]}\">\n" \
             "      <span class=\"bg-base-40 opacity-25 inline-block radius-default\" " \
             "style=\"height: 16px; width: 16px;\"></span>\n    </span>\n\n" \
             "    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      #{h(s[10])}\n" \
             "    </span>\n</button>\n\n<button\n  id=\"reaction-butt-readinglist\"\n  aria-label=\"#{h(s[12])}\"\n" \
             "  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-reaction--readinglist " \
             "crayons-tooltip__activator relative\"\n  data-category=\"readinglist\">\n" \
             "    <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless " \
             "crayons-reaction__icon--inactive\">\n      #{s[3]}\n    </span>\n"
      if d[1]
        out << "      <span class=\"crayons-reaction__icon crayons-reaction__icon--borderless " \
               "crayons-reaction__icon--active\">\n        #{s[4]}\n      </span>\n"
      end
      out << "    <span class=\"crayons-reaction__count\" id=\"reaction-number-readinglist\">" \
             "<span class=\"bg-base-40 opacity-25 inline-block radius-default\" " \
             "style=\"height: 16px; width: 16px;\"></span></span>\n\n" \
             "    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      #{h(s[11])}\n" \
             "    </span>\n</button>\n\n<button\n  id=\"reaction-butt-boost\"\n  aria-label=\"#{h(s[13])}\"\n" \
             "  aria-pressed=\"false\"\n  class=\"crayons-reaction crayons-reaction--boost " \
             "crayons-tooltip__activator relative\">\n    <span class=\"crayons-reaction__icon " \
             "crayons-reaction__icon--borderless crayons-reaction__icon--inactive\">\n      #{s[5]}\n    </span>\n" \
             "    <span data-testid=\"tooltip\" class=\"crayons-tooltip__content\">\n      #{h(s[13])}\n" \
             "    </span>\n</button>\n\n      <div class=\"only-sidebar-menu-item community-leader-visible-block " \
             "align-center\">\n        #{d[11]}\n      </div>\n\n      <div id=\"mod-actions-menu-btn-area\" " \
             "class=\"only-sidebar-menu-item trusted-visible-block align-center\">\n"
      if d[1]
        out << "          <button class=\"crayons-btn crayons-btn--ghost crayons-btn--icon-rounded " \
               "mod-actions-menu-btn\" data-article-path=\"#{h(d[3])}\">\n" \
               "            #{MODERATION_BUTTON_SVG}\n          </button>\n"
      end
      out << "      </div>\n      <div class=\"align-center m:relative\">\n" \
             "        <button id=\"article-show-more-button\" aria-controls=\"article-show-more-dropdown\" " \
             "aria-expanded=\"false\" aria-haspopup=\"true\" class=\"dropbtn crayons-btn " \
             "crayons-btn--ghost-dimmed crayons-btn--icon-rounded\" aria-label=\"#{h(s[14])}\">\n" \
             "          #{s[6]}\n        </button>\n\n        <div id=\"article-show-more-dropdown\" " \
             "class=\"crayons-dropdown side-bar left-2 right-2 m:right-auto m:left-100 s:left-auto " \
             "mb-1 m:mb-0 top-unset bottom-100 m:top-0 m:bottom-unset\">\n"
      if d[1]
        out << "            <div class=\"only-mobile-menu-item community-leader-visible-block\">\n" \
               "              #{d[12]}\n            </div>\n" \
               "            <div class=\"only-mobile-menu-item trusted-visible-block\">\n" \
               "              <button class=\"mod-actions-menu-btn crayons-link crayons-link--block " \
               "w-100 bg-transparent border-0 fw-bold\" data-article-path=\"#{h(d[3])}\">\n" \
               "                Moderate\n              </button>\n            </div>\n"
      end
      out << "          <div>\n            <button\n              id=\"copy-post-url-button\"\n" \
             "              class=\"flex justify-between crayons-link crayons-link--block w-100 " \
             "bg-transparent border-0\"\n              data-postUrl=\"#{h(d[4])}\">\n" \
             "              <span class=\"fw-bold\">#{h(s[15])}</span>\n              #{s[7]}\n" \
             "            </button>\n            <div id=\"article-copy-link-announcer\" aria-live=\"polite\" " \
             "class=\"crayons-notice crayons-notice--success my-2 p-1\" aria-live=\"polite\" hidden>" \
             "#{h(s[16])}</div>\n          </div>\n\n          <div class=\"Desktop-only\">\n" \
             "            <a\n              target=\"_blank\"\n              class=\"crayons-link " \
             "crayons-link--block\"\n              rel=\"noopener\"\n" \
             "              href='https://twitter.com/intent/tweet?text=#{u(d[8])}%20#{u(d[9])}%20#{u(d[4])}'>\n" \
             "              #{h(s[17])}\n            </a>\n            <a\n              target=\"_blank\"\n" \
             "              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n" \
             "              href=\"https://www.linkedin.com/shareArticle?mini=true&url=#{u(d[4])}" \
             "&title=#{u(d[5])}&summary=#{u(d[6])}&source=#{u(d[7])}\">\n" \
             "              #{h(s[18])}\n            </a>\n            <a\n              target=\"_blank\"\n" \
             "              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n" \
             "              href=\"https://www.facebook.com/sharer.php?u=#{u(d[4])}\">\n" \
             "              #{h(s[19])}\n            </a>\n            <a\n              target=\"_blank\"\n" \
             "              class=\"crayons-link crayons-link--block\"\n              rel=\"noopener\"\n" \
             "              href=\"https://s2f.kytta.dev/?text=#{u(d[4])}\">\n" \
             "              #{h(s[20])}\n            </a>\n          </div>\n\n" \
             "          <web-share-wrapper shareurl=\"#{h(d[4])}\" sharetitle=\"#{h(d[5])}\" " \
             "sharetext=\"#{h(d[6])}\" template=\"web-share-button\">\n          </web-share-wrapper>\n" \
             "          <template id=\"web-share-button\">\n            <a href=\"#\" " \
             "class=\"dropdown-link-row crayons-link crayons-link--block\">#{h(s[21])}</a>\n" \
             "          </template>\n\n          <a href=\"/report-abuse\" " \
             "class=\"crayons-link crayons-link--block\" id=\"ReportButtonAuthor\">#{h(s[22])}</a>\n" \
             "        </div>\n      </div>\n    </div>\n  </div>\n"
    elsif d[1] && d[2]
      out << "    <div class=\"crayons-article-actions print-hidden\">\n" \
             "      <div class=\"crayons-article-actions__inner\">\n" \
             "        <div id=\"mod-actions-menu-btn-area\" class=\"align-center\">\n" \
             "          <button class=\"crayons-btn crayons-btn--ghost crayons-btn--icon-rounded " \
             "mod-actions-menu-btn\" data-article-path=\"#{h(d[3])}\">\n" \
             "            #{MODERATION_BUTTON_SVG}\n          </button>\n        </div>\n      </div>\n    </div>\n"
    end
    out
  end

  # 5. `ForemNative.ssr_render_article_sticky_nav_articles`
  def legacy_ssr_article_sticky_nav_articles(m, items_flat)
    return "" if items_flat.empty?

    out = +""
    if m[0]
      actor_link = "<a href=\"#{h(m[2])}\">#{h(m[1])}</a>"
      heading = m[3].sub("__FOREM_ACTOR__", actor_link)
      out << "<div class=\"crayons-card crayons-card--secondary\">\n  <header class=\"crayons-card__header\">\n" \
             "    <h3 class=\"crayons-subtitle-3\">\n      #{heading}\n    </h3>\n  </header>\n  <div>\n"
      items_flat.each_slice(5) do |path, title, tags, _aname, _aimg|
        out << "      <a class=\"crayons-link crayons-link--contentful\" href=\"#{h(path)}\">\n" \
               "        #{h(title)}\n        <div class=\"crayons-link__secondary -ml-1\">\n"
        tags.each { |tag| out << "            <span class=\"mr-1\"><span class=\"opacity-50\">#</span>#{h(tag)}</span>\n" }
        out << "        </div>\n      </a>\n"
      end
    else
      app_link = "<a href=\"#{h(m[5])}\">#{h(m[4])}</a>"
      heading = m[6].sub("__FOREM_APP__", app_link)
      out << "<div class=\"crayons-card crayons-card--secondary\">\n  <header class=\"crayons-card__header\">\n" \
             "    <h3 class=\"crayons-subtitle-2\">\n      #{heading}\n      #{m[7]}\n    </h3>\n  </header>\n  <div>\n"
      items_flat.each_slice(5) do |path, title, tags, aname, aimg|
        out << "      <a class=\"crayons-link crayons-link--contentful flex\" href=\"#{h(path)}\">\n" \
               "        <span class=\"crayons-avatar mr-2 shrink-0\">\n          <img src=\"#{h(aimg)}\" " \
               "class=\"crayons-avatar__image\" loading=\"lazy\" alt=\"#{h(aname)} profile image\">\n" \
               "        </span>\n        <div>\n          #{h(title)}\n" \
               "          <div class=\"crayons-link__secondary -ml-1\">\n"
        tags.each { |tag| out << "              <span class=\"mr-1\"><span class=\"opacity-50\">#</span>#{h(tag)}</span>\n" }
        out << "          </div>\n        </div>\n      </a>\n"
      end
    end
    out << "  </div>\n</div>\n"
    out
  end

  def legacy_profile_card_content(pc, pf_flat, abbr_months)
    avatar_cls = if pc[0]
                   "crayons-avatar crayons-avatar--xl"
                 elsif pc[1]
                   "crayons-logo crayons-logo--xl"
                 else
                   ""
                 end
    img_cls = if pc[0]
                "crayons-avatar__image"
              elsif pc[1]
                "crayons-logo__image"
              else
                ""
              end
    out = +"<div class=\"-mt-4\">\n  <a href=\"#{h(pc[2])}\" class=\"flex\">\n" \
           "    <span class=\"#{avatar_cls}  mr-2 shrink-0\">\n      <img src=\"#{h(pc[3])}\" " \
           "class=\"#{img_cls}\" alt=\"\" loading=\"lazy\" />\n    </span>\n" \
           "    <span class=\"crayons-link crayons-subtitle-2 mt-5\">\n      #{h(pc[4])}\n" \
           "      #{pc[5]}\n      #{pc[6]}\n    </span>\n  </a>\n</div>\n\n<div class=\"print-hidden\">\n" \
           "  <button name=\"button\" type=\"button\" data-info=\"#{h(pc[8])}\" " \
           "class=\"crayons-btn follow-action-button whitespace-nowrap w-100 #{pc[0] ? 'follow-user' : ''}\" " \
           "aria-label=\"#{h(pc[9])}\" aria-pressed=\"false\">#{h(pc[7])}</button>\n</div>\n"
    if pc[10] && !pc[10].strip.empty?
      out << "  <div class=\"color-base-70\">\n    #{legacy_truncate_h(pc[10], 200)}\n  </div>\n"
    end
    out << "\n"
    if pc[0]
      out << "  <div class=\"user-metadata-details\">\n    <ul class=\"user-metadata-details-inner\">\n"
      if pc[12]
        out << "        <li>\n          <div class=\"key\">\n            #{h(pc[20])}\n          </div>\n" \
               "          <div class=\"value\">\n            <a href=\"mailto:#{h(pc[13])}\">#{h(pc[13])}</a>\n" \
               "          </div>\n        </li>\n"
      end
      if pc[14] && !pc[14].strip.empty?
        out << "        <li>\n          <div class=\"key\">\n            #{h(pc[21])}\n          </div>\n" \
               "          <div class=\"value\">\n            #{h(pc[14])}\n          </div>\n        </li>\n"
      end
      pf_flat.each_slice(2) do |k, v|
        out << "          <li>\n            <div class=\"key\">\n              #{h(k)}\n            </div>\n" \
               "            <div class=\"value\">\n              #{h(v)}\n            </div>\n          </li>\n"
      end
      date_html = pc[15].nil? ? "" : legacy_local_date(pc[15], pc[16], true, pc[23], pc[24], abbr_months)
      out << "      <li>\n        <div class=\"key\">\n          #{h(pc[22])}\n        </div>\n" \
             "        <div class=\"value\">\n          #{date_html}\n        </div>\n      </li>\n" \
             "    </ul>\n  </div>\n"
    elsif pc[1] && pc[17]
      out << "  <div>\n    #{pc[17]}\n  </div>\n"
      if pc[18] && !pc[18].strip.empty? && pc[19] && !pc[19].strip.empty?
        out << "    <div>\n      <a href=\"#{h(pc[19])}\" class=\"crayons-btn crayons-btn--outlined w-100\">\n" \
               "        #{h(pc[18])}\n      </a>\n    </div>\n"
      end
    end
    out
  end

  def legacy_tag_pill_with_prefix(name, bg_hex, prefix)
    return "" if name.empty? || name.include?("/")

    hex = bg_hex
    faded = legacy_opacity(hex, 0.1)
    unless faded
      hex = "#d6d9e0"
      faded = legacy_opacity(hex, 0.1)
    end
    escaped_seg = h(ActionDispatch::Journey::Router::Utils.escape_segment(name))
    "<a class=\"crayons-tag   \" style=\"\n        --tag-bg: #{faded};\n        --tag-prefix: #{hex};\n" \
      "        --tag-bg-hover: #{faded};\n        --tag-prefix-hover: #{hex};\n      \" " \
      "href=\"#{h(prefix)}#{escaped_seg}\"><span class=\"crayons-tag__prefix\">#</span>#{h(name)}</a>"
  end

  def legacy_article_notice(n_slice, heading_tag, fmt_short_with_year, abbr_months)
    nid, owner_kind, loc, heading, ca_sec, ca_off, body_html = n_slice
    iso = Time.at(ca_sec).utc.strftime("%Y-%m-%dT%H:%M:%SZ")
    formatted = legacy_format_date(ca_sec, ca_off, fmt_short_with_year, abbr_months)
    "<aside class=\"crayons-notice crayons-notice--info article-site-notice article-notice " \
      "article-notice--#{h(owner_kind)} mb-4 border-1 border-solid border-accent-brand\"\n" \
      "  aria-labelledby=\"article-notice-heading-#{nid}\" lang=\"#{h(loc)}\"\n" \
      "  data-notice-id=\"#{nid}\" data-owner-type=\"#{h(owner_kind)}\">\n" \
      "  <#{heading_tag} id=\"article-notice-heading-#{nid}\" class=\"fs-base fw-bold\">#{h(heading)}</#{heading_tag}>\n" \
      "  <p class=\"fs-s color-base-70 mb-2\"><time datetime=\"#{iso}\" data-localized=\"true\">#{formatted}</time></p>\n" \
      "  <div class=\"article-notice__body text-styles fs-base\">\n    #{body_html}\n  </div>\n</aside>\n"
  end

  def legacy_collection(col, rendered_id, rendered_slug)
    return "" if col.nil?

    articles = col[4].each_slice(6).to_a
    size = articles.size
    return "" if size <= 1

    inbetween_active = size > 5 && articles[2...(size - 2)].any? { |a| a[1] == rendered_slug }
    out = +"  <nav class=\"series-switcher crayons-card crayons-card--secondary\">\n" \
           "    <header class=\"crayons-card__header\">\n      <h2 class=\"crayons-subtitle-2\">\n" \
           "        #{col[0]}\n      </h2>\n    </header>\n\n    <div class=\"series-switcher__list\">\n"
    articles.each_with_index do |art, i|
      aid, _slug, path, title, cover, tooltip = art
      if size > 5 && i == 2
        out << "            <a\n              href=\"#{h(path)}\"\n" \
               "              class=\"crayons-link crayons-link--contentful series-switcher__link " \
               "#{inbetween_active ? 'series-switcher__link--active' : ''} series-switcher__link--inbetween\"\n" \
               "              data-preload-image=\"#{h(cover)}\"\n              data-no-instant\n" \
               "              title=\"#{h(col[1])}\">\n              <span class=\"series-switcher__num\">" \
               "#{h(col[2])}</span>\n              <span class=\"series-switcher__title\">#{h(col[3])}</span>\n" \
               "            </a>\n"
      end
      active_cls = rendered_id == aid ? "series-switcher__link--active" : ""
      hidden_cls = size > 5 && i > 1 && i < size - 2 && rendered_id != aid ? "series-switcher__link--hidden" : ""
      out << "          <a\n            href=\"#{h(path)}\"\n" \
             "            class=\"crayons-link crayons-link--contentful series-switcher__link " \
             "#{active_cls} #{hidden_cls}\"\n            data-preload-image=\"#{h(cover)}\"\n" \
             "            title=\"#{h(tooltip)}\">\n            <span class=\"series-switcher__num\">#{i + 1}</span>\n" \
             "            <span class=\"series-switcher__title\">#{h(title)}</span>\n          </a>\n"
    end
    out << "    </div>\n  </nav>\n"
    out
  end

  def legacy_comment_sort_option(path, order, title, desc, selected, check_svg)
    "<li class=\"comment-sort-option\">\n  <a\n    href=\"#{h(path)}?comments_sort=#{order}#toggle-comments-sort-dropdown\"\n" \
      "    class=\"comment-sort-option__header pl-7 pb-0 crayons-link--block block\"\n" \
      "    aria-describedby=\"#{order}-description-text\"\n    aria-current=\"#{selected ? 'page' : ''}\">\n" \
      "    <div>\n      #{selected ? check_svg : ''}\n       #{h(title)}\n    </div>\n" \
      "     <div id=\"#{order}-description-text\" class=\"crayons-field__description\">\n" \
      "      #{h(desc)}\n    </div>\n  </a>\n</li>\n"
  end

  # 6. `ForemNative.ssr_render_article_show`
  def legacy_ssr_article_show(a_s, s, reaction_cats_flat, d, pc, pf_flat, tag_pills_flat, col,
                              body_notices_flat, disc_notices_flat, extra_scripts, quickie_sf_flat)
    abbr_months = s[50]
    actions_dyn = [d[11], d[0], d[27], d[6], d[28], d[7], d[29], s[0], d[30], s[1], d[60], d[31], d[32]]
    out = +"<style>\n  .html-variant-wrapper { display: none}\n</style>\n\n"
    out << "<link rel=\"preload\" href=\"https://embed.bsky.app/static/embed.js\" as=\"script\">\n\n" if d[41]
    out << "#{d[42]}\n" unless d[42].empty?
    out << "#{WEBCOMPONENTS_LOADER_SCRIPT}\n"
    out << "#{d[43]}\n" unless d[43].empty?
    out << "#{d[44]}\n" unless d[44].empty?
    out << "\n<script type=\"application/ld+json\">\n  #{d[45]}\n</script>\n" if d[45] && !d[1] && !d[0]
    if d[1]
      out << "\n<!-- You may be seeing the canonical URL in the body for human inspection -->\n" \
             "<!-- This is because of navigation via InstantClick, instantclick.io -->\n" \
             "<!-- However, the crawled version of the page has the canonical in the head. -->\n" \
             "<!-- This is confirmed by the canonical url inspector. See https://github.com/forem/forem/issues/9509#issuecomment-732259221. -->\n" \
             "<link rel=\"canonical\" href=\"#{h(d[46])}\" />\n" \
             "<meta name=\"description\" content=\"#{h(d[47])}\">\n" \
             "#{legacy_meta_keywords_article(d[14], s[2])}\n"
    end
    out << "\n  <div class=\"crayons-layout crayons-layout--3-cols crayons-layout--article\">\n" \
           "    <aside class=\"crayons-layout__sidebar-left\" aria-label=\"#{h(s[3])}\">\n" \
           "#{legacy_ssr_article_actions(a_s, reaction_cats_flat, actions_dyn)}" \
           "    </aside>\n\n    <main id=\"main-content\" class=\"crayons-layout__content grid gap-4\">\n" \
           "      <div class=\"article-wrapper\">\n"
    unless d[18]
      out << "          <div class=\"crayons-notice crayons-notice--danger mb-4\" aria-live=\"polite\">\n" \
             "            <strong>#{h(d[19])}</strong>#{h(d[20])}\n"
      if d[0]
        out << "              <a id=\"author-click-to-edit\" href=\"#{h(d[6])}/edit\" class=\"fw-bold\" " \
               "style=\"display: none;\">#{h(d[21])}</a>\n"
      end
      out << "          </div>\n"
    end
    if d[22]
      out << "          <div class=\"crayons-notice crayons-notice--warning mb-4\" aria-live=\"polite\">" \
             "#{h(s[4])}</div>\n"
    end
    lang_attr = d[23] && !d[23].strip.empty? ? "lang=#{h(d[23])}" : " "
    pinned_attr = d[24] == d[5] ? "data-pinned" : " "
    out << "        <article class=\"crayons-card crayons-article mb-4\"\n" \
           "          id=\"article-show-container\"\n          data-article-id=\"#{d[5]}\"\n" \
           "          data-article-slug=\"#{h(d[8])}\"\n          data-article-tags=\"#{h(d[15])}\"\n" \
           "          data-author-id=\"#{d[48]}\"\n          data-author-name=\"#{h(d[49])}\"\n" \
           "          data-author-username=\"#{h(d[111])}\"\n          data-co-author-ids=\"#{h(d[16])}\"\n" \
           "          data-path=\"#{h(d[6])}\"\n          data-pin-path=\"#{h(s[5])}\"\n" \
           "          data-pinned-article-id=\"#{d[24].nil? ? '' : d[24]}\"\n" \
           "          data-published=\"#{d[11] ? 'true' : 'false'}\"\n" \
           "          data-scheduled=\"#{d[17] ? 'true' : 'false'}\"\n          #{lang_attr}\n" \
           "          #{pinned_attr}>\n          <script>\n            try {\n              if(localStorage) {\n" \
           "                let currentUser = localStorage.getItem('current_user');\n\n" \
           "                if (currentUser) {\n                  currentUser = JSON.parse(currentUser);\n" \
           "                  if (currentUser.id === #{d[48]}) {\n" \
           "                    document.getElementById('article-show-container').classList.add('current-user-is-article-author');\n" \
           "                  }\n                }\n              }\n            } catch (e) {\n" \
           "              console.error(e);\n            }\n          </script>\n" \
           "          <header class=\"crayons-article__header\" id=\"main-title\">\n"
    case d[33]
    when 1
      out << "              <div class=\"crayons-article__cover\" style=\"width:100%; aspect-ratio:16/9; position:relative;\">\n" \
             "                <iframe\n                  src=\"#{h(d[34])}\"\n" \
             "                  style=\"border:0; position:absolute; top:0; left:0; width:100%; height:100%;\"\n" \
             "                  allow=\"accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture\"\n" \
             "                  allowfullscreen\n                  title=\"#{h(d[35])}\"\n                ></iframe>\n" \
             "              </div>\n"
    when 2
      out << "#{d[34]}\n"
    when 3
      out << "              <a class=\"crayons-article__cover\" href=\"#{h(d[34])}\">\n" \
             "                <img\n                  src=\"#{h(d[34])}\"\n" \
             "                  style=\"aspect-ratio: auto 1000 / #{h(d[35])};\"\n" \
             "                  width=\"1000\" height=\"#{h(d[35])}\"\n" \
             "                  class=\"crayons-article__cover__image\" alt=\"Cover image for #{h(d[36])}\">\n" \
             "              </a>\n"
    end
    stack_mobile = !d[56].nil? || d[51].length > 18
    out << "\n            <div class=\"crayons-article__header__meta\">\n" \
           "              <div class=\"crayons-article__header__top #{stack_mobile ? 'crayons-article__header__top--stacked-mobile' : ''}\">\n" \
           "                <div id=\"action-space\" class=\"crayons-article__actions\"></div>\n" \
           "                <div class=\"crayons-article__header__author flex flex-1 items-start\">\n" \
           "                  <div class=\"relative shrink-0\">\n"
    if d[56] && d[57] && d[58]
      out << "                      <a href=\"#{h(d[57])}\"><img src=\"#{h(d[58])}\" class=\"radius-default align-middle\" " \
             "width=\"40\" height=\"40\" alt=\"#{h(d[56])} profile image\"></a>\n" \
             "                      <a href=\"/#{h(d[50])}\" class=\"absolute -right-2 -bottom-2 radius-full border " \
             "border-solid border-2 border-base-inverted inline-flex\">\n" \
             "                        <img class=\"radius-full align-middle\" src=\"#{h(d[52])}\" width=\"24\" height=\"24\" " \
             "alt=\"#{h(d[51])}\" />\n                      </a>\n"
    else
      out << "                      <a href=\"/#{h(d[50])}\"><img class=\"radius-full align-middle\" " \
             "src=\"#{h(d[52])}\" width=\"40\" height=\"40\" alt=\"#{h(d[51])}\" /></a>\n"
    end
    out << "                  </div>\n                  <div class=\"pl-3 flex-1\">\n" \
           "                    <a href=\"/#{h(d[50])}\" class=\"crayons-link fw-bold\">#{h(d[51])}</a>\n" \
           "                    #{d[54]}\n                    #{d[55]}\n"
    out << "                      <span class=\"c-indicator c-indicator--danger\">Spam</span>\n" if d[53]
    if d[56] && d[57]
      org_link = "<a href=\"#{h(d[57])}\" class=\"crayons-link\">#{h(d[56])}</a>"
      out << "                      #{s[6].sub('__FOREM_ORG__', org_link)}\n"
    end
    out << "                    <p class=\"fs-xs color-base-60 flex flex-wrap items-center gap-1\">\n"
    if d[59]
      dh = legacy_local_date(d[59], d[61], d[62] != d[3], s[11], s[12], abbr_months)
      out << "                        <span>#{d[63].sub('__FOREM_DATE__', dh)}</span>\n"
    end
    out << "                        <span>#{d[64]}</span>\n" if d[64]
    if d[65]
      dh = legacy_local_date(d[65], d[66], d[67] != d[3], s[11], s[12], abbr_months)
      out << "                        <span class=\"mx-0.5 opacity-60\" aria-hidden=\"true\">&bull;</span>\n" \
             "                        <span>#{s[7].sub('__FOREM_DATE__', dh)}</span>\n"
    end
    if d[68] && d[69]
      link_html = "<a style=\"color:#1395b8\" href=\"#{h(d[69])}\">#{h(d[68])}</a>"
      on_html = if d[71]
                  dh = legacy_local_date(d[71], d[72], d[73] != d[3], s[11], s[12], abbr_months)
                  s[9].sub("__FOREM_DATE__", dh)
                else
                  ""
                end
      cp_text = s[8].gsub(/__FOREM_URL__|__FOREM_ON__/) { |m| m == "__FOREM_URL__" ? link_html : on_html }
      out << "                        <span class=\"mx-0.5 opacity-60\" aria-hidden=\"true\">&bull;</span>\n" \
             "                        <span>#{cp_text}</span>\n"
    end
    if d[74]
      out << "                        <span class=\"mx-0.5 opacity-60\" aria-hidden=\"true\">&bull;</span>\n" \
             "                        <span class=\"crayons-hover-tooltip inline-flex items-center ai-disclosure-tag " \
             "fs-xs color-base-60 cursor-help\" data-tooltip=\"#{h(d[75])}\">\n" \
             "                          #{s[10]}\n                          <span>#{h(d[76])}</span>\n" \
             "                        </span>\n"
    end
    out << "                    </p>\n                  </div>\n                </div>\n              </div>\n\n"
    if d[25] != 0
      out << "<div class=\"multiple_reactions_engagement\">\n"
      reaction_cats_flat.each_slice(4) do |slug, name, _img32, img24|
        out << "    <button\n      class=\"reaction_engagement_#{h(slug)} hidden crayons-reaction " \
               "crayons-reaction--#{h(slug)}\"\n      data-category=\"#{h(slug)}\"\n      aria-label=\"#{h(name)}\"\n" \
               "      type=\"button\"\n    ><span class=\"crayons-reaction__icon crayons-reaction__icon--inactive p-1\">" \
               "#{img24}</span>"
        if d[0]
          out << "        <span class=\"crayons-reaction__icon crayons-reaction__icon--active p-1\">#{img24}</span>"
        end
        out << "      <span class=\"crayons-reaction__count\" id=\"reaction_engagement_#{h(slug)}_count\">&nbsp;</span>\n" \
               "    </button>"
      end
      out << "\n</div>\n"
    end
    tlen = d[7].length
    tcls = if tlen > 105
             "longest"
           elsif tlen > 80
             "longer"
           elsif tlen > 60
             "long"
           elsif tlen > 22
             "medium"
           else
             "short"
           end
    h1_cls = d[9] == "full_post" ? "fs-3xl m:fs-4xl l:fs-5xl fw-bold s:fw-heavy" : "fs-xl m:fs-2xl l:fs-3xl fw-normal"
    out << "              <h1 class=\" #{h1_cls} lh-tight mb-2 #{tcls}\">\n"
    if d[13] && !d[13].strip.empty? && !d[0]
      out << "                  <span class=\"fs-xl color-base-70 block\">#{h(d[13])}</span>\n"
    end
    out << "                #{d[12] ? d[10] : h(d[10])}\n              </h1>\n\n"
    if d[9] == "full_post"
      out << "                  <div class=\"spec__tags flex flex-wrap\">\n"
      tag_pills_flat.each_slice(2) do |tname, thex|
        out << "                      #{legacy_tag_pill_with_prefix(tname, thex, s[51])}\n"
      end
      out << "                  </div>\n"
    end
    out << "            </div>\n          </header>\n\n          <div class=\"crayons-article__main " \
           "#{d[9] == 'status' ? 'pt-0' : ''}\">\n"
    series_nav = legacy_collection(col, d[5], d[8])
    out << series_nav
    if d[77]
      out << "              <div class=\"crayons-article__context-note\">\n                #{d[77]}\n              </div>\n"
    end
    body_notices_flat.each_slice(7) { |ns| out << legacy_article_notice(ns, "h2", s[12], abbr_months) }
    out << "            <div class=\"crayons-article__body text-styles spec__body\" data-article-id=\"#{d[5]}\""
    if d[79]
      out << "\n                data-cue-message=\"#{h(d[80])}\"\n                data-cue-close-label=\"#{h(s[13])}\""
    end
    out << "\n              id=\"article-body\">\n"
    if d[9] == "status" && !d[78].strip.empty?
      out << if d[0]
               "                  <div class=\"pt-2\">\n                    #{d[78]}\n                  </div>\n"
             else
               "                  <a href=\"/enter?state=new-user\" class=\"crayons-card p-4 fs-s block mt-2\">\n" \
                 "                    Sign in to view linked content\n                  </a>\n"
             end
    else
      out << "                #{d[78]}\n"
    end
    out << "            </div>\n\n"
    if d[26]
      out << series_nav
      if d[81] || d[82]
        out << "                <div class=\"bb-shuffle-group js-bb-shuffle-group\">\n"
        out << "                    <div class=\"below-post-bb body-billboard-container\" data-async-url=\"#{h(d[81])}\"></div>\n" if d[81]
        out << "                    <div class=\"below-post-bb body-billboard-container\" data-async-url=\"#{h(d[82])}\"></div>\n" if d[82]
        out << "                </div>\n"
      end
    end
    out << "          </div>\n"

    # Full comment area
    out << "<section id=\"comments\" data-follow-button-container=\"true\" data-updated-at=\"#{h(d[4])}\" " \
           "class=\"text-padding mb-4 border-t-1 border-0 border-solid border-base-10\">\n"
    if d[37]
      count_span = "<span class=\"js-comments-count\" data-comments-count=\"#{d[60]}\">#{h(d[91])}</span>"
      out << "    <header class=\"relative flex justify-between items-center mb-6\">\n      <div class=\"flex items-center\">\n" \
             "        <h2 class=\"crayons-subtitle-1\">\n          #{d[90].sub('__FOREM_NUM__', count_span)}\n        </h2>\n"
      if d[0]
        out << "          <button class=\"c-btn c-btn--ghost crayons-btn--icon-left\" id=\"toggle-comments-sort-dropdown\" " \
               "aria-controls=\"comments-sort-dropdown-container\" aria-expanded=\"false\" aria-label=\"#{h(s[14])}\" " \
               "aria-haspopup=\"true\">\n            #{s[15]}\n          </button>\n"
      end
      out << "      </div>\n\n"
      if d[0]
        out << "        <nav class=\"crayons-dropdown p-4\" id=\"comments-sort-dropdown-container\" " \
               "aria-labelledby=\"comments-sort-title\">\n            <h3 id=\"comments-sort-title\" class=\"mb-3\">" \
               "#{h(s[16])}</h3>\n            <ul class=\"comments-sort-dropdown__list\">\n" \
               "#{legacy_comment_sort_option(d[6], 'top', s[18], s[19], d[89] == 'top', s[17])}" \
               "#{legacy_comment_sort_option(d[6], 'latest', s[20], s[21], d[89] == 'latest', s[17])}" \
               "#{legacy_comment_sort_option(d[6], 'oldest', s[22], s[23], d[89] == 'oldest', s[17])}" \
               "            </ul>\n        </nav>\n"
      end
      out << "\n      <div id=\"comment-subscription\" class=\"print-hidden\">\n        <div class=\"crayons-btn-group\">\n" \
             "          <span class=\"crayons-btn crayons-btn--outlined\">#{h(s[24])}</span>\n        </div>\n      </div>\n" \
             "    </header>\n    <div id=\"billboard_delay_trigger\"></div>\n    <div\n      id=\"comments-container\"\n" \
             "      data-testid=\"comments-container\"\n      data-commentable-id=\"#{d[5]}\"\n" \
             "      data-commentable-type=\"Article\"\n      data-has-recent-comment-activity=\"#{d[38] ? 'true' : 'false'}\">\n\n"
      disc_notices_flat.each_slice(7) { |ns| out << legacy_article_notice(ns, "h3", s[12], abbr_months) }
      if d[92]
        out << "<div id=\"discussion-lock\" class=\"crayons-notice crayons-notice--warning mb-5\" aria-live=\"polite\">\n" \
               "  #{h(s[25])}\n"
        out << "    <div>\n      <em>\n        #{h(d[93])}\n      </em>\n    </div>\n" if d[93]
        out << "</div>\n"
      elsif d[94]
        out << "#{d[94]}\n"
      else
        out << "  <div id=\"response-templates-data\" class=\"hidden\"></div>\n  #{s[26]}\n" if d[0]
        out << "<div class=\" #{h(d[98])}\">" if d[98]
        out << "<form class=\"comment-form print-hidden\" id=\"new_comment\" action=\"#{h(s[52])}\" " \
               "accept-charset=\"UTF-8\" method=\"post\">\n"
        out << "    <div class=\"article-comment-form-preamble\">\n      #{h(s[27])}\n    </div>\n" if d[95]
        out << "\n  <input type=\"hidden\" name=\"authenticity_token\" value=\"NOTHING\" id=\"new_comment_authenticity_token\">\n\n" \
               "    <input value=\"#{d[5]}\" autocomplete=\"off\" type=\"hidden\" name=\"comment[commentable_id]\" " \
               "id=\"comment_commentable_id\" />\n    <input value=\"Article\" autocomplete=\"off\" type=\"hidden\" " \
               "name=\"comment[commentable_type]\" id=\"comment_commentable_type\" />\n\n" \
               "  <span class=\"crayons-avatar m:crayons-avatar--l mr-2 shrink-0\">\n    <img src=\"#{h(s[28])}\" " \
               "width=\"32\" height=\"32\" alt=\"pic\" class=\"crayons-avatar__image overflow-hidden\" " \
               "id=\"comment-primary-user-profile--avatar\" loading=\"lazy\" />\n  </span>\n  <div class=\"comment-form__inner\">\n" \
               "    <div class=\"comment-form__field\" data-tracking-name=\"comment_form_textfield\">\n" \
               "      <textarea placeholder=\"#{h(s[29])}\" onfocus=\"handleFocus(event)\" onkeyup=\"handleKeyUp(event)\" " \
               "onkeydown=\"handleKeyDown(event)\" oninput=\"handleChange(event)\" id=\"text-area\" required=\"required\" " \
               "class=\"crayons-textfield comment-textarea crayons-textfield--ghost\" aria-label=\"#{h(s[30])}\" " \
               "name=\"comment[body_markdown]\">\n#{h(d[96])}</textarea>\n\n    </div>\n\n"
        if d[0]
          out << "      <div class=\"response-templates-container crayons-card crayons-card--secondary p-4 mb-4 " \
                 "comment-form__templates fs-base hidden\">\n        <header class=\"mb-3\">\n" \
                 "          <button type=\"button\" class=\"crayons-btn personal-template-button active\" " \
                 "data-target-type=\"personal\" data-form-id=\"new_comment\">#{h(s[31])}</button>\n" \
                 "          <button type=\"button\" class=\"crayons-btn moderator-template-button hidden\" " \
                 "data-target-type=\"moderator\" data-form-id=\"new_comment\">#{h(s[32])}</button>\n" \
                 "        </header>\n\n        <div class=\"personal-responses-container\">\n        </div>\n" \
                 "        <div class=\"moderator-responses-container hidden\">\n        </div>\n\n" \
                 "        <a target=\"_blank\" rel=\"noopener nofollow\" href=\"#{h(s[33])}\">\n" \
                 "          #{h(s[34])}\n        </a>\n        <p>#{h(s[35])}</p>\n      </div>\n"
        end
        out << "\n    <div class=\"comment-form__preview text-styles text-styles--secondary\" id=\"preview-div\"></div>\n\n" \
               "    <div class=\"comment-form__buttons mb-4 flex items-center flex-wrap gap-2\">\n" \
               "      <button type=\"submit\" class=\"crayons-btn mr-2 js-btn-enable\" onclick=\"validateField(event)\" " \
               "data-tracking-name=\"comment_submit_button\" disabled>#{h(s[36])}</button>\n" \
               "      <button type=\"button\" class=\"preview-toggle crayons-btn crayons-btn--secondary " \
               "comment-action-preview js-btn-enable mr-2\" data-tracking-name=\"comment_preview_button\" disabled>" \
               "#{h(s[37])}</button>\n      <a href=\"#{h(d[97])}\" class=\"dismiss-edit-comment crayons-btn " \
               "crayons-btn--ghost js-btn-dismiss hidden\">#{h(s[38])}</a>\n    </div>\n  </div>\n\n" \
               "  <div class=\"code-of-conduct\" id=\"toggle-code-of-conduct-checkbox\"></div>\n</form>"
        out << "</div>" if d[98]
        out << "\n"
      end
      out << "\n      <div class=\"comments\" id=\"comment-trees-container\">\n#{d[99]}      </div>\n    </div>\n\n" \
             "<div class=\"align-center\">\n"
      if d[88] && d[60] > d[88]
        out << "    <div class=\"mb-4\">\n      <a class=\"crayons-btn crayons-btn--secondary w-100\" " \
               "href=\"#{h(d[6])}/comments\">\n        #{h(d[101])}\n      </a>\n    </div>\n"
      end
      if d[40] || d[39]
        out << "    <p class=\"fs-s color-base-60 mb-4\">\n      "
        out << s[39].sub("__FOREM_SIGN_IN__", "<a href=\"/enter\">#{h(s[40])}</a>") if d[40]
        out << "\n      "
        out << s[41].sub("__FOREM_INFO__", "<a href=\"/faq\">#{h(s[42])}</a>") if d[39]
        out << "\n    </p>\n"
      end
      out << "\n  <nav class=\"fs-s align-center block\" aria-label=\"#{h(s[43])}\">\n" \
             "  <a href=\"/code-of-conduct\" class=\"crayons-link crayons-link--secondary\">#{h(s[44])}</a>\n" \
             "  <span class=\"opacity-25 px-2\" role=\"presentation\">&bull;</span>\n" \
             "  <a href=\"/report-abuse\" class=\"crayons-link crayons-link--secondary\">#{h(s[45])}</a>\n</nav>\n</div>\n"
    end
    out << "</section>\n"
    out << "#{d[100]}\n" if d[0] && !d[100].empty?
    out << "\n        </article>\n\n"
    if d[83] || d[84]
      out << "          <div class=\"pb-4 crayons-layout__comments-billboard bb-shuffle-group js-bb-shuffle-group\">\n"
      if d[83]
        out << "              <div class=\"new-bb-container pb-4 crayons-layout__comments-billboard\" " \
               "data-async-url=\"#{h(d[83])}\"></div>\n"
      end
      if d[84]
        out << "              <div class=\"new-bb-container pb-4 crayons-layout__comments-billboard\" " \
               "data-async-url=\"#{h(d[84])}\"></div>\n"
      end
      out << "          </div>\n"
    end
    out << case d[70]
           when 0 then "          <!-- Bottom content skipped via SKIP_BOTTOM_CONTENT config -->\n"
           when 1 then "          <div id=\"aync-bottom-content\" class=\"pb-4\"></div>\n"
           else "#{d[102]}\n"
           end
    border_col = /\A#?[0-9a-fA-F]{6}\z/.match?(d[103]) ? legacy_brightness(d[103], 0.88) : d[103]
    out << "      </div>\n    </main>\n\n    <aside class=\"crayons-layout__sidebar-right\" aria-label=\"#{h(s[46])}\">\n" \
           "<div class=\"crayons-article-sticky grid gap-4 pb-4 break-word\" id=\"article-show-primary-sticky-nav\">\n" \
           "  <div class=\"crayons-card crayons-card--secondary branded-7 p-4 pt-0 gap-4 grid\" " \
           "style=\"border-top-color: #{h(border_col)};\">\n#{legacy_profile_card_content(pc, pf_flat, abbr_months)}" \
           "  </div>\n\n#{d[105]}</div>\n\n"
    if d[85] || d[86]
      out << "  <div class=\"crayons-article-sticky grid gap-4 break-word bb-shuffle-group js-bb-shuffle-group\">\n"
      out << "      <div class=\"grid gap-4 sidebar-bb\" data-async-url=\"#{h(d[85])}\"></div>\n" if d[85]
      out << "      <div class=\"grid gap-4 sidebar-bb\" data-async-url=\"#{h(d[86])}\"></div>\n" if d[86]
      out << "  </div>\n"
    end
    out << "    </aside>\n  </div>\n\n  <div class=\"mod-actions-menu print-hidden\"></div>\n" \
           "  <div data-testid=\"unpublish-post-modal-container\" class=\"unpublish-post-modal-container hidden\"></div>\n"
    out << "#{d[106]}\n" if d[0] && !d[106].empty?
    out << "  <div class=\"fullscreen-code js-fullscreen-code\"></div>\n  #{d[107]}\n\n  <script>\n"
    out << "      #{FLUIDVIDS_SNIPPET}\n" if d[108]
    extra_scripts.each { |sc| out << "      #{sc}\n" }
    out << "  </script>\n"
    if d[87]
      out << "    <div class=\"js-billboard-container pb-4 crayons-layout__comments-billboard\" " \
             "data-async-url=\"#{h(d[87])}\"></div>\n"
    end
    if d[0]
      out << "\n    <div id=\"quickie-wrapper\" class=\"hidden\">\n      <div class=\"crayons-modal\">\n" \
             "        <div role=\"dialog\" aria-modal=\"true\" aria-label=\"modal\" class=\"crayons-modal__box\" " \
             "style=\"max-width:800px\">\n          <header class=\"crayons-modal__box__header\">\n" \
             "            <h2 class=\"crayons-subtitle-2\">Boost Post to the Feed</h2>\n" \
             "            <button id=\"quickie-modal-close\" type=\"button\" aria-label=\"Close\" " \
             "class=\"c-btn c-btn--icon-alone crayons-modal__dismiss modal-close-el\">\n" \
             "              <svg width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" xmlns=\"http://www.w3.org/2000/svg\" " \
             "aria-hidden=\"true\" focusable=\"false\" class=\"crayons-icon c-btn__icon\"><path d=\"M12 10.586l4.95-4.95 " \
             "1.414 1.414-4.95 4.95 4.95 4.95-1.414 1.414-4.95-4.95-4.95 4.95-1.414-1.414 4.95-4.95-4.95-4.95L7.05 " \
             "5.636l4.95 4.95z\"></path></svg>\n            </button>\n          </header>" \
             "<div class=\"crayons-modal__box__body\">\n          <div class=\"h-100 w-100\">\n" \
             "<form id=\"main-status-form\" action=\"/articles\" accept-charset=\"UTF-8\" data-remote=\"true\" " \
             "method=\"post\">\n<input name=\"utf8\" type=\"hidden\" value=\"✓\" autocomplete=\"off\">\n" \
             "<input type=\"hidden\" name=\"authenticity_token\" value=\"NOTHING\" autocomplete=\"off\">\n" \
             "<div class=\"\">\n  <textarea class=\"crayons-textfield element-focused\"\n" \
             "    placeholder=\"#{h(s[47])}\" aria-label=\"#{h(s[48])}\" maxlength=\"256\" rows=\"4\" " \
             "name=\"article[title]\" id=\"article_title\" style=\"height: 120px;\"></textarea>\n" \
             "  <input value=\"status\" autocomplete=\"off\" type=\"hidden\" name=\"article[type_of]\" id=\"article_type_of\">\n" \
             "  <input value=\"1\" autocomplete=\"off\" type=\"hidden\" name=\"article[published]\" id=\"article_published\">\n"
      out << if d[109] && d[110]
               "    #{d[109]}\n    <input value=\"#{h(d[110])}\" autocomplete=\"off\" type=\"hidden\" " \
                 "name=\"article[body_url]\" id=\"article_body_url\">\n"
             else
               "    <input value=\"\" autocomplete=\"off\" type=\"hidden\" name=\"article[body_markdown]\" " \
                 "id=\"article_body_markdown\">\n"
             end
      out << "  <div id=\"main-status-form-controls\" class=\"justify-between items-center pt-2 flex \">\n"
      unless quickie_sf_flat.empty?
        out << "      <input value=\"#{h(d[14])}\" autocomplete=\"off\" type=\"hidden\" name=\"article[tag_list]\" " \
               "id=\"article_tag_list\">\n      <div>\n        <select name=\"article[subforem_id]\" " \
               "id=\"article_subforem_id\" class=\"crayons-select\">\n"
        quickie_sf_flat.each_slice(3) do |sf_id, sf_lbl, sf_sel|
          out << "            <option value=\"#{sf_id}\"#{sf_sel ? ' selected' : ' '}>#{h(sf_lbl)}</option>\n"
        end
        out << "        </select>\n      </div>\n"
      end
      out << "    <div class=\"flex items-center\">\n      <div class=\"fs-s color-base-60 pr-2 align-right pr-1\" " \
             "style=\"min-width:65px\">\n        <span id=\"main-status-form-char-count\">0</span>/256\n      </div>\n" \
             "      <input type=\"submit\" name=\"commit\" value=\"#{h(s[49])}\" " \
             "class=\"crayons-btn crayons-btn--primary py-1\" data-disable-with=\"#{h(s[49])}\">\n" \
             "    </div>\n  </div>\n</div>\n</form>\n\n#{QUICKIE_FORM_SCRIPT_EXPANDED}\n" \
             "          </div>\n        </div>\n      </div>\n      <div class=\"crayons-modal__backdrop modal-close-el\">" \
             "</div></div>\n    </div>\n#{QUICKIE_MODAL_SCRIPT}\n"
    end
    out
  end

  # 7. `ForemNative.ssr_render_user_meta`
  def legacy_ssr_user_meta(a)
    out = +"<link rel=\"canonical\" href=\"#{h(a[0])}\" />\n<meta name=\"description\" content=\"#{h(a[1])}\">\n"
    out << "<meta name=\"keywords\" content=\"#{h(a[2])}\">" unless a[2].strip.empty?
    out << "\n\n<meta property=\"og:type\" content=\"website\" />\n" \
           "<meta property=\"og:url\" content=\"#{h(a[0])}\" />\n" \
           "<meta property=\"og:title\" content=\"#{h(a[3])}\" />\n" \
           "<meta property=\"og:image\" content=\"#{h(a[4])}\" />\n" \
           "<meta property=\"og:description\" content=\"#{h(a[1])}\" />\n" \
           "<meta property=\"og:site_name\" content=\"#{h(a[5])}\" />\n" \
           "<meta name=\"twitter:card\" content=\"summary_large_image\">\n" \
           "<meta name=\"twitter:site\" content=\"@#{h(a[6])}\">\n" \
           "<meta name=\"twitter:creator\" content=\"@#{h(a[7])}\">\n" \
           "<meta name=\"twitter:title\" content=\"#{h(a[3])}\">\n" \
           "<meta name=\"twitter:description\" content=\"#{h(a[1])}\">\n" \
           "<meta name=\"twitter:image:src\" content=\"#{h(a[4])}\" />\n"
    if a[8]
      out << "<link rel=\"alternate\" type=\"application/rss+xml\" title=\"#{h(a[10])}\" href=\"#{h(a[9])}\" />\n"
    end
    out << "<meta name=\"robots\" content=\"noindex\">\n<meta name=\"robots\" content=\"nofollow\">\n" if a[11]
    out
  end

  def legacy_badges_area(badges_flat, limit, show_heading, grid_class, heading_text, all_button_text, close_icon_html)
    badges = badges_flat.each_slice(6).to_a
    out = +"<div class=\"crayons-card crayons-card--secondary\">\n"
    if show_heading
      out << "    <header class=\"crayons-card__header\">\n      <h3 class=\"crayons-subtitle-3\">" \
             "#{h(heading_text)}</h3>\n    </header>\n"
    end
    out << "\n  <div class=\"crayons-card__body\">\n    <div class=\"grid gap-4 #{h(grid_class)} " \
           "align-center items-center js-profile-badges\">\n"
    badges.each_with_index do |(bid, title, desc, img_url, cnt, ind), idx|
      out << "        <div role=\"button\" onclick=\"window.Forem.showModal({size: 'medium', showHeader: false, " \
             "contentSelector: '#badge-#{bid}', overlay: true, backdropDismissible: true})\"\n" \
             "           title=\"#{h(title)}\"\n           class=\"js-profile-badge #{idx >= limit ? 'hidden' : ''} " \
             "relative\">\n          <img src=\"#{h(img_url)}\"\n               alt=\"#{h(title)}\"\n" \
             "               class=\"mx-auto w-75 h-auto align-middle\"\n               style=\"object-fit: contain; " \
             "cursor: pointer; width: 100%; aspect-ratio: 1 / 1; max-width: 80px;\"\n               loading=\"lazy\" />\n"
      out << "          <div class=\"badge-indicator\" title=\"#{h(ind)}\">#{cnt}</div>\n" if cnt > 1
      out << "        </div>\n\n        <template id=\"badge-#{bid}\">\n<div class=\"badge_details\">\n" \
             "  <div class=\"badge-image-container p-3\">\n    <img\n      class=\"badge-image\"\n" \
             "      src=\"#{h(img_url)}\"\n      alt=\"#{h(title)} badge\"\n      title=\"#{h(title)}\"\n" \
             "      loading=\"lazy\" />\n  </div>\n\n  <div class=\"badge_text_content\">\n" \
             "    <h4 class=\"title fw-800 fs-l\">#{h(title)}</h4>\n    <p class=\"description\">#{h(desc)}</p>\n" \
             "  </div>\n  <div class=\"close\" onclick=\"window.Forem.closeModal()\">\n    #{close_icon_html}\n" \
             "  </div>\n</div>\n        </template>\n"
    end
    out << "    </div>\n"
    if limit > 1 && badges.length > limit
      out << "\n      <button type=\"button\"\n              class=\"crayons-btn crayons-btn--ghost-brand " \
             "crayons-btn--s w-100 mt-3 js-profile-badges-trigger\">\n        #{h(all_button_text)}\n      </button>\n"
    end
    out << "  </div>\n</div>\n"
    out
  end

  # 8. `ForemNative.ssr_render_user_profile_header`
  def legacy_ssr_user_profile_header(s, d, social_links_flat, header_fields_flat, badges_flat)
    brand_col = /\A#?[0-9a-fA-F]{6}\z/.match?(d[6]) ? legacy_brightness(d[6], 0.88) : d[6]
    out = +"<style>\n  :root {\n    --profile-brand-color: #{h(brand_col)};\n  }\n</style>\n" \
           "<div class=\"brand-bg\">\n  <div class=\"crayons-layout crayons-layout--limited-l pt-7 m:pt-9\">\n" \
           "    <header class=\"profile-header crayons-card mt-2\">\n      <div class=\"relative profile-header__top\">\n" \
           "        <span class=\"crayons-avatar crayons-avatar--3xl\">\n          <img src=\"#{h(d[7])}\" " \
           "width=\"128\" height=\"128\" alt=\"#{h(d[2])} profile picture\" class=\"crayons-avatar__image\">\n" \
           "        </span>\n\n        <div class=\"profile-header__actions\">\n          " \
           "<button id=\"user-follow-butt\" class=\"crayons-btn whitespace-nowrap follow-action-button follow-user\" " \
           "data-info='#{h(d[8])}'>#{h(s[0])}</button>\n" \
           "          <div class=\"profile-dropdown ml-2 s:relative hide-if-belongs-to-current-user-#{d[0]}\" " \
           "data-username=\"#{h(d[1])}\">\n            <button id=\"user-profile-dropdown\" aria-expanded=\"false\" " \
           "aria-controls=\"user-profile-dropdownmenu\" aria-haspopup=\"true\" class=\"crayons-btn " \
           "crayons-btn--ghost-dimmed crayons-btn--icon\">\n              #{s[1]}\n            </button>\n\n" \
           "            <div id=\"user-profile-dropdownmenu\" class=\"crayons-dropdown left-2 right-2 s:right-0 " \
           "s:left-auto top-100 mt-1\">\n"
    if d[4]
      out << "                <a href=\"javascript:void(0);\" id=\"user-profile-dropdownmenu-block-button\" " \
             "data-profile-user-id=\"#{d[0]}\" class=\"border-none crayons-link crayons-link--block\">#{h(d[9])}</a>\n" \
             "                <a\n                  href=\"javascript:void(0);\"\n" \
             "                  id=\"user-profile-dropdownmenu-flag-button\"\n                  data-profile-user-id=\"#{d[0]}\"\n" \
             "                  data-profile-user-name=\"@#{h(d[1])}\"\n" \
             "                  class=\"border-none crayons-link crayons-link--block\">\n                  #{h(d[10])}\n" \
             "                </a>\n                <a\n                  href=\"javascript:void(0);\"\n" \
             "                  id=\"user-profile-dropdownmenu-spam-button\"\n                  data-profile-user-id=\"#{d[0]}\"\n" \
             "                  data-profile-user-name=\"@#{h(d[1])}\"\n" \
             "                  data-is-user-spam=\"#{d[3] ? 'true' : 'false'}\"\n" \
             "                  class=\"border-none crayons-link crayons-link--block\">\n                  #{h(d[11])}\n" \
             "                </a>\n                <span\n                  class=\"admin-actions hidden\"\n" \
             "                  data-path=\"#{h(d[12])}\"\n                  data-text=\"#{h(s[2])}\"></span>\n"
    end
    out << "              <span class=\"report-abuse-link-wrapper\" data-path=\"/report-abuse?url=#{h(d[13])}\"></span>\n" \
           "            </div>\n          </div>\n        </div>\n      </div>\n\n" \
           "      <div class=\"profile-header__details\" data-url=\"#{h(d[14])}\">\n" \
           "        <div class=\"items-center js-username-container mb-2\">\n          <h1 class=\"crayons-title lh-tight\">\n" \
           "            #{h(d[2])}\n"
    has_sub = !d[15].strip.empty?
    has_leader = !d[16].strip.empty?
    if has_sub || has_leader
      out << "              <span class=\"ml-2\">#{has_sub ? d[15] : ''}#{has_sub && has_leader ? ' ' : ''}" \
             "#{has_leader ? d[16] : ''}</span>\n"
    end
    out << "              &nbsp;<span class=\"c-indicator c-indicator--danger\">Spam</span>\n" if d[3]
    out << "          </h1>\n        </div>\n\n        <p class=\"fs-base profile-header__bio m:fs-l color-base-90 " \
           "mb-4 mx-auto max-w-100 m:max-w-75\">#{h(d[17])}</p>\n\n        <div class=\"profile-header__meta\">\n"
    if d[18] && !d[18].strip.empty?
      out << "            <span class=\"profile-header__meta__item\">\n              #{s[3]}\n" \
             "              <span>\n                #{h(d[18])}\n              </span>\n            </span>\n"
    end
    joined_date = legacy_local_date(d[19], d[20], true, s[8], s[9], s[10])
    out << "          <span class=\"profile-header__meta__item\">\n            #{s[4]}\n            <span>\n" \
           "              #{s[5].sub('__FOREM_DATE__', joined_date)}\n            </span>\n          </span>\n"
    if d[21]
      out << "\n            <a href=\"mailto:#{h(d[22])}\" class=\"profile-header__meta__item\">\n" \
             "              #{s[6]}\n              <span>\n                #{h(d[22])}\n              </span>\n" \
             "            </a>\n"
    end
    if d[23] && !d[23].strip.empty?
      out << "\n            <a href=\"#{h(d[23])}\" target=\"_blank\" rel=\"noopener me #{d[5] ? '' : 'ugc'}\" " \
             "class=\"profile-header__meta__item\">\n              #{s[7]}\n              <span>\n" \
             "                #{h(d[23])}\n              </span>\n            </a>\n"
    end
    social_links_flat.each_slice(2) do |surl, sicon|
      out << "\n            <a href=\"#{h(surl)}\" target=\"_blank\" rel=\"noopener me\" " \
             "class=\"profile-header__meta__item p-1\">\n              #{sicon}\n            </a>\n"
    end
    out << "        </div>\n      </div>\n\n"
    if d[27]
      out << d[27]
    elsif !header_fields_flat.empty?
      out << "  <div class=\"profile-header__bottom fs-base\">\n"
      header_fields_flat.each_slice(2) do |title, value|
        out << "      <div class=\"crayons-definition\">\n        <strong class=\"crayons-definition__title\">\n" \
               "          #{legacy_sanitized_sidebar_ruby(title)}\n        </strong>\n" \
               "        <p class=\"crayons-definition__value\">\n        #{legacy_sanitized_sidebar_ruby(value)}\n" \
               "        </p>\n      </div>\n"
      end
      out << "  </div>\n"
    end
    if d[24] >= 7
      cnt = d[24]
      grid_cls = "grid-cols-#{[cnt, 6].min} s:grid-cols-#{[cnt, 8].min} m:grid-cols-#{[cnt, 12].min}"
      out << legacy_badges_area(badges_flat, 12, false, grid_cls, "", d[25], s[11])
    end
    out << "\n      <div class=\"p-3 block m:hidden js-user-info-trigger-wrapper\">\n" \
           "        <button type=\"button\" class=\"my-3 crayons-btn crayons-btn--outlined w-100 " \
           "js-user-info-trigger\">#{h(d[26])}</button>\n      </div>\n\n    </header>\n  </div>\n</div>\n"
    out
  end

  # 9. `ForemNative.ssr_render_user_sidebar_additional`
  def legacy_ssr_user_sidebar_additional(s, badge_count, badges_flat, orgs_flat, repos_flat)
    out = +""
    if badge_count.positive? && badge_count <= 6
      out << legacy_badges_area(badges_flat, 6, true, "grid-cols-3 s:grid-cols-4 m:grid-cols-2", s[1], s[2], s[0])
    end
    unless orgs_flat.empty?
      out << "  <div class=\"crayons-card crayons-card--secondary crayons-layout__content\">\n" \
             "    <header class=\"crayons-card__header\">\n      <h3 class=\"crayons-subtitle-3 spec-org-titles\">" \
             "#{h(s[3])}</h3>\n    </header>\n    <div>\n"
      orgs_flat.each_slice(3) do |slug, name, img|
        out << "        <a href=\"/#{h(slug)}\" class=\"flex items-center crayons-link crayons-link--contentful\">\n" \
               "          <span class=\"crayons-logo crayons-logo--l mr-2 shrink-0\">\n" \
               "            <img src=\"#{h(img)}\" alt=\"#{h(name)} profile image\" class=\"crayons-logo__image\" " \
               "loading=\"lazy\" />\n          </span>\n          <h4 class=\"fs-base fw-medium\">#{h(name)}</h4>\n" \
               "        </a>\n"
      end
      out << "    </div>\n  </div>\n"
    end
    unless repos_flat.empty?
      out << "  <div class=\"crayons-card crayons-card--secondary\">\n    <header class=\"crayons-card__header\">\n" \
             "      <h3 class=\"crayons-subtitle-3 flex items-center\">#{h(s[4])}</h3>\n    </header>\n\n    <div>\n"
      repos_flat.each_slice(7) do |url, name, desc, fork_flag, lang, stars, stars_lbl|
        out << "        <a href=\"#{h(url)}\" target=\"_blank\" rel=\"noopener\" " \
               "class=\"crayons-link crayons-link--contentful\">\n          <p class=\"fw-bold flex items-center\">\n" \
               "            #{h(name)}\n          </p>\n"
        if desc && !desc.strip.empty?
          out << "            <p class=\"fs-s color-base-80 mb-1\">#{h(ForemNative.parse_emojis(desc))}</p>\n"
        end
        out << "          <p class=\"fs-s color-base-60 flex items-center\">\n"
        out << "              <span class=\"c-indicator mr-3\">#{h(s[5])}</span>\n" if fork_flag
        out << "              #{h(lang)}\n" if lang
        out << "              <span class=\"opacity-50 inline-block px-1\">&bull;</span>\n" if lang && stars.positive?
        out << "              #{h(stars_lbl)}\n" if stars.positive?
        out << "          </p>\n        </a>\n"
      end
      out << "    </div>\n  </div>\n"
    end
    out
  end

  # 10. `ForemNative.ssr_render_user_sidebar_profile_details`
  def legacy_ssr_user_sidebar_profile_details(fields_flat)
    return "" if fields_flat.empty?

    out = +""
    fields_flat.each_slice(2) do |title, value|
      out << "  <div class=\"crayons-card crayons-card--secondary\">\n    <header class=\"crayons-card__header\">\n" \
             "      <h3 class=\"crayons-subtitle-3\">\n        #{legacy_sanitized_sidebar_ruby(title)}\n" \
             "      </h3>\n    </header>\n\n    <div class=\"crayons-card__body\">\n" \
             "      #{legacy_sanitized_sidebar_ruby(value)}\n    </div>\n  </div>\n"
    end
    out
  end

  # 11. `ForemNative.ssr_render_user_sidebar_stats`
  def legacy_ssr_user_sidebar_stats(a)
    "<div class=\"crayons-card crayons-card--secondary p-4\">\n  <div class=\"flex items-center mb-4\">\n" \
      "    #{a[0]}\n    #{h(a[1])}\n  </div>\n  <div class=\"flex items-center mb-4\">\n" \
      "    #{a[2]}\n    #{h(a[3])}\n  </div>\n  <div class=\"flex items-center\">\n" \
      "    #{a[4]}\n    #{h(a[5])}\n  </div>\n</div>\n"
  end

  # 12. `ForemNative.ssr_render_user_profile_page`
  def legacy_ssr_user_profile_page(a)
    out = +"<main id=\"main-content\">\n"
    out << "<script type=\"application/ld+json\">\n  #{a[2]}\n</script>\n\n" if a[2] && !a[0] && !a[1]
    out << "#{a[3]}\n<div\n  class=\"crayons-layout crayons-layout--limited-l crayons-layout--2-cols " \
           "crayons-layout--2-cols--1-2 pt-4 m:pt-0\"\n  id=\"index-container\"\n  data-params=\"#{h(a[4])}\" " \
           "data-which=\"#{h(a[5])}\"\n  data-tag=\"\"\n  data-feed=\"#{h(a[6])}\"\n  data-articles-since=\"0\">\n\n" \
           "  <div class=\"crayons-layout__sidebar-left crayons-layout__content\">\n" \
           "    <div class=\"m:gap-4 hidden m:grid js-user-info\">\n#{a[7]}#{a[8]}#{a[9]}    </div>\n  </div>\n\n" \
           "  <main class=\"crayons-layout__content articles-list\" id=\"articles-list\" data-follow-button-container=\"true\">\n" \
           "    <div class=\"substories\" id=\"substories\">\n#{a[10]}    </div>\n" \
           "    <div class=\"loading-articles\" id=\"loading-articles\">\n      #{h(a[11])}\n    </div>\n" \
           "  </main>\n</div>\n</main>\n\n#{a[12]}\n"
    out
  end
end
# rubocop:enable Layout/LineContinuationLeadingSpace, Layout/LineLength, Layout/TrailingWhitespace, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity, Naming/MethodParameterName
