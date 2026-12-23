module AgentPages
  # Decides which clients count as readers for page views and billboard impressions when a page
  # is served without JavaScript to record them.
  #
  # Self-identified crawlers are left out, as they are on HTML pages. Agents fetching a page for
  # a person are readers, although their User-Agents (e.g. "+https://support.anthropic.com/")
  # match the bot filter written for HTML pages, whose scripts those agents never run.
  class Audience
    READER_AGENT_TYPES = %w[user-triggered dev-tool].freeze

    def self.reader?(user_agent)
      return false if user_agent.blank?

      entry = AgentRegistry.match_user_agent(user_agent)
      return READER_AGENT_TYPES.include?(entry.agent_type) if entry

      !Ga::FallbackPayload.bot_user_agent?(user_agent)
    end
  end
end
