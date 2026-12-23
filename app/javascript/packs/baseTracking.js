/*eslint-disable prefer-rest-params*/
/* global isTouchDevice */
import { isBotUserAgent } from '@utilities/isBot';

const GA4_WAIT_INTERVAL_MS = 25;
const GA4_MAX_WAIT_TICKS = 85;
const CSRF_WAIT_INTERVAL_MS = 50;
const CSRF_MAX_WAIT_TICKS = 100;

let currentReferrer = document.referrer;
let currentUrl = window.location.href;
let ga4ScriptInjected = false;
let ga4Configured = false;
let ga4LoadFailed = false;
let activeGa4Interval = null;
let activeFallbackCsrfInterval = null;
let activeImpressionTimeout = null;
let activeTimeOnSiteInterval = null;
let pageViewAttemptCounter = 0;
let latestTrackingAttemptByElement = new WeakMap();

function getCookieStatus() {
  try {
    return localStorage.getItem('cookie_status');
  } catch (_error) {
    return null;
  }
}

export function hasAnalyticsConsent() {
  const cookieStatus = getCookieStatus();
  if (cookieStatus === 'dismissed') {
    return false;
  }
  if (cookieStatus === 'allowed') {
    return true;
  }
  return !shouldShowCookieBanner();
}

function ensureGtag() {
  window.dataLayer = window.dataLayer || [];
  window.gtag =
    window.gtag ||
    function gtag() {
      window.dataLayer.push(arguments);
    };
  return window.gtag;
}

function clearPendingGa4Timers() {
  if (activeGa4Interval !== null) {
    clearInterval(activeGa4Interval);
    activeGa4Interval = null;
  }
  if (activeFallbackCsrfInterval !== null) {
    clearInterval(activeFallbackCsrfInterval);
    activeFallbackCsrfInterval = null;
  }
}

function minimizeInternalReferrer(url) {
  if (!url) {
    return '';
  }

  try {
    const parsed = new URL(url, window.location.origin);
    return `${parsed.origin}${parsed.pathname}`;
  } catch (_error) {
    return '';
  }
}

function clearPendingImpressionTimers() {
  if (activeImpressionTimeout !== null) {
    clearTimeout(activeImpressionTimeout);
    activeImpressionTimeout = null;
  }
  if (activeTimeOnSiteInterval !== null) {
    clearInterval(activeTimeOnSiteInterval);
    activeTimeOnSiteInterval = null;
  }
}

function getArticleElement() {
  return (
    document.getElementById('article-body') ||
    document.getElementById('comment-article-indicator')
  );
}

function getViewableTrackingElement() {
  const pageContentInner = document.getElementById('page-content-inner');
  if (
    pageContentInner &&
    pageContentInner.dataset.viewableType &&
    pageContentInner.dataset.viewableId
  ) {
    return pageContentInner;
  }
  return null;
}

function resetTrackingElementVisitState() {
  const articleElement = getArticleElement();
  const viewableElement = getViewableTrackingElement();
  [articleElement, viewableElement].forEach((element) => {
    if (!element) {
      return;
    }
    delete element.dataset.pageViewTracked;
    delete element.dataset.pageViewReferrer;
    delete element.dataset.timeOnSiteCounter;
    latestTrackingAttemptByElement.delete(element);
  });
}

