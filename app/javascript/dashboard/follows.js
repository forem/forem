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

  const load = createLoader(lifetime, {
    setLoading(loading) {
      pending = loading;
      link.textContent = loading ? link.dataset.loading : label;
      list.setAttribute('aria-busy', loading);
      if (loading) {
        observer?.disconnect();
        error.hidden = true;
      }
    },
    onError() {
      // Keep a manual retry. Do not loop on 4xx or 5xx responses.
      error.hidden = false;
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
      if (signal.aborted || !root.isConnected) return;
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

  function loadMore() {
    if (!pending && more.isConnected) load();
  }

  listenUntilAbort(lifetime, link, 'click', (event) => {
    event.preventDefault();
    loadMore();
  });
  listenUntilAbort(lifetime, list, 'dashboard:tag-removed', () => {
    if (!more.isConnected) return;
    // Removing a tag shifts subsequent offsets, including a pending page.
    const url = new URL(link.href);
    url.searchParams.set(
      'offset',
      Math.max(0, Number(url.searchParams.get('offset')) - 1),
    );
    link.href = url.href;
    if (pending || !list.childElementCount) load();
  });
  if (window.IntersectionObserver) {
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
