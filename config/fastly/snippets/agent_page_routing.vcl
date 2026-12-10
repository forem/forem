# ============================================================
# Forem Agent Page Routing (Vendor-Agnostic)
#
# Routes enabled AI agent traffic and `?agent_view=...` preview requests to
# Forem's own Rails origin in an isolated cache bucket (`vcl_hash`), while
# leaving human visitors, search engines, and non-enabled agents 100% untouched
# on existing Fastly cache keys.
#
# Rollout control lives in Forem's in-app Admin Settings (`/admin/customization/config`)
# and syncs live to the `forem_agent_routing` Fastly Edge Dictionary without
# requiring VCL edits or redeploys:
#   - "__enabled__"         => "1"  (master switch; absent = zero UA regex work)
#   - "__all_known__"       => "1"  (optional wildcard for all built-in agents)
#   - "__fetcher_enabled__" => "1"  (set when AGENT_PAGES_FETCHER_KEY is configured)
#   - "<agent_token>"       => "1"  (per-agent rollout toggle, e.g. "chatgpt-user")
#   - "ua:<lowercase_ua>"   => "1"  (optional custom exact User-Agent match)
#   - "html:<agent_token>"  => "1"  (agents receiving slim HTML by default)
#
# Note: Agents blocked by `bad_bot_detection.vcl` (e.g. bytespider, amazonbot,
# rednote-websearch-bot) remain blocked unless removed from that snippet.
# ============================================================

sub vcl_recv {
  # Only evaluate on the Edge POP before shielding/restarts. On the Shield POP,
  # preserve the trusted X-Forem-Agent-* headers set by the Edge POP.
  if (fastly.ff.visits_this_service == 0 && req.restarts == 0) {
    # Never trust client-supplied internal agent routing headers.
    unset req.http.X-Forem-Agent-Request;
    unset req.http.X-Forem-Agent-Mode;
    unset req.http.X-Forem-Agent-Format;
    unset req.http.X-Forem-Agent-Token;
    unset req.http.X-Forem-Agent-Variant;
    unset req.http.X-Forem-Agent-Client-IP;
    unset req.http.X-Forem-Agent-Country;
    unset req.http.X-Forem-Browser-HTML;

    if ((req.method == "GET" || req.method == "HEAD")
        && req.url.path !~ "^/(api|admin|assets|packs|rails|sidekiq|users|bb|bb_tabulations|ahoy|search|stories|sidebars|async_info|notifications|reactions|comments|follows|internal|sitemaps|sitemap-|up|health|favicon\.ico|robots\.txt|llms\.txt|manifest\.json|serviceworker\.js)(/|$)"
        && req.url.path !~ "(?i)\.(js|css|png|jpe?g|gif|webp|svg|ico|woff2?|ttf|eot|xml|json|txt|rss|atom|map)$") {
      declare local var.agent_mode STRING;
      declare local var.agent_format STRING;
      declare local var.agent_token STRING;
      declare local var.preview_val STRING;
      declare local var.ua_lower STRING;
      declare local var.lookup_key STRING;
      declare local var.html_key STRING;

      set var.agent_mode = "";
      set var.agent_format = "markdown";
      set var.agent_token = "";

      # 1. Explicit preview parameter (?agent_view=1|true|md|markdown|html|auto)
      if (req.url.qs ~ "(?i)(^|&)agent_view=(1|true|md|markdown|html|auto)(&|$)") {
        set var.preview_val = std.tolower(re.group.2);
        set var.agent_mode = "preview";
        if (var.preview_val == "html") {
          set var.agent_format = "html";
        } else if (var.preview_val == "auto") {
          if (req.http.Accept ~ "(?i)(^|[,\s])text/markdown([;\s,]|$)") {
            set var.agent_format = "markdown";
          } else if (req.http.Accept ~ "(?i)(^|[,\s])text/html([;\s,]|$)" && req.http.Accept !~ "\*/\*") {
            set var.agent_format = "html";
          }
        }
      # 2. Authorized external page fetcher (secret verified in constant time by Rails)
      } else if (std.strlen(req.http.X-Forem-Agent-Fetcher-Key) > 0
                 && table.lookup(forem_agent_routing, "__fetcher_enabled__", "") == "1") {
        set var.agent_mode = "fetcher";
        if (req.http.Accept ~ "(?i)(^|[,\s])text/markdown([;\s,]|$)") {
          set var.agent_format = "markdown";
        } else if (req.http.Accept ~ "(?i)(^|[,\s])text/html([;\s,]|$)" && req.http.Accept !~ "\*/\*") {
          set var.agent_format = "html";
        }
      # 3. Live User-Agent routing (fast O(1) short-circuit when master switch is off)
      } else if (table.lookup(forem_agent_routing, "__enabled__", "") == "1"
                 && std.strlen(req.http.User-Agent) > 0) {
        set var.ua_lower = std.tolower(req.http.User-Agent);
        set var.lookup_key = "ua:" + var.ua_lower;

        if (table.lookup(forem_agent_routing, var.lookup_key, "") == "1") {
          set var.agent_token = var.ua_lower;
          set var.agent_mode = "agent";
        } else {
          if (var.ua_lower == "google") {
            set var.agent_token = "google-gemini-app";
          } else if (req.http.User-Agent ~ "(?i)(cohere-training-data-crawler|googleagent-urlcontext|yandexaccessibilitybot|google-cloudvertexbot|google-gemininotebook|rednote-websearch-bot|gemini-deep-research|meta-externalagent|azureai-searchbot|google-notebooklm|google-read-aloud|aranet-searchbot|claude-searchbot|meta-externalads|yandexadditional|meta-webindexer|perplexity-user|amzn-searchbot|mistralai-user|duckassistbot|keenable-user|kunatocrawler|oai-searchbot|perplexitybot|yandexmetrika|anthropic-ai|chatgpt-user|exasearchbot|google-agent|kangaroo bot|tiktokspider|yahoo! slurp|claude-code|claude-user|duckduckbot|isonai-user|bytespider|claude-web|hanaleibot|iaskspider|manus-user|oai-adsbot|amazonbot|brightbot|claudebot|cohere-ai|linkupbot|shap-user|yandexbot|crawl4ai|petalbot|qwantbot|timpibot|diffbot|exauser|shapbot|ai2bot|exabot|gptbot|youbot|ccbot)") {
            set var.agent_token = std.tolower(re.group.1);
          }

          if (var.agent_token != "") {
            if (table.lookup(forem_agent_routing, var.agent_token, "") == "1"
                || table.lookup(forem_agent_routing, "__all_known__", "") == "1") {
              set var.agent_mode = "agent";
            }
          }
        }

        if (var.agent_mode == "agent") {
          set var.html_key = "html:" + var.agent_token;
          if (req.http.Accept ~ "(?i)(^|[,\s])text/markdown([;\s,]|$)") {
            set var.agent_format = "markdown";
          } else if (req.http.Accept ~ "(?i)(^|[,\s])text/html([;\s,]|$)" && req.http.Accept !~ "\*/\*") {
            set var.agent_format = "html";
          } else if (table.lookup(forem_agent_routing, var.html_key, "") == "1") {
            set var.agent_format = "html";
          }
        }
      }

      if (var.agent_mode != "") {
        set req.http.X-Forem-Agent-Request = "1";
        set req.http.X-Forem-Agent-Mode = var.agent_mode;
        set req.http.X-Forem-Agent-Format = var.agent_format;
        if (var.agent_token != "") {
          set req.http.X-Forem-Agent-Token = var.agent_token;
        }
        set req.http.X-Forem-Agent-Variant = var.agent_mode + ":" + var.agent_format;
        set req.http.X-Forem-Agent-Client-IP = client.ip;
        if (client.geo.country_code != "**") {
          set req.http.X-Forem-Agent-Country = client.geo.country_code;
        }
      } else if ((req.url.path ~ "(?i)\.md/*$" || req.http.Accept ~ "(?i)(^|[,\s])text/markdown([;\s,]|$)")
                 && table.lookup(forem_agent_routing, "__public_markdown__", "") == "1") {
        set req.http.X-Forem-Agent-Variant = "public:reader";
      } else if (!req.http.X-Requested-With && !req.http.Content-Type
                 && (!req.http.Accept || req.http.Accept ~ "(?i)^\s*(text/html|\*/\*)\s*$"
                     || (req.http.Accept ~ "(?i)^\s*text/html\s*,"
                         && req.http.Accept ~ ",\s*\*/\*"))) {
        # Ordinary navigation, including Rails' browser-like wildcard lists.
        # Other negotiations keep their full Accept; do not rewrite it at origin.
        set req.http.X-Forem-Browser-HTML = "1";
      }
    }
  }
}

