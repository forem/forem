import { findAiEvidence } from '../aiDisclosureEvidence';

describe('findAiEvidence', () => {
  it.each([
    [
      'Intro.\n\n*This article was written with the help of AI, and checked by me.*',
      'some_ai',
      'This article was written with the help of AI',
    ],
    [
      'AI assistance disclosure: This draft was prepared with AI assistance.',
      'some_ai',
      'This draft was prepared with AI',
    ],
    [
      '*This article and its example were generated with AI.*',
      'some_ai',
      'This article and its example were generated with AI',
    ],
    [
      'Bye!\n\n> _Drafted with help from Claude._',
      'some_ai',
      'Drafted with help from Claude',
    ],
    [
      'Bye!\n\n(Written by an AI agent for the account holder.)',
      'fully_autonomous',
      'Written by an AI',
    ],
    [
      '[docs](https://example.com/?utm_source=chatgpt.com)',
      'some_ai',
      'utm_source=chatgpt.com',
    ],
    ['It is fast. :contentReference[oaicite:0]', 'some_ai', 'oaicite'],
    [
      'Use `` ``` `` to fence.\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      'A stray ` here.\n\nThis post was written by AI.\n\nAnd ` here.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '~~~\ncode\n~~~\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '- ```js\n  code\n  ```\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '> ```\n> code\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '> ~~~\n> code\n   >   ~~~\n> This post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      'Intro:\n\n    ```js\n    const x = 1;\n\nThis post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      'Intro:\n\n\t```js\n\tconst x = 1;\n\nThis post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      'Intro:\n\n    ~~~\n    hello\n\nThis post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      '10. item\n\n    ```js\n    code\n    ```\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '10. item\n\n        ```js\n        const x = 1;\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '> - item\n\n    ```js\n    const x = 1;\n\nThis post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      '---\n\nThis post was written by AI.\n\n---',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '---\n---\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      'A stray <code> tag.\n\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<pre>\n\n    </pre>\n\nThis post was written by AI.\n\n<pre>example</pre>',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      'Use `<pre>` for blocks.\n\nThis post was written by AI.\n\n<pre>code</pre>',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '{% details This post was written with AI assistance %}\nbody\n{% enddetails %}',
      'some_ai',
      'This post was written with AI',
    ],
    [
      '<pre>\n\n    </pre>\nThis post was written by AI.\n\n<pre>example</pre>',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<code\n</code>\nThis post was written by AI.\n<code>x</code>',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '# Title\nThis post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '{%- details This post was written by AI -%}\nbody\n{% enddetails %}',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '>    This post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      '>\tThis post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      'Intro\n\n>\tThis post was written with AI assistance.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      ' ## Heading\n    This post was written by AI.',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      'Avoid a bare <code in prose.\n\n> This post was written with AI assistance.\n\nUse <code>x</code> instead.',
      'some_ai',
      'This post was written with AI',
    ],
    [
      'Run the <pre-commit> hook.\n\nThis post was written with AI assistance.\n\n<pre>x</pre>',
      'some_ai',
      'This post was written with AI',
    ],
    [
      '<code>a</code >\n\nThis post was written by AI.\n\n<code>x</code>',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<!-- <code> -->\n\nThis post was written by AI.\n\n<!-- </code> -->',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<!--\n\n    -->\n\nThis post was written by AI.\n\n<!-- x -->',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<!-- Old snippet:\n\n    npm install foo\n    -->\n\nThis post was written by AI.\n\n<!-- x -->',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<!-- x --!>\n\nThis post was written by AI.\n\n<!-- y -->',
      'fully_autonomous',
      'This post was written by AI',
    ],
    [
      '<!--\n\n    --!>\n\nThis post was written by AI.\n\n<!-- x -->',
      'fully_autonomous',
      'This post was written by AI',
    ],
  ])('finds evidence in %j', (body, level, excerpt) => {
    expect(findAiEvidence(body)).toEqual({ level, excerpt });
  });

  it.each([
    ['This post was written by AI.', 'fully_autonomous'],
    ['This post was entirely generated by ChatGPT.', 'fully_autonomous'],
    ['*Created by Claude.*', 'fully_autonomous'],
    ['This post was edited by AI.', 'some_ai'],
    ['*Translated by Claude.*', 'some_ai'],
    ['This post was polished by AI.', 'some_ai'],
    ['This post was researched by AI.', 'some_ai'],
    ['*Assisted by Gemini.*', 'some_ai'],
    ['*Drafted by ChatGPT.*', 'some_ai'],
    ['This post was prepared by AI.', 'some_ai'],
    ['This post was partially written by AI.', 'some_ai'],
    ['This post was partly generated by AI.', 'some_ai'],
    ['This post was written by the help of AI.', 'some_ai'],
  ])('reads %j as %s', (body, level) => {
    expect(findAiEvidence(body).level).toBe(level);
  });

  it.each([
    [''],
    [undefined],
    ['This article was not written by AI.'],
    ['This post was written by AI engineers at a small startup.'],
    ['The easier an article written with AI is to read, the harder it is.'],
    ['Synthesized answers generated by AI search engines are everywhere.'],
    ['This post is about code generated by AI.'],
    ['Strip `utm_source=chatgpt.com` from links.'],
    ['```\nThis post was written by AI\n```'],
    ['~~~\nThis post was written by AI\n~~~'],
    ['~~~\n```\nThis post was written by AI\n~~~'],
    ['````\n```\nThis post was written by AI\n````'],
    ['~~~\n- ~~~\nThis post was written by AI\n~~~'],
    ['~~~\n> ~~~\nThis post was written by AI\n~~~'],
    ['~~~\n    ~~~\nThis post was written by AI\n~~~'],
    ['> ```\n> This post was written by AI\n> ```'],
    ['1. ```\n   This post was written by AI\n   ```'],
    ['Example:\n\n    This post was written by AI'],
    ['10. item\n\n    ```js\n  This post was written by AI.\n    ```'],
    ['- item\n\n    ```js\n  This post was written by AI.\n    ```'],
    ['10. item\n\n      ```js\n  This post was written by AI.\n      ```'],
    [
      '---\ntitle: My post\ncanonical_url: https://example.com/?utm_source=chatgpt.com\n---\n\nHello world.',
    ],
    [
      '---\ntitle: My post\ndescription: This post was written by AI\n---\n\nHello world.',
    ],
    ['<pre><code>This post was written by AI.</code></pre>'],
    ['<pre>\ncode\n\nThis post was written by AI.\n</pre>'],
    ['Strip <code>utm_source=chatgpt.com</code> from URLs.'],
    ['{% link https://example.com/?utm_source=chatgpt.com %}'],
    ['Use ``oaicite`` in your parser.'],
    ['Use `` `oaicite` `` in your parser.'],
    ['   1. Step:\n      ~~~js\n      This post was written by AI.\n      ~~~'],
    ['  10. a\n      ~~~js\n      This post was written by AI.\n      ~~~'],
    ['1000. ~~~js\n      This post was written by AI.\n      ~~~'],
    ['## Example\n    ~~~\n    // This post was written by AI.\n\nHello.'],
    ['>     - ~~~js\n>       This post was written by AI.\n>       ~~~'],
    ['>    ~~~js\n>    This post was written by AI.\n>    ~~~'],
    ['>    - ~~~js\n>      This post was written by AI.\n>      ~~~'],
    [
      '>    - item\n>      ~~~js\n>      This post was written by AI.\n>      ~~~',
    ],
    [
      '> 10. item\n>\n>     ~~~js\n>     This post was written by AI.\n>     ~~~',
    ],
    ['> - item\n>\n>     ~~~js\n>     This post was written by AI.\n>     ~~~'],
    ['<!-- This post was written by AI. -->'],
    ['<!-- This post was written by AI. --!>'],
    ['-\titem\n    ~~~js\n    This post was written by AI.\n    ~~~'],
    [
      '10. parent\n    - child\n    ~~~js\n    This post was written by AI.\n    ~~~',
    ],
  ])('ignores %j', (body) => {
    expect(findAiEvidence(body)).toBeNull();
  });

  it.each([
    ['blank lines', '\n'],
    ['line prefixes', '> '],
    ['backticks', '`'],
    ['uneven backtick runs', '` `` '],
    ['unclosed code tags', '<code>'],
    ['incomplete code openers', '<code '],
    ['incomplete pre openers', '<pre '],
    ['unclosed quoted code attributes', '<code a="'],
    ['unclosed quoted pre attributes', "<pre a='"],
    ['unclosed pre tags', '<pre>'],
    ['unclosed liquid tags', '{% '],
    ['unclosed front matter markers', '---\n'],
    ['unclosed yaml lines', '---\nkey: val\n'],
  ])('stays fast on a long run of %s', (_name, text) => {
    const start = performance.now();
    findAiEvidence(`${text.repeat(100000)}z`);
    expect(performance.now() - start).toBeLessThan(1000);
  });

  // Every blank line is also a paragraph break, so use fewer repetitions
  it.each([
    ['code openers across blank lines', '<code\n\n'],
    ['quoted code openers across blank lines', '<code "\n\n'],
  ])('stays fast on a long run of %s', (_name, text) => {
    const start = performance.now();
    findAiEvidence(`${text.repeat(20000)}z`);
    expect(performance.now() - start).toBeLessThan(1000);
  });

  it('stays fast on a long run of unclosed comment openers', () => {
    const start = performance.now();
    findAiEvidence(`${'<!-- '.repeat(100000)}z`);
    expect(performance.now() - start).toBeLessThan(1000);
  });

  it.each([['-'], [' ']])(
    'stays fast on a long run of %j inside a details summary',
    (char) => {
      const start = performance.now();
      findAiEvidence(`{% details ${char.repeat(200000)}x %}`);
      expect(performance.now() - start).toBeLessThan(1000);
    },
  );
});
