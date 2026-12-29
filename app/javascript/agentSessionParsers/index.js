import { detectTool, detectAndParse, parserFor } from './autoDetect.js';
import { scrub, scrubText } from './sensitiveDataScrubber.js';
import { truncateStr } from './base.js';

export { detectTool, detectAndParse, parserFor };
export { scrub, scrubText };

/**
 * Parse a session file's content client-side.
 *
 * @param {string} content - The raw file content
 * @param {string} [toolName] - Explicit tool name, or 'auto'/null for auto-detection
 * @returns {{ messages: Array, metadata: Object, toolName: string, redactions: Array }}
 */
export function parseSessionFile(content, toolName) {
  let detectedTool;
  let result;

  if (!toolName || toolName === 'auto') {
    const detected = detectAndParse(content);
    detectedTool = detected.toolName;
    result = detected.result;
  } else {
    detectedTool = toolName;
    const parser = parserFor(toolName);
    result = parser.parse(content);
  }

  // Scrub secrets
  const scrubResult = scrub(result);

  // Cap marked tool-call inputs only after the counted scrubber has seen
  // the full text, so a secret crossing the cutoff is still redacted.
  // Unmarked inputs (intentionally uncapped paths and parsers that cap at
  // parse time) are left untouched.
  for (const message of scrubResult.scrubbed_data.messages || []) {
    for (const block of message.content || []) {
      if (block._truncateAfterScrub) {
        delete block._truncateAfterScrub;
        if (typeof block.input === 'string') block.input = truncateStr(block.input, 200);
      }
    }
  }

  return {
    messages: scrubResult.scrubbed_data.messages,
    metadata: scrubResult.scrubbed_data.metadata,
    toolName: detectedTool,
    redactions: scrubResult.redactions,
  };
}
