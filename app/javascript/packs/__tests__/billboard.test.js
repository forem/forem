import { getBillboard, cleanupStaleLiveStreamIntervals } from '../billboard';
import { setupBillboardInteractivity, ensurePersistentMinimizedBillboardContainer } from '../../utilities/billboardInteractivity';
import {
  observeBillboards,
  executeBBScripts,
  initializeBillboardVisibility,
} from '../billboardAfterRenderActions';

jest.mock('../../utilities/billboardInteractivity', () => ({
  setupBillboardInteractivity: jest.fn(),
  ensurePersistentMinimizedBillboardContainer: jest.fn(),
}));

jest.mock('../billboardAfterRenderActions', () => ({
  observeBillboards: jest.fn(),
  executeBBScripts: jest.fn(),
  initializeBillboardVisibility: jest.fn(),
  implementSpecialBehavior: jest.fn(),
}));

describe('billboard.js - internal navigation behavior', () => {
  let mockFetch;
  let originalFetch;
  let originalHoneybadger;

  beforeEach(() => {
    // Reset mocks
    jest.clearAllMocks();
    
    // Set up dummy elements and environment variables
    document.body.innerHTML = '';
    originalHoneybadger = global.Honeybadger;
    global.Honeybadger = { notify: jest.fn() };
    
    // Mock window.fetch
    originalFetch = global.fetch;
    mockFetch = jest.fn();
    global.fetch = mockFetch;
  });

  afterEach(() => {
    global.fetch = originalFetch;
    global.Honeybadger = originalHoneybadger;
  });

  it('renders billboard normally when isInternalNav is false', async () => {
    // Setup DOM
    document.body.innerHTML = `
      <div id="page-content-inner" data-internal-nav="false"></div>
      <div class="js-billboard-container" data-async-url="/billboards/post_fixed_bottom"></div>
    `;

    mockFetch.mockResolvedValue({
      text: () => Promise.resolve(`
        <div class="js-billboard" data-special="standard" data-dismissal-sku="TEST_SKU">
          <div class="content">Normal Billboard Content</div>
        </div>
      `),
    });

    const element = document.querySelector('.js-billboard-container');
    await getBillboard();

    // Verify it fetched the billboard
    expect(mockFetch).toHaveBeenCalledWith('/billboards/post_fixed_bottom');
    
    // Verify it was appended to the container
    expect(element.innerHTML).toContain('Normal Billboard Content');
    expect(element.style.display).not.toBe('none');
    expect(setupBillboardInteractivity).toHaveBeenCalled();
  });

  it('applies the sponsor visibility setting to a billboard loaded after page init', async () => {
    document.body.innerHTML = `
      <div id="page-content-inner" data-internal-nav="false"></div>
      <div class="js-billboard-container" data-async-url="/billboards/post_sidebar"></div>
    `;

    mockFetch.mockResolvedValue({
      text: () => Promise.resolve(`
        <div class="js-billboard" data-display-unit data-type-of="partner">Sponsored</div>
      `),
    });

    const element = document.querySelector('.js-billboard-container');
    await getBillboard();

    expect(initializeBillboardVisibility).toHaveBeenCalledWith(element);
  });

  describe('article sidebar priority', () => {
    let resize;
    const originalResizeObserver = window.ResizeObserver;
    const recommendation =
      '<details class="rel-card-frame" data-related-organization open><summary>Related organization</summary><div class="rel-card"><a href="/vultr">Vultr</a></div></details>';
    const sponsor =
      '<div data-display-unit data-type-of="partner">Google Cloud</div>';

    beforeEach(() => {
      window.ResizeObserver = jest.fn((callback) => {
        resize = callback;
        return { observe: jest.fn(), disconnect: jest.fn() };
      });
      jest
        .spyOn(HTMLElement.prototype, 'offsetHeight', 'get')
        .mockImplementation(function height() {
          return this.matches('.hidden, [data-placement-hidden="true"]') ||
            this.style.display === 'none' ||
            !this.textContent
            ? 0
            : 200;
        });
      document.body.innerHTML = `
        <aside class="crayons-layout__sidebar-right">
          <div id="article-show-primary-sticky-nav">
            <div class="author">Author</div>
            <div class="sidebar-bb sidebar-bb--related" data-async-url="/related_card/1"></div>
            <div class="trending">Trending</div>
          </div>
          <div class="js-bb-shuffle-group" style="--supports-related-card: 1">
            <div class="sidebar-bb" data-async-url="/bb/post_sidebar"></div>
            <div class="sidebar-bb" data-async-url="/bb/post_sidebar_secondary"></div>
          </div>
        </aside>`;
    });

    afterEach(() => {
      window.ResizeObserver = originalResizeObserver;
      jest.restoreAllMocks();
    });

    const order = () =>
      [
        ...document.querySelectorAll(
          '.author, .trending, .rel-card, [data-display-unit]',
        ),
      ]
        .map((element) => element.textContent)
        .filter(Boolean)
        .join(' ');

    function mockSidebar(card, ad, placement = '/bb/post_sidebar') {
      const responses = { '/related_card/1': card, [placement]: ad };
      mockFetch.mockImplementation(async (url) => ({
        text: async () => responses[url] || '',
      }));
    }

    async function renderSidebar(card, ad, placement) {
      mockSidebar(card, ad, placement);
      await getBillboard();
      resize();
    }

    it('reveals the organization in its final position without waiting for unrelated requests', async () => {
      document.body.insertAdjacentHTML(
        'beforeend',
        '<div class="below-post-bb" data-async-url="/other"></div>',
      );
      let fill;
      let finish;
      const responses = {
        '/related_card/1': recommendation,
        '/bb/post_sidebar_secondary': new Promise((resolve) => { fill = resolve; }),
        '/other': new Promise((resolve) => { finish = resolve; }),
      };
      mockFetch.mockImplementation(async (url) => ({
        text: async () => responses[url] || '',
      }));
      const loading = getBillboard();
      await new Promise((resolve) => setTimeout(resolve, 0));
      const related = document.querySelector('.sidebar-bb--related');
      expect(related.hidden).toBe(true);
      fill(sponsor);
      await new Promise((resolve) => setTimeout(resolve, 0));
      expect(related.hidden).toBe(false);
      expect(order()).toBe('Author Trending Google Cloud Vultr');
      expect(related.querySelector('details').open).toBe(false);
      finish('');
      await loading;
    });

    it('bounds the wait for an empty partner and still responds to a later fill', async () => {
      jest.useFakeTimers();
      try {
        await renderSidebar(recommendation, '<div data-display-unit data-type-of="partner"></div>');
        const related = document.querySelector('.sidebar-bb--related');
        expect(related.hidden).toBe(true);
        jest.advanceTimersByTime(2500);
        expect(related.hidden).toBe(false);
        expect(related.querySelector('details').open).toBe(true);
        document.querySelector('[data-display-unit]').textContent = 'Paid';
        resize();
        expect(order()).toBe('Author Trending Paid Vultr');
      } finally {
        jest.useRealTimers();
      }
    });

    it('keeps the card expanded under the author with cached styles that hide non-ads in the group', async () => {
      document.querySelector('.js-bb-shuffle-group').removeAttribute('style');
      resize = undefined;
      mockSidebar(recommendation, sponsor);
      await getBillboard();
      resize?.();
      expect(order()).toBe('Author Vultr Trending Google Cloud');
      expect(document.querySelector('details').open).toBe(true);
    });

    it.each(['/bb/post_sidebar', '/bb/post_sidebar_secondary'])(
      'places an automatic organization after a paid ad in %s',
      async (placement) => {
        await renderSidebar(recommendation, sponsor, placement);

        expect(order()).toBe('Author Trending Google Cloud Vultr');
        expect(document.querySelector('details').open).toBe(false);
        expect(mockFetch).toHaveBeenCalledTimes(3);
      },
    );

    it('keeps a recommendation expanded when the reader opens it and the ad resizes', async () => {
      await renderSidebar(recommendation, sponsor);
      const details = document.querySelector('details');
      expect(details.open).toBe(false);
      details.querySelector('summary').click();
      resize();
      expect(details.open).toBe(true);
    });

    it.each([true, false])('keeps a reader-selected open state of %s when the ad fills late', async (open) => {
      await renderSidebar(
        recommendation,
        '<div data-display-unit data-type-of="partner" class="hidden">Paid</div>',
      );
      const summary = document.querySelector('summary');
      summary.click();
      if (open) summary.click();
      else summary.focus();

      const ad = document.querySelector('[data-display-unit]');
      ad.classList.remove('hidden');
      resize();
      expect(document.querySelector('details').open).toBe(open);

      ad.classList.add('hidden');
      resize();
      expect(document.querySelector('details').open).toBe(open);
    });

    it('preserves focus inside the recommendation on late fill and dismissal without moveBefore', async () => {
      await renderSidebar(
        recommendation,
        '<div data-display-unit data-type-of="partner" class="hidden">Paid</div>',
      );
      const ad = document.querySelector('[data-display-unit]');
      const link = document.querySelector('.rel-card a');
      link.focus();
      ad.classList.remove('hidden');
      resize();
      expect(order()).toBe('Author Trending Paid Vultr');
      expect(document.activeElement).toBe(link);
      expect(document.querySelector('details').open).toBe(true);

      ad.classList.add('hidden');
      resize();
      expect(document.activeElement).toBe(link);
    });

    it('reacts to a placement being revealed or dismissed without moving the ad', async () => {
      await renderSidebar(
        recommendation,
        '<div data-display-unit data-type-of="external" data-placement-hidden="true">Paid</div>',
      );
      const ad = document.querySelector('[data-display-unit]');
      const slot = ad.parentElement;
      expect(order()).toBe('Author Vultr Trending Paid');
      expect(document.querySelector('details').open).toBe(true);

      ad.dataset.placementHidden = 'false';
      resize();
      expect(order()).toBe('Author Trending Paid Vultr');
      expect(document.querySelector('details').open).toBe(false);
      expect(ad.parentElement).toBe(slot);

      ad.style.display = 'none';
      resize();
      expect(order()).toBe('Author Vultr Trending Paid');
      expect(document.querySelector('details').open).toBe(true);
    });

    it.each([
      [recommendation, '', 'Author Vultr Trending'],
      [
        recommendation,
        '<div data-display-unit data-type-of="partner"></div>',
        'Author Vultr Trending',
      ],
      [
        recommendation,
        '<div data-display-unit data-type-of="community">News</div>',
        'Author Vultr Trending News',
      ],
      [
        recommendation,
        '<div data-display-unit data-type-of="partner" class="hidden">Paid</div>',
        'Author Vultr Trending Paid',
      ],
      [
        '<div class="rel-card-frame"><div class="rel-card">Event</div></div>',
        sponsor,
        'Author Event Trending Google Cloud',
      ],
      [
        '<div data-display-unit data-type-of="partner">Custom</div>',
        sponsor,
        'Author Custom Trending Google Cloud',
      ],
    ])(
      'leaves the related slot in place for %s and %s',
      async (card, ad, expected) => {
        await renderSidebar(card, ad);
        expect(order()).toBe(expected);
      },
    );
  });

  it('shows minimized version and hides main container when isInternalNav is true and billboard is persistent', async () => {
    // Setup DOM
    document.body.innerHTML = `
      <div id="page-content-inner" data-internal-nav="true"></div>
      <div id="persistent-minimized-billboard-container" class="hidden"></div>
      <div class="js-billboard-container" data-async-url="/billboards/post_fixed_bottom"></div>
    `;

    const mockContainer = document.getElementById('persistent-minimized-billboard-container');
    ensurePersistentMinimizedBillboardContainer.mockReturnValue(mockContainer);

    mockFetch.mockResolvedValue({
      text: () => Promise.resolve(`
        <div class="js-billboard" data-special="persistent" data-dismissal-sku="PERSISTENT_TEST_SKU">
          <template class="js-minimized-template">
            <div class="minimized-content">Minimized text!</div>
          </template>
        </div>
      `),
    });

    const element = document.querySelector('.js-billboard-container');
    await getBillboard();

    // Verify it fetched the billboard
    expect(mockFetch).toHaveBeenCalledWith('/billboards/post_fixed_bottom');

    // Verify minimized container was populated and shown
    expect(mockContainer.innerHTML).toContain('Minimized text!');
    expect(mockContainer.classList.contains('hidden')).toBe(false);

    // Verify main container is cleared and hidden
    expect(element.style.display).toBe('none');
    expect(element.innerHTML).toBe('');

    // Verify appropriate rendering callbacks
    expect(executeBBScripts).toHaveBeenCalledWith(mockContainer);
    expect(observeBillboards).toHaveBeenCalled();
    expect(setupBillboardInteractivity).toHaveBeenCalled();
  });

  it('ignores a persistent billboard response after its page is replaced', async () => {
    document.body.innerHTML = `
      <div id="page-content-inner" data-internal-nav="true">
        <div class="js-billboard-container" data-async-url="/billboards/post_fixed_bottom"></div>
      </div>
    `;

    let resolveFetch;
    mockFetch.mockReturnValueOnce(new Promise((resolve) => {
      resolveFetch = resolve;
    }));

    const loading = getBillboard();
    document.body.innerHTML = '<div id="page-content-inner" data-internal-nav="true"></div>';
    resolveFetch({
      text: async () => `
        <div class="js-billboard" data-special="persistent">
          <template class="js-minimized-template">Minimized text</template>
        </div>
      `,
    });
    await loading;

    expect(ensurePersistentMinimizedBillboardContainer).not.toHaveBeenCalled();
    expect(executeBBScripts).not.toHaveBeenCalled();
  });

  it('hides main container and does not show minimized when isInternalNav is true and billboard is NOT persistent', async () => {
    // Setup DOM
    document.body.innerHTML = `
      <div id="page-content-inner" data-internal-nav="true"></div>
      <div id="persistent-minimized-billboard-container" class="hidden"></div>
      <div class="js-billboard-container" data-async-url="/billboards/post_fixed_bottom"></div>
    `;

    const mockContainer = document.getElementById('persistent-minimized-billboard-container');

    mockFetch.mockResolvedValue({
      text: () => Promise.resolve(`
        <div class="js-billboard" data-special="standard" data-dismissal-sku="TEST_SKU">
          <div class="content">Normal Billboard Content</div>
        </div>
      `),
    });

    const element = document.querySelector('.js-billboard-container');
    await getBillboard();

    // Verify it fetched the billboard
    expect(mockFetch).toHaveBeenCalledWith('/billboards/post_fixed_bottom');

    // Verify minimized container was NOT populated
    expect(mockContainer.innerHTML).toBe('');
    expect(mockContainer.classList.contains('hidden')).toBe(true);

    // Verify main container is cleared and hidden
    expect(element.style.display).toBe('none');
    expect(element.innerHTML).toBe('');

    // Verify helper callbacks were not called for the minimized container
    expect(executeBBScripts).not.toHaveBeenCalledWith(mockContainer);
  });

  describe('embedded browser context suppression for post_fixed_bottom', () => {
    let originalUserAgent;
    let originalUserAgentData;

    beforeEach(() => {
      originalUserAgent = window.navigator.userAgent;
      originalUserAgentData = window.navigator.userAgentData;
    });

    afterEach(() => {
      Object.defineProperty(window.navigator, 'userAgent', {
        value: originalUserAgent,
        configurable: true,
      });
      Object.defineProperty(window.navigator, 'userAgentData', {
        value: originalUserAgentData,
        configurable: true,
      });
    });

    it.each([
      ['Forem mobile app', 'ForemWebView/1'],
      [
        'Cursor built-in browser',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Cursor/0.49.6 Chrome/132.0.0.0 Electron/34.3.4 Safari/537.36',
      ],
      [
        'VS Code Integrated Browser',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Code/1.109.5 Chrome/134.0.0.0 Electron/35.1.2 Safari/537.36',
      ],
      [
        'Antigravity webview',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Antigravity/2.0.0 Chrome/136.0.0.0 Electron/36.0.0 Safari/537.36',
      ],
      [
        'Claude Desktop preview',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Claude/1.2.0 Chrome/134.0.0.0 Electron/35.0.0 Safari/537.36',
      ],
      [
        'Codex Desktop preview',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Codex/1.0.0 Chrome/135.0.0.0 Electron/35.1.0 Safari/537.36',
      ],
      [
        'macOS native WKWebView wrapper',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)',
      ],
    ])(
      'skips fetching post_fixed_bottom in %s while still loading other placements',
      async (_label, ua) => {
        Object.defineProperty(window.navigator, 'userAgent', {
          value: ua,
          configurable: true,
        });

        document.body.innerHTML = `
          <div id="page-content-inner" data-internal-nav="false"></div>
          <div class="js-billboard-container" data-async-url="/billboards/post_fixed_bottom"></div>
          <div class="js-billboard-container" data-async-url="/billboards/post_sidebar"></div>
        `;

        mockFetch.mockResolvedValue({
          text: () =>
            Promise.resolve(
              '<div class="js-billboard"><div class="content">Sidebar Ad</div></div>',
            ),
        });

        await getBillboard();

        expect(mockFetch).not.toHaveBeenCalledWith('/billboards/post_fixed_bottom');
        expect(mockFetch).toHaveBeenCalledWith('/billboards/post_sidebar');
      },
    );
  });

  describe('cleanupStaleLiveStreamIntervals', () => {
    it('preserves intervals for overlays still present in the DOM and clears intervals for detached overlays', () => {
      document.body.innerHTML = '<div id="overlay-feed-42"></div>';
      const activeInterval = setInterval(() => {}, 10000);
      const staleInterval = setInterval(() => {}, 10000);

      window.liveStreamIntervals = {
        42: activeInterval,
        99: staleInterval,
      };

      cleanupStaleLiveStreamIntervals();

      expect(window.liveStreamIntervals['42']).toBe(activeInterval);
      expect(window.liveStreamIntervals['99']).toBeUndefined();

      clearInterval(activeInterval);
      clearInterval(staleInterval);
    });
  });
});
