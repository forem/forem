import { listenUntilAbort } from './mount';
import { createLoader } from './loader';

export function initializeFollows(root, lifetime) {
  const list = root.querySelector('#following-wrapper');
  const more = root.querySelector('[data-dashboard-more]');
  if (!list || !more) return;

  const link = more.querySelector('a');
  const error = more.querySelector('[role="status"]');
  const label = link.textContent;
  let observer;
  let pending = false;
  let deferred = false;
  let waitTimer;

  const tagActionPending = () =>
    list.querySelector('[data-tag-id][aria-busy="true"]') !== null;
  const reloadRequired = () => list.dataset.dashboardReloadRequired === 'true';
  const refreshPromptShown = () => more.dataset.refreshPromptShown === 'true';

  function updateLoading() {
    const loading = !reloadRequired() && (pending || deferred);
    link.textContent = refreshPromptShown()
      ? link.dataset.refreshLabel || label
      : loading
        ? link.dataset.loading
        : label;
    list.setAttribute('aria-busy', loading);
  }

  function clearDeferred() {
    deferred = false;
    clearTimeout(waitTimer);
    updateLoading();
  }

  function requireReload() {
    const requested = pending || deferred;
    list.dataset.dashboardReloadRequired = 'true';
    clearDeferred();
    load.cancel();
    if (requested) showRefreshPrompt();
  }

  function showRefreshPrompt() {
    if (refreshPromptShown()) return;
    more.dataset.refreshPromptShown = 'true';
    updateLoading();
    observer?.disconnect();
    error.textContent = error.dataset.refreshMessage || error.textContent;
    error.hidden = false;
  }

  function waitForTagActions() {
    clearTimeout(waitTimer);
    // If the actions stop settling, their effects on the offset are unknown.
    waitTimer = setTimeout(requireReload, 15000);
  }

  function deferPage() {
    if (deferred) return;
    deferred = true;
    load.cancel();
    updateLoading();
    observer?.disconnect();
    error.hidden = true;
    waitForTagActions();
  }

  lifetime.addEventListener('abort', clearDeferred, { once: true });

  const load = createLoader(lifetime, {
    setLoading(loading) {
      pending = loading;
      updateLoading();
      if (loading) {
        observer?.disconnect();
        error.hidden = true;
      }
    },
    onError() {
      // Keep a manual retry. Do not loop on 4xx or 5xx responses.
      if (!deferred && !reloadRequired()) error.hidden = false;
    },
    async load(signal) {
      const url = new URL(link.href);
      url.searchParams.set('mode', 'list');
      const response = await fetch(url.href, {
        credentials: 'same-origin',
        signal,
      });
      if (!response.ok || response.redirected) throw new Error();
      const html = await response.text();
      if (signal.aborted || !root.isConnected || reloadRequired()) return;
      // The server may have removed a tag before its action response arrives.
      if (tagActionPending()) {
        deferPage();
        return;
      }
      const doc = new DOMParser().parseFromString(html, 'text/html');
      const batch = doc.querySelector('#following-wrapper');
      if (!batch || batch.dataset.section !== list.dataset.section)
        throw new Error();

      const next = doc.querySelector('[data-dashboard-more] a');
      const cards = Array.from(batch.children).filter(
        (card) => !document.getElementById(card.id),
      );
      list.append(...cards);
      list.dispatchEvent(
        new CustomEvent('dashboard:appended', { detail: cards }),
      );
      if (document.activeElement === link)
        cards[0]?.querySelector('a')?.focus();
      if (next) {
        link.href = next.getAttribute('href');
        observer?.observe(more);
      } else {
        more.remove();
        if (!list.childElementCount)
          root.querySelector('[data-dashboard-empty]').hidden = false;
      }
    },
  });

  function requestPage() {
    if (reloadRequired()) return;
    if (tagActionPending()) {
      deferPage();
      return;
    }
    clearDeferred();
    load();
  }

  function loadMore() {
    if (lifetime.aborted || pending || !more.isConnected) return;
    if (reloadRequired()) showRefreshPrompt();
    else requestPage();
  }

  listenUntilAbort(lifetime, link, 'click', (event) => {
    event.preventDefault();
    if (refreshPromptShown()) {
      window.location.reload();
      return;
    }
    loadMore();
  });
  listenUntilAbort(lifetime, list, 'dashboard:tag-removed', () => {
    if (!more.isConnected || reloadRequired()) return;
    // Removing a tag shifts subsequent offsets, including a pending page.
    const url = new URL(link.href);
    url.searchParams.set(
      'offset',
      Math.max(0, Number(url.searchParams.get('offset')) - 1),
    );
    link.href = url.href;
    if (pending || deferred || !list.childElementCount) requestPage();
  });
  listenUntilAbort(lifetime, list, 'dashboard:tag-action-settled', () => {
    if (!more.isConnected) return;
    if (reloadRequired()) {
      requireReload();
    } else if (deferred) {
      if (tagActionPending()) waitForTagActions();
      else requestPage();
    }
  });
  if (!refreshPromptShown() && window.IntersectionObserver) {
    observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) loadMore();
      },
      { rootMargin: '300px' },
    );
    observer.observe(more);
    lifetime.addEventListener('abort', () => observer.disconnect(), {
      once: true,
    });
  }
}
