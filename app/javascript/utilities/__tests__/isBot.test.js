import { isBotUserAgent } from '@utilities/isBot';

describe('isBotUserAgent', () => {
  describe('crawlers whose UA contains "bot"', () => {
    it.each([
      ['GPTBot', 'Mozilla/5.0 (compatible; GPTBot/1.2)'],
      ['Googlebot', 'Mozilla/5.0 (compatible; Googlebot/2.1)'],
      ['bingbot', 'Mozilla/5.0 (compatible; bingbot/2.0)'],
    ])('flags %s', (_label, ua) => {
      expect(isBotUserAgent(ua)).toBe(true);
    });
  });

  describe('crawlers whose UA lacks "bot" (the regression cases)', () => {
    it.each([
      ['ChatGPT-User', 'Mozilla/5.0 ChatGPT-User/1.0'],
      ['anthropic-ai', 'anthropic-ai/1.0'],
      ['cohere-ai', 'cohere-ai'],
      ['facebookexternalhit', 'facebookexternalhit/1.1'],
      ['Bytespider', 'Mozilla/5.0 (compatible; Bytespider; spider-feedback@bytedance.com)'],
    ])('flags %s', (_label, ua) => {
      expect(ua.toLowerCase()).not.toContain('bot');
      expect(isBotUserAgent(ua)).toBe(true);
    });
  });

  describe('real human browsers are never flagged', () => {
    it.each([
      [
        'Chrome on macOS',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      ],
      [
        'Safari on iOS',
        'Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1',
      ],
      [
        'Firefox on Windows',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:125.0) Gecko/20100101 Firefox/125.0',
      ],
    ])('does not flag %s', (_label, ua) => {
      expect(isBotUserAgent(ua)).toBe(false);
    });
  });

  describe('human devices whose model name contains "bot"', () => {
    it.each([
      [
        'CUBOT KING KONG (Android WebView)',
        'Mozilla/5.0 (Linux; Android 7.0; CUBOT KING KONG Build/NRD90M; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/83.0.4103.96 Mobile Safari/537.36',
      ],
      [
        'CUBOT CHEETAH 2 (Chrome)',
        'Mozilla/5.0 (Linux; Android 7.0; CUBOT CHEETAH 2 Build/NRD90M) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/63.0.3239.111 Mobile Safari/537.36',
      ],
      [
        'CUBOT model name with underscore separators',
        'Mozilla/5.0 (Linux; Android 9; CUBOT_NOTE_S Build/PPR1; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/90.0.4430.91 Mobile Safari/537.36',
      ],
    ])('does not flag %s', (_label, ua) => {
      expect(isBotUserAgent(ua)).toBe(false);
    });

    it('does not strip "cubot" inside a longer word', () => {
      expect(isBotUserAgent('Mozilla/5.0 (compatible; Acubot/1.0)')).toBe(true);
    });

    it('still flags a crawler on the same device', () => {
      expect(
        isBotUserAgent(
          'Mozilla/5.0 (Linux; Android 7.0; CUBOT KING KONG) (compatible; Googlebot/2.1)',
        ),
      ).toBe(true);
    });
  });

  describe('edge cases', () => {
    it('returns false for an empty string', () => {
      expect(isBotUserAgent('')).toBe(false);
    });

    it('returns false for null or undefined', () => {
      expect(isBotUserAgent(null)).toBe(false);
      expect(isBotUserAgent(undefined)).toBe(false);
    });
  });
});