function startTimeOnSiteInterval(articleId, csrfToken) {
  if (!articleId || !csrfToken || !checkUserLoggedIn()) {
    return;
  }

  const initialArticleElement = getArticleElement();
  let timeOnSiteCounter =
    Number(
      initialArticleElement && initialArticleElement.dataset.timeOnSiteCounter,
    ) || 0;
  if (timeOnSiteCounter > 118) {
    return;
  }

  if (activeTimeOnSiteInterval !== null) {
    clearInterval(activeTimeOnSiteInterval);
    activeTimeOnSiteInterval = null;
  }

  activeTimeOnSiteInterval = setInterval(() => {
    timeOnSiteCounter += 1;
    const currentArticleElement = getArticleElement();
    if (currentArticleElement && checkUserLoggedIn()) {
      const currentArticleId = currentArticleElement.dataset.articleId;
      if (currentArticleId && currentArticleId === articleId) {
        currentArticleElement.dataset.timeOnSiteCounter =
          String(timeOnSiteCounter);
        trackFifteenSecondsOnPage(currentArticleId, csrfToken);
      } else {
        clearPendingImpressionTimers();
      }
    } else {
      clearPendingImpressionTimers();
    }
    if (timeOnSiteCounter > 118) {
      clearPendingImpressionTimers();
    }
  }, 15000);
}

export function initializeBaseTracking() {
  showCookieConsentBanner();
  trackGoogleAnalytics4();
  trackCustomImpressions();
  trackEmailClicks();
}

function configureGa4(ga4MeasurementCode) {
  const gtag = ensureGtag();
  if (!ga4Configured) {
    const consent = getCookieStatus() === 'allowed' ? 'granted' : 'denied';
    gtag('consent', 'default', {
      ad_storage: consent,
      analytics_storage: consent,
    });
    gtag('js', new Date());
    gtag('config', ga4MeasurementCode, { anonymize_ip: true });
    ga4Configured = true;
  } else {
    gtag('config', ga4MeasurementCode, {
      anonymize_ip: true,
      page_location: window.location.href,
      page_title: document.title,
      page_referrer: currentReferrer,
    });
  }
}

export function trackGoogleAnalytics4() {
  clearPendingGa4Timers();

  const ga4MeasurementCode = document.body.dataset.ga4TrackingId;
  if (!ga4MeasurementCode) {
    return;
  }

  ga4eventListening();

  if (window.google_tag_manager) {
    configureGa4(ga4MeasurementCode);
    return;
  }

  if (ga4LoadFailed) {
    fallbackActivityRecording();
    return;
  }

  let wait = 0;
  let fallbackTriggered = false;
  const triggerFallback = () => {
    if (fallbackTriggered || ga4LoadFailed || ga4Configured) {
      return;
    }
    fallbackTriggered = true;
    ga4LoadFailed = true;
    if (activeGa4Interval !== null) {
      clearInterval(activeGa4Interval);
      activeGa4Interval = null;
    }
    fallbackActivityRecording();
  };

  if (!ga4ScriptInjected) {
    ga4ScriptInjected = true;
    const script = document.createElement('script');
    script.src = `//www.googletagmanager.com/gtag/js?id=${ga4MeasurementCode}`;
    script.async = true;
    script.onerror = triggerFallback;
    document.head.appendChild(script);
  }

  activeGa4Interval = setInterval(() => {
    wait += 1;
    if (window.google_tag_manager) {
      clearInterval(activeGa4Interval);
      activeGa4Interval = null;
      configureGa4(ga4MeasurementCode);
      return;
    }
    if (wait > GA4_MAX_WAIT_TICKS) {
      triggerFallback();
    }
  }, GA4_WAIT_INTERVAL_MS);
}

function sendFallbackRequest(dataBody, csrfToken) {
  window.fetch('/fallback_activity_recorder', {
    method: 'POST',
    headers: {
      Accept: 'application/json',
      'Content-Type': 'application/json',
      'X-CSRF-Token': csrfToken,
    },
    body: JSON.stringify(dataBody),
    credentials: 'same-origin',
  });
}

