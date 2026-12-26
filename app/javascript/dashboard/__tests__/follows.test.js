import { initializeFollows } from '../follows';
import { initializeTagActions } from '../../packs/dashboardTags';

jest.mock('@utilities/showUserAlertModal', () => ({
  showModalAfterError: jest.fn(),
  showUserAlertModal: jest.fn(),
}));

const response = (id, next = '', section = 'following_tags') => ({
  ok: true,
  text: async () => `
    <div id="following-wrapper" data-section="${section}">
      ${id ? `<div id="follows-${id}"><a href="/t/ruby">Ruby</a></div>` : ''}
    </div>
    ${next ? `<div data-dashboard-more><a href="/dashboard/following_tags?offset=${next}">More</a></div>` : ''}
  `,
});

const deferredResponse = () => {
  let resolve;
  let reject;
  const promise = new Promise((done, fail) => {
    resolve = done;
    reject = fail;
  });
  return { promise, resolve, reject };
};

describe('dashboard follow loading', () => {
  let page;
  let root;
  let link;
  let list;
  let observer;
  let intersect;
  let originalLocation;
  let reload;
  const nextTask = window.setTimeout;
  const flush = () => new Promise((resolve) => nextTask(resolve, 0));

  beforeEach(() => {
    document.body.innerHTML = `
      <main class="dashboard">
        <div id="following-wrapper" data-section="following_tags">
          <div id="follows-1" data-tag-id="1"><button class="follow-button">Rails</button></div>
        </div>
        <div data-dashboard-more>
          <span role="status" data-refresh-message="The list may have changed. Refresh it to continue." hidden>Failed</span>
          <a href="/dashboard/following_tags?offset=1&per_page=1" data-loading="Loading" data-refresh-label="Refresh list">More</a>
        </div>
        <div data-dashboard-empty hidden>No tags</div>
      </main>`;
    root = document.querySelector('main');
    link = root.querySelector('a');
    list = root.querySelector('#following-wrapper');
    window.fetch = jest.fn();
    originalLocation = window.location;
    delete window.location;
    reload = jest.fn();
    window.location = { reload };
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
    window.location = originalLocation;
    jest.useRealTimers();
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

  it('discards a page fetched after a tag was removed on the server but before the mutation response', async () => {
    const pendingPage = deferredResponse();
    const mutation = deferredResponse();
    window.fetch
      .mockReturnValueOnce(pendingPage.promise)
      .mockReturnValueOnce(mutation.promise)
      .mockResolvedValueOnce(response(2));
    initializeFollows(root, page.signal);
    initializeTagActions(list);

    intersect();
    list.querySelector('button').click();
    expect(window.fetch.mock.calls[0][0]).toContain('offset=1');
    expect(window.fetch.mock.calls[1][0]).toBe('/follows');

    pendingPage.resolve(response(null));
    await flush();
    expect(root.querySelector('[data-dashboard-more]')).not.toBeNull();
    expect(list.children).toHaveLength(1);

    mutation.resolve({ ok: true });
    await flush();
    expect(window.fetch).toHaveBeenCalledTimes(3);
    expect(window.fetch.mock.calls[2][0]).toContain('offset=0');
    expect(list.firstElementChild.id).toBe('follows-2');
    expect(list.children).toHaveLength(1);
    expect(root.querySelector('[data-dashboard-more]')).toBeNull();
    expect(root.querySelector('[data-dashboard-empty]').hidden).toBe(true);
  });

  it.each([true, false])(
    'waits for a pending tag action before requesting a page (successful: %s)',
    async (successful) => {
      const mutation = deferredResponse();
      window.fetch
        .mockReturnValueOnce(mutation.promise)
        .mockResolvedValueOnce(response(2));
      initializeFollows(root, page.signal);
      initializeTagActions(list);

      list.querySelector('button').click();
      link.click();
      intersect();
      expect(window.fetch).toHaveBeenCalledTimes(1);

      mutation.resolve({ ok: successful, status: successful ? 200 : 422 });
      await flush();
      expect(window.fetch).toHaveBeenCalledTimes(2);
      expect(window.fetch.mock.calls[1][0]).toContain(
        `offset=${successful ? 0 : 1}`,
      );
      expect(list.children).toHaveLength(successful ? 1 : 2);
      expect(list.lastElementChild.id).toBe('follows-2');
      expect(root.querySelector('[data-dashboard-empty]').hidden).toBe(true);
    },
  );

  it.each([true, false])(
    'waits for overlapping tag actions to settle before loading the corrected offset (second successful: %s)',
    async (successful) => {
      list.insertAdjacentHTML(
        'beforeend',
        '<div id="follows-2" data-tag-id="2"><button class="hide-button">Hide Ruby</button></div>',
      );
      link.href = '/dashboard/following_tags?offset=2&per_page=1';
      const pendingPage = deferredResponse();
      const firstMutation = deferredResponse();
      const secondMutation = deferredResponse();
      window.fetch
        .mockReturnValueOnce(pendingPage.promise)
        .mockReturnValueOnce(firstMutation.promise)
        .mockReturnValueOnce(secondMutation.promise)
        .mockResolvedValueOnce(response(3));
      initializeFollows(root, page.signal);
      initializeTagActions(list);

      intersect();
      list.querySelector('.follow-button').click();
      list.querySelector('.hide-button').click();
      firstMutation.resolve({ ok: true });
      await flush();
      expect(window.fetch).toHaveBeenCalledTimes(3);
      expect(link.href).toContain('offset=1');
      expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);

      pendingPage.resolve(response(null));
      await flush();
      expect(root.querySelector('[data-dashboard-more]')).not.toBeNull();
      secondMutation.resolve({
        ok: successful,
        status: successful ? 200 : 422,
      });
      await flush();
      expect(window.fetch).toHaveBeenCalledTimes(4);
      expect(window.fetch.mock.calls[3][0]).toContain(
        `offset=${successful ? 0 : 1}`,
      );
      expect(list.children).toHaveLength(successful ? 1 : 2);
      expect(list.lastElementChild.id).toBe('follows-3');
      expect(root.querySelector('[data-dashboard-empty]').hidden).toBe(true);
    },
  );

  it('waits for healthy overlapping actions even when the total wait exceeds 15 seconds', async () => {
    jest.useFakeTimers();
    list.insertAdjacentHTML(
      'beforeend',
      '<div id="follows-2" data-tag-id="2"><button class="hide-button">Hide Ruby</button></div>',
    );
    link.href = '/dashboard/following_tags?offset=2&per_page=1';
    const firstMutation = deferredResponse();
    const secondMutation = deferredResponse();
    window.fetch
      .mockReturnValueOnce(firstMutation.promise)
      .mockReturnValueOnce(secondMutation.promise)
      .mockResolvedValueOnce(response(3));
    initializeFollows(root, page.signal);
    initializeTagActions(list);

    list.querySelector('.follow-button').click();
    link.click();
    jest.advanceTimersByTime(9000);
    list.querySelector('.hide-button').click();
    jest.advanceTimersByTime(1000);
    firstMutation.resolve({ ok: true });
    await flush();
    jest.advanceTimersByTime(7000);
    expect(link.textContent).toBe('Loading');
    expect(root.querySelector('[role="status"]').hidden).toBe(true);
    secondMutation.resolve({ ok: true });
    await flush();
    expect(window.fetch).toHaveBeenCalledTimes(3);
    expect(window.fetch.mock.calls[2][0]).toContain('offset=0');
    expect(list.firstElementChild.id).toBe('follows-3');
    expect(reload).not.toHaveBeenCalled();
  });

  it('ignores a superseded page failure and timeout while another tag action is pending', async () => {
    jest.useFakeTimers();
    list.insertAdjacentHTML(
      'beforeend',
      '<div id="follows-2" data-tag-id="2"><button class="hide-button">Hide Ruby</button></div>',
    );
    link.href = '/dashboard/following_tags?offset=2&per_page=1';
    const pendingPage = deferredResponse();
    const firstMutation = deferredResponse();
    const secondMutation = deferredResponse();
    window.fetch
      .mockReturnValueOnce(pendingPage.promise)
      .mockReturnValueOnce(firstMutation.promise)
      .mockReturnValueOnce(secondMutation.promise)
      .mockResolvedValueOnce(response(3));
    initializeFollows(root, page.signal);
    initializeTagActions(list);

    intersect();
    jest.advanceTimersByTime(10000);
    list.querySelector('.follow-button').click();
    list.querySelector('.hide-button').click();
    firstMutation.resolve({ ok: true });
    await flush();
    expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    jest.advanceTimersByTime(5000);
    expect(root.querySelector('[role="status"]').hidden).toBe(true);
    pendingPage.reject(new Error('Page request failed'));
    await flush();
    expect(root.querySelector('[role="status"]').hidden).toBe(true);
    expect(link.textContent).toBe('Loading');
    secondMutation.resolve({ ok: true });
    await flush();
    expect(window.fetch.mock.calls[3][0]).toContain('offset=0');
    expect(list.firstElementChild.id).toBe('follows-3');
  });

  it.each(['network', 'server', 'unknown'])(
    'requires a fresh list after an unconfirmed tag action (%s error)',
    async (failure) => {
      const pendingPage = deferredResponse();
      const mutation = deferredResponse();
      window.fetch
        .mockReturnValueOnce(pendingPage.promise)
        .mockReturnValueOnce(mutation.promise)
        .mockResolvedValueOnce(response(null));
      initializeFollows(root, page.signal);
      initializeTagActions(list);

      intersect();
      list.querySelector('button').click();
      pendingPage.resolve(response(2));
      await flush();
      if (failure === 'network') {
        mutation.reject(new Error('Connection lost'));
      } else {
        mutation.resolve({
          ok: false,
          status: failure === 'server' ? 503 : undefined,
        });
      }
      await flush();
      expect(window.fetch).toHaveBeenCalledTimes(2);
      expect(list.children).toHaveLength(1);
      expect(root.querySelector('[role="status"]').hidden).toBe(false);
      expect(link.textContent).toBe('Refresh list');
      expect(root.querySelector('[role="status"]').textContent).toBe(
        'The list may have changed. Refresh it to continue.',
      );
      expect(root.querySelector('[data-dashboard-more]')).not.toBeNull();

      // A restored page must not trust the offset of the uncertain mutation.
      page.abort();
      root.remove();
      document.body.appendChild(root);
      page = new AbortController();
      initializeFollows(root, page.signal);
      expect(link.textContent).toBe('Refresh list');
      expect(window.IntersectionObserver).toHaveBeenCalledTimes(1);
      expect(reload).not.toHaveBeenCalled();
      expect(window.fetch).toHaveBeenCalledTimes(2);
      link.click();
      expect(reload).toHaveBeenCalledTimes(1);
      expect(window.fetch).toHaveBeenCalledTimes(2);
    },
  );

  it.each([true, false])(
    'only offers recovery when the user reaches or requests pagination (observer: %s)',
    async (hasObserver) => {
      if (!hasObserver) delete window.IntersectionObserver;
      window.fetch.mockRejectedValueOnce(new Error('Connection lost'));
      initializeFollows(root, page.signal);
      initializeTagActions(list);

      list.querySelector('button').click();
      await flush();
      expect(root.querySelector('[role="status"]').hidden).toBe(true);
      expect(link.textContent).toBe('More');
      if (hasObserver) intersect();
      else link.click();
      expect(root.querySelector('[role="status"]').hidden).toBe(false);
      expect(link.textContent).toBe('Refresh list');
      expect(window.fetch).toHaveBeenCalledTimes(1);
      expect(reload).not.toHaveBeenCalled();
      link.click();
      expect(reload).toHaveBeenCalledTimes(1);
    },
  );

  it('cancels a pending page immediately when a tag action has an uncertain outcome', async () => {
    const pendingPage = deferredResponse();
    window.fetch
      .mockReturnValueOnce(pendingPage.promise)
      .mockRejectedValueOnce(new Error('Connection lost'));
    initializeFollows(root, page.signal);
    initializeTagActions(list);

    intersect();
    list.querySelector('button').click();
    await flush();
    expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    expect(link.textContent).toBe('Refresh list');
    pendingPage.resolve(response(2));
    await flush();
    expect(list.children).toHaveLength(1);
  });

  it('offers a fresh list after a stalled tag action defers pagination for too long', async () => {
    jest.useFakeTimers();
    const mutation = deferredResponse();
    window.fetch.mockReturnValueOnce(mutation.promise);
    initializeFollows(root, page.signal);
    initializeTagActions(list);

    list.querySelector('button').click();
    link.click();
    expect(link.textContent).toBe('Loading');
    expect(list.getAttribute('aria-busy')).toBe('true');
    jest.advanceTimersByTime(14999);
    expect(root.querySelector('[role="status"]').hidden).toBe(true);
    jest.advanceTimersByTime(1);
    expect(root.querySelector('[role="status"]').hidden).toBe(false);
    expect(link.textContent).toBe('Refresh list');
    expect(list.getAttribute('aria-busy')).toBe('false');
    expect(window.fetch).toHaveBeenCalledTimes(1);
    expect(reload).not.toHaveBeenCalled();

    link.click();
    expect(reload).toHaveBeenCalledTimes(1);
    mutation.resolve({ ok: true });
    await flush();
    expect(window.fetch).toHaveBeenCalledTimes(1);
  });

  it('does not load a deferred page after navigation and releases the detached card', async () => {
    jest.useFakeTimers();
    const mutation = deferredResponse();
    window.fetch.mockReturnValueOnce(mutation.promise);
    initializeFollows(root, page.signal);
    initializeTagActions(list);
    const card = list.firstElementChild;
    card.querySelector('button').click();
    link.click();
    page.abort();
    root.remove();
    jest.advanceTimersByTime(15000);
    expect(root.querySelector('[role="status"]').hidden).toBe(true);

    mutation.resolve({ ok: true });
    await flush();
    expect(window.fetch).toHaveBeenCalledTimes(1);
    expect(card.hasAttribute('aria-busy')).toBe(false);

    document.body.appendChild(root);
    page = new AbortController();
    initializeFollows(root, page.signal);
    expect(root.querySelector('[role="status"]').hidden).toBe(true);
    expect(link.textContent).toBe('More');
    link.click();
    expect(root.querySelector('[role="status"]').hidden).toBe(false);
    expect(link.textContent).toBe('Refresh list');
    expect(reload).not.toHaveBeenCalled();
    link.click();
    expect(reload).toHaveBeenCalledTimes(1);
    expect(window.fetch).toHaveBeenCalledTimes(1);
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
