import { initializeComparison } from '../dashboard/comparison';
import { initializeFollows } from '../dashboard/follows';
import { initializePostMenus } from '../dashboard/menus';
import { loadMetrics } from '../dashboard/metrics';
import { listenUntilAbort, mountDashboard } from '../dashboard/mount';
import { initializeDashboardSort } from './initializers/initializeDashboardSort';

mountDashboard('main.dashboard', (root, signal) => {
  if (!root.dataset.initialized) {
    root.dataset.initialized = 'true';
    initializeDashboardSort();
    initializeComparison(root);
    initializePostMenus(root);
  }
  const filter = root.querySelector('[data-dashboard-filter]');
  listenUntilAbort(signal, filter, 'change', () => filter.form.requestSubmit());
  loadMetrics(root, signal);
  initializeFollows(root, signal);
});
