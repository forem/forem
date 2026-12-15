import { initializeDropdown } from '@utilities/dropdownUtils';

async function archive(event) {
  event.preventDefault();
  const form = event.currentTarget;
  const button = form.querySelector('button');
  if (button.disabled) return;
  button.disabled = true;
  const error = form.querySelector('[role="alert"]');
  error.hidden = true;
  try {
    const response = await fetch(form.action, {
      method: 'PATCH',
      credentials: 'same-origin',
      headers: { Accept: 'application/json' },
      body: new FormData(form),
    });
    if (!response.ok || response.redirected) throw new Error();
    // Refresh the page boundary, pagination, and archive filter together.
    if (form.isConnected) window.location.reload();
  } catch {
    error.hidden = false;
    button.disabled = false;
  }
}

function initializeMenu(trigger) {
  const menu = document.getElementById(trigger.getAttribute('aria-controls'));
  if (!menu || trigger.dataset.initialized) return;
  initializeDropdown({
    triggerElementId: trigger.id,
    dropdownContentId: menu.id,
    onOpen() {
      // The same organization roster is shared across all article forms.
      const author = menu.querySelector('[data-author]');
      if (author && !author.options.length) {
        author.append(
          document.getElementById('dashboard-authors').content.cloneNode(true),
        );
        author.value = author.dataset.author;
      }
    },
  });
  menu.querySelector('.js-archive-toggle').addEventListener('submit', archive);
  trigger.dataset.initialized = 'true';
}

export function initializePostMenus(root) {
  root.querySelectorAll('.js-ellipsis-menu > button').forEach(initializeMenu);
}
