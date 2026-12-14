import { checkUserLoggedIn } from '../utilities/checkUserLoggedIn';
import { setupSource } from '../embedEditor/source';
import { setupPages } from '../embedEditor/pages';
import { setupPreview } from '../embedEditor/preview';

const form = document.querySelector('form[data-embed-editor]');
if (checkUserLoggedIn() && form && !form.dataset.initialized) {
  const input = form.querySelector('[data-embed-input]');
  setupSource(form, input);
  setupPages(form, input);
  setupPreview(form, input);
  form.dataset.initialized = 'true';
}
