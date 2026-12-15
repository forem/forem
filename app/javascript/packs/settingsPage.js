import { mountDashboard as mountPage } from '../dashboard/mount';
import { initializeSettingsNavigation } from '../settings/navigation';
import { initializeSettingsForm } from '../settings/form';
import { initializeMembers } from '../settings/members';

mountPage('.settings-page', (root, signal) => {
  initializeSettingsNavigation(root, signal);
  initializeSettingsForm(root, signal);
  initializeMembers(root, signal);
});