export function fallbackActivityRecording() {
  if (isBotUserAgent(navigator.userAgent) || !hasAnalyticsConsent()) {
    return;
  }

  const screenW = window.screen && (window.screen.width || window.screen.availWidth);
  const screenH = window.screen && (window.screen.height || window.screen.availHeight);
  const dataBody = {
    path: location.pathname + location.search,
    user_language: navigator.language,
    referrer: currentReferrer,
    user_agent: navigator.userAgent,
    document_title: document.title,
    document_path: window.location.href,
  };
  if (screenW && screenH) {
    dataBody.screen_resolution = `${screenW}x${screenH}`;
  }

  const tokenMeta = document.querySelector("meta[name='csrf-token']");
  if (tokenMeta && tokenMeta.getAttribute('content')) {
    sendFallbackRequest(dataBody, tokenMeta.getAttribute('content'));
    return;
  }

  let csrfWait = 0;
  activeFallbackCsrfInterval = setInterval(() => {
    csrfWait += 1;
    const asyncTokenMeta = document.querySelector("meta[name='csrf-token']");
    if (asyncTokenMeta && asyncTokenMeta.getAttribute('content')) {
      clearInterval(activeFallbackCsrfInterval);
      activeFallbackCsrfInterval = null;
      sendFallbackRequest(dataBody, asyncTokenMeta.getAttribute('content'));
      return;
    }
    if (csrfWait >= CSRF_MAX_WAIT_TICKS) {
      clearInterval(activeFallbackCsrfInterval);
      activeFallbackCsrfInterval = null;
    }
  }, CSRF_WAIT_INTERVAL_MS);
}

function ga4eventListening() {
  const registerNowButt = document.getElementById('cta-comment-register-now-link');
  if (registerNowButt) {
    registerNowButt.onclick = function onRegisterNowClick() {
      if (typeof window.gtag === 'function') {
        window.gtag('event', 'register-now-click');
      }
    };
  }
}

function checkUserLoggedIn() {
  const {body} = document;
  if (!body) {
    return false;
  }

  return body.getAttribute('data-user-status') === 'logged-in';
}

function trackCustomImpressions() {
  clearPendingImpressionTimers();

  const initialArticleElement = getArticleElement();
  const initialArticleId = initialArticleElement
    ? initialArticleElement.dataset.articleId
    : null;
  const initialTrackingElement =
    (initialArticleId && initialArticleElement) || getViewableTrackingElement();
  if (
    initialTrackingElement &&
    initialTrackingElement.dataset.pageViewReferrer === undefined
  ) {
    initialTrackingElement.dataset.pageViewReferrer = currentReferrer;
  }

  activeImpressionTimeout = setTimeout(() => {
    activeImpressionTimeout = null;
    const tokenMeta = document.querySelector("meta[name='csrf-token']");
    const csrfToken = tokenMeta && tokenMeta.getAttribute('content');
    const isBot = isBotUserAgent(navigator.userAgent);
    // eslint-disable-next-line no-unused-vars
    const windowBigEnough = window.innerWidth > 1023;

    // page view
    if (csrfToken && !isBot) {
      const ArticleElement = getArticleElement();
      const articleId = ArticleElement
        ? ArticleElement.dataset.articleId
        : null;
      const pageContentInner = getViewableTrackingElement();
      const viewableType = pageContentInner
        ? pageContentInner.dataset.viewableType
        : null;
      const viewableId = pageContentInner
        ? pageContentInner.dataset.viewableId
        : null;

      if (!articleId && !(viewableType && viewableId)) {
        return;
      }

      const trackingElement = (articleId && ArticleElement) || pageContentInner;
      let trackingAttemptId = null;
      if (trackingElement) {
        pageViewAttemptCounter += 1;
        trackingAttemptId = pageViewAttemptCounter;
        trackingElement.dataset.pageViewTracked = 'true';
        latestTrackingAttemptByElement.set(trackingElement, trackingAttemptId);
      }

      // See https://github.com/forem/forem/blob/main/app/controllers/page_views_controller.rb
      //
      // If you change the 10, you should look at the PageViewsController as well.
      const randomNumber = Math.floor(Math.random() * 10); // 1 in 10; Only track 1 in 10 impressions
      if (!checkUserLoggedIn() && randomNumber !== 1) {
        return;
      }

      const pageViewReferrer =
        trackingElement && trackingElement.dataset.pageViewReferrer !== undefined
          ? trackingElement.dataset.pageViewReferrer
          : currentReferrer;

      const dataBody = {
        article_id: articleId,
        referrer: pageViewReferrer,
        user_agent: navigator.userAgent,
      };
      if (viewableType && viewableId) {
        dataBody.viewable_type = viewableType;
        dataBody.viewable_id = viewableId;
      }

      const clearFailedTrackingMarker = () => {
        if (
          trackingElement &&
          latestTrackingAttemptByElement.get(trackingElement) ===
            trackingAttemptId
        ) {
          delete trackingElement.dataset.pageViewTracked;
          latestTrackingAttemptByElement.delete(trackingElement);
        }
      };

      const request = trackPageView(dataBody, csrfToken);
      if (request && typeof request.then === 'function') {
        request
          .then((response) => {
            if (response && response.ok === false) {
              clearFailedTrackingMarker();
            }
          })
          .catch(() => {
            clearFailedTrackingMarker();
          });
      }

      if (articleId) {
        startTimeOnSiteInterval(articleId, csrfToken);
      }
    }
  }, 1800);
}

