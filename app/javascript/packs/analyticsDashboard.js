import { mountAnalytics } from '../analytics/dashboard';
import { listenUntilAbort, mountDashboard } from '../dashboard/mount';

export { getActiveOrganizationId } from '../analytics/dashboard';

export function registerOrgMenuDismissHandlers(menu, signal) {
  listenUntilAbort(signal, document, 'click', (event) => {
    if (menu.open && !menu.contains(event.target)) menu.open = false;
  });

  listenUntilAbort(signal, document, 'keydown', (event) => {
    if (menu.open && event.key === 'Escape') {
      menu.open = false;
      menu.querySelector('summary')?.focus();
    }
  });
}

mountDashboard('[data-analytics-org-menu]', registerOrgMenuDismissHandlers);
mountAnalytics();
