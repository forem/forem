import {
  extractCodeText,
  initializeCodeBlockCopy,
} from '@utilities/codeBlockCopy';
import { addFullScreenModeControl } from '@utilities/codeFullscreenModeSwitcher';
import { copyToClipboard } from '@utilities/runtime';

jest.mock('@utilities/runtime', () => ({ copyToClipboard: jest.fn() }));

const CODE_BLOCK_HTML = `
  <div class="highlight js-code-highlight">
    <pre class="highlight ruby"><code><span class="k">def</span> <span class="nf">greet</span>
  puts "hi"
<span class="k">end</span>
</code></pre>
    <div class="highlight__panel js-actions-panel">
      <div class="highlight__panel-action js-fullscreen-code-action"></div>
    </div>
  </div>
`;

const EN_TRANSLATIONS = {
  en: {
    core: {
      copy_code: 'Copy code',
      copied_code: 'Copied code',
      copied_code_short: 'Copied',
      code_copied_status: 'Code copied to clipboard',
      copy_code_failed: 'Copy failed — copy manually',
      copy_code_failed_status:
        'Unable to copy code. Select the code and copy manually.',
    },
  },
};

const FR_TRANSLATIONS = {
  fr: {
    core: {
      copy_code: 'Copier le code',
      copied_code: 'Code copié',
      copied_code_short: 'Copié',
      code_copied_status: 'Code copié dans le presse-papiers',
      copy_code_failed: 'Échec — copiez manuellement',
      copy_code_failed_status:
        'Impossible de copier le code. Sélectionnez le code et copiez-le manuellement.',
    },
  },
};

function setPageLocale(lang, translations) {
  let el = document.getElementById('i18n-translations');
  if (!el) {
    el = document.createElement('div');
    el.id = 'i18n-translations';
    document.body.prepend(el);
  }
  el.dataset.locale = lang;
  el.dataset.translations = JSON.stringify(translations);
  document.body.dataset.locale = lang;
}