function trackEmailClicks() {
  const urlParams = new URLSearchParams(window.location.search);

    if (urlParams.get('ahoy_click') === 'true' && urlParams.get('t') && urlParams.get('s') && urlParams.get('u')){
      const dataBody = {
        t: urlParams.get('t'),
        c: urlParams.get('c'),
        u: decodeURIComponent(urlParams.get('u')),
        s: urlParams.get('s'),
        bb: urlParams.get('bb'),
      };
      window.fetch('/ahoy/email_clicks', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(dataBody),
        credentials: 'same-origin'
      });
      // Remove t,c,u,s params and ahoy_click param from url without modifying the history
      urlParams.delete('t');
      urlParams.delete('c');
      urlParams.delete('u');
      urlParams.delete('s');
      urlParams.delete('ahoy_click');
      urlParams.delete('bb');
      const newUrl = `${window.location.pathname  }?${  urlParams.toString()}`;
      window.history.replaceState({}, null, newUrl);
    }
}

function showCookieConsentBanner() {
  // if current url includes ?cookietest=true
  if (shouldShowCookieBanner()) {
    // show modal with cookie consent
    const cookieDiv = document.getElementById('cookie-consent');

    if (cookieDiv && localStorage.getItem('cookie_status') !== 'allowed' && localStorage.getItem('cookie_status') !== 'dismissed') {
      cookieDiv.innerHTML = `
        <div class="cookie-consent-modal">
          <div class="cookie-consent-modal__content">
            <p>
              <strong>Some content on our site requires cookies for personalization.</strong>
            </p>
            <p>
              Read our full <a href="/privacy">privacy policy</a> to learn more.
            </p>
            <div class="cookie-consent-modal__actions">
              <button class="c-btn c-btn--secondary" id="cookie-dismiss">
                Dismiss
              </button>
              <button class="c-btn c-btn--primary" id="cookie-accept">
                Accept Cookies
              </button>
            </div
          </div>
        </div>
      `;

      document.getElementById('cookie-accept').onclick = (() => {
        localStorage.setItem('cookie_status', 'allowed');
        cookieDiv.style.display = 'none';
        if (window.gtag) {
          window.gtag('consent', 'update', {
            ad_storage: 'granted',
            analytics_storage: 'granted',
          });
        } else if (ga4LoadFailed) {
          fallbackActivityRecording();
        }
      });

      document.getElementById('cookie-dismiss').onclick = (() => {
        localStorage.setItem('cookie_status', 'dismissed');
        cookieDiv.style.display = 'none';
      });
    }
  }
}

