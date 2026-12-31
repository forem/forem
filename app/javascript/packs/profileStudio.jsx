import { h, render } from 'preact';
import { checkUserLoggedIn } from '../utilities/checkUserLoggedIn';
import { ProfileStudio } from '../settings/ProfileStudio';

const root = document.getElementById('profile-studio');
if (root && checkUserLoggedIn() && !root.dataset.initialized) {
  root.dataset.initialized = 'true';
  render(<ProfileStudio {...JSON.parse(root.dataset.studio)} />, root);
}
