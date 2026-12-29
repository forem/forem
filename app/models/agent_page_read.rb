# A sample of the pages served to AI agents and other clients as Markdown or slim HTML.
#
# Kept apart from PageView and BillboardEvent: these reads never affect view counts, billboard
# delivery or analytics. Each row stands for `counts_for` reads, so sum that column.
class AgentPageRead < ApplicationRecord
  SAMPLE_SIZE = 10
  # Clients missing from AgentPages::AgentRegistry, told apart by whether they say they are bots.
  OTHER_BOT = "other-bot".freeze
  UNIDENTIFIED = "unidentified".freeze

  belongs_to :article, optional: true

  # Fails open, since losing a sample must never cost the reader the page.
  def self.record(document:, context:)
    return unless context.live_read? && rand(SAMPLE_SIZE).zero?

    user_agent = context.request.user_agent
    entry = AgentPages::AgentRegistry.match_user_agent(user_agent)
    create!(
      article_id: document.article&.id,
      path: URI(document.canonical_url).path.presence || "/",
      page_type: document.content_type,
      content_format: context.format_name,
      agent: entry&.token,
      agent_type: entry&.agent_type || unregistered_type(user_agent),
      user_agent: user_agent,
      counts_for: SAMPLE_SIZE,
    )
  rescue StandardError => e
    Rails.logger.warn("[AgentPageRead] Not recorded: #{e.class}: #{e.message}")
    nil
  end

  def self.unregistered_type(user_agent)
    Ga::FallbackPayload.bot_user_agent?(user_agent) ? OTHER_BOT : UNIDENTIFIED
  end
  private_class_method :unregistered_type
end
