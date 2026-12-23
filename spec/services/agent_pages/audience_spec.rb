require "rails_helper"

RSpec.describe AgentPages::Audience do
  {
    "Claude-User (claude-code/2.1.355; +https://support.anthropic.com/)" => true,
    "Mozilla/5.0 (compatible; ChatGPT-User/1.0; +https://openai.com/bot)" => true,
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Chrome/136.0.0.0 Safari/537.36" => true,
    "Mozilla/5.0 (compatible; GPTBot/1.4; +https://openai.com/gptbot)" => false,
    "Mozilla/5.0 (compatible; ClaudeBot/1.0; +claudebot@anthropic.com)" => false,
    "Mozilla/5.0 (compatible; KeenableBot/1.0; +https://keenable.ai/bot)" => false,
    "Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)" => false,
    "Mozilla/5.0 (compatible; YandexMetrika/2.0; +http://yandex.com/bots)" => false,
    "Mozilla/5.0 (compatible; YandexAccessibilityBot/3.0; +http://yandex.com/bots)" => false,
    nil => false
  }.each do |user_agent, reader|
    it "#{reader ? 'counts' : 'does not count'} #{user_agent.inspect}" do
      expect(described_class.reader?(user_agent)).to be(reader)
    end
  end
end
