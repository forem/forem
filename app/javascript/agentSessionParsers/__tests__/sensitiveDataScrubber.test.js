import { scrub, scrubText } from '../sensitiveDataScrubber';

describe('sensitiveDataScrubber', () => {
  describe('scrub', () => {
    function makeData(text) {
      return {
        messages: [
          { role: 'user', content: [{ type: 'text', text }] },
        ],
        metadata: {},
      };
    }

    it('redacts GitHub tokens', () => {
      const result = scrub(makeData('My token is ghp_abcdefghijklmnopqrstuvwxyz1234567890'));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
      expect(result.scrubbed_data.messages[0].content[0].text).not.toContain('ghp_');
      expect(result.redactions).toHaveLength(1);
      expect(result.redactions[0].pattern_name).toBe('GitHub Token');
    });

    it('redacts GitHub fine-grained tokens', () => {
      const token = 'github_pat_' + 'a'.repeat(22) + '_' + 'b'.repeat(29) + '_' + 'c'.repeat(29);
      const result = scrub(makeData('My token is ' + token));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
      expect(result.scrubbed_data.messages[0].content[0].text).not.toContain(token);
      expect(result.redactions.some(r => r.pattern_name === 'GitHub Fine-Grained Token')).toBe(true);
    });

    it('does not redact masked GitHub fine-grained token placeholders', () => {
      const token = 'github_pat_' + 'a'.repeat(22) + '_' + '*'.repeat(35);
      const result = scrub(makeData('Masked token: ' + token));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain(token);
      expect(result.redactions.some(r => r.pattern_name === 'GitHub Fine-Grained Token')).toBe(false);
    });

    it('records redaction counts on individual messages', () => {
      const result = scrub(makeData('My token is ghp_abcdefghijklmnopqrstuvwxyz1234567890'));
      expect(result.scrubbed_data.messages[0].metadata.redactions).toEqual([
        { pattern_name: 'GitHub Token', match_count: 1 },
      ]);
    });

    it('redacts AWS access keys', () => {
      const result = scrub(makeData('Key: AKIAIOSFODNN7EXAMPLE'));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
      expect(result.redactions.some(r => r.pattern_name === 'AWS Access Key')).toBe(true);
    });

    it('redacts Anthropic API keys', () => {
      const result = scrub(makeData('sk-ant-' + 'a'.repeat(45)));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
      expect(result.redactions.some(r => r.pattern_name === 'Anthropic API Key')).toBe(true);
    });

    it('redacts Stripe keys', () => {
      const result = scrub(makeData('sk_live_' + 'a'.repeat(25)));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
    });

    it('redacts Heroku API keys when explicitly labeled', () => {
      const key = '01234567-89ab-cdef-0123-456789abcdef';
      const result = scrub(makeData('HEROKU_API_KEY=' + key));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
      expect(result.scrubbed_data.messages[0].content[0].text).not.toContain(key);
      expect(result.redactions.some(r => r.pattern_name === 'Heroku API Key')).toBe(true);
    });

    it('does not redact unrelated UUIDs just because Heroku is mentioned', () => {
      const uuid = '01234567-89ab-cdef-0123-456789abcdef';
      const result = scrub(makeData('Review Heroku deploy logs for session ' + uuid));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain(uuid);
      expect(result.redactions.some(r => r.pattern_name === 'Heroku API Key')).toBe(false);
    });

    it('redacts private key headers', () => {
      const result = scrub(makeData('-----BEGIN RSA PRIVATE KEY-----'));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
    });

    it('redacts JWT tokens', () => {
      const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U';
      const result = scrub(makeData('Bearer ' + jwt));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
    });

    it('redacts home directories', () => {
      const result = scrub(makeData('Path: /home/username/project'));
      expect(result.scrubbed_data.messages[0].content[0].text).toContain('[REDACTED]');
    });

    it('skips noisy patterns in tool output blocks', () => {
      const data = {
        messages: [
          {
            role: 'assistant',
            content: [{
              type: 'tool_call',
              name: 'Bash',
              input: 'ls',
              output: 'Working in /home/user/project on 192.168.1.1',
            }],
          },
        ],
        metadata: {},
      };
      const result = scrub(data);
      // Home directory and IPv4 should NOT be redacted in tool output
      expect(result.scrubbed_data.messages[0].content[0].output).toContain('/home/user/project');
      expect(result.scrubbed_data.messages[0].content[0].output).toContain('192.168.1.1');
    });

    it('does not modify the original data', () => {
      const original = makeData('ghp_abcdefghijklmnopqrstuvwxyz1234567890');
      const originalText = original.messages[0].content[0].text;
      scrub(original);
      expect(original.messages[0].content[0].text).toBe(originalText);
    });

    it('returns empty redactions when no secrets found', () => {
      const result = scrub(makeData('Just normal text'));
      expect(result.redactions).toHaveLength(0);
    });

    it('scrubs tool_call input field', () => {
      const data = {
        messages: [{
          role: 'assistant',
          content: [{
            type: 'tool_call',
            name: 'Bash',
            input: 'export API_KEY=ghp_abcdefghijklmnopqrstuvwxyz1234567890',
          }],
        }],
        metadata: {},
      };
      const result = scrub(data);
      expect(result.scrubbed_data.messages[0].content[0].input).toContain('[REDACTED]');
    });

    it('scrubs secrets from metadata', () => {
      const data = {
        messages: [],
        metadata: {
          working_directory: '/Users/jane/code/proj',
          git_branch: 'main',
          total_messages: 3,
        },
      };
      const result = scrub(data);
      expect(result.scrubbed_data.metadata.working_directory).not.toContain('/Users/jane');
      expect(result.scrubbed_data.metadata.working_directory).toContain('[REDACTED]');
      expect(result.scrubbed_data.metadata.git_branch).toBe('main');
      expect(result.scrubbed_data.metadata.total_messages).toBe(3);
    });

    it('counts redactions found in metadata', () => {
      const data = {
        messages: [],
        metadata: { working_directory: '/home/jane/proj' },
      };
      const result = scrub(data);
      expect(result.redactions).toContainEqual(
        expect.objectContaining({ pattern_name: 'Home Directory', match_count: 1 }),
      );
    });

    it('does not modify the original metadata', () => {
      const data = {
        messages: [],
        metadata: { working_directory: '/Users/jane/code/proj' },
      };
      scrub(data);
      expect(data.metadata.working_directory).toBe('/Users/jane/code/proj');
    });
  });

  describe('scrubText', () => {
    it('redacts secrets from plain text', () => {
      const text = 'Token: ghp_abcdefghijklmnopqrstuvwxyz1234567890';
      const result = scrubText(text);
      expect(result).toContain('[REDACTED]');
      expect(result).not.toContain('ghp_');
    });

    it('leaves clean text unchanged', () => {
      const text = 'Hello world';
      expect(scrubText(text)).toBe('Hello world');
    });
  });
});
