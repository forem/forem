import { listenUntilAbort } from './mount';
import { createLoader } from './loader';
import { dashboardNumber, setDashboardNumber } from './numbers';

function writeCount(root, key, count) {
  root.querySelectorAll(`[data-dashboard-count="${key}"]`).forEach((node) => {
    if (node.tagName === 'OPTION') {
      node.textContent = node.dataset.template.replace(
        '__COUNT__',
        dashboardNumber(count),
      );
    } else {
      setDashboardNumber(node.querySelector('.c-indicator'), count, 10000);
    }
  });
}

export function loadMetrics(root, lifetime) {
  const header = root.querySelector('[data-dashboard-url]');
  const summary = root.querySelector('[data-dashboard-summary]');
  const error = root.querySelector('[data-dashboard-error]');
  const retry = error.querySelector('[data-dashboard-retry]');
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
        if (value === null) {
          node.textContent = summary.dataset.lowViews;
          node.removeAttribute('title');
          node.style.removeProperty('--digits');
        } else {
          setDashboardNumber(node, value);
        }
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
