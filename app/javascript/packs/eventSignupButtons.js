import { getInstantClick } from '../topNavigation/utilities';
import {
  findClosestInEventPath,
  queryAllIncludingBillboardShadows,
} from '../utilities/billboardShadowDom';

let observer;
const statusRequests = new Map();
const signupRequests = new Map();
const validSlug = (slug) => Boolean(slug) && !/[^a-z0-9-]/.test(slug);

const matchingButtons = (nameSlug, variationSlug) =>
  queryAllIncludingBillboardShadows(
    `[data-event-signup-button="true"][data-event-name-slug="${nameSlug}"][data-event-variation-slug="${variationSlug}"]`,
  );

const disableForSignup = (button) => {
  if (button.disabled) return;
  button.disabled = true;
  button.dataset.eventSignupPending = 'true';
};

const enableAfterSignup = (button) => {
  if (button.dataset.eventSignupPending !== 'true') return;
  button.disabled = false;
  button.removeAttribute('data-event-signup-pending');
};

const updateButtonState = (button, isSignedUp) => {
  // Leave failed status checks eligible for a later refresh.
  button.setAttribute('data-fetched', 'true');
  button.setAttribute('data-signed-up', isSignedUp ? 'true' : 'false');
  button.setAttribute('aria-pressed', isSignedUp ? 'true' : 'false');

  const signedUpClass = button.dataset.signedUpClass;
  const unsignedUpClass = button.dataset.unsignedUpClass;

  if (signedUpClass) {
    signedUpClass.split(' ').forEach((cls) => {
      if (cls) {
        if (isSignedUp) {
          button.classList.add(cls);
        } else {
          button.classList.remove(cls);
        }
      }
    });
  }

  if (unsignedUpClass) {
    unsignedUpClass.split(' ').forEach((cls) => {
      if (cls) {
        if (!isSignedUp) {
          button.classList.add(cls);
        } else {
          button.classList.remove(cls);
        }
      }
    });
  }

  const template = isSignedUp
    ? button.querySelector('template[data-signed-up-html]')
    : button.querySelector('template[data-unsigned-up-html]');

  if (template) {
    // Clear non-template nodes
    Array.from(button.childNodes).forEach((child) => {
      if (child.tagName !== 'TEMPLATE') {
        button.removeChild(child);
      }
    });
    // Append clone of template content
    button.appendChild(template.content.cloneNode(true));
  }
};

const fetchStatuses = () => {
  const buttons = queryAllIncludingBillboardShadows(
    '[data-event-signup-button="true"]',
  ).filter((button) => {
    const key = `${button.dataset.eventNameSlug}/${button.dataset.eventVariationSlug}`;
    if (signupRequests.has(key)) {
      disableForSignup(button);
      return false;
    }
    // InstantClick can restore controls after their request settled off-page.
    if (button.dataset.eventSignupPending === 'true') {
      enableAfterSignup(button);
      button.removeAttribute('data-fetched');
    }
    return !button.hasAttribute('data-fetched');
  });
  if (buttons.length === 0) return;

  const userStatus = document.body.getAttribute('data-user-status');
  if (userStatus === 'logged-out') {
    buttons.forEach((button) => updateButtonState(button, false));
    return;
  }

  const eventKeys = new Set();
  buttons.forEach((button) => {
    const nameSlug = button.dataset.eventNameSlug;
    const variationSlug = button.dataset.eventVariationSlug;
    if (!validSlug(nameSlug) || !validSlug(variationSlug)) return;
    eventKeys.add(`${nameSlug}/${variationSlug}`);
  });

  eventKeys.forEach((key) => {
    const [nameSlug, variationSlug] = key.split('/');
    if (statusRequests.has(key)) return;

    const request = Symbol();
    statusRequests.set(key, request);
    fetch(`/events/${nameSlug}/${variationSlug}/signup_status`, {
      headers: {
        Accept: 'application/json',
      },
    })
      .then((res) => {
        if (!res.ok) throw new Error('Status check failed');
        return res.json();
      })
      .then((data) => {
        if (statusRequests.get(key) !== request) return;
        matchingButtons(nameSlug, variationSlug).forEach((button) => {
          updateButtonState(button, data.signed_up);
        });
      })
      .catch((err) => {
        if (statusRequests.get(key) === request) {
          console.error('Error fetching signup status:', err);
        }
      })
      .finally(() => {
        if (statusRequests.get(key) === request) {
          statusRequests.delete(key);
        }
      });
  });
};

