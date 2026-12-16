import {
  MAX_QUOTE_LENGTH,
  applyQuotedReply,
  bindCommentQuoteReply,
  consumeCapturedQuote,
  focusReplyWithQuote,
  formatMarkdownBlockquote,
  getSelectedBlockquoteWithin,
  getSelectedTextWithin,
} from '../commentQuoteReply';

function selectText(startNode, endNode = startNode) {
  const range = document.createRange();
  range.setStart(startNode, 0);
  range.setEnd(endNode, endNode.textContent.length);
  const selection = window.getSelection();
  selection.removeAllRanges();
  selection.addRange(range);
}

describe('commentQuoteReply', () => {
  beforeEach(() => {
    document.body.setAttribute('data-user-status', 'logged-in');
  });

  afterEach(() => {
    jest.restoreAllMocks();
    window.getSelection().removeAllRanges();
    document.body.innerHTML = '';
    document.body.removeAttribute('data-user-status');
    delete document.documentElement.dataset.commentQuoteShortcutBound;
    delete window.__foremPendingCommentQuotes;
    delete window.Forem;
  });

  it('formats single-line, multi-paragraph, indented, and blank selections', () => {
    expect(formatMarkdownBlockquote('  Great point!  ')).toBe(
      '> Great point!\n\n',
    );
    expect(
      formatMarkdownBlockquote('\n\r\nFirst line\r\n\r\n\r\n  indented()\n\n'),
    ).toBe('> First line\n>\n>   indented()\n\n');
    expect(formatMarkdownBlockquote('   \n\t  ')).toBe('');
    expect(formatMarkdownBlockquote(null)).toBe('');
  });

  it('captures selection on pointerdown, scopes to target comment, and rejects external ranges', () => {
    document.body.innerHTML = `
      <p id="outside">Article text</p>
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__body"><p id="b1">First insight</p></div>
          <button type="button" class="toggle-reply-form" id="r1">Reply</button>
        </div>
        <div class="comment__details" id="c2">
          <div class="comment__body"><p id="b2">Second comment</p></div>
          <button type="button" class="toggle-reply-form" id="r2">Reply</button>
        </div>
      </div>
    `;
    const container = document.getElementById('comments-container');
    const r1 = document.getElementById('r1');
    const r2 = document.getElementById('r2');
    const b1 = document.getElementById('b1').firstChild;
    const b2 = document.getElementById('b2').firstChild;

    bindCommentQuoteReply(container, {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });

    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    r1.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));

    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('> First insight\n\n');
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');

    selectText(b1);
    expect(
      consumeCapturedQuote(r2, '.comment__details', '.comment__body'),
    ).toBe('');

    selectText(document.getElementById('outside').firstChild);
    expect(
      getSelectedTextWithin(document.querySelector('#c1 .comment__body')),
    ).toBe('');

    selectText(b1, b2);
    expect(
      getSelectedTextWithin(document.querySelector('#c1 .comment__body')),
    ).toBe('');
  });

  it('opens quote-reply on r shortcut and ignores modifiers, form fields, and open forms', () => {
    document.body.innerHTML = `
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__body"><p id="b1">Quoted text</p></div>
          <button type="button" class="toggle-reply-form" id="r1">Reply</button>
        </div>
      </div>
    `;
    const r1 = document.getElementById('r1');
    const quotes = [];
    r1.addEventListener('click', () => {
      quotes.push(
        consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
      );
    });

    bindCommentQuoteReply(document.getElementById('comments-container'), {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });
    selectText(document.getElementById('b1').firstChild);

    document.dispatchEvent(
      new KeyboardEvent('keydown', {
        key: 'r',
        ctrlKey: true,
        cancelable: true,
      }),
    );
    const input = document.body.appendChild(document.createElement('input'));
    input.dispatchEvent(
      new KeyboardEvent('keydown', {
        key: 'r',
        bubbles: true,
        cancelable: true,
      }),
    );
    expect(quotes).toEqual([]);

    const keyEvent = new KeyboardEvent('keydown', {
      key: 'r',
      cancelable: true,
    });
    document.dispatchEvent(keyEvent);
    expect(keyEvent.defaultPrevented).toBe(true);
    expect(quotes).toEqual(['> Quoted text\n\n']);

    document.getElementById('c1').classList.add('replying');
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(quotes).toEqual(['> Quoted text\n\n']);
  });

  it('inserts blockquote, moves caret to end after enhancement, and preserves existing drafts', () => {
    const textarea = document.createElement('textarea');
    textarea.id = 'reply-box';
    const onInput = jest.fn();
    textarea.addEventListener('input', onInput);
    document.body.appendChild(textarea);

    window.Forem = {
      initializeEnhancedCommentTextArea: jest.fn((orig) => {
        const enhanced = document.createElement('textarea');
        enhanced.id = orig.id;
        enhanced.value = orig.value;
        orig.replaceWith(enhanced);
      }),
    };

    focusReplyWithQuote(textarea, 'Selected passage');
    const live = document.getElementById('reply-box');
    expect(live.value).toBe('> Selected passage\n\n');
    expect(live.selectionStart).toBe(live.value.length);
    expect(onInput).toHaveBeenCalledTimes(1);

    live.value = 'Existing draft';
    expect(applyQuotedReply(live, 'Other text')).toBe(false);
    expect(live.value).toBe('Existing draft');
  });

  it('shares pending quotes across separate bundle instances via window', () => {
    document.body.innerHTML = `
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__body"><p id="b1">Cross bundle quote</p></div>
          <button type="button" class="toggle-reply-form" id="r1">Reply</button>
        </div>
      </div>
    `;
    const r1 = document.getElementById('r1');
    bindCommentQuoteReply(document.getElementById('comments-container'), {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });

    let secondaryBundle;
    jest.isolateModules(() => {
      secondaryBundle = require('../commentQuoteReply');
    });

    const quotes = [];
    r1.addEventListener('click', () => {
      window.getSelection().removeAllRanges();
      quotes.push(
        secondaryBundle.consumeCapturedQuote(
          r1,
          '.comment__details',
          '.comment__body',
        ),
      );
    });

    selectText(document.getElementById('b1').firstChild);
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(quotes).toEqual(['> Cross bundle quote\n\n']);
  });

  it('preserves pointerdown quote across touch mousedown delays > 100ms and clears on new empty pointerdown', () => {
    document.body.innerHTML = `
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__body"><p id="b1">Touch tap text</p></div>
          <button type="button" class="toggle-reply-form" id="r1">Reply</button>
        </div>
      </div>
    `;
    let now = 10000;
    jest.spyOn(Date, 'now').mockImplementation(() => now);
    const r1 = document.getElementById('r1');
    const b1 = document.getElementById('b1').firstChild;

    bindCommentQuoteReply(document.getElementById('comments-container'), {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });

    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    now += 250;
    r1.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('> Touch tap text\n\n');

    // Cancelled tap followed by a fresh press with no selection clears stale entry.
    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    now += 300;
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');
  });

  it('supports triple-click trailing endOffset=0 boundaries while rejecting cross-element drags and multi-range leaks', () => {
    document.body.innerHTML = `
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__content">
            <div class="comment__body"><p id="b1">Only paragraph</p></div>
            <div class="hidden">Hidden notice</div>
          </div>
          <script>window.__noop = true;</script>
          <footer class="comment__footer" id="f1">
            <button type="button" class="reaction-button" id="like1">5 likes</button>
            <button type="button" class="toggle-reply-form" id="r1">Reply</button>
          </footer>
        </div>
        <div class="comment__details" id="c2">
          <div class="comment__body"><p id="b2">Second comment</p></div>
        </div>
      </div>
    `;
    const body1 = document.querySelector('#c1 .comment__body');
    const b1 = document.getElementById('b1').firstChild;
    const f1 = document.getElementById('f1');
    const r1 = document.getElementById('r1');
    const b2 = document.getElementById('b2').firstChild;

    const quotes = [];
    r1.addEventListener('click', () => {
      quotes.push(
        consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
      );
    });
    bindCommentQuoteReply(document.getElementById('comments-container'), {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });

    // Chromium/Safari triple-click places endContainer on following sibling block at offset 0.
    const tripleRange = document.createRange();
    tripleRange.setStart(b1, 0);
    tripleRange.setEnd(f1, 0);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(tripleRange);
    jest.spyOn(selection, 'toString').mockReturnValue('Only paragraph\n');

    expect(getSelectedTextWithin(body1)).toBe('Only paragraph\n');
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(quotes).toEqual(['> Only paragraph\n\n']);

    // Ancestor endContainer right after .comment__body is also accepted.
    const contentEl = document.querySelector('#c1 .comment__content');
    const bodyIndex = Array.prototype.indexOf.call(contentEl.childNodes, body1);
    const ancestorRange = document.createRange();
    ancestorRange.setStart(b1, 0);
    ancestorRange.setEnd(contentEl, bodyIndex + 1);
    selection.removeAllRanges();
    selection.addRange(ancestorRange);
    expect(getSelectedTextWithin(body1)).toBe('Only paragraph\n');

    // Dragging across footer text ("5 likes") into next comment at offset 0 must be rejected.
    const crossRange = document.createRange();
    crossRange.setStart(b1, 0);
    crossRange.setEnd(b2, 0);
    selection.removeAllRanges();
    selection.addRange(crossRange);
    expect(getSelectedTextWithin(body1)).toBe('');

    // Multi-range selection (Firefox Ctrl-select): allow when all ranges are inside, reject if any range leaves bodyElement.
    const inRange = document.createRange();
    inRange.setStart(b1, 0);
    inRange.setEnd(b1, 4);
    const inRange2 = document.createRange();
    inRange2.setStart(b1, 5);
    inRange2.setEnd(b1, 14);
    const outRange = document.createRange();
    outRange.setStart(b2, 0);
    outRange.setEnd(b2, 6);
    jest.spyOn(window, 'getSelection').mockReturnValue({
      isCollapsed: false,
      rangeCount: 2,
      getRangeAt: (i) => (i === 0 ? inRange : inRange2),
      toString: () => 'Only paragraph',
      removeAllRanges: jest.fn(),
    });
    expect(getSelectedTextWithin(body1)).toBe('Only paragraph');

    window.getSelection.mockReturnValue({
      isCollapsed: false,
      rangeCount: 2,
      getRangeAt: (i) => (i === 0 ? inRange : outRange),
      toString: () => 'OnlySecond',
      removeAllRanges: jest.fn(),
    });
    expect(getSelectedTextWithin(body1)).toBe('');
  });

  it('ignores r shortcut when reply button has a hidden ancestor or user is signed out', () => {
    document.body.innerHTML = `
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__body"><p id="b1">Policy gated</p></div>
          <span class="js-policy-comment-create hidden" id="policy-wrap">
            <button type="button" class="toggle-reply-form" id="r1">Reply</button>
          </span>
        </div>
      </div>
    `;
    const r1 = document.getElementById('r1');
    const onClick = jest.fn();
    r1.addEventListener('click', onClick);
    bindCommentQuoteReply(document.getElementById('comments-container'), {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });
    selectText(document.getElementById('b1').firstChild);

    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(onClick).not.toHaveBeenCalled();

    document.getElementById('policy-wrap').classList.remove('hidden');
    document.getElementById('policy-wrap').hidden = true;
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(onClick).not.toHaveBeenCalled();

    document.getElementById('policy-wrap').hidden = false;
    document.body.setAttribute('data-user-status', 'logged-out');
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(onClick).not.toHaveBeenCalled();

    document.body.setAttribute('data-user-status', 'logged-in');
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(onClick).toHaveBeenCalledTimes(1);
  });

  it('restores caret after async CommentTextArea lazy-load without jumping fast typists or throwing on error', async () => {
    const createBox = (id) => {
      const el = document.createElement('textarea');
      el.id = id;
      document.body.appendChild(el);
      return el;
    };

    // 1. Async replacement moves caret to end once resolved.
    const box1 = createBox('reply-async-1');
    let resolveLoad;
    window.Forem = {
      initializeEnhancedCommentTextArea: jest.fn(
        (orig) =>
          new Promise((resolve) => {
            resolveLoad = () => {
              const enhanced = document.createElement('textarea');
              enhanced.id = orig.id;
              enhanced.value = orig.value;
              orig.replaceWith(enhanced);
              enhanced.focus();
              enhanced.setSelectionRange(0, 0);
              resolve();
            };
          }),
      ),
    };
    focusReplyWithQuote(box1, 'Async quote');
    resolveLoad();
    await Promise.resolve();
    await Promise.resolve();
    const enhanced1 = document.getElementById('reply-async-1');
    expect(enhanced1.selectionStart).toBe(enhanced1.value.length);

    // 2. Fast typist modifies value before load resolves: caret must not jump.
    const box2 = createBox('reply-async-2');
    window.Forem.initializeEnhancedCommentTextArea = jest.fn(
      (orig) =>
        new Promise((resolve) => {
          resolveLoad = () => {
            const enhanced = document.createElement('textarea');
            enhanced.id = orig.id;
            enhanced.value = `${orig.value}typed`;
            orig.replaceWith(enhanced);
            enhanced.focus();
            enhanced.setSelectionRange(2, 2);
            resolve();
          };
        }),
    );
    focusReplyWithQuote(box2, 'Async quote');
    resolveLoad();
    await Promise.resolve();
    await Promise.resolve();
    expect(document.getElementById('reply-async-2').selectionStart).toBe(2);

    // 3. Focus moved away after replacement: caret must not be forced.
    const box3 = createBox('reply-async-3');
    const otherInput = document.body.appendChild(
      document.createElement('input'),
    );
    window.Forem.initializeEnhancedCommentTextArea = jest.fn(
      (orig) =>
        new Promise((resolve) => {
          resolveLoad = () => {
            const enhanced = document.createElement('textarea');
            enhanced.id = orig.id;
            enhanced.value = orig.value;
            orig.replaceWith(enhanced);
            enhanced.setSelectionRange(0, 0);
            otherInput.focus();
            resolve();
          };
        }),
    );
    focusReplyWithQuote(box3, 'Blurred quote');
    resolveLoad();
    await Promise.resolve();
    await Promise.resolve();
    expect(document.getElementById('reply-async-3').selectionStart).toBe(0);

    // 3b. Focus moved away BEFORE replacement even when enhancer unconditionally focuses replacement.
    const box3b = createBox('reply-async-3b');
    window.Forem.initializeEnhancedCommentTextArea = jest.fn(
      (orig) =>
        new Promise((resolve) => {
          resolveLoad = () => {
            const enhanced = document.createElement('textarea');
            enhanced.id = orig.id;
            enhanced.value = orig.value;
            orig.replaceWith(enhanced);
            enhanced.focus();
            enhanced.setSelectionRange(0, 0);
            resolve();
          };
        }),
    );
    focusReplyWithQuote(box3b, 'Tab away before load');
    otherInput.focus();
    resolveLoad();
    await Promise.resolve();
    await Promise.resolve();
    expect(document.activeElement).toBe(otherInput);
    expect(document.getElementById('reply-async-3b').selectionStart).toBe(0);

    // 3c. User moves caret inside original textarea before load resolves: preserve that selection.
    const box3c = createBox('reply-async-3c');
    window.Forem.initializeEnhancedCommentTextArea = jest.fn(
      (orig) =>
        new Promise((resolve) => {
          resolveLoad = () => {
            const enhanced = document.createElement('textarea');
            enhanced.id = orig.id;
            enhanced.value = orig.value;
            orig.replaceWith(enhanced);
            enhanced.focus();
            enhanced.setSelectionRange(0, 0);
            resolve();
          };
        }),
    );
    focusReplyWithQuote(box3c, 'Caret moved before load');
    box3c.setSelectionRange(4, 7);
    box3c.dispatchEvent(new Event('select'));
    resolveLoad();
    await Promise.resolve();
    await Promise.resolve();
    const enhanced3c = document.getElementById('reply-async-3c');
    expect(document.activeElement).toBe(enhanced3c);
    expect(enhanced3c.selectionStart).toBe(4);
    expect(enhanced3c.selectionEnd).toBe(7);

    // 4. Network failure rejects cleanly without unhandled rejection.
    const box4 = createBox('reply-async-4');
    window.Forem.initializeEnhancedCommentTextArea = jest.fn(() =>
      Promise.reject(new Error('network error')),
    );
    focusReplyWithQuote(box4, 'Fallback quote');
    await Promise.resolve();
    await Promise.resolve();
    expect(box4.value).toBe('> Fallback quote\n\n');
  });

  it('preserves literal text by escaping Markdown/HTML/Liquid syntax and preserving code delimiters', () => {
    // Plain prose stays readable without noisy escapes.
    expect(
      formatMarkdownBlockquote(
        'Great point! Use Ruby 3.3 (Rails 8), snake_case, ~10ms, Tom & Jerry, a -> b.',
      ),
    ).toBe(
      '> Great point! Use Ruby 3.3 (Rails 8), snake_case, ~10ms, Tom & Jerry, a -> b.\n\n',
    );

    // Markdown, raw HTML, alerts, block starters, and Liquid syntax stay literal.
    expect(
      formatMarkdownBlockquote(
        '**bold** _em_ ~~strike~~ \\~~escaped~~ `tick` [link](https://example.com) ![img](https://example.com/a.png) <img src="x"> &lt;tag&gt; a | b',
      ),
    ).toBe(
      '> \\*\\*bold\\*\\* \\_em\\_ \\~\\~strike\\~\\~ \\\\\\~\\~escaped\\~\\~ \\`tick\\` \\[link\\](https://example.com) !\\[img\\](https://example.com/a.png) \\<img src="x"> \\&lt;tag\\&gt; a \\| b\n\n',
    );
    expect(
      formatMarkdownBlockquote(
        '# Heading\n> Nested\n- Bullet\n+ Plus\n1. Ordered\n===\n[!CAUTION]\n    indented *star*',
      ),
    ).toBe(
      '> \\# Heading\n> \\> Nested\n> \\- Bullet\n> \\+ Plus\n> 1\\. Ordered\n> \\===\n> \\[!CAUTION\\]\n>    indented \\*star\\*\n\n',
    );
    expect(
      formatMarkdownBlockquote(
        'Check {% embed https://example.com %} and {{ user }} and {% unclosed',
      ),
    ).toBe(
      '> Check `{% embed https://example.com %}` and `{{ user }}` and `{%` unclosed\n\n',
    );

    // DOM selections inside <code> and <pre> preserve code delimiters and ignore highlight panels.
    document.body.innerHTML = `
      <div class="comment__body" id="code-body">
        <p id="p-inline">Use <code id="inline-liquid">{% embed https://example.com %}</code> or <code id="inline-ticks">a \`b\` c</code> here.</p>
        <div class="highlight">
          <pre><code id="pre-code"># comment\ndef foo(*args, **kwargs):\n    return a &lt; b</code></pre>
          <div class="highlight__panel"><button type="button">Copy</button></div>
        </div>
        <p id="p-after">After code block.</p>
      </div>
    `;
    const body = document.getElementById('code-body');
    const inlineLiquid = document.getElementById('inline-liquid').firstChild;
    const inlineTicks = document.getElementById('inline-ticks').firstChild;
    const pInline = document.getElementById('p-inline');
    const preCode = document.getElementById('pre-code').firstChild;
    const pAfter = document.getElementById('p-after').firstChild;

    selectText(inlineLiquid);
    expect(getSelectedBlockquoteWithin(body)).toBe(
      '> `{% embed https://example.com %}`\n\n',
    );

    selectText(inlineTicks);
    expect(getSelectedBlockquoteWithin(body)).toBe('> ``a `b` c``\n\n');

    selectText(pInline.firstChild, pInline.lastChild);
    expect(getSelectedBlockquoteWithin(body)).toBe(
      '> Use `{% embed https://example.com %}` or ``a `b` c`` here.\n\n',
    );

    selectText(preCode);
    expect(getSelectedBlockquoteWithin(body)).toBe(
      '> `# comment`\n> `def foo(*args, **kwargs):`\n> `    return a < b`\n\n',
    );

    // Selecting a single indented code line preserves leading indentation.
    const singleIndentStart = preCode.textContent.indexOf('    return a < b');
    const singleIndentRange = document.createRange();
    singleIndentRange.setStart(preCode, singleIndentStart);
    singleIndentRange.setEnd(preCode, preCode.textContent.length);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(singleIndentRange);
    expect(getSelectedBlockquoteWithin(body)).toBe('> `    return a < b`\n\n');

    // Selection spanning across .highlight__panel into trailing prose excludes Copy button text.
    selectText(pInline.firstChild, pAfter);
    const mixed = getSelectedBlockquoteWithin(body);
    expect(mixed).toContain(
      '> Use `{% embed https://example.com %}` or ``a `b` c`` here.',
    );
    expect(mixed).toContain('> `# comment`');
    expect(mixed).toContain('> After code block.');
    expect(mixed).not.toContain('Copy');
  });

  it('caps oversized quotes to leave room for a reply within the 25,000-character comment limit', () => {
    const shortQuote = formatMarkdownBlockquote('Short passage');
    expect(shortQuote).toBe('> Short passage\n\n');

    // Valid 24,999-character single-line comment must not exceed MAX_QUOTE_LENGTH (20,000).
    const singleLine = formatMarkdownBlockquote('a'.repeat(24999));
    expect(singleLine.length).toBeLessThanOrEqual(MAX_QUOTE_LENGTH);
    expect(singleLine.length).toBeLessThan(25000);
    expect(singleLine.startsWith('> a')).toBe(true);
    expect(singleLine.endsWith('...\n\n')).toBe(true);

    // Escaped-heavy oversized input never leaves a dangling trailing backslash.
    const starLine = formatMarkdownBlockquote('*'.repeat(20000));
    expect(starLine.length).toBeLessThanOrEqual(MAX_QUOTE_LENGTH);
    expect(starLine.endsWith('\\*...\n\n')).toBe(true);

    // Multi-line oversized input stops cleanly and indicates truncation.
    const multiLine = formatMarkdownBlockquote(
      Array.from(
        { length: 500 },
        (_, i) => `Line ${i}: ${'x'.repeat(50)}`,
      ).join('\n'),
    );
    expect(multiLine.length).toBeLessThanOrEqual(MAX_QUOTE_LENGTH);
    expect(multiLine.endsWith('...\n\n')).toBe(true);

    // Surrogate pairs are not split at the truncation boundary.
    const emojiQuote = formatMarkdownBlockquote('😀'.repeat(12000));
    expect(emojiQuote.length).toBeLessThanOrEqual(MAX_QUOTE_LENGTH);
    expect(emojiQuote.endsWith('😀...\n\n')).toBe(true);

    // Oversized code selection keeps inline code backticks closed.
    document.body.innerHTML = `<div class="comment__body" id="huge-code"><code>${'z'.repeat(24999)}</code></div>`;
    const codeNode = document.querySelector('#huge-code code').firstChild;
    selectText(codeNode);
    const hugeCodeQuote = getSelectedBlockquoteWithin(
      document.getElementById('huge-code'),
    );
    expect(hugeCodeQuote.length).toBeLessThanOrEqual(MAX_QUOTE_LENGTH);
    expect(hugeCodeQuote.startsWith('> `z')).toBe(true);
    expect(hugeCodeQuote.endsWith('`...\n\n')).toBe(true);
  });

  it('does not leak unfinished pointer captures into later keyboard or assistive activations', () => {
    document.body.innerHTML = `
      <p id="outside">Outside</p>
      <div id="comments-container">
        <div class="comment__details" id="c1">
          <div class="comment__body"><p id="b1">Stale pointer text</p></div>
          <button type="button" class="toggle-reply-form" id="r1">Reply</button>
        </div>
      </div>
    `;
    const r1 = document.getElementById('r1');
    const b1 = document.getElementById('b1').firstChild;
    const outside = document.getElementById('outside');

    bindCommentQuoteReply(document.getElementById('comments-container'), {
      containerSelector: '.comment__details',
      bodySelector: '.comment__body',
    });

    // 1. Dragging off the button clears the capture on pointerup outside the button.
    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    outside.dispatchEvent(new Event('pointerup', { bubbles: true }));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');

    // 2. pointercancel clears the capture immediately.
    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    window.dispatchEvent(new Event('pointercancel'));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');

    // 3. Non-primary button (right-click) does not capture a quote.
    selectText(b1);
    r1.dispatchEvent(
      new MouseEvent('pointerdown', { bubbles: true, button: 2 }),
    );
    window.getSelection().removeAllRanges();
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');

    // 4. Keyboard Enter/Space on the button clears any lingering pointer capture.
    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    r1.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }),
    );
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');

    // 5. Trusted non-pointer assistive activation (detail === 0) ignores a pointer capture.
    selectText(b1);
    r1.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body', {
        isTrusted: true,
        detail: 0,
        pointerType: '',
      }),
    ).toBe('');

    // 6. Multi-touch: release/cancel from another pointerId does not clear the capturing pointer's quote.
    const createPointerEvent = (type, pointerId) =>
      Object.assign(new Event(type, { bubbles: true }), { pointerId });
    selectText(b1);
    r1.dispatchEvent(createPointerEvent('pointerdown', 1));
    window.getSelection().removeAllRanges();
    outside.dispatchEvent(createPointerEvent('pointerup', 2));
    window.dispatchEvent(createPointerEvent('pointercancel', 2));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('> Stale pointer text\n\n');

    // Same pointerId releasing outside clears the capture.
    selectText(b1);
    r1.dispatchEvent(createPointerEvent('pointerdown', 1));
    window.getSelection().removeAllRanges();
    outside.dispatchEvent(createPointerEvent('pointerup', 1));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');

    // Mouse fallback without pointer events still clears on mouseup outside.
    selectText(b1);
    r1.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    outside.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
    expect(
      consumeCapturedQuote(r1, '.comment__details', '.comment__body'),
    ).toBe('');
  });
});
