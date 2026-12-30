import { parse } from '../codex';
import { parseSessionFile } from '../index';

describe('codex parser', () => {
  function makeRecord(type, payload = {}, extra = {}) {
    return JSON.stringify({ type, payload, ...extra });
  }

  it('parses user messages from event_msg', () => {
    const input = makeRecord('event_msg', {
      type: 'user_message',
      message: 'Hello world',
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].role).toBe('user');
    expect(result.messages[0].content[0].text).toBe('Hello world');
  });

  it('parses assistant text from response_item message', () => {
    const input = makeRecord('response_item', {
      role: 'assistant',
      type: 'message',
      content: [{ type: 'output_text', text: 'Hi there' }],
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].role).toBe('assistant');
    expect(result.messages[0].content[0].text).toBe('Hi there');
  });

  it.each(['token_count', 'agent_message'])(
    'preserves assistant content before %s events',
    (eventType) => {
      const input = [
        makeRecord('event_msg', {
          type: 'user_message',
          message: 'First question',
        }),
        makeRecord('response_item', {
          role: 'assistant',
          type: 'message',
          content: [{ type: 'output_text', text: 'First answer' }],
        }),
        makeRecord('event_msg', {
          type: eventType,
          ...(eventType === 'token_count'
            ? { info: null }
            : { message: 'First answer' }),
        }),
        makeRecord('event_msg', {
          type: 'user_message',
          message: 'Next question',
        }),
      ].join('\n');

      const result = parse(input);
      expect(result.messages.map((message) => message.role)).toEqual([
        'user',
        'assistant',
        'user',
      ]);
      expect(result.messages[1].content).toEqual([
        { type: 'text', text: 'First answer' },
      ]);
      expect(result.messages[2].content[0].text).toBe('Next question');
    },
  );

  it('parses function_call from response_item', () => {
    const input = makeRecord('response_item', {
      type: 'function_call',
      name: 'shell',
      arguments: 'ls -la',
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].type).toBe('tool_call');
    expect(result.messages[0].content[0].name).toBe('shell');
  });

  it('attaches function_call_output to previous tool call', () => {
    const input = [
      makeRecord('response_item', {
        type: 'function_call',
        name: 'shell',
        arguments: 'ls',
      }),
      makeRecord('response_item', {
        type: 'function_call_output',
        output: 'file1.txt\nfile2.txt',
      }),
    ].join('\n');
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].output).toContain('file1.txt');
  });

  it('attaches function_call_output by call_id when outputs arrive out of order', () => {
    const input = [
      makeRecord('response_item', {
        type: 'function_call',
        name: 'shell',
        call_id: 'call_A',
        arguments: 'ls A',
      }),
      makeRecord('response_item', {
        type: 'function_call',
        name: 'shell',
        call_id: 'call_B',
        arguments: 'ls B',
      }),
      makeRecord('response_item', {
        type: 'function_call_output',
        call_id: 'call_B',
        output: 'output-B',
      }),
      makeRecord('response_item', {
        type: 'function_call_output',
        call_id: 'call_A',
        output: 'output-A',
      }),
    ].join('\n');
    const result = parse(input);
    const blocks = result.messages.flatMap((m) => m.content);
    expect(blocks).toHaveLength(2);
    expect(blocks.find((b) => b.tool_call_id === 'call_A').output).toContain('output-A');
    expect(blocks.find((b) => b.tool_call_id === 'call_B').output).toContain('output-B');
  });

  it('parses item.completed with command type', () => {
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'command',
        name: 'apply_diff',
        command: 'apply_diff',
        arguments: '{"file": "test.js"}',
        output: 'Applied successfully',
      },
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].type).toBe('tool_call');
    expect(result.messages[0].content[0].name).toBe('apply_diff');
    expect(result.messages[0].content[0].output).toContain('Applied successfully');
  });

  it('parses item.completed with message type', () => {
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'message',
        content: [{ type: 'text', text: 'Done!' }],
      },
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].text).toBe('Done!');
  });

  it('flushes assistant blocks on turn.completed', () => {
    const input = [
      makeRecord('response_item', {
        role: 'assistant',
        type: 'message',
        content: [{ type: 'text', text: 'Part 1' }],
      }),
      makeRecord('turn.completed', {}),
      makeRecord('response_item', {
        role: 'assistant',
        type: 'message',
        content: [{ type: 'text', text: 'Part 2' }],
      }),
    ].join('\n');
    const result = parse(input);
    expect(result.messages).toHaveLength(2);
  });

  it('extracts metadata from session_meta', () => {
    const input = [
      JSON.stringify({
        type: 'session_meta',
        payload: {
          id: 'sess-123',
          model_provider: 'o4-mini',
          cli_version: '1.0.0',
          timestamp: '2025-01-01T00:00:00Z',
        },
      }),
      makeRecord('event_msg', { type: 'user_message', message: 'Hello' }),
    ].join('\n');
    const result = parse(input);
    expect(result.metadata.tool_name).toBe('codex');
    expect(result.metadata.session_id).toBe('sess-123');
    expect(result.metadata.model).toBe('o4-mini');
    expect(result.metadata.start_time).toBe('2025-01-01T00:00:00Z');
  });

  it('handles empty content gracefully', () => {
    const result = parse('');
    expect(result.messages).toHaveLength(0);
    expect(result.metadata.tool_name).toBe('codex');
  });

  it('parses reasoning blocks from response_item', () => {
    const input = makeRecord('response_item', {
      type: 'reasoning',
      summary: [{ text: 'Thinking about the problem' }],
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].text).toBe('Thinking about the problem');
  });

  it('handles file_change items', () => {
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'file_change',
        file_path: '/src/app.js',
        diff: '+ new line',
      },
    });
    const result = parse(input);
    expect(result.messages).toHaveLength(1);
    expect(result.messages[0].content[0].type).toBe('tool_call');
    expect(result.messages[0].content[0].name).toBe('FileChange');
    expect(result.messages[0].content[0].input).toBe('/src/app.js');
  });

  it('keeps long completed-item inputs whole at parse time (cap deferred until after scrub)', () => {
    const longInput = 'x'.repeat(500);
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parse(input);
    const block = result.messages[0].content[0];
    expect(block.type).toBe('tool_call');
    expect(block.input).toBe(longInput);
  });

  it('caps long completed-item inputs after scrub in parseSessionFile', () => {
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: 'x'.repeat(500),
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content[0];
    expect(block.input).toHaveLength(203);
    expect(block.input.endsWith('...')).toBe(true);
  });

  it('redacts a database URL whose @ crosses the input cap', () => {
    const url = 'postgres://user:s3cr3tpass@db.internal:5432/app';
    const longInput = `${'x'.repeat(190)} ${url} ${'y'.repeat(100)}`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const serialized = JSON.stringify(result.messages);
    expect(serialized).not.toContain('s3cr3tpass');
    expect(result.messages[0].metadata.redactions).toBeDefined();
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
    const block = result.messages[0].content[0];
    expect(block.input.length).toBeLessThanOrEqual(203);
  });

  it('keeps the input cutoff on a Unicode character boundary', () => {
    const prefix = 'a'.repeat(199);
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: `${prefix}\u{1F600}${'b'.repeat(50)}`,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content[0];
    expect(block.input).toBe(`${prefix}...`);
    expect(() => JSON.stringify(result.messages)).not.toThrow();
    expect(JSON.parse(JSON.stringify(result.messages))).toBeDefined();
  });

  it('redacts a response_item database URL whose @ is beyond the cap', () => {
    const url = 'postgres://user:s3cr3tpass@db.internal:5432/app';
    const longInput = `${'x'.repeat(190)} ${url} ${'y'.repeat(100)}`;
    const input = [
      makeRecord('response_item', {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        call_id: 'c9',
      }),
      makeRecord('response_item', {
        type: 'function_call_output',
        call_id: 'c9',
        output: 'ok',
      }),
    ].join('\n');
    const result = parseSessionFile(input, 'codex');
    const serialized = JSON.stringify(result.messages);
    expect(serialized).not.toContain('s3cr3tpass');
    expect(result.messages[0].metadata.redactions).toBeDefined();
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input.length).toBeLessThanOrEqual(203);
    expect(block._truncateAfterScrub).toBeUndefined();
  });

  it('re-scrubs a capped input that only matches at the capped length', () => {
    const fakeKey = `AKIA${'A'.repeat(16)}`;
    const longInput = `${' '.repeat(180)}${fakeKey}B`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).not.toContain('AKIA');
    expect(block.input.length).toBeLessThanOrEqual(203);
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
  });

  it('redacts a real Discord-shaped token in a long input', () => {
    const token = `M${'A'.repeat(23)}.${'B'.repeat(6)}.${'C'.repeat(27)}`;
    const longInput = `${'x '.repeat(200)}${token} tail`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    expect(JSON.stringify(result.messages)).not.toContain(token);
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
  });

  it('handles a long repeated-letter input without quadratic slowdown', () => {
    const longInput = 'M'.repeat(32000);
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const started = Date.now();
    const result = parseSessionFile(input, 'codex');
    expect(Date.now() - started).toBeLessThan(5000);
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).toHaveLength(203);
  });

  it('redacts a database URL with a trailing @ below the cap', () => {
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: 'postgres://u:s3cr3tpw@localhost:5432/db@',
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    expect(JSON.stringify(result.messages)).not.toContain('s3cr3tpw');
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
  });

  it('redacts a trailing-@ database URL crossing the cap', () => {
    const longInput = `postgres://u:${'p'.repeat(250)}@localhost/db@`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const serialized = JSON.stringify(result.messages);
    expect(serialized).not.toContain('pppp');
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input.length).toBeLessThanOrEqual(203);
  });

  it('handles a long scheme-repeat input without quadratic slowdown', () => {
    const longInput = 'redis://localhost,'.repeat(8000);
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const started = Date.now();
    const result = parseSessionFile(input, 'codex');
    expect(Date.now() - started).toBeLessThan(5000);
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).toHaveLength(203);
    expect(result.messages[0].metadata).toBeUndefined();
  });

  it('redacts a valid JWT-shaped token', () => {
    const token = `eyJ${'a'.repeat(10)}.eyJ${'b'.repeat(10)}.${'c'.repeat(10)}`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: `auth ${token} end`,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    expect(JSON.stringify(result.messages)).not.toContain(token);
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
  });

  it('handles a long repeated eyJ input without quadratic slowdown', () => {
    const longInput = 'eyJ'.repeat(8000);
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const started = Date.now();
    const result = parseSessionFile(input, 'codex');
    expect(Date.now() - started).toBeLessThan(5000);
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).toHaveLength(203);
  });

  it('caps a response_item surrogate-pair input with exactly three dots', () => {
    const prefix = 'a'.repeat(199);
    const input = [
      makeRecord('response_item', {
        type: 'function_call',
        name: 'shell',
        arguments: `${prefix}\u{1F600}${'b'.repeat(50)}`,
        call_id: 'c10',
      }),
    ].join('\n');
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).toBe(`${prefix}...`);
  });

  it('leaves long file_change paths uncapped in parseSessionFile', () => {
    const longPath = `/src/${'deep/'.repeat(60)}file.rb`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: { type: 'file_change', file_path: longPath, diff: 'x' },
    });
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).toBe(longPath);
  });

  it('redacts a database URL containing non-breaking space across the cap', () => {
    const url = 'postgres://user:s3cr3t\u00a0pass@db.internal:5432/app';
    const longInput = `${'x'.repeat(175)} ${url}`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    expect(JSON.stringify(result.messages)).not.toContain('s3cr3t');
    expect(result.messages[0].metadata.redactions).toBeDefined();
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
  });

  it('does not slice a redaction marker at the cutoff', () => {
    const url = 'postgres://user:s3cr3tpass@db.internal:5432/app';
    const longInput = `${'x'.repeat(190)} ${url} ${'y'.repeat(100)}`;
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: longInput,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content.find((b) => b.type === 'tool_call');
    expect(block.input).not.toContain('[REDACTED');
    expect(block.input.endsWith('...')).toBe(true);
    expect(result.messages[0].metadata.redactions.length).toBeGreaterThan(0);
  });

  it('keeps a whole emoji that fits within the cap', () => {
    const prefix = 'a'.repeat(150);
    const input = JSON.stringify({
      type: 'item.completed',
      item: {
        type: 'function_call',
        name: 'shell',
        arguments: `${prefix}\u{1F600}${'b'.repeat(100)}`,
        output: 'ok',
      },
    });
    const result = parseSessionFile(input, 'codex');
    const block = result.messages[0].content[0];
    expect(block.input).toBe(`${prefix}\u{1F600}${'b'.repeat(48)}...`);
  });
});
