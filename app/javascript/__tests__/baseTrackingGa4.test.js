import {
  trackGoogleAnalytics4,
  fallbackActivityRecording,
  handleInstantClickChange,
  hasAnalyticsConsent,
  resetTrackingStateForTests,
} from '../packs/baseTracking';

describe('baseTracking GA4 and fallback Measurement Protocol', () => {
  let originalFetch;
  let originalUserAgent;
  let originalScreen;

  const setUserAgent = (ua) => {
    Object.defineProperty(window.navigator, 'userAgent', {
      value: ua,
      configurable: true,
    });
  };

  const setCsrfToken = (token) => {
    document
      .querySelectorAll('meta[name="csrf-token"]')
      .forEach((node) => node.remove());
    if (token) {
      const meta = document.createElement('meta');
      meta.setAttribute('name', 'csrf-token');
      meta.setAttribute('content', token);
      document.head.appendChild(meta);
    }
  };

  const setupDom = ({
    ga4Id = 'G-TYEM8Y3JN3',
    userContext = 'logged_out_only',
    platformContext = 'off',
    userStatus = 'logged-out',
    csrfToken = 'test-csrf-token',
  } = {}) => {
    document.head.replaceChildren();
    document.body.replaceChildren();
    Object.keys(document.body.dataset).forEach((key) => {
      delete document.body.dataset[key];
    });
    if (ga4Id) {
      document.body.dataset.ga4TrackingId = ga4Id;
    }
    document.body.dataset.cookieBannerUserContext = userContext;
    document.body.dataset.cookieBannerPlatformContext = platformContext;
    document.body.dataset.userStatus = userStatus;
    document.title = 'Trends - DEV Community';
    setCsrfToken(csrfToken);
  };

  beforeEach(() => {
    jest.useFakeTimers();
    originalFetch = global.fetch;
    originalUserAgent = window.navigator.userAgent;
    originalScreen = window.screen;
    global.fetch = jest.fn(() => Promise.resolve({}));
    global.isTouchDevice = () => false;
    window.localStorage.clear();
    delete window.google_tag_manager;
    delete window.gtag;
    delete window.dataLayer;
    Object.defineProperty(window, 'screen', {
      value: { width: 1440, height: 900, availWidth: 1440, availHeight: 875 },
      configurable: true,
    });
    setUserAgent(
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
    );
    setupDom();
    resetTrackingStateForTests({
      referrer: 'https://www.google.com/',
      url: 'http://localhost/',
    });
  });

  afterEach(() => {
    resetTrackingStateForTests();
    global.fetch = originalFetch;
    setUserAgent(originalUserAgent);
    Object.defineProperty(window, 'screen', {
      value: originalScreen,
      configurable: true,
    });
    delete global.isTouchDevice;
    jest.useRealTimers();
  });

  it('loads gtag.js once, orders consent default before config, and does not fire fallback when gtag loads', () => {
    trackGoogleAnalytics4();

    const scripts = document.head.querySelectorAll('script[src*="googletagmanager.com/gtag/js"]');
    expect(scripts).toHaveLength(1);

    window.google_tag_manager = {};
    jest.advanceTimersByTime(25);

    expect(window.dataLayer.map((args) => args[0])).toEqual([
      'consent',
      'js',
      'config',
    ]);
    expect(global.fetch).not.toHaveBeenCalled();

    // InstantClick navigation reuses loaded gtag without injecting another <script>
    handleInstantClickChange();
    expect(
      document.head.querySelectorAll('script[src*="googletagmanager.com/gtag/js"]'),
    ).toHaveLength(1);
    expect(window.dataLayer[window.dataLayer.length - 1][0]).toBe('config');
    expect(window.dataLayer[window.dataLayer.length - 1][2]).toEqual(
      expect.objectContaining({
        anonymize_ip: true,
        page_location: window.location.href,
        page_title: 'Trends - DEV Community',
      }),
    );
    expect(global.fetch).not.toHaveBeenCalled();
  });

  it('fires /fallback_activity_recorder once when gtag.js is blocked and sends GA4-ready fields', () => {
    trackGoogleAnalytics4();

    const script = document.head.querySelector('script[src*="googletagmanager.com/gtag/js"]');
    script.onerror();

    // Advancing past the polling timeout must not double-fire
    jest.advanceTimersByTime(5000);

    expect(global.fetch).toHaveBeenCalledTimes(1);
    const [url, options] = global.fetch.mock.calls[0];
    expect(url).toBe('/fallback_activity_recorder');
    expect(options.method).toBe('POST');
    expect(options.headers).toEqual(
      expect.objectContaining({
        'Content-Type': 'application/json',
        'X-CSRF-Token': 'test-csrf-token',
      }),
    );
    const parsedBody = JSON.parse(options.body);
    expect(parsedBody).toEqual(
      expect.objectContaining({
        document_title: 'Trends - DEV Community',
        document_path: window.location.href,
        referrer: 'https://www.google.com/',
        screen_resolution: '1440x900',
      }),
    );
    expect(parsedBody.viewport_size).toBeUndefined();
    expect(parsedBody.document_encoding).toBeUndefined();
  });

  it('waits for asynchronously injected csrf-token before posting fallback', () => {
    setupDom({ csrfToken: null });
    resetTrackingStateForTests({ referrer: 'https://www.google.com/' });

    trackGoogleAnalytics4();
    document.head.querySelector('script').onerror();
    expect(global.fetch).not.toHaveBeenCalled();

    jest.advanceTimersByTime(100);
    setCsrfToken('async-csrf-token');
    jest.advanceTimersByTime(50);

    expect(global.fetch).toHaveBeenCalledTimes(1);
    expect(global.fetch.mock.calls[0][1].headers['X-CSRF-Token']).toBe(
      'async-csrf-token',
    );
  });

  it('fires fallback immediately on InstantClick transitions after initial GA4 load failure', () => {
    trackGoogleAnalytics4();
    document.head.querySelector('script').onerror();
    expect(global.fetch).toHaveBeenCalledTimes(1);

    handleInstantClickChange();

    expect(
      document.head.querySelectorAll('script[src*="googletagmanager.com/gtag/js"]'),
    ).toHaveLength(1);
    expect(global.fetch).toHaveBeenCalledTimes(2);
  });

  it('suppresses fallback for bot user agents', () => {
    setUserAgent('Mozilla/5.0 (compatible; Bytespider; spider-feedback@bytedance.com)');

    fallbackActivityRecording();

    expect(global.fetch).not.toHaveBeenCalled();
  });

  describe('consent rules for server-side GA4 fallback', () => {
    it('allows fallback when cookie banner is off and visitor did not dismiss', () => {
      setupDom({ platformContext: 'off', userContext: 'logged_out_only' });
      expect(hasAnalyticsConsent()).toBe(true);

      fallbackActivityRecording();
      expect(global.fetch).toHaveBeenCalledTimes(1);
    });

    it('skips fallback when visitor dismissed cookies even if banner is off', () => {
      setupDom({ platformContext: 'off', userContext: 'logged_out_only' });
      window.localStorage.setItem('cookie_status', 'dismissed');
      expect(hasAnalyticsConsent()).toBe(false);

      fallbackActivityRecording();
      expect(global.fetch).not.toHaveBeenCalled();
    });

    it('skips fallback when cookie banner is active and visitor has not accepted', () => {
      setupDom({ platformContext: 'all', userContext: 'all' });
      expect(hasAnalyticsConsent()).toBe(false);

      fallbackActivityRecording();
      expect(global.fetch).not.toHaveBeenCalled();
    });

    it('allows fallback when cookie banner is active and visitor accepted cookies', () => {
      setupDom({ platformContext: 'all', userContext: 'all' });
      window.localStorage.setItem('cookie_status', 'allowed');
      expect(hasAnalyticsConsent()).toBe(true);

      fallbackActivityRecording();
      expect(global.fetch).toHaveBeenCalledTimes(1);
    });
  });
});
