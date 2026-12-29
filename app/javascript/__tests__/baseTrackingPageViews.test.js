import {
  initializeBaseTracking,
  handleInstantClickChange,
  handleInstantClickRestore,
  resetTrackingStateForTests,
} from '../packs/baseTracking';

describe('baseTracking page view impressions and read-time timers', () => {
  let originalFetch;
  let originalUserAgent;

  const setUserAgent = (ua) => {
    Object.defineProperty(window.navigator, 'userAgent', {
      value: ua,
      configurable: true,
    });
  };

  const setDomForArticle = (articleId, { userStatus = 'logged-in', csrfToken = 'test-csrf-token' } = {}) => {
    document.head.replaceChildren();
    document.body.replaceChildren();
    Object.keys(document.body.dataset).forEach((key) => {
      delete document.body.dataset[key];
    });
    document.body.dataset.userStatus = userStatus;
    document.body.dataset.cookieBannerUserContext = 'off';
    document.body.dataset.cookieBannerPlatformContext = 'off';

    if (csrfToken) {
      const meta = document.createElement('meta');
      meta.setAttribute('name', 'csrf-token');
      meta.setAttribute('content', csrfToken);
      document.head.appendChild(meta);
    }

    if (articleId) {
      const articleBody = document.createElement('div');
      articleBody.id = 'article-body';
      articleBody.dataset.articleId = String(articleId);
      document.body.appendChild(articleBody);
    }
  };

  const pageViewCalls = () =>
    global.fetch.mock.calls.filter(([url]) => url.startsWith('/page_views'));

  beforeEach(() => {
    jest.useFakeTimers();
    originalFetch = global.fetch;
    originalUserAgent = window.navigator.userAgent;
    global.fetch = jest.fn(() => Promise.resolve({ ok: true }));
    global.isTouchDevice = () => false;
    setUserAgent(
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
    );
    window.history.replaceState({}, '', '/');
    setDomForArticle(null);
    resetTrackingStateForTests({
      referrer: '',
      url: 'http://localhost/',
    });
  });

  afterEach(() => {
    resetTrackingStateForTests();
    global.fetch = originalFetch;
    setUserAgent(originalUserAgent);
    delete global.isTouchDevice;
    jest.useRealTimers();
  });

  it('cancels pending impression timeouts on rapid InstantClick navigation and sends internal referrer', () => {
    // Land on homepage
    initializeBaseTracking();

    // Navigate to an article before the 1800ms homepage timeout expires
    jest.advanceTimersByTime(500);
    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    handleInstantClickChange(false);

    // Advance past both the cancelled homepage timer and the article timer
    jest.advanceTimersByTime(2000);

    const calls = pageViewCalls();
    expect(calls).toHaveLength(1);
    expect(calls[0][0]).toBe('/page_views');
    expect(calls[0][1].method).toBe('POST');
    expect(JSON.parse(calls[0][1].body)).toEqual(
      expect.objectContaining({
        article_id: '101',
        referrer: 'http://localhost/',
      }),
    );
  });

  it('clears the previous article read-time interval on InstantClick navigation so PATCH cannot fire early on the next article', () => {
    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    resetTrackingStateForTests({
      referrer: 'http://localhost/',
      url: 'http://localhost/author/first-post',
    });

    initializeBaseTracking();
    // 1.8s: POST /page_views for article 101
    jest.advanceTimersByTime(1800);
    // 14s later: right before article 101's first 15s interval tick
    jest.advanceTimersByTime(14000);

    // Navigate via InstantClick to article 202
    window.history.replaceState({}, '', '/author/second-post');
    setDomForArticle(202);
    handleInstantClickChange(false);

    // Advance 1500ms (past when article 101's old interval would have fired at +1000ms,
    // but before article 202's 1800ms POST /page_views)
    jest.advanceTimersByTime(1500);

    const patchCallsBeforePost = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/202' && opts.method === 'PATCH',
    );
    expect(patchCallsBeforePost).toHaveLength(0);

    // Advance another 300ms (1800ms total on article 202): POST /page_views for 202 fires
    jest.advanceTimersByTime(300);
    const post202 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views' && JSON.parse(opts.body).article_id === '202',
    );
    expect(post202).toHaveLength(1);
    expect(JSON.parse(post202[0][1].body).referrer).toBe('http://localhost/author/first-post');

    // Advance 15s on article 202: exactly ONE PATCH fires (no stacked interval from article 101)
    jest.advanceTimersByTime(15000);
    const patchCalls202 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/202' && opts.method === 'PATCH',
    );
    expect(patchCalls202).toHaveLength(1);
  });

  it('clears active read-time intervals, syncs currentUrl, and strips query/fragment from internal referrers on InstantClick restore (Back navigation)', () => {
    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    resetTrackingStateForTests({
      referrer: 'http://localhost/',
      url: 'http://localhost/author/first-post',
    });

    initializeBaseTracking();
    jest.advanceTimersByTime(1800);

    // User clicks browser Back to homepage URL containing query params and a fragment
    window.history.replaceState({}, '', '/?q=secret-search&tab=top#feed-top');
    setDomForArticle(null);
    handleInstantClickRestore();

    // Advancing 30s should not emit any PATCH requests
    jest.advanceTimersByTime(30000);
    const patchCalls = pageViewCalls().filter(([, opts]) => opts.method === 'PATCH');
    expect(patchCalls).toHaveLength(0);

    // User clicks another article from the restored homepage
    window.history.replaceState({}, '', '/author/second-post?preview=secret#comments');
    setDomForArticle(202);
    handleInstantClickChange(false);
    jest.advanceTimersByTime(1800);

    const post202 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views' && JSON.parse(opts.body).article_id === '202',
    );
    expect(post202).toHaveLength(1);
    const post202Referrer = JSON.parse(post202[0][1].body).referrer;
    expect(post202Referrer).toBe('http://localhost/');
    expect(post202Referrer).not.toContain('?');
    expect(post202Referrer).not.toContain('#');

    // Navigating onward from an article with query/fragment also strips them from referrer
    window.history.replaceState({}, '', '/author/third-post');
    setDomForArticle(303);
    handleInstantClickChange(false);
    jest.advanceTimersByTime(1800);

    const post303 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views' && JSON.parse(opts.body).article_id === '303',
    );
    expect(post303).toHaveLength(1);
    expect(JSON.parse(post303[0][1].body).referrer).toBe(
      'http://localhost/author/second-post',
    );
  });

  it('restarts impression and read-time tracking when InstantClick restores an article left before its impression fired', () => {
    // Land on homepage then navigate to article 101
    initializeBaseTracking();
    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    const cachedArticle101Node = document.getElementById('article-body');
    handleInstantClickChange(false);

    // Leave article 101 after 500ms (before its 1800ms impression fires)
    jest.advanceTimersByTime(500);
    window.history.replaceState({}, '', '/author/second-post?tab=2#details');
    setDomForArticle(202);
    handleInstantClickChange(false);

    // Leave article 202 after 500ms via browser Back to cached article 101
    jest.advanceTimersByTime(500);
    expect(pageViewCalls()).toHaveLength(0);

    window.history.replaceState({}, '', '/author/first-post');
    document.body.replaceChildren(cachedArticle101Node);
    handleInstantClickRestore();

    // After 1800ms on restored article 101, its impression fires once and article 202 never fires
    jest.advanceTimersByTime(1800);
    const postCalls = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views' && opts.method === 'POST',
    );
    expect(postCalls).toHaveLength(1);
    expect(JSON.parse(postCalls[0][1].body)).toEqual(
      expect.objectContaining({
        article_id: '101',
        referrer: 'http://localhost/',
      }),
    );

    // After 15s more on restored article 101, its read-time heartbeat fires
    jest.advanceTimersByTime(15000);
    const patchCalls101 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/101' && opts.method === 'PATCH',
    );
    const patchCalls202 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/202' && opts.method === 'PATCH',
    );
    expect(patchCalls101).toHaveLength(1);
    expect(patchCalls202).toHaveLength(0);
  });

  it('resumes read-time heartbeats without duplicating POST when InstantClick restores an already-tracked article', () => {
    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    const cachedArticle101Node = document.getElementById('article-body');
    resetTrackingStateForTests({
      referrer: 'http://localhost/',
      url: 'http://localhost/author/first-post',
    });

    initializeBaseTracking();
    // 1.8s: POST /page_views fires for article 101
    jest.advanceTimersByTime(1800);
    expect(
      pageViewCalls().filter(
        ([url, opts]) => url === '/page_views' && opts.method === 'POST',
      ),
    ).toHaveLength(1);

    // Navigate to article 202 (cancels article 101's interval)
    window.history.replaceState({}, '', '/author/second-post');
    setDomForArticle(202);
    handleInstantClickChange(false);

    // Press Back after 500ms to restore cached article 101
    jest.advanceTimersByTime(500);
    window.history.replaceState({}, '', '/author/first-post');
    document.body.replaceChildren(cachedArticle101Node);
    handleInstantClickRestore();

    // Waiting 1800ms must NOT emit a duplicate POST for 101 or any POST for 202
    jest.advanceTimersByTime(1800);
    const postCalls = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views' && opts.method === 'POST',
    );
    expect(postCalls).toHaveLength(1);

    // Waiting the remaining 13.2s (15s total after restore) emits PATCH for article 101
    jest.advanceTimersByTime(13200);
    const patchCalls101 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/101' && opts.method === 'PATCH',
    );
    const patchCalls202 = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/202' && opts.method === 'PATCH',
    );
    expect(patchCalls101).toHaveLength(1);
    expect(patchCalls202).toHaveLength(0);
  });

  it('resets DOM-stored visit state when InstantClick reuses a cached article node on a fresh forward revisit', () => {
    // Visit 1: / -> article 101
    initializeBaseTracking();
    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    const cachedArticle101Node = document.getElementById('article-body');
    handleInstantClickChange(false);

    // Complete Visit 1 impression and exhaust the 30-minute heartbeat cap (> 118 ticks)
    jest.advanceTimersByTime(1800);
    jest.advanceTimersByTime(119 * 15000);
    expect(cachedArticle101Node.dataset.pageViewTracked).toBe('true');
    expect(cachedArticle101Node.dataset.pageViewReferrer).toBe('http://localhost/');
    expect(Number(cachedArticle101Node.dataset.timeOnSiteCounter)).toBe(119);

    const visit1PatchCount = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/101' && opts.method === 'PATCH',
    ).length;

    // Navigate to /t/ruby
    window.history.replaceState({}, '', '/t/ruby');
    setDomForArticle(null);
    handleInstantClickChange(false);

    // Visit 2: normal forward InstantClick link back to article 101 reusing the exact cached DOM node
    window.history.replaceState({}, '', '/author/first-post');
    document.body.replaceChildren(cachedArticle101Node);
    handleInstantClickChange(false);

    expect(cachedArticle101Node.dataset.pageViewTracked).toBeUndefined();
    expect(cachedArticle101Node.dataset.timeOnSiteCounter).toBeUndefined();
    expect(cachedArticle101Node.dataset.pageViewReferrer).toBe('http://localhost/t/ruby');

    // Leave Visit 2 before 1.8s, then press Back to verify stale Visit 1 state cannot skip Visit 2's POST
    jest.advanceTimersByTime(500);
    window.history.replaceState({}, '', '/author/second-post');
    setDomForArticle(202);
    handleInstantClickChange(false);

    jest.advanceTimersByTime(500);
    window.history.replaceState({}, '', '/author/first-post');
    document.body.replaceChildren(cachedArticle101Node);
    handleInstantClickRestore();

    // After 1.8s, Visit 2 sends a fresh POST with /t/ruby as referrer (not Visit 1's /)
    jest.advanceTimersByTime(1800);
    const postCalls101 = pageViewCalls().filter(
      ([url, opts]) =>
        url === '/page_views' &&
        opts.method === 'POST' &&
        JSON.parse(opts.body).article_id === '101',
    );
    expect(postCalls101).toHaveLength(2);
    expect(JSON.parse(postCalls101[1][1].body).referrer).toBe('http://localhost/t/ruby');

    // After 15s, Visit 2 emits PATCH heartbeats again starting from a reset counter
    jest.advanceTimersByTime(15000);
    const totalPatchCount = pageViewCalls().filter(
      ([url, opts]) => url === '/page_views/101' && opts.method === 'PATCH',
    ).length;
    expect(totalPatchCount).toBe(visit1PatchCount + 1);
    expect(cachedArticle101Node.dataset.timeOnSiteCounter).toBe('1');
  });

  it('clears the tracked marker on non-2xx or rejected impression POSTs so restore retries, while preventing duplicate POSTs in flight', async () => {
    const flushPromises = async () => {
      await Promise.resolve();
      await Promise.resolve();
    };

    // 1. In-flight POST must keep the marker set so restore does not send a duplicate
    let resolveInFlight;
    global.fetch = jest.fn(
      () =>
        new Promise((resolve) => {
          resolveInFlight = resolve;
        }),
    );

    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    const cachedArticle101Node = document.getElementById('article-body');
    resetTrackingStateForTests({
      referrer: 'http://localhost/',
      url: 'http://localhost/author/first-post',
    });

    initializeBaseTracking();
    jest.advanceTimersByTime(1800);
    expect(cachedArticle101Node.dataset.pageViewTracked).toBe('true');

    // Navigate away and immediately restore while POST is still in flight
    window.history.replaceState({}, '', '/author/second-post');
    setDomForArticle(202);
    handleInstantClickChange(false);
    window.history.replaceState({}, '', '/author/first-post');
    document.body.replaceChildren(cachedArticle101Node);
    handleInstantClickRestore();
    jest.advanceTimersByTime(1800);

    expect(
      pageViewCalls().filter(
        ([url, opts]) => url === '/page_views' && opts.method === 'POST',
      ),
    ).toHaveLength(1);

    // 2. When that POST resolves with a non-2xx status, the marker clears so restore retries
    resolveInFlight({ ok: false, status: 500 });
    await flushPromises();
    expect(cachedArticle101Node.dataset.pageViewTracked).toBeUndefined();

    // Next attempt rejects with a network error, which also clears the marker cleanly
    global.fetch = jest.fn(() => Promise.reject(new Error('network error')));
    handleInstantClickRestore();
    jest.advanceTimersByTime(1800);
    await flushPromises();
    expect(cachedArticle101Node.dataset.pageViewTracked).toBeUndefined();
    expect(
      pageViewCalls().filter(
        ([url, opts]) => url === '/page_views' && opts.method === 'POST',
      ),
    ).toHaveLength(1);

    // 3. Subsequent restore succeeds and keeps the marker set
    global.fetch = jest.fn(() => Promise.resolve({ ok: true }));
    handleInstantClickRestore();
    jest.advanceTimersByTime(1800);
    await flushPromises();
    expect(cachedArticle101Node.dataset.pageViewTracked).toBe('true');
    expect(
      pageViewCalls().filter(
        ([url, opts]) => url === '/page_views' && opts.method === 'POST',
      ),
    ).toHaveLength(1);
  });

  it('does not let a stale failed POST from Visit 1 clear Visit 2 tracking state on a reused DOM node', async () => {
    const flushPromises = async () => {
      await Promise.resolve();
      await Promise.resolve();
    };

    let resolveVisit1Post;
    global.fetch = jest
      .fn()
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            resolveVisit1Post = resolve;
          }),
      )
      .mockImplementation(() => Promise.resolve({ ok: true }));

    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);
    const cachedArticle101Node = document.getElementById('article-body');
    resetTrackingStateForTests({
      referrer: 'http://localhost/',
      url: 'http://localhost/author/first-post',
    });

    // Visit 1 fires POST /page_views (still in flight)
    initializeBaseTracking();
    jest.advanceTimersByTime(1800);
    expect(cachedArticle101Node.dataset.pageViewTracked).toBe('true');

    // Navigate away and forward-revisit the same cached DOM node (Visit 2)
    window.history.replaceState({}, '', '/t/ruby');
    setDomForArticle(null);
    handleInstantClickChange(false);

    window.history.replaceState({}, '', '/author/first-post');
    document.body.replaceChildren(cachedArticle101Node);
    handleInstantClickChange(false);
    jest.advanceTimersByTime(1800);
    await flushPromises();
    expect(cachedArticle101Node.dataset.pageViewTracked).toBe('true');

    // Visit 1's stale POST fails late; Visit 2's marker must stay intact
    resolveVisit1Post({ ok: false, status: 500 });
    await flushPromises();
    expect(cachedArticle101Node.dataset.pageViewTracked).toBe('true');
  });

  it('preserves active read-time heartbeats across beforeunload so BFCache restores continue tracking', () => {
    const previousNodeEnv = process.env.NODE_ENV;
    const previousInstantClick = window.InstantClick;
    const onSpy = jest.fn();
    window.InstantClick = { on: onSpy };
    delete window._baseTrackingListenersRegistered;

    window.history.replaceState({}, '', '/author/first-post');
    setDomForArticle(101);

    let isolatedModule;
    try {
      process.env.NODE_ENV = 'production';
      jest.isolateModules(() => {
        isolatedModule = require('../packs/baseTracking');
      });

      expect(onSpy).toHaveBeenCalledWith('change', expect.any(Function));
      expect(onSpy).toHaveBeenCalledWith('restore', expect.any(Function));

      // 1.8s: initial POST /page_views fires and starts the 15s read-time interval
      jest.advanceTimersByTime(1800);
      expect(
        pageViewCalls().filter(
          ([url, opts]) => url === '/page_views' && opts.method === 'POST',
        ),
      ).toHaveLength(1);

      // Simulate browser firing beforeunload prior to placing the page into BFCache
      window.dispatchEvent(new Event('beforeunload'));

      // After BFCache restore, the browser resumes paused timers and PATCH heartbeats continue
      jest.advanceTimersByTime(15000);
      const patchCalls101 = pageViewCalls().filter(
        ([url, opts]) => url === '/page_views/101' && opts.method === 'PATCH',
      );
      expect(patchCalls101).toHaveLength(1);
    } finally {
      if (isolatedModule && isolatedModule.resetTrackingStateForTests) {
        isolatedModule.resetTrackingStateForTests();
      }
      process.env.NODE_ENV = previousNodeEnv;
      window.InstantClick = previousInstantClick;
      delete window._baseTrackingListenersRegistered;
    }
  });
});
