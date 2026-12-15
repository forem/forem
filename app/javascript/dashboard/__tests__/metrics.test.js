import { loadMetrics } from '../metrics';

const respond = (views = 900) => ({
  ok: true,
  json: async () => ({
    summary: { views },
    counts: { following_tags: 2, hidden_tags: 1 },
  }),
});

describe('dashboard metrics', () => {
  let root;
  let page;
  let summary;
  let retry;
  let error;
  const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
  const count = (key) =>
    root.querySelector(`span[data-dashboard-count="${key}"]`).textContent;
  const remove = () =>
    root.dispatchEvent(
      new CustomEvent('dashboard:tag-removed', {
        detail: { from: 'following_tags', hidden: true },
      }),
    );

  beforeEach(() => {
    page = new AbortController();
    window.fetch = jest.fn();
    document.body.innerHTML = `
      <main>
        <header data-dashboard-url="/dashboard.json?state=status">
          <div data-dashboard-error hidden><button data-dashboard-retry>Retry</button></div>
        </header>
        <span data-dashboard-count="following_tags"><span class="c-indicator"></span></span>
        <span data-dashboard-count="hidden_tags"><span class="c-indicator"></span></span>
        <select><option data-dashboard-count="following_tags" data-template="Tags (__COUNT__)">Tags</option></select>
        <div data-dashboard-summary data-low-views="&lt; 500"><strong data-dashboard-total="views">—</strong></div>
        <a href="/dashboard/following_tags">Tags</a>
      </main>`;
    root = document.querySelector('main');
    summary = root.querySelector('[data-dashboard-summary]');
    retry = root.querySelector('[data-dashboard-retry]');
    error = root.querySelector('[data-dashboard-error]');
  });

  afterEach(() => {
    page.abort();
    delete window.fetch;
    root.remove();
  });

  it('updates the existing totals and navigation from one request and preserves focus', async () => {
    window.fetch.mockResolvedValue(respond(null));
    const link = root.querySelector('a');
    link.focus();
    const pending = loadMetrics(root, page.signal);
    expect(summary.getAttribute('aria-busy')).toBe('true');
    await pending;
    expect(summary.textContent).toBe('< 500');
    expect(document.activeElement).toBe(link);
    expect(summary.getAttribute('aria-busy')).toBe('false');
    expect(window.fetch).toHaveBeenCalledTimes(1);
    expect(window.fetch.mock.calls[0][0]).toBe('/dashboard.json?state=status');
    expect(count('following_tags')).toBe('2');
    expect(root.querySelector('option').textContent).toBe('Tags (2)');
    remove();
    expect(count('following_tags')).toBe('1');
    expect(root.querySelector('option').textContent).toBe('Tags (1)');
    expect(count('hidden_tags')).toBe('2');
    expect(window.fetch).toHaveBeenCalledTimes(1);
  });

  it('shows compact totals and navigation counts with accessible exact values', async () => {
    window.fetch.mockResolvedValue({
      ok: true,
      json: async () => ({
        summary: { views: 2_111_111_111 },
        counts: { following_tags: 10_000 },
      }),
    });
    await loadMetrics(root, page.signal);
    const views = summary.querySelector('strong');
    expect(views.querySelector('[aria-hidden="true"]').textContent).toBe(
      '2.11B',
    );
    expect(views.querySelector('.screen-reader-only').textContent).toBe(
      '2,111,111,111',
    );
    expect(views.title).toBe('2,111,111,111');
    expect(views.style.getPropertyValue('--digits')).toBe('5');
    const badge = root.querySelector('.c-indicator');
    expect(badge.title).toBe('10,000');
    expect(badge.querySelector('[aria-hidden]').textContent).toBe('10K');
    expect(root.querySelector('option').textContent).toBe('Tags (10,000)');

    remove();
    expect(badge.title).toBe('');
    expect(badge.textContent).toBe('9,999');
    expect(badge.childElementCount).toBe(0);
    expect(root.querySelector('option').textContent).toBe('Tags (9,999)');
  });

  it.each(['fr', 'pt'])(
    'respects the server locale %s for short and full counts',
    async (locale) => {
      const countValue = 2_111_111_111;
      document.body.dataset.locale = locale;
      try {
        window.fetch.mockResolvedValue(respond(countValue));
        await loadMetrics(root, page.signal);
        const views = summary.querySelector('strong');
        expect(views.title).toBe(countValue.toLocaleString(locale));
        expect(views.querySelector('[aria-hidden]').textContent).toBe(
          countValue.toLocaleString(locale, {
            notation: 'compact',
            maximumSignificantDigits: 3,
          }),
        );
      } finally {
        delete document.body.dataset.locale;
      }
    },
  );

  it('clears the exact total when loading a different scope with a suppressed count', async () => {
    window.fetch
      .mockResolvedValueOnce(respond(987_654_321))
      .mockResolvedValueOnce(respond(null));
    await loadMetrics(root, page.signal);
    page.abort();
    page = new AbortController();
    await loadMetrics(root, page.signal);
    const views = summary.querySelector('strong');
    expect(views.textContent).toBe('< 500');
    expect(views.title).toBe('');
    expect(views.style.getPropertyValue('--digits')).toBe('');
  });

  it.each([{ ok: false }, { ok: true, redirected: true }])(
    'keeps the page usable after a failed request and recovers on demand',
    async (response) => {
      window.fetch
        .mockResolvedValueOnce(response)
        .mockResolvedValueOnce(respond());
      await loadMetrics(root, page.signal);
      expect(error.hidden).toBe(false);
      expect(summary.getAttribute('aria-busy')).toBe('false');
      expect(root.querySelector('a').getAttribute('href')).toBe(
        '/dashboard/following_tags',
      );
      retry.click();
      await flush();
      expect(summary.textContent).toBe('900');
      expect(error.hidden).toBe(true);
    },
  );

  it('does not overwrite an edited count with an earlier response', async () => {
    let resolve;
    window.fetch
      .mockReturnValueOnce(
        new Promise((done) => {
          resolve = done;
        }),
      )
      .mockResolvedValueOnce(respond(800));
    const initial = loadMetrics(root, page.signal);
    remove();
    await flush();
    resolve(respond(600));
    await initial;
    expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    expect(summary.textContent).toBe('800');
  });

  it('silently cancels when the page is replaced', async () => {
    window.fetch.mockResolvedValue(respond());
    const pending = loadMetrics(root, page.signal);
    page.abort();
    await pending;
    expect(summary.textContent).toBe('—');
    expect(error.hidden).toBe(true);
  });
});