const handleEventSignupClick = (e) => {
  const button = findClosestInEventPath(e, '[data-event-signup-button="true"]');
  if (!button) return;

  e.preventDefault();

  const userStatus = document.body.getAttribute('data-user-status');
  if (userStatus === 'logged-out') {
    if (typeof window.showLoginModal === 'function') {
      window.showLoginModal({ trigger: 'event_signup_button' });
    } else {
      window.location.href = `/signup?return_to=${encodeURIComponent(
        window.location.pathname + window.location.search
      )}`;
    }
    return;
  }

  const nameSlug = button.dataset.eventNameSlug;
  const variationSlug = button.dataset.eventVariationSlug;
  if (!validSlug(nameSlug) || !validSlug(variationSlug)) return;

  const key = `${nameSlug}/${variationSlug}`;
  if (signupRequests.has(key)) return;

  const isSignedUp = button.getAttribute('data-signed-up') === 'true';

  if (isSignedUp) {
    const confirmMsg = button.dataset.signupConfirmMessage;
    if (confirmMsg && !window.confirm(confirmMsg)) {
      return;
    }
  }

  const request = Symbol();
  signupRequests.set(key, request);
  // A status response from before this change must not restore the old state.
  statusRequests.delete(key);
  matchingButtons(nameSlug, variationSlug).forEach(disableForSignup);

  const csrfToken =
    document.querySelector("meta[name='csrf-token']")?.getAttribute('content') || '';

  const method = isSignedUp ? 'DELETE' : 'POST';

  fetch(`/events/${nameSlug}/${variationSlug}/signup.json`, {
    method,
    headers: {
      'X-CSRF-Token': csrfToken,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
  })
    .then((res) => {
      if (!res.ok) throw new Error('Signup request failed');
      return res.json();
    })
    .then((data) => {
      if (signupRequests.get(key) !== request) return;
      matchingButtons(nameSlug, variationSlug).forEach((btn) => {
        updateButtonState(btn, data.signed_up);
      });
    })
    .catch((err) => {
      if (signupRequests.get(key) !== request) return;
      // The signup may have changed on the server before the response failed.
      matchingButtons(nameSlug, variationSlug).forEach((btn) => {
        btn.removeAttribute('data-fetched');
      });
      console.error('Error during event signup:', err);
      alert('Something went wrong. Please try again.');
    })
    .finally(() => {
      if (signupRequests.get(key) !== request) return;
      signupRequests.delete(key);
      matchingButtons(nameSlug, variationSlug).forEach(enableAfterSignup);
      fetchStatuses();
    });
};

const setupEventSignupFunctionality = () => {
  fetchStatuses();

  if (observer) {
    observer.disconnect();
  }

  observer = new MutationObserver((mutationsList) => {
    let hasNewButtons = false;
    for (const mutation of mutationsList) {
      if (mutation.type === 'childList') {
        for (const node of mutation.addedNodes) {
          if (node.nodeType === Node.ELEMENT_NODE) {
            if (
              node.matches('[data-event-signup-button="true"]') ||
              node.querySelector('[data-event-signup-button="true"]') ||
              node.matches('[data-billboard-shadow-host="true"]') ||
              node.querySelector('[data-billboard-shadow-host="true"]')
            ) {
              hasNewButtons = true;
              break;
            }
          }
        }
      }
      if (hasNewButtons) break;
    }
    if (hasNewButtons) {
      fetchStatuses();
    }
  });

  observer.observe(document.body, {
    childList: true,
    subtree: true,
  });
};

const listenForEventSignupClicks = () => {
  if (document.body.dataset.eventSignupHandlerInitialized === 'true') {
    return;
  }
  document.body.addEventListener('click', handleEventSignupClick);
  document.body.dataset.eventSignupHandlerInitialized = 'true';
};

// Initial setup
if (window.eventSignupCleanup) {
  window.eventSignupCleanup();
}

window.eventSignupCleanup = () => {
  signupRequests.forEach((_request, key) => {
    const [nameSlug, variationSlug] = key.split('/');
    matchingButtons(nameSlug, variationSlug).forEach((btn) => {
      enableAfterSignup(btn);
      btn.removeAttribute('data-fetched');
    });
  });
  signupRequests.clear();
  statusRequests.clear();
  if (observer) {
    observer.disconnect();
  }
  document.body.removeEventListener('click', handleEventSignupClick);
  document.body.removeAttribute('data-event-signup-handler-initialized');
};

listenForEventSignupClicks();

if (document.readyState !== 'loading') {
  setupEventSignupFunctionality();
} else {
  document.addEventListener('DOMContentLoaded', setupEventSignupFunctionality);
}

getInstantClick().then((ic) => {
  ic.on('change', setupEventSignupFunctionality);
});

window.addEventListener('beforeunload', () => {
  if (observer) {
    observer.disconnect();
  }
});
