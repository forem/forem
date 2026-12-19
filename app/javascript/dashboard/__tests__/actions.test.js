import { initializeEmbedCopy } from '../../packs/dashboardEmbeds';
import { initializeTagActions } from '../../packs/dashboardTags';
import { initializePostMenus } from '../menus';
import { copyToClipboard } from '@utilities/runtime';
import {
  showModalAfterError,
  showUserAlertModal,
} from '@utilities/showUserAlertModal';

jest.mock('@utilities/runtime', () => ({ copyToClipboard: jest.fn() }));
jest.mock('@utilities/showUserAlertModal', () => ({
  showModalAfterError: jest.fn(),
  showUserAlertModal: jest.fn(),
}));

// Flush clipboard promises independently of the UI's reset timer.
const nextTask = window.setTimeout;
const flush = () => new Promise((resolve) => nextTask(resolve, 0));

describe('dashboard embed snippets', () => {
  let page;
  let copy;
  let error;
  const snippet = '{% embed https://example.org/me/embed/demo %}';

  beforeEach(() => {
    jest.useFakeTimers();
    page = new AbortController();
    document.body.innerHTML = `
      <div class="dashboard-embed">
        <code>${snippet}</code>
        <button data-copy-embed data-copied="Copied" data-error="Copy manually">
          <span role="status">Copy</span>
        </button>
        <p role="alert" hidden></p>
      </div>`;
    initializeEmbedCopy(document.body, page.signal);
    copy = document.querySelector('button');
    error = document.querySelector('[role="alert"]');
  });

  afterEach(() => {
    page.abort();
    jest.useRealTimers();
    document.body.replaceChildren();

    jest.clearAllMocks();
  });

  it('copies only the Liquid tag, announces success then restores the original label', async () => {
    copyToClipboard.mockResolvedValueOnce();
    copy.click();
    await flush();
    expect(copy.textContent.trim()).toBe('Copied');
    expect(copyToClipboard).toHaveBeenCalledWith(snippet);
    jest.advanceTimersByTime(2000);
    expect(copy.textContent.trim()).toBe('Copy');
  });

  it('selects the snippet and offers manual copying when clipboard access fails', async () => {
    copyToClipboard.mockRejectedValueOnce(new Error('Clipboard access denied'));
    copy.click();
    await flush();
    expect(error.hidden).toBe(false);
    expect(window.getSelection().toString()).toBe(snippet);
    expect(error.textContent).toBe('Copy manually');
  });

  it('ignores a copy which completes after leaving the page', async () => {
    copyToClipboard.mockResolvedValueOnce();
    copy.click();
    page.abort();
    await flush();
    expect(copy.textContent.trim()).toBe('Copy');
    expect(error.hidden).toBe(true);
  });
});

