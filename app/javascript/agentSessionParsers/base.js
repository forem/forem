export const MAX_JSON_NESTING = 50;
export const MAX_RECORDS = 50000;

export function buildResult(messages, metadata = {}) {
  const indexed = messages.map((msg, i) => ({ ...msg, index: i }));
  return { messages: indexed, metadata };
}

export function buildMessage({ role, contentBlocks, timestamp, model }) {
  const msg = { role, content: contentBlocks };
  if (timestamp) msg.timestamp = timestamp;
  if (model) msg.model = model;
  return msg;
}

export function textBlock(text) {
  return { type: 'text', text };
}

export function toolCallBlock({ name, input, output, toolCallId }) {
  const block = { type: 'tool_call', name };
  if (input != null) block.input = input;
  if (output != null) block.output = output;
  if (toolCallId != null) block.tool_call_id = toolCallId;
  return block;
}

export function truncateOutput(text) {
  return text;
}

export function truncateStr(str, maxLen) {
  if (str == null) return str;
  if (str.length <= maxLen) return str;
  return str.substring(0, maxLen) + '...';
}

export function parseJsonlLines(content) {
  const records = [];
  const lines = content.split('\n');
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    try {
      const record = JSON.parse(line);
      records.push(record);
      if (records.length >= MAX_RECORDS) break;
    } catch {
      // Skip invalid JSON lines
    }
  }
  return records;
}

// Per-parse index of assistant tool_call blocks still waiting for output, in
// message order: attaching a result must not rescan every message every time.
const pendingToolCalls = new WeakMap();

export function attachOutputToToolCall(messages, output, predicate) {
  let state = pendingToolCalls.get(messages);
  if (!state) {
    state = { scanned: 0, blocks: [] };
    pendingToolCalls.set(messages, state);
  }
  for (; state.scanned < messages.length; state.scanned++) {
    const m = messages[state.scanned];
    if (m.role !== 'assistant') continue;
    const content = m.content;
    if (!content) continue;
    for (const b of content) {
      if (b.type === 'tool_call' && b.output == null) state.blocks.push(b);
    }
  }
  const index = state.blocks.findIndex(
    (b) => b.output == null && (!predicate || predicate(b))
  );
  if (index === -1) return;
  state.blocks[index].output = output;
  state.blocks.splice(index, 1);
}
