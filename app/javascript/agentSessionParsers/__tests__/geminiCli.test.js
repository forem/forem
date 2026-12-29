import { parse } from '../geminiCli';

describe('geminiCli parser', () => {
  it('parses user and assistant messages from JSON array', () => {
    const input = JSON.stringify([
      { type: 'user', content: 'Hello' },
      { type: 'model', content: 'Hi there' },
    ]);
    const result = parse(input);
    expect(result.messages).toHaveLength(2);
    expect(result.messages[0].role).toBe('user');
    expect(result.messages[0].content[0].text).toBe('Hello');
    expect(result.messages[1].role).toBe('assistant');
    expect(result.messages[1].content[0].text).toBe('Hi there');
  });

  it('normalizes role types (gemini, human)', () => {
    const input = JSON.stringify([
      { type: 'human', content: 'Hello' },
      { type: 'gemini', content: 'Hi' },
    ]);
    const result = parse(input);
    expect(result.messages[0].role).toBe('user');
    expect(result.messages[1].role).toBe('assistant');
  });

  it('parses messages from a wrapper object', () => {
    const input = JSON.stringify({
      messages: [
        { type: 'user', content: 'Hello' },
        { role: 'assistant', content: 'Hi' },
      ],
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(2);
  });

  it('handles array content with text parts', () => {
    const input = JSON.stringify([
      { type: 'user', content: [{ text: 'Part 1' }, { text: 'Part 2' }] },
    ]);
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content).toHaveLength(2);
    expect(result.messages[0].content[0].text).toBe('Part 1');
    expect(result.messages[0].content[1].text).toBe('Part 2');
  });

  it('extracts thoughts from assistant messages', () => {
    const input = JSON.stringify([
      {
        type: 'model',
        content: 'Response text',
        thoughts: [{ subject: 'Planning' }, { subject: 'Analyzing' }],
      },
    ]);
    const result = parse(input);
    // Thoughts + content = 2 messages (thoughts flush as text, then content)
    expect(result.messages.length).toBeGreaterThanOrEqual(1);
    const allText = result.messages.map(m => m.content.map(c => c.text).join(' ')).join(' ');
    expect(allText).toContain('Planning');
    expect(allText).toContain('Response text');
  });

  it('parses tool calls from toolCalls array', () => {
    const input = JSON.stringify([
      {
        type: 'model',
        toolCalls: [
          { name: 'read_file', displayName: 'ReadFile', args: { path: '/foo.js' } },
        ],
      },
    ]);
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].type).toBe('tool_call');
    expect(result.messages[0].content[0].name).toBe('ReadFile');
  });

  it('parses inline functionCall in content array', () => {
    const input = JSON.stringify([
      {
        type: 'model',
        content: [
          { functionCall: { name: 'shell', args: { command: 'ls' } } },
        ],
      },
    ]);
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].type).toBe('tool_call');
    expect(result.messages[0].content[0].name).toBe('shell');
  });

  it('skips entries with unknown role types', () => {
    const input = JSON.stringify([
      { type: 'system', content: 'System prompt' },
      { type: 'user', content: 'Hello' },
    ]);
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].role).toBe('user');
  });

  it('extracts metadata', () => {
    const input = JSON.stringify({
      sessionId: 'gemini-123',
      startTime: '2025-06-01T10:00:00Z',
      messages: [
        { type: 'user', content: 'Hello', model: 'gemini-2.5-pro' },
      ],
    });
    const result = parse(input);
    expect(result.metadata.tool_name).toBe('gemini_cli');
    expect(result.metadata.session_id).toBe('gemini-123');
    expect(result.metadata.start_time).toBe('2025-06-01T10:00:00Z');
  });

  it('handles empty content gracefully', () => {
    const result = parse('');
    expect(result.messages).toHaveLength(0);
    expect(result.metadata.tool_name).toBe('gemini_cli');
  });

  it('attaches functionResponse output to the matching assistant tool call', () => {
    const input = JSON.stringify([
      { type: 'user', content: 'What is the weather?' },
      {
        type: 'model',
        content: [
          { functionCall: { name: 'get_weather', args: { city: 'Oslo' } } },
        ],
      },
      {
        type: 'user',
        content: [
          {
            functionResponse: {
              name: 'get_weather',
              response: { output: 'sunny' },
            },
          },
        ],
      },
    ]);
    const result = parse(input);

    const toolBlocks = result.messages.flatMap(m => m.content)
      .filter(b => b.type === 'tool_call');
    expect(toolBlocks).toHaveLength(1);
    expect(toolBlocks[0].name).toBe('get_weather');
    expect(toolBlocks[0].output).toBe(JSON.stringify({ output: 'sunny' }));

    const userToolBlocks = result.messages
      .filter(m => m.role === 'user')
      .flatMap(m => m.content)
      .filter(b => b.type === 'tool_call');
    expect(userToolBlocks).toHaveLength(0);
  });

  function callEntry(id, city) {
    return {
      type: 'model',
      content: [
        {
          functionCall: {
            id,
            name: 'get_weather',
            args: { city },
          },
        },
      ],
    };
  }

  function responseEntry(id, output) {
    return {
      type: 'user',
      content: [
        {
          functionResponse: {
            id,
            name: 'get_weather',
            response: { output },
          },
        },
      ],
    };
  }

  function toolBlocks(result) {
    return result.messages.flatMap((m) => m.content || []).filter((b) => b.type === 'tool_call');
  }

  it('correlates out-of-order responses by invocation ID', () => {
    const input = JSON.stringify([
      callEntry('call_A', 'Oslo'),
      callEntry('call_B', 'Paris'),
      responseEntry('call_B', 'paris-output'),
      responseEntry('call_A', 'oslo-output'),
    ]);
    const blocks = toolBlocks(parse(input));
    expect(blocks).toHaveLength(2);
    expect(blocks[0].input).toContain('Oslo');
    expect(blocks[0].output).toBe(JSON.stringify({ output: 'oslo-output' }));
    expect(blocks[1].input).toContain('Paris');
    expect(blocks[1].output).toBe(JSON.stringify({ output: 'paris-output' }));
  });

  it('attaches a partial response to its own call only', () => {
    const input = JSON.stringify([
      callEntry('call_A', 'Oslo'),
      callEntry('call_B', 'Paris'),
      responseEntry('call_B', 'paris-output'),
    ]);
    const blocks = toolBlocks(parse(input));
    expect(blocks[0].output).toBeUndefined();
    expect(blocks[1].output).toBe(JSON.stringify({ output: 'paris-output' }));
  });

  it('preserves a response with an unknown invocation ID', () => {
    const input = JSON.stringify([
      callEntry('call_A', 'Oslo'),
      responseEntry('call_UNKNOWN', 'mystery-output'),
    ]);
    const result = parse(input);
    const blocks = toolBlocks(result);
    expect(blocks).toHaveLength(2);
    expect(blocks[0].output).toBeUndefined();
    expect(blocks[1].output).toBe(JSON.stringify({ output: 'mystery-output' }));
    expect(result.messages.some((m) => m.role === 'user')).toBe(true);
  });

  it('correlates an inline assistant functionResponse by ID', () => {
    const input = JSON.stringify([
      callEntry('call_A', 'Oslo'),
      callEntry('call_B', 'Paris'),
      {
        type: 'model',
        content: [
          {
            functionResponse: {
              id: 'call_B',
              name: 'get_weather',
              response: { output: 'paris-output' },
            },
          },
        ],
      },
    ]);
    const blocks = toolBlocks(parse(input));
    expect(blocks).toHaveLength(2);
    expect(blocks[0].output).toBeUndefined();
    expect(blocks[1].output).toBe(JSON.stringify({ output: 'paris-output' }));
  });

  it('does not attach a nameless response to a nameless call', () => {
    const input = JSON.stringify([
      {
        type: 'model',
        content: [{ functionCall: { args: { city: 'Oslo' } } }],
      },
      {
        type: 'user',
        content: [{ functionResponse: { response: { output: 'anon-output' } } }],
      },
    ]);
    const blocks = toolBlocks(parse(input));
    expect(blocks).toHaveLength(2);
    expect(blocks[0].output).toBeUndefined();
  });

  it('matches a displayName toolCall by canonical name for ID-less responses', () => {
    const input = JSON.stringify([
      {
        type: 'model',
        toolCalls: [
          {
            name: 'read_file',
            displayName: 'ReadFile',
            args: { path: '/tmp/x' },
          },
        ],
      },
      {
        type: 'user',
        content: [
          {
            functionResponse: {
              name: 'read_file',
              response: { output: 'file-contents' },
            },
          },
        ],
      },
    ]);
    const blocks = toolBlocks(parse(input));
    expect(blocks).toHaveLength(1);
    expect(blocks[0].name).toBe('ReadFile');
    expect(blocks[0].output).toBe(JSON.stringify({ output: 'file-contents' }));
  });

  it('keeps text from a mixed text + functionResponse user entry', () => {
    const input = JSON.stringify([
      callEntry('call_A', 'Oslo'),
      {
        type: 'user',
        content: [
          { text: 'here is the result' },
          {
            functionResponse: {
              id: 'call_A',
              name: 'get_weather',
              response: { output: 'oslo-output' },
            },
          },
        ],
      },
    ]);
    const result = parse(input);
    const userMessages = result.messages.filter((m) => m.role === 'user');
    expect(userMessages).toHaveLength(1);
    expect(userMessages[0].content).toEqual([{ type: 'text', text: 'here is the result' }]);
  });

  it('treats empty-string invocation IDs as ID-less and matches by name', () => {
    const input = JSON.stringify([
      {
        type: 'model',
        content: [
          { functionCall: { id: '', name: 'tool_a', args: { n: 1 } } },
          { functionCall: { id: '', name: 'tool_b', args: { n: 2 } } },
        ],
      },
      {
        type: 'user',
        content: [
          {
            functionResponse: {
              id: '',
              name: 'tool_a',
              response: { output: 'a-output' },
            },
          },
        ],
      },
    ]);
    const blocks = toolBlocks(parse(input));
    expect(blocks).toHaveLength(2);
    expect(blocks[0].output).toBe(JSON.stringify({ output: 'a-output' }));
    expect(blocks[1].output).toBeUndefined();
  });

  it('stamps the attached layout version by default', () => {
    const result = parse(JSON.stringify([callEntry('call_A', 'Oslo')]));
    expect(result.metadata.parser_layout).toBe('attached-responses-v1');
  });

  it('preserves legacy message positions in legacy layout', () => {
    const input = JSON.stringify([
      callEntry('call_A', 'Oslo'),
      responseEntry('call_A', 'oslo-output'),
      { type: 'model', content: [{ text: 'summary' }] },
    ]);
    const legacy = parse(input, { legacyLayout: true });
    expect(legacy.metadata.parser_layout).toBe('legacy-responses-v1');
    expect(legacy.messages.map((m) => m.index)).toEqual([0, 1, 2]);
    const blocks = toolBlocks(legacy);
    expect(blocks).toHaveLength(2);
    expect(blocks[0].output).toBeUndefined();
    expect(blocks[1].output).toBe(JSON.stringify({ output: 'oslo-output' }));

    const attached = parse(input);
    expect(attached.messages.map((m) => m.index)).toEqual([0, 1]);
    expect(toolBlocks(attached)[0].output).toBe(JSON.stringify({ output: 'oslo-output' }));
  });

  it('falls back to JSONL parsing if JSON.parse fails', () => {
    const input = [
      JSON.stringify({ type: 'user', content: 'Line 1' }),
      JSON.stringify({ type: 'model', content: 'Line 2' }),
    ].join('\n');
    const result = parse(input);
    expect(result.messages).toHaveLength(2);
  });
});