describe('dashboard tag changes', () => {
  let list;
  let updated;

  beforeEach(() => {
    window.fetch = jest.fn();
    document.body.innerHTML = `
      <main class="dashboard">
        <div id="following-wrapper" data-section="following_tags" data-update-error="Try again"></div>
        <div data-dashboard-empty hidden></div>
      </main>`;
    list = document.getElementById('following-wrapper');
    updated = jest.fn();
    list.addEventListener('dashboard:tag-removed', updated);
    initializeTagActions(list);
    initializeTagActions(list);
    list.innerHTML =
      '<div data-tag-id="23"><button class="hide-button"><span>Hide</span></button></div>';
  });

  afterEach(() => {
    document.body.replaceChildren();
    delete window.fetch;
    jest.clearAllMocks();
  });

  it('handles nested targets on later batches once and reveals the empty state', async () => {
    window.fetch.mockResolvedValueOnce({ ok: true });
    const label = list.querySelector('span');
    label.click();
    label.click();
    await flush();
    expect(window.fetch).toHaveBeenCalledTimes(1);
    const [url, options] = window.fetch.mock.calls[0];
    expect(url).toBe('/follows');
    expect(options.method).toBe('POST');
    expect(JSON.parse(options.body)).toEqual({
      followable_type: 'Tag',
      followable_id: '23',
      verb: 'follow',
      explicit_points: -1,
    });
    expect(list.children).toHaveLength(0);
    expect(updated.mock.calls[0][0].detail).toEqual({
      from: 'following_tags',
      hidden: true,
    });
    expect(document.querySelector('[data-dashboard-empty]').hidden).toBe(false);
  });

  it('retains the card and can retry after a server or network error', async () => {
    window.fetch
      .mockResolvedValueOnce({ ok: false })
      .mockRejectedValueOnce(new Error())
      .mockResolvedValueOnce({ ok: true });
    const button = list.querySelector('button');
    button.className = 'follow-button';
    button.click();
    await flush();
    expect(showModalAfterError).toHaveBeenCalledTimes(1);
    button.click();
    await flush();
    expect(showUserAlertModal).toHaveBeenCalledWith('Try again', '', 'OK');
    expect(updated).not.toHaveBeenCalled();
    expect(list.children).toHaveLength(1);
    button.click();
    await flush();
    expect(JSON.parse(window.fetch.mock.calls[2][1].body)).toEqual({
      followable_type: 'Tag',
      followable_id: '23',
      verb: 'unfollow',
    });
    expect(updated.mock.calls[0][0].detail).toEqual({
      from: 'following_tags',
      hidden: false,
    });
  });
});

describe('dashboard post menus', () => {
  const originalFetch = window.fetch;
  let trigger;
  let form;
  beforeEach(() => {
    window.fetch = jest.fn();
    document.body.innerHTML = `
      <template id="dashboard-authors"><option value="2">Ada</option><option value="3">Tim</option></template>
      <div class="js-ellipsis-menu">
        <button id="open-menu" aria-controls="details">More</button>
        <div id="details">
          <a href="/ada/hello/stats">Stats</a>
          <form class="js-archive-toggle" action="/articles/17">
            <input type="hidden" name="article[archived]" value="true">
            <button type="submit">Archive</button>
            <span role="alert" hidden>Could not archive</span>
          </form>
          <select data-author="3"></select>
        </div>
      </div>`;
    initializePostMenus(document.body);
    trigger = document.getElementById('open-menu');
    form = document.querySelector('form');
  });

  afterEach(() => {
    if (trigger.getAttribute('aria-expanded') === 'true') trigger.click();
    document.body.replaceChildren();
    window.fetch = originalFetch;
  });

  it('marks a menu ready only once after attaching its archive handler', () => {
    expect(trigger.dataset.initialized).toBe('true');
    const bind = jest.spyOn(form, 'addEventListener');
    initializePostMenus(document.body);
    expect(bind).not.toHaveBeenCalled();
    bind.mockRestore();
  });

  it('copies author choices on first open and retains edits when reopened', () => {
    const author = document.querySelector('select');
    expect(author.options).toHaveLength(0);
    trigger.click();
    expect(author.value).toBe('3');
    author.value = '2';
    trigger.click();
    trigger.click();
    expect(author.value).toBe('2');
    expect(author.options).toHaveLength(2);
  });

  it('sends the archive form once and allows another attempt after an error', async () => {
    window.fetch
      .mockResolvedValueOnce({ ok: false })
      .mockRejectedValueOnce(new Error('offline'));
    trigger.click();
    const button = form.querySelector('button');
    const error = form.querySelector('[role="alert"]');
    button.click();
    form.dispatchEvent(new Event('submit', { cancelable: true }));
    expect(button.disabled).toBe(true);
    expect(window.fetch).toHaveBeenCalledTimes(1);
    const [url, options] = window.fetch.mock.calls[0];
    expect(url).toBe(form.action);
    expect(options.method).toBe('PATCH');
    expect(options.body.get('article[archived]')).toBe('true');
    await flush();
    expect(error.hidden).toBe(false);
    expect(button.disabled).toBe(false);
    button.click();
    expect(error.hidden).toBe(true);
    await flush();
    expect(error.hidden).toBe(false);
    expect(window.fetch).toHaveBeenCalledTimes(2);
  });
});
