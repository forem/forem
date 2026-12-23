module AgentPages
  # Curated, vendor-agnostic registry of AI agent User-Agent tokens.
  #
  # Every entry here has a matching token in `config/fastly/snippets/agent_page_routing.vcl`
  # so admins can enable or disable individual agents from Forem's in-app settings and sync
  # them to the `forem_agent_routing` Fastly Edge Dictionary without editing VCL or redeploying.
  class AgentRegistry
    AgentEntry = Data.define(
      :token,
      :operator,
      :agent_type,
      :match_type,
      :exact_match_value,
      :default_format,
      :blocked_by_bad_bot_vcl,
      :ip_list_url,
    ) do
      def exact?
        match_type == :exact
      end

      def html_default?
        default_format == :html
      end

      def matches_user_agent?(user_agent)
        return false if user_agent.blank?

        if exact?
          user_agent.casecmp?(exact_match_value)
        else
          user_agent.downcase.include?(token)
        end
      end
    end

    # Agents currently blocked in `config/fastly/snippets/bad_bot_detection.vcl`.
    # Enabling them in Agent Pages settings will not serve agent pages through Fastly
    # unless their block rules are removed from `bad_bot_detection.vcl`.
    BAD_BOT_VCL_BLOCKED_TOKENS = %w[
      amazonbot
      bytespider
      rednote-websearch-bot
    ].freeze

    # Agents that expect slim HTML rather than raw Markdown when they do not send an
    # explicit `Accept: text/markdown` header (e.g. Google's AI fetchers).
    DEFAULT_HTML_TOKENS = %w[
      google-cloudvertexbot
      google-agent
      google-notebooklm
      google-gemininotebook
      googleagent-urlcontext
      gemini-deep-research
      google-read-aloud
      google-gemini-app
    ].freeze

    RAW_AGENTS = [
      # OpenAI
      { token: "gptbot", operator: "OpenAI", agent_type: "crawler",
        ip_list_url: "https://openai.com/gptbot.json" },
      { token: "chatgpt-user", operator: "OpenAI", agent_type: "user-triggered",
        ip_list_url: "https://openai.com/chatgpt-user.json" },
      { token: "oai-searchbot", operator: "OpenAI", agent_type: "search-index",
        ip_list_url: "https://openai.com/searchbot.json" },
      { token: "oai-adsbot", operator: "OpenAI", agent_type: "ads" },

      # Anthropic
      { token: "claudebot", operator: "Anthropic", agent_type: "crawler" },
      { token: "claude-user", operator: "Anthropic", agent_type: "user-triggered" },
      { token: "claude-searchbot", operator: "Anthropic", agent_type: "search-index" },
      { token: "claude-web", operator: "Anthropic", agent_type: "user-triggered" },
      { token: "claude-code", operator: "Anthropic", agent_type: "dev-tool" },
      { token: "anthropic-ai", operator: "Anthropic", agent_type: "crawler" },

      # Perplexity
      { token: "perplexitybot", operator: "Perplexity", agent_type: "multi-use",
        ip_list_url: "https://www.perplexity.ai/perplexitybot.json" },
      { token: "perplexity-user", operator: "Perplexity", agent_type: "user-triggered",
        ip_list_url: "https://www.perplexity.ai/perplexity-user.json" },

      # Google AI fetchers (Googlebot & GoogleOther are intentionally excluded)
      { token: "google-cloudvertexbot", operator: "Google", agent_type: "multi-use" },
      { token: "google-agent", operator: "Google", agent_type: "user-triggered" },
      { token: "google-notebooklm", operator: "Google", agent_type: "user-triggered" },
      { token: "google-gemininotebook", operator: "Google", agent_type: "user-triggered" },
      { token: "googleagent-urlcontext", operator: "Google", agent_type: "user-triggered" },
      { token: "gemini-deep-research", operator: "Google", agent_type: "user-triggered" },
      { token: "google-read-aloud", operator: "Google", agent_type: "user-triggered" },
      { token: "google-gemini-app", operator: "Google", agent_type: "user-triggered",
        match_type: :exact, exact_match_value: "Google" },

      # Meta
      { token: "meta-externalagent", operator: "Meta", agent_type: "multi-use" },
      { token: "meta-externalads", operator: "Meta", agent_type: "crawler" },
      { token: "meta-webindexer", operator: "Meta", agent_type: "search-index" },

      # Amazon
      { token: "amazonbot", operator: "Amazon", agent_type: "multi-use",
        ip_list_url: "https://developer.amazon.com/amazonbot" },
      { token: "amzn-searchbot", operator: "Amazon", agent_type: "search-index" },

      # Microsoft
      { token: "azureai-searchbot", operator: "Microsoft", agent_type: "search-index" },

      # Mistral
      { token: "mistralai-user", operator: "Mistral", agent_type: "user-triggered" },

      # Cohere
      { token: "cohere-ai", operator: "Cohere", agent_type: "crawler" },
      { token: "cohere-training-data-crawler", operator: "Cohere", agent_type: "crawler" },

      # Exa
      { token: "exasearchbot", operator: "Exa", agent_type: "search-index" },
      { token: "exauser", operator: "Exa", agent_type: "user-triggered" },

      # DuckDuckGo
      { token: "duckassistbot", operator: "DuckDuckGo", agent_type: "user-triggered" },
      { token: "duckduckbot", operator: "DuckDuckGo", agent_type: "search-index" },

      # ByteDance
      { token: "bytespider", operator: "ByteDance", agent_type: "multi-use" },
      { token: "tiktokspider", operator: "ByteDance", agent_type: "crawler" },

      # Yandex
      { token: "yandexaccessibilitybot", operator: "Yandex", agent_type: "user-triggered" },
      { token: "yandexadditional", operator: "Yandex", agent_type: "crawler" },
      { token: "yandexmetrika", operator: "Yandex", agent_type: "user-triggered" },
      { token: "yandexbot", operator: "Yandex", agent_type: "search-index" },

      # Parallel Web Systems
      { token: "shapbot", operator: "Parallel Web Systems", agent_type: "search-index",
        ip_list_url: "https://docs.parallel.ai/resources/shapbot.json" },
      { token: "shap-user", operator: "Parallel Web Systems", agent_type: "user-triggered" },

      # Other AI agents, crawlers & search indexes
      { token: "ai2bot", operator: "Allen Institute for AI", agent_type: "crawler" },
      { token: "manus-user", operator: "Manus", agent_type: "user-triggered" },
      { token: "iaskspider", operator: "iAsk.Ai", agent_type: "search-index" },
      { token: "crawl4ai", operator: "Crawl4AI", agent_type: "crawler" },
      { token: "kangaroo bot", operator: "Kangaroo LLM", agent_type: "crawler" },
      { token: "brightbot", operator: "Bright Data", agent_type: "crawler" },
      { token: "aranet-searchbot", operator: "Aranet", agent_type: "search-index" },
      { token: "hanaleibot", operator: "Hanalei", agent_type: "crawler" },
      { token: "kunatocrawler", operator: "Kunato", agent_type: "crawler" },
      { token: "petalbot", operator: "Huawei", agent_type: "multi-use" },
      { token: "rednote-websearch-bot", operator: "RedNote", agent_type: "search-index" },
      { token: "qwantbot", operator: "Qwant", agent_type: "search-index" },
      { token: "ccbot", operator: "Common Crawl", agent_type: "crawler" },
      { token: "diffbot", operator: "Diffbot", agent_type: "search-index" },
      { token: "exabot", operator: "Exalead", agent_type: "search-index" },
      { token: "timpibot", operator: "Timpi", agent_type: "search-index" },
      { token: "youbot", operator: "You.com", agent_type: "search-index" },
      { token: "linkupbot", operator: "Linkup", agent_type: "search-index" },
      { token: "yahoo! slurp", operator: "Yahoo", agent_type: "search-index" },
      { token: "keenable-user", operator: "Keenable", agent_type: "user-triggered",
        ip_list_url: "https://app.keenable.ai/bot/keenable-user.json" },
      { token: "isonai-user", operator: "IsonAI", agent_type: "user-triggered",
        ip_list_url: "https://search.isonai.com/bot/isonai-user.json" },
    ].freeze

    ENTRIES = RAW_AGENTS.map do |attrs|
      token = attrs[:token]
      AgentEntry.new(
        token: token,
        operator: attrs[:operator],
        agent_type: attrs[:agent_type],
        match_type: attrs.fetch(:match_type, :substring),
        exact_match_value: attrs[:exact_match_value],
        default_format: DEFAULT_HTML_TOKENS.include?(token) ? :html : :markdown,
        blocked_by_bad_bot_vcl: BAD_BOT_VCL_BLOCKED_TOKENS.include?(token),
        ip_list_url: attrs[:ip_list_url],
      )
    end.freeze

    ENTRIES_BY_TOKEN = ENTRIES.index_by(&:token).freeze

    EXACT_ENTRIES = ENTRIES.select(&:exact?).freeze

    # Longest tokens first so more specific substrings (e.g. `google-gemininotebook`)
    # always match before shorter substrings.
    SUBSTRING_ENTRIES_LONGEST_FIRST = ENTRIES
      .reject(&:exact?)
      .sort_by { |entry| [-entry.token.length, entry.token] }
      .freeze

    SUBSTRING_TOKENS_LONGEST_FIRST = SUBSTRING_ENTRIES_LONGEST_FIRST.map(&:token).freeze

    SUBSTRING_REGEX = Regexp.new(
      "(#{SUBSTRING_TOKENS_LONGEST_FIRST.map { |t| Regexp.escape(t) }.join('|')})",
      Regexp::IGNORECASE,
    ).freeze

    class << self
      def all
        ENTRIES
      end

      def tokens
        ENTRIES_BY_TOKEN.keys
      end

      def find(token)
        return if token.blank?

        ENTRIES_BY_TOKEN[token.to_s.strip.downcase]
      end

      def grouped_by_operator
        ENTRIES.group_by(&:operator)
      end

      def substring_tokens_longest_first
        SUBSTRING_TOKENS_LONGEST_FIRST
      end

      def vcl_substring_pattern
        "(?i)(#{SUBSTRING_TOKENS_LONGEST_FIRST.join('|')})"
      end

      def match_user_agent(user_agent)
        return if user_agent.blank?

        ua = user_agent.to_s
        matched_token = ForemNative.agent_pages_match_user_agent(ua)
        return if matched_token == false
        return ENTRIES_BY_TOKEN[matched_token] if matched_token

        legacy_match_user_agent(ua)
      end

      def legacy_match_user_agent(user_agent)
        exact_match = EXACT_ENTRIES.detect { |entry| entry.matches_user_agent?(user_agent) }
        return exact_match if exact_match

        match = SUBSTRING_REGEX.match(user_agent)
        return unless match

        ENTRIES_BY_TOKEN[match[1].downcase]
      end
      private :legacy_match_user_agent
    end
  end
end