function shouldShowCookieBanner() {
  const { userStatus, cookieBannerUserContext, cookieBannerPlatformContext } = document.body.dataset;
  function determineActualPlatformContext() {
    if (navigator.userAgent.includes('DEV-Native')) {
      return 'mobile_app';
    } else if (typeof isTouchDevice === 'function' && isTouchDevice()) {
      return 'mobile_web';
    }
    return 'desktop_web';
  }

  // Determine the actual platform context
  const actualPlatformContext = determineActualPlatformContext();

  // Check if either user or platform context is set to 'off'
  if (cookieBannerUserContext === 'off' || cookieBannerPlatformContext === 'off') {
    return false;
  }

  // Check based on user status
  const showForUserContext = (userStatus === 'logged-in' && cookieBannerUserContext === 'all') ||
                             (userStatus !== 'logged-in' && cookieBannerUserContext !== 'off');

  // Check based on platform context
  const showForPlatformContext = (cookieBannerPlatformContext === 'all') ||
                                 (cookieBannerPlatformContext === 'all_web' && ['desktop_web', 'mobile_web'].includes(actualPlatformContext)) ||
                                 (cookieBannerPlatformContext === actualPlatformContext);

  // Return true if both user context and platform context conditions are met
  return showForUserContext && showForPlatformContext;
}

function trackPageView(dataBody, csrfToken) {
  return window.fetch('/page_views', {
    method: 'POST',
    headers: {
      'X-CSRF-Token': csrfToken,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(dataBody),
    credentials: 'same-origin',
  });
}

function trackFifteenSecondsOnPage(articleId, csrfToken) {
  window.fetch(`/page_views/${  articleId}`, {
    method: 'PATCH',
    headers: {
      'X-CSRF-Token': csrfToken,
      'Content-Type': 'application/json',
    },
    credentials: 'same-origin',
  }).catch((error) => console.error(error))
}

export function handleInstantClickChange(isInitialLoad) {
  clearPendingImpressionTimers();
  if (!isInitialLoad) {
    currentReferrer = minimizeInternalReferrer(currentUrl);
  }
  currentUrl = window.location.href;
  resetTrackingElementVisitState();
  initializeBaseTracking();
}

export function handleInstantClickRestore() {
  const hasPendingGa4Work =
    activeGa4Interval !== null || activeFallbackCsrfInterval !== null;
  clearPendingImpressionTimers();
  const previousUrl = currentUrl;
  currentUrl = window.location.href;
  currentReferrer = minimizeInternalReferrer(previousUrl);

  if (hasPendingGa4Work) {
    trackGoogleAnalytics4();
  }

  const articleElement = getArticleElement();
  const articleId = articleElement ? articleElement.dataset.articleId : null;
  const trackingElement =
    (articleId && articleElement) || getViewableTrackingElement();

  if (!trackingElement) {
    return;
  }

  if (trackingElement.dataset.pageViewTracked === 'true') {
    if (articleId) {
      const tokenMeta = document.querySelector("meta[name='csrf-token']");
      const csrfToken = tokenMeta && tokenMeta.getAttribute('content');
      if (csrfToken && !isBotUserAgent(navigator.userAgent)) {
        startTimeOnSiteInterval(articleId, csrfToken);
      }
    }
    return;
  }

  trackCustomImpressions();
}

export function resetTrackingStateForTests(options = {}) {
  clearPendingGa4Timers();
  clearPendingImpressionTimers();
  currentReferrer = options.referrer !== undefined ? options.referrer : document.referrer;
  currentUrl = options.url !== undefined ? options.url : window.location.href;
  ga4ScriptInjected = false;
  ga4Configured = false;
  ga4LoadFailed = false;
  pageViewAttemptCounter = 0;
  latestTrackingAttemptByElement = new WeakMap();
}

if (typeof process === 'undefined' || process.env.NODE_ENV !== 'test') {
  if (!window._baseTrackingListenersRegistered) {
    window._baseTrackingListenersRegistered = true;
    if (window.InstantClick) {
      window.InstantClick.on('change', handleInstantClickChange);
      window.InstantClick.on('restore', handleInstantClickRestore);
    }
  }
  initializeBaseTracking();
}
