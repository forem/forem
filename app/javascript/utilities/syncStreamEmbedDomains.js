const TWITCH_DOMAINS = ['twitch.tv'];
const YOUTUBE_DOMAINS = ['youtube.com', 'youtu.be', 'youtube-nocookie.com'];
const PLAYER_CONTAINER_SELECTOR = '[id^="player-container-"]';
const ACTIVE_OBSERVERS_KEY = '__foremStreamEmbedObservers';
const BEFORE_UNLOAD_KEY = '__foremStreamEmbedBeforeUnloadBound';

function normalizeHostname(host) {
  return typeof host === 'string' ? host.trim().toLowerCase() : '';
}

function getActiveObservers() {
  if (!globalThis[ACTIVE_OBSERVERS_KEY]) {
    globalThis[ACTIVE_OBSERVERS_KEY] = new Set();
  }
  return globalThis[ACTIVE_OBSERVERS_KEY];
}

function ensureBeforeUnloadCleanup() {
  if (globalThis[BEFORE_UNLOAD_KEY] || typeof window === 'undefined') {
    return;
  }
  globalThis[BEFORE_UNLOAD_KEY] = true;
  window.addEventListener('beforeunload', cleanupAllStreamEmbedObservers);
}

/**
 * Checks whether a hostname matches one of the allowed domains exactly
 * or as a subdomain.
 *
 * @param {string} hostname
 * @param {string[]} allowedDomains
 * @returns {boolean}
 */
export function matchesAllowedHost(hostname, allowedDomains) {
  const normalized = normalizeHostname(hostname);
  if (!normalized) return false;

  return allowedDomains.some(
    (domain) => normalized === domain || normalized.endsWith(`.${domain}`),
  );
}

/**
 * Collects the current frame's hostname plus any ancestor frame hostnames
 * required by Twitch's embed `parent` policy.
 *
 * @param {Window} [win=window]
 * @returns {string[]}
 */
export function getEmbedParentDomains(win = window) {
  const parents = [];
  const addHost = (host) => {
    const normalized = normalizeHostname(host);
    if (normalized && !parents.includes(normalized)) {
      parents.push(normalized);
    }
  };

  if (!win?.location) {
    return parents;
  }

  addHost(win.location.hostname);

  try {
    const { ancestorOrigins } = win.location;
    if (ancestorOrigins && ancestorOrigins.length > 0) {
      for (let i = 0; i < ancestorOrigins.length; i += 1) {
        try {
          addHost(new URL(ancestorOrigins[i]).hostname);
        } catch (_err) {
          // Ignore opaque or invalid ancestor origins (e.g. "null")
        }
      }
    } else if (win.self !== win.top && win.document?.referrer) {
      try {
        addHost(new URL(win.document.referrer).hostname);
      } catch (_err) {
        // Ignore invalid referrer URLs
      }
    }
  } catch (_err) {
    // Ignore cross-origin frame access errors
  }

  return parents;
}

function isTwitchEmbedUrl(url) {
  const host = normalizeHostname(url.hostname);
  return (
    host === 'player.twitch.tv' ||
    host === 'clips.twitch.tv' ||
    url.searchParams.has('parent') ||
    url.pathname.startsWith('/embed/')
  );
}

/**
 * Rewrites domain-bound query parameters on live stream embed URLs so a
 * single cached response works across primary, subforem, and custom domains.
 *
 * Returns `rawUrl` unchanged when the URL is not a supported embed or its
 * domain parameters already match the current host (avoiding iframe reloads).
 *
 * @param {string} rawUrl
 * @param {Window} [win=window]
 * @returns {string}
 */
export function rewriteStreamEmbedUrl(rawUrl, win = window) {
  if (!rawUrl || typeof rawUrl !== 'string') {
    return rawUrl;
  }

  let url;
  try {
    const base =
      win?.location?.href && win.location.href !== 'about:blank'
        ? win.location.href
        : 'https://example.invalid/';
    url = new URL(rawUrl, base);
  } catch (_err) {
    return rawUrl;
  }

  if (url.protocol !== 'https:' && url.protocol !== 'http:') {
    return rawUrl;
  }

  if (matchesAllowedHost(url.hostname, TWITCH_DOMAINS)) {
    if (!isTwitchEmbedUrl(url)) {
      return rawUrl;
    }

    const parents = getEmbedParentDomains(win);
    if (parents.length === 0) {
      return rawUrl;
    }

    const currentParents = url.searchParams
      .getAll('parent')
      .map(normalizeHostname);
    const matchesCurrent =
      currentParents.length === parents.length &&
      currentParents.every((value, index) => value === parents[index]);

    if (matchesCurrent) {
      return rawUrl;
    }

    url.searchParams.delete('parent');
    parents.forEach((parent) => url.searchParams.append('parent', parent));
    return url.toString();
  }

  if (matchesAllowedHost(url.hostname, YOUTUBE_DOMAINS)) {
    let changed = false;
    const currentHostname = normalizeHostname(win?.location?.hostname);

    if (
      url.searchParams.has('embed_domain') &&
      currentHostname &&
      normalizeHostname(url.searchParams.get('embed_domain')) !== currentHostname
    ) {
      url.searchParams.set('embed_domain', currentHostname);
      changed = true;
    }

    const currentOrigin = win?.location?.origin;
    if (
      url.searchParams.has('origin') &&
      currentOrigin &&
      currentOrigin !== 'null' &&
      url.searchParams.get('origin') !== currentOrigin
    ) {
      url.searchParams.set('origin', currentOrigin);
      changed = true;
    }

    return changed ? url.toString() : rawUrl;
  }

  return rawUrl;
}