describe('codeBlockCopy utility', () => {
  let container;

  beforeEach(() => {
    jest.useFakeTimers();
    copyToClipboard.mockReset().mockResolvedValue();
    document.body.innerHTML = `<div id="test-root">${CODE_BLOCK_HTML}</div>`;
    setPageLocale('en', EN_TRANSLATIONS);
    container = document.getElementById('test-root');
    initializeCodeBlockCopy(container);
  });

  afterEach(() => {
    jest.useRealTimers();
    document.body.innerHTML = '';
    delete document.body.dataset.locale;
  });

  it('injects an accessible copy button with idle label text idempotently', () => {
    initializeCodeBlockCopy(container);
    const panel = container.querySelector('.highlight__panel');
    const buttons = panel.querySelectorAll('.js-copy-code-action');
    const label = buttons[0].querySelector('.highlight-action__label');

    expect(buttons).toHaveLength(1);
    expect(panel.firstElementChild).toBe(buttons[0]);
    expect(buttons[0].tagName).toBe('BUTTON');
    expect(buttons[0].getAttribute('aria-label')).toBe('Copy code');
    expect(buttons[0].getAttribute('title')).toBe('Copy code');
    // Idle text prevents stale pre-deploy stylesheets from showing "Copied" before a click.
    expect(label.textContent).toBe('Copy code');
  });

  it('copies code without trailing newline, lets clicks bubble, and resets after 2s', async () => {
    const button = container.querySelector('.js-copy-code-action');
    const panel = container.querySelector('.highlight__panel');
    const label = button.querySelector('.highlight-action__label');
    const status = button.querySelector('.js-copy-code-status');
    const outsideClickHandler = jest.fn();
    document.addEventListener('click', outsideClickHandler);

    try {
      button.click();
      await Promise.resolve();

      expect(outsideClickHandler).toHaveBeenCalledTimes(1);
      expect(copyToClipboard).toHaveBeenCalledWith(
        'def greet\n  puts "hi"\nend',
      );
      expect(button.classList.contains('is-copied')).toBe(true);
      expect(panel.classList.contains('highlight__panel--copied')).toBe(true);
      expect(button.getAttribute('aria-label')).toBe('Copied code');
      expect(label.textContent).toBe('Copied');
      expect(status.textContent).toBe('Code copied to clipboard');

      jest.advanceTimersByTime(1500);
      button.click();
      await Promise.resolve();
      jest.advanceTimersByTime(1000);
      expect(button.classList.contains('is-copied')).toBe(true);

      jest.advanceTimersByTime(1000);
      expect(button.classList.contains('is-copied')).toBe(false);
      expect(panel.classList.contains('highlight__panel--copied')).toBe(false);
      expect(button.getAttribute('aria-label')).toBe('Copy code');
      expect(label.textContent).toBe('Copy code');
      expect(status.textContent).toBe('');
    } finally {
      document.removeEventListener('click', outsideClickHandler);
    }
  });

  it('clears copied state on fullscreen clones and supports copying inside fullscreen', async () => {
    globalThis.scrollTo = jest.fn();
    container.insertAdjacentHTML(
      'beforeend',
      `<div class="highlight js-code-highlight">
        <pre><code>  echo "second"\n</code></pre>
        <div class="highlight__panel js-actions-panel"></div>
      </div>
      <div class="fullscreen-code js-fullscreen-code"></div>`,
    );
    initializeCodeBlockCopy(container);

    const buttons = container.querySelectorAll('.js-copy-code-action');
    expect(buttons).toHaveLength(2);
    buttons[0].click();
    await Promise.resolve();
    expect(buttons[0].classList.contains('is-copied')).toBe(true);

    addFullScreenModeControl(
      container.getElementsByClassName('js-fullscreen-code-action'),
    );
    container.querySelector('.js-fullscreen-code-action').click();

    const fsCopy = container.querySelector(
      '.js-fullscreen-code .js-copy-code-action',
    );
    const fsPanel = fsCopy.closest('.highlight__panel');
    expect(fsCopy.classList.contains('is-copied')).toBe(false);
    expect(fsPanel.classList.contains('highlight__panel--copied')).toBe(false);
    expect(fsCopy.getAttribute('aria-label')).toBe('Copy code');
    expect(fsCopy.querySelector('.highlight-action__label').textContent).toBe(
      'Copy code',
    );
    expect(fsCopy.querySelector('.js-copy-code-status').textContent).toBe('');

    fsCopy.click();
    await Promise.resolve();
    expect(copyToClipboard).toHaveBeenLastCalledWith(
      'def greet\n  puts "hi"\nend',
    );
    expect(fsCopy.classList.contains('is-copied')).toBe(true);
    document.body.dispatchEvent(new KeyboardEvent('keyup', { key: 'Escape' }));
  });

  it('clears stale confirmation and surfaces a localized manual-copy hint on failure', async () => {
    container.insertAdjacentHTML(
      'beforeend',
      `<div class="highlight js-code-highlight" id="empty-block">
        <pre><code>   \n</code></pre>
        <div class="highlight__panel js-actions-panel"></div>
      </div>`,
    );
    initializeCodeBlockCopy(container);

    expect(
      container.querySelector('#empty-block .js-copy-code-action'),
    ).toBeNull();
    expect(extractCodeText(null)).toBe('');

    const button = container.querySelector('.js-copy-code-action');
    const panel = container.querySelector('.highlight__panel');
    const label = button.querySelector('.highlight-action__label');
    const status = button.querySelector('.js-copy-code-status');

    // First click succeeds, second click rejects 500ms later within the 2s window.
    button.click();
    await Promise.resolve();
    expect(button.classList.contains('is-copied')).toBe(true);

    jest.advanceTimersByTime(500);
    copyToClipboard.mockRejectedValueOnce(new Error('Clipboard denied'));
    button.click();
    await Promise.resolve();
    await Promise.resolve();

    expect(button.classList.contains('is-copied')).toBe(false);
    expect(panel.classList.contains('highlight__panel--copied')).toBe(false);
    expect(button.classList.contains('is-copy-failed')).toBe(true);
    expect(panel.classList.contains('highlight__panel--failed')).toBe(true);
    expect(label.textContent).toBe('Copy failed — copy manually');
    expect(button.getAttribute('aria-label')).toBe(
      'Unable to copy code. Select the code and copy manually.',
    );
    expect(status.textContent).toBe(
      'Unable to copy code. Select the code and copy manually.',
    );

    // Ensure the prior 2s success timer was cleared and does not clear failure early.
    jest.advanceTimersByTime(2000);
    expect(button.classList.contains('is-copy-failed')).toBe(true);

    jest.advanceTimersByTime(2000);
    expect(button.classList.contains('is-copy-failed')).toBe(false);
    expect(panel.classList.contains('highlight__panel--failed')).toBe(false);
    expect(button.getAttribute('aria-label')).toBe('Copy code');
    expect(label.textContent).toBe('Copy code');
    expect(status.textContent).toBe('');
  });

  it('uses active non-English translations after a page swap without rebinding', async () => {
    // Simulate an InstantClick navigation swapping page content and locale payload to French.
    document.body.innerHTML = `<div id="page-content">${CODE_BLOCK_HTML}</div>`;
    setPageLocale('fr', FR_TRANSLATIONS);
    initializeCodeBlockCopy(document);

    const button = document.querySelector('.js-copy-code-action');
    const label = button.querySelector('.highlight-action__label');
    const status = button.querySelector('.js-copy-code-status');

    expect(button.getAttribute('aria-label')).toBe('Copier le code');
    expect(label.textContent).toBe('Copier le code');

    button.click();
    await Promise.resolve();

    expect(button.getAttribute('aria-label')).toBe('Code copié');
    expect(label.textContent).toBe('Copié');
    expect(status.textContent).toBe('Code copié dans le presse-papiers');

    jest.advanceTimersByTime(2000);
    expect(button.getAttribute('aria-label')).toBe('Copier le code');
    expect(label.textContent).toBe('Copier le code');
    expect(status.textContent).toBe('');

    copyToClipboard.mockRejectedValueOnce(new Error('Clipboard denied'));
    button.click();
    await Promise.resolve();
    await Promise.resolve();

    expect(label.textContent).toBe('Échec — copiez manuellement');
    expect(status.textContent).toBe(
      'Impossible de copier le code. Sélectionnez le code et copiez-le manuellement.',
    );
  });

  it('enhances code blocks inside dynamically inserted comments from commentsPage', async () => {
    const savedGlobals = {
      userData: global.userData,
      globalFeatureFlagEnabled: global.globalFeatureFlagEnabled,
      I18n: global.I18n,
      getCsrfToken: global.getCsrfToken,
      sendFetch: global.sendFetch,
      addLocalizedDateTimeToElementsTitles:
        global.addLocalizedDateTimeToElementsTitles,
    };

    try {
      global.userData = jest.fn(() => ({
        id: 7,
        checked_code_of_conduct: true,
      }));
      global.globalFeatureFlagEnabled = jest.fn(() => false);
      global.I18n = { t: jest.fn((key) => key) };
      global.getCsrfToken = jest.fn(() => Promise.resolve('token'));
      global.addLocalizedDateTimeToElementsTitles = jest.fn();
      global.sendFetch = jest.fn(
        () => () =>
          Promise.resolve({
            status: 200,
            json: () =>
              Promise.resolve({
                id: 99,
                depth: 0,
                newly_created: true,
                url: '/user/comment/99',
                published_timestamp: '2026-01-01T00:00:00Z',
                readable_publish_date: 'Jan 1',
                public_reactions_count: 0,
                heart_ids: [],
                user: {
                  id: 7,
                  username: 'tester',
                  name: 'Tester',
                  profile_pic: '/avatar.png',
                },
                body_html:
                  '<div class="highlight js-code-highlight"><pre><code>puts "new"\n</code></pre><div class="highlight__panel js-actions-panel"></div></div>',
              }),
          }),
      );

      document.body.innerHTML = `
        <form id="new_comment" class="comment-form">
          <textarea class="comment-textarea">\`\`\`ruby\nputs "new"\n\`\`\`</textarea>
          <input id="comment_commentable_id" value="1" />
          <input id="comment_commentable_type" value="Article" />
        </form>
        <div id="preview-div"></div>
        <button class="preview-toggle">Preview</button>
        <div id="comment-trees-container"></div>
      `;
      document.body.dataset.user = JSON.stringify({
        id: 7,
        checked_code_of_conduct: true,
      });
      setPageLocale('en', EN_TRANSLATIONS);

      require('../../packs/commentsPage');

      const form = document.getElementById('new_comment');
      window.handleCommentSubmit({
        preventDefault: jest.fn(),
        target: form,
      });

      for (let i = 0; i < 6; i += 1) {
        await Promise.resolve();
      }

      const copyButton = document.querySelector(
        '#comment-trees-container .js-copy-code-action',
      );
      expect(copyButton).not.toBeNull();

      copyButton.click();
      await Promise.resolve();
      expect(copyToClipboard).toHaveBeenCalledWith('puts "new"');

      // Reply insertion path under an existing parent comment.
      document.body.insertAdjacentHTML(
        'beforeend',
        `<div id="comment-node-42">
          <div class="comment__inner">
            <div class="comment__details replying">
              <form id="new-comment-42" class="comment-form" data-comment-id="42">
                <textarea class="comment-textarea">reply</textarea>
                <input id="comment_commentable_id" value="1" />
                <input id="comment_commentable_type" value="Article" />
                <input id="comment_parent_id" value="42" />
              </form>
            </div>
          </div>
        </div>`,
      );
      window.handleCommentSubmit({
        preventDefault: jest.fn(),
        target: document.getElementById('new-comment-42'),
      });
      for (let i = 0; i < 6; i += 1) {
        await Promise.resolve();
      }
      const replyCopyButton = document.querySelector(
        '#comment-node-42 .js-copy-code-action',
      );
      expect(replyCopyButton).not.toBeNull();
    } finally {
      Object.assign(global, savedGlobals);
      delete document.body.dataset.user;
    }
  });

  it('preserves copy controls and reset timers when opening a comment reply form', async () => {
    const savedGlobals = {
      userData: global.userData,
      Forem: window.Forem,
    };

    try {
      global.userData = jest.fn(() => ({
        id: 7,
        codeOfConduct: true,
        commentCount: 2,
      }));
      window.Forem = { initializeEnhancedCommentTextArea: jest.fn() };
      document.head.innerHTML = '<meta name="csrf-token" content="test-csrf">';
      document.body.dataset.userStatus = 'logged-in';
      document.body.innerHTML = `
        <div id="comments-container" data-commentable-id="" data-commentable-type="Article" data-has-recent-comment-activity="false">
          <div class="comment" id="comment-node-55" data-comment-id="55">
            <div class="comment__inner">
              <div class="comment__details">
                ${CODE_BLOCK_HTML}
                <button type="button" class="toggle-reply-form">Reply</button>
              </div>
            </div>
          </div>
        </div>
      `;
      setPageLocale('en', EN_TRANSLATIONS);
      initializeCodeBlockCopy(document);

      require('../../packs/commentsPage');
      window.initializeCommentsPage();

      const copyButton = document.querySelector(
        '#comment-node-55 .js-copy-code-action',
      );
      copyButton.click();
      await Promise.resolve();
      expect(copyButton.classList.contains('is-copied')).toBe(true);

      document.querySelector('#comment-node-55 .toggle-reply-form').click();
      jest.advanceTimersByTime(50);

      expect(document.getElementById('new-comment-55')).not.toBeNull();
      expect(
        document.querySelector('#comment-node-55 .js-copy-code-action'),
      ).toBe(copyButton);
      expect(copyButton.classList.contains('is-copied')).toBe(true);

      jest.advanceTimersByTime(2000);
      expect(copyButton.classList.contains('is-copied')).toBe(false);
    } finally {
      Object.assign(global, { userData: savedGlobals.userData });
      window.Forem = savedGlobals.Forem;
      document.head.innerHTML = '';
      delete document.body.dataset.userStatus;
    }
  });
});
