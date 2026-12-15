import { destroyHeatmap, renderHeatmap } from '../dashboardHeatmap/heatmap';
import { dashboardNumber, setDashboardText } from '../dashboard/numbers';
import { createLoader } from '../dashboard/loader';
import { listenUntilAbort, mountDashboard } from '../dashboard/mount';

// The API uses a rolling year ending today, or December 31 of a past year.
function pastYear(selection) {
  const year = Number(selection);
  return year > 0 && year < new Date().getUTCFullYear() ? year : null;
}

mountDashboard('.dashboard-heatmap', (wrapper, lifetime) => {
  const root = wrapper.querySelector('#dashboard-heatmap');
  const picker = wrapper.querySelector('[data-heatmap-year]');
  const subtitle = wrapper.querySelector('[data-heatmap-subtitle]');
  const error = wrapper.querySelector('[data-heatmap-error]');
  const body = wrapper.querySelector('.dashboard-heatmap__body');
  const stats = wrapper.querySelector('[data-heatmap-stats]');

  const load = createLoader(lifetime, {
    timeout: 30000,
    setLoading(loading) {
      wrapper.setAttribute('aria-busy', loading);
      if (loading) {
        subtitle.removeAttribute('title');
        subtitle.textContent = subtitle.dataset.loading;
        error.hidden = true;
        body.hidden = false;
        stats.hidden = false;
      }
    },
    onError() {
      destroyHeatmap();
      subtitle.textContent = '';
      error.hidden = false;
      body.hidden = true;
      stats.hidden = true;
    },
    async load(signal) {
      const year = pastYear(picker?.value);
      const url = year
        ? `/api/analytics/heatmap?end=${year}-12-31`
        : '/api/analytics/heatmap';
      const response = await fetch(url, {
        signal,
        credentials: 'same-origin',
        headers: { Accept: 'application/vnd.forem.api-v1+json' },
      });
      if (!response.ok || response.redirected) throw new Error();
      const payload = await response.json();
      if (signal.aborted || !root.isConnected) return;
      await renderHeatmap(root, payload, {
        ...root.dataset,
        wrapperEl: wrapper,
      });
      if (signal.aborted || !root.isConnected) return;

      const { templateYear, templateRolling } = subtitle.dataset;
      const total = payload.totals?.total || 0;
      const format = (threshold) =>
        (year ? templateYear : templateRolling)
          .replace('__COUNT__', dashboardNumber(total, threshold))
          .replace('__YEAR__', year);
      setDashboardText(subtitle, format(1_000_000), format());
      const viewport = root.parentElement;
      viewport.scrollLeft = year ? 0 : viewport.scrollWidth;
    },
  });

  listenUntilAbort(lifetime, picker, 'change', load);
  listenUntilAbort(
    lifetime,
    error.querySelector('[data-heatmap-retry]'),
    'click',
    () => {
      picker?.focus();
      load();
    },
  );
  lifetime.addEventListener('abort', destroyHeatmap, { once: true });
  load();
});