/**
 * Updates a single iframe's `src` attribute in place if its embed domain
 * parameters do not match the current window location.
 *
 * @param {HTMLIFrameElement} iframe
 * @param {Window} [win=window]
 * @returns {boolean} True if `src` was updated.
 */
export function syncStreamEmbedIframe(iframe, win = window) {
  if (!iframe || typeof iframe.getAttribute !== 'function') {
    return false;
  }

  const currentSrc = iframe.getAttribute('src');
  if (!currentSrc) {
    return false;
  }

  const updatedSrc = rewriteStreamEmbedUrl(currentSrc, win);
  if (updatedSrc && updatedSrc !== currentSrc) {
    iframe.setAttribute('src', updatedSrc);
    return true;
  }

  return false;
}

/**
 * Syncs all matching stream embed iframes within `root`.
 *
 * @param {ParentNode|Element} [root=document]
 * @param {Window} [win=window]
 * @returns {number} Count of updated iframes.
 */
export function syncStreamEmbedIframesIn(root = document, win = window) {
  if (!root) {
    return 0;
  }

  let updated = 0;

  if (root.tagName === 'IFRAME') {
    if (syncStreamEmbedIframe(root, win)) {
      updated += 1;
    }
    return updated;
  }

  if (typeof root.querySelectorAll !== 'function') {
    return 0;
  }

  root.querySelectorAll('iframe[src]').forEach((iframe) => {
    if (syncStreamEmbedIframe(iframe, win)) {
      updated += 1;
    }
  });

  return updated;
}

function collectPlayerContainers(root) {
  const containers = [];
  if (
    typeof root.matches === 'function' &&
    root.matches(PLAYER_CONTAINER_SELECTOR)
  ) {
    containers.push(root);
  }
  if (typeof root.querySelectorAll === 'function') {
    root.querySelectorAll(PLAYER_CONTAINER_SELECTOR).forEach((container) => {
      if (!containers.includes(container)) {
        containers.push(container);
      }
    });
  }
  return containers;
}

/**
 * Syncs existing stream embed iframes inside `root` and attaches a one-shot
 * MutationObserver to any empty live-stream player containers so already-cached
 * or pre-deploy countdown billboards also get their embed domain updated the
 * instant their script inserts an iframe.
 *
 * @param {ParentNode|Element} [root=document]
 * @param {{ win?: Window, registerObserver?: (observer: MutationObserver) => void }} [options]
 * @returns {number} Count of immediately updated iframes.
 */
export function syncAndObserveStreamEmbeds(
  root = document,
  { win = window, registerObserver = null } = {},
) {
  if (!root) {
    return 0;
  }

  const updated = syncStreamEmbedIframesIn(root, win);

  if (typeof MutationObserver !== 'function') {
    return updated;
  }

  const activeObservers = getActiveObservers();
  const containers = collectPlayerContainers(root);

  containers.forEach((container) => {
    if (
      container.querySelector('iframe') ||
      container.dataset?.streamDomainObserved === 'true'
    ) {
      return;
    }

    container.dataset.streamDomainObserved = 'true';

    let entry = null;
    const observer = new MutationObserver(() => {
      syncStreamEmbedIframesIn(container, win);
      if (container.querySelector('iframe') || !container.isConnected) {
        observer.disconnect();
      }
    });

    const originalDisconnect = observer.disconnect.bind(observer);
    observer.disconnect = () => {
      delete container.dataset.streamDomainObserved;
      if (entry) {
        activeObservers.delete(entry);
      }
      originalDisconnect();
    };

    observer.observe(container, { childList: true, subtree: true });

    if (typeof registerObserver === 'function') {
      registerObserver(observer);
    } else {
      ensureBeforeUnloadCleanup();
      entry = { observer, container };
      activeObservers.add(entry);
    }
  });

  return updated;
}

/**
 * Disconnects any stream-player container observers whose target nodes have
 * been removed from the DOM (e.g. across InstantClick navigations).
 */
export function cleanupDisconnectedStreamEmbedObservers() {
  const activeObservers = getActiveObservers();
  Array.from(activeObservers).forEach((entry) => {
    if (!entry.container.isConnected) {
      entry.observer.disconnect();
      delete entry.container.dataset.streamDomainObserved;
      activeObservers.delete(entry);
    }
  });
}

/**
 * Disconnects all tracked stream-player container observers.
 */
export function cleanupAllStreamEmbedObservers() {
  const activeObservers = getActiveObservers();
  Array.from(activeObservers).forEach((entry) => {
    entry.observer.disconnect();
    delete entry.container.dataset.streamDomainObserved;
    activeObservers.delete(entry);
  });
}
