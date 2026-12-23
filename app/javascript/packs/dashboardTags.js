import { checkUserLoggedIn } from '@utilities/checkUserLoggedIn';
import { initializeDropdown } from '@utilities/dropdownUtils';
import {
  showModalAfterError,
  showUserAlertModal,
} from '@utilities/showUserAlertModal';

function initializeMenus(cards) {
  for (const card of cards) {
    const button = card.querySelector('.dropdown-trigger');
    if (button) {
      initializeDropdown({
        triggerElementId: button.id,
        dropdownContentId: button.getAttribute('aria-controls'),
      });
    }
  }
}

async function handleClick({ target, currentTarget: list }) {
  const button = target.closest('.follow-button, .hide-button, .unhide-button');
  if (!button) return;
  const card = button.closest('[data-tag-id]');
  if (!card || card.getAttribute('aria-busy') === 'true') return;
  card.setAttribute('aria-busy', 'true');
  const hidden = button.classList.contains('hide-button');
  const action = hidden
    ? 'hide'
    : button.classList.contains('unhide-button')
      ? 'unhide'
      : 'follow';

  let response;
  let reloadRequired = false;
  try {
    response = await fetch('/follows', {
      method: 'POST',
      credentials: 'same-origin',
      headers: {
        'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')
          ?.content,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        followable_type: 'Tag',
        followable_id: card.dataset.tagId,
        verb: hidden ? 'follow' : 'unfollow',
        ...(hidden && { explicit_points: -1 }),
      }),
    });
    if (!response.ok || response.redirected) throw new Error();
    if (!card.isConnected) {
      reloadRequired = true;
      return;
    }

    const neighbor = card.nextElementSibling || card.previousElementSibling;
    const hadFocus = card.contains(document.activeElement);
    const open = card.querySelector('.dropdown-trigger[aria-expanded="true"]');
    open?.click();
    card.remove();
    list.dispatchEvent(
      new CustomEvent('dashboard:tag-removed', {
        bubbles: true,
        detail: { from: list.dataset.section, hidden },
      }),
    );
    if (
      !list.childElementCount &&
      !list.parentElement.querySelector('[data-dashboard-more]')
    ) {
      list
        .closest('.dashboard')
        .querySelector('[data-dashboard-empty]').hidden = false;
    }
    if (hadFocus) {
      const nav = document.getElementById('mobile_nav_dashboard');
      const fallback = nav?.offsetWidth
        ? nav
        : document.querySelector('.dashboard-nav [aria-current]');
      (
        neighbor?.querySelector('a') ||
        list.parentElement.querySelector('[data-dashboard-more] a') ||
        fallback
      )?.focus();
    }
  } catch {
    reloadRequired =
      !response ||
      response.redirected ||
      response.status < 400 ||
      response.status >= 500;
    if (!card.isConnected) return;
    if (!response) {
      showUserAlertModal(list.dataset.updateError, '', 'OK');
      return;
    }
    showModalAfterError({
      response,
      element: `${action} action`,
      action_ing: 'updating',
      action_past: 'updated',
    });
  } finally {
    card.removeAttribute('aria-busy');
    if (reloadRequired) list.dataset.dashboardReloadRequired = 'true';
    list.dispatchEvent(new CustomEvent('dashboard:tag-action-settled'));
  }
}

export function initializeTagActions(list) {
  if (!list || list.dataset.tagsInitialized) return;
  list.dataset.tagsInitialized = 'true';
  initializeMenus(list.children);
  list.addEventListener('dashboard:appended', ({ detail }) =>
    initializeMenus(detail),
  );
  list.addEventListener('click', handleClick);
}

if (checkUserLoggedIn())
  initializeTagActions(document.getElementById('following-wrapper'));
