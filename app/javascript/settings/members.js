import { createLoader } from '../dashboard/loader';
import { listenUntilAbort } from '../dashboard/mount';

export function initializeMembers(root, lifetime) {
  const panel = root.querySelector('#section-members');
  if (!panel) return;
  const list = panel.querySelector('[data-member-list]');
  const progress = panel.querySelector('[data-members-loading]');
  const error = panel.querySelector('[data-members-error]');
  // A restored page has no failed request to retry. Keep its working links.
  error.hidden = true;
  let destination;

  const load = createLoader(lifetime, {
    setLoading(loading) {
      progress.hidden = !loading;
      list.setAttribute('aria-busy', loading);
      if (loading) error.hidden = true;
    },
    onError() {
      error.hidden = false;
      error.querySelector('button').focus({ preventScroll: true });
    },
    async load(signal) {
      const url = new URL(destination);
      url.searchParams.set('mode', 'members');
      const response = await fetch(url, {
        credentials: 'same-origin',
        headers: { 'X-Requested-With': 'XMLHttpRequest' },
        signal,
      });
      if (!response.ok || response.redirected) throw new Error();
      const html = await response.text();
      if (signal.aborted || !panel.isConnected) return;
      const doc = new DOMParser().parseFromString(html, 'text/html');
      const next = doc.querySelector('[data-member-list]');
      if (!next || next.dataset.memberList !== list.dataset.memberList)
        throw new Error();
      list.replaceChildren(...next.children);
      panel.querySelector('h2').focus({ preventScroll: true });
      panel.scrollIntoView({ block: 'start' });
    },
  });

  listenUntilAbort(lifetime, list, 'click', (event) => {
    const link = event.target.closest('[data-members-page]');
    if (
      !link ||
      event.metaKey ||
      event.ctrlKey ||
      event.shiftKey ||
      event.altKey
    )
      return;
    event.preventDefault();
    destination = link.href;
    load();
  });
  listenUntilAbort(lifetime, error.querySelector('button'), 'click', () =>
    load(),
  );
}
