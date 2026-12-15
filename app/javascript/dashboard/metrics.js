import { listenUntilAbort } from './mount';
import { createLoader } from './loader';

function writeCount(root, key, count) {
  root.querySelectorAll(`[data-dashboard-count="${key}"]`).forEach((node) => {
    if (node.tagName === 'OPTION') {
      node.textContent = node.dataset.template.replace('__COUNT__', count);
    } else {
      node.querySelector('.c-indicator').textContent = count;
    }
  });
}

export function loadMetrics(root, lifetime) {
  const header = root.querySelector('[data-dashboard-url]');
  const summary = root.querySelector('[data-dashboard-summary]');
  const error = header.querySelector('[data-dashboard-error]');
  const retry = header.querySelector('[data-dashboard-retry]');
  let counts;

  const load = createLoader(lifetime, {
    setLoading(loading) {
      if (loading) error.hidden = true;
      summary?.setAttribute('aria-busy', loading);
    },
    onError() {
      error.hidden = false;
    },
    async load(signal) {
      const response = await fetch(header.dataset.dashboardUrl, {
        headers: { Accept: 'application/json' },
        credentials: 'same-origin',
        signal,
      });
      if (!response.ok || response.redirected) throw new Error();
      const data = await response.json();
      if (signal.aborted || !root.isConnected) return;

      summary?.querySelectorAll('[data-dashboard-total]').forEach((node) => {
        const value = data.summary[node.dataset.dashboardTotal];
        node.textContent =
          value === null
            ? summary.dataset.lowViews
            : value.toLocaleString(document.documentElement.lang || undefined);
        node.style.setProperty('--digits', node.textContent.length);
      });
      ({ counts } = data);
      Object.entries(counts).forEach(([key, count]) =>
        writeCount(root, key, count),
      );
    },
  });

  listenUntilAbort(lifetime, retry, 'click', () => {
    // The retry control disappears while loading. Keep keyboard focus in
    // the dashboard without scrolling past the posts the user is reading.
    const heading = header.querySelector('h1');
    if (heading) {
      heading.tabIndex = -1;
      heading.focus({ preventScroll: true });
    }
    load();
  });
  listenUntilAbort(lifetime, root, 'dashboard:tag-removed', ({ detail }) => {
    // If a mutation beats the initial response, re-read the current counts.
    if (!counts) {
      load();
      return;
    }
    counts[detail.from] = Math.max(0, counts[detail.from] - 1);
    writeCount(root, detail.from, counts[detail.from]);
    if (detail.hidden) {
      counts.hidden_tags += 1;
      writeCount(root, 'hidden_tags', counts.hidden_tags);
    }
  });

  return load();
}
