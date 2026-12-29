// Client-side bot user-agent filter, shared by the page-view and billboard
// tracking gates. Must be kept in sync with the server-side list in
// app/services/ga/fallback_payload.rb (also used by
// Articles::UpdatePageViewsWorker).
const BOT_USER_AGENT =
  /bot|crawl|spider|google|baidu|bing|msn|duckduckbot|teoma|slurp|yandex|chatgpt|anthropic|cohere-ai|facebookexternalhit/i;

// Human device names that contain "bot" (e.g. CUBOT Android phones report
// "CUBOT KING KONG" as the device model). Stripped before matching. Uses
// explicit non-alphanumeric delimiters rather than \b so "CUBOT_X" model
// names are covered (\b treats "_" as a word character), and avoids
// lookbehind for older Safari.
const HUMAN_DEVICE_TOKENS = /(^|[^a-z0-9])cubot(?=[^a-z0-9]|$)/gi;

export function isBotUserAgent(userAgent) {
  const normalized = (userAgent || '').replace(HUMAN_DEVICE_TOKENS, '$1');
  return BOT_USER_AGENT.test(normalized);
}
