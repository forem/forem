import { initializeFollows } from '../follows';

const response = (id, next = '', section = 'following_tags') => ({
  ok: true,
  text: async () => `
    <div id="following-wrapper" data-section="${section}">
      <div id="follows-${id}"><a href="/t/ruby">Ruby</a></div>
    </div>
    ${next ? `<div data-dashboard-more><a href="/dashboard/following_tags?offset=${next}">More</a></div>` : ''}
  `,
});

describe('dashboard follow loading', () => {
  let page;
  let root;
  let link;
  let list;
  let observer;
  let intersect;
  const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

  beforeEach(() => {
    document.body.innerHTML = `
      <main>
        <div id="following-wrapper" data-section="following_tags"><div id="follows-1">Rails</div></div>
        <div data-dashboard-more>
          <span role="status" hidden>Failed</span>
          <a href="/dashboard/following_tags?offset=1&per_page=1" data-loading="Loading">More</a>
        </div>
        <div data-dashboard-empty hidden>No tags</div>
      </main>`;
    root = document.querySelector('main');
    link = root.querySelector('a');
    list = root.querySelector('#following-wrapper');
    window.fetch = jest.fn();
    page = new AbortController();
    observer = { observe: jest.fn(), disconnect: jest.fn() };
    window.IntersectionObserver = jest.fn((callback) => {
      intersect = () => callback([{ isIntersecting: true }]);
      return observer;
    });
  });

  afterEach(() => {
    page.abort();
    delete window.fetch;
    delete window.IntersectionObserver;
    root.remove();
  });

  it('observes only when there is more content and deduplicates pending and overlapping pages', async () => {
    window.fetch
      .mockResolvedValueOnce(response(1, 2))
      .mockResolvedValueOnce(response(2));
    initializeFollows(root, page.signal);
    expect(window.fetch).not.toHaveBeenCalled();
    intersect();
    intersect();
    expect(list.getAttribute('aria-busy')).toBe('true');
    expect(link.textContent).toBe('Loading');
    await flush();
    expect(window.fetch).toHaveBeenCalledTimes(1);
    expect(window.fetch.mock.calls[0][0]).toContain(
      'offset=1&per_page=1&mode=list',
    );
    expect(list.children).toHaveLength(1);
    expect(link.href).toContain('offset=2');
    intersect();
    await flush();
    expect(list.children).toHaveLength(2);
    expect(root.querySelector('[data-dashboard-more]')).toBeNull();
    intersect();
    expect(window.fetch).toHaveBeenCalledTimes(2);
  });

  it('supports keyboard activation without IntersectionObserver and focuses the first new link', async () => {
    delete window.IntersectionObserver;
    window.fetch.mockResolvedValueOnce(response(2));
    initializeFollows(root, page.signal);
    link.focus();
    link.click();
    await flush();
    expect(document.activeElement).toBe(list.querySelector('#follows-2 a'));
    expect(list.getAttribute('aria-busy')).toBe('false');
  });

  it.each([
    { ok: false },
    { ok: true, redirected: true },
    response(2, '', 'hidden_tags'),
  ])(
    'stops automatic loading and offers manual recovery for a failed or mismatched response',
    async (invalid) => {
      window.fetch
        .mockResolvedValueOnce(invalid)
        .mockResolvedValueOnce(response(2));
      initializeFollows(root, page.signal);
      intersect();
      await flush();
      expect(observer.observe).toHaveBeenCalledTimes(1);
      expect(observer.disconnect).toHaveBeenCalled();
      expect(list.children).toHaveLength(1);
      expect(root.querySelector('[role="status"]').hidden).toBe(false);
      expect(link.textContent).toBe('More');
      link.click();
      await flush();
      expect(list.children).toHaveLength(2);
    },
  );

  it('adjusts the offset when a tag disappears during a load and discards the old page', async () => {
    let resolve;
    window.fetch
      .mockReturnValueOnce(
        new Promise((done) => {
          resolve = done;
        }),
      )
      .mockResolvedValueOnce(response(2));
    initializeFollows(root, page.signal);
    intersect();
    list.replaceChildren();
    list.dispatchEvent(new CustomEvent('dashboard:tag-removed'));
    expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    expect(window.fetch.mock.calls[1][0]).toContain('offset=0');
    resolve(response(3));
    await flush();
    expect(list.children).toHaveLength(1);
    expect(list.firstElementChild.id).toBe('follows-2');
  });

  it('disconnects on navigation without appending a late response or displaying a failure', async () => {
    window.fetch.mockResolvedValueOnce(response(2));
    initializeFollows(root, page.signal);
    intersect();
    page.abort();
    await flush();
    expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    expect(observer.disconnect).toHaveBeenCalled();
    expect(list.children).toHaveLength(1);
    expect(root.querySelector('[role="status"]').hidden).toBe(true);
    expect(link.textContent).toBe('More');
  });
});