sub vcl_hash {
  # Isolate agent, preview, and fetcher cache buckets from human HTML responses.
  # Normal human traffic has X-Forem-Agent-Variant unset, keeping req.hash 100% unchanged.
  if (req.http.X-Forem-Agent-Variant) {
    set req.hash += req.http.X-Forem-Agent-Variant;
  }
}

sub vcl_fetch {
  if (req.http.X-Forem-Agent-Variant) {
    if (beresp.http.Vary !~ "X-Forem-Agent-Variant") {
      if (beresp.http.Vary) {
        set beresp.http.Vary = beresp.http.Vary ", X-Forem-Agent-Variant";
      } else {
        set beresp.http.Vary = "X-Forem-Agent-Variant";
      }
    }

    # Never cache variant-marked responses at Fastly (including declined
    # agent/fetcher/prefix requests that return normal HTML) so an invalid
    # fetcher key or excluded path prefix cannot poison the variant bucket.
    set beresp.ttl = 0s;
    set beresp.grace = 0s;
    set beresp.stale_while_revalidate = 0s;
    set beresp.cacheable = false;
    set beresp.http.Surrogate-Control = "no-store";
  } else if (req.http.X-Forem-Browser-HTML == "1" && beresp.http.X-Forem-Public-Markdown == "1" && beresp.http.Vary) {
    # Rails marks only cacheable public HTML with a Markdown alternate.
    set beresp.http.Vary = regsuball(beresp.http.Vary,
      "(?i)(^|,)(\s*)Accept(?=\s*(,|$))", "\1\2X-Forem-Browser-HTML");
  }
}

sub vcl_deliver {
  # Keep the internal Vary and origin marker intact between shield and edge.
  if (fastly.ff.visits_this_service == 0) {
    if (resp.http.X-Forem-Public-Markdown == "1" && resp.http.Vary) {
      set resp.http.Vary = regsuball(resp.http.Vary,
        "(?i)(^|,)(\s*)X-Forem-Browser-HTML(?=\s*(,|$))", "\1\2Accept");
    }
    unset resp.http.X-Forem-Public-Markdown;
    unset resp.http.X-Forem-Browser-HTML;
  }
}
