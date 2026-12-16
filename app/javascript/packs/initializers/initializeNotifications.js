import { sendHapticMessage } from '../../utilities/sendHapticMessage';
import { checkUserLoggedIn } from '../../utilities/checkUserLoggedIn';
import {
  bindCommentQuoteReply,
  consumeCapturedQuote,
  focusReplyWithQuote,
} from '../../utilities/commentQuoteReply';
import { showModalAfterError } from '../../utilities/showUserAlertModal';
import { initializeSubscribeButton } from '../../packs/subscribeButton';
// eslint-disable-next-line no-redeclare
/* global InstantClick, instantClick, getCsrfToken, sendFetch */

const pendingReplyFocusTimers = new WeakMap();

function cancelPendingReplyFocus(form) {
  if (!form) return;
  const timerId = pendingReplyFocusTimers.get(form);
  if (timerId !== undefined) {
    clearTimeout(timerId);
    pendingReplyFocusTimers.delete(form);
  }
}

function markNotificationsAsRead() {
  if (navigator.userAgent === 'ForemWebView/1') {
    return;
  }
  setTimeout(() => {
    if (document.getElementById('notifications-container')) {
      getCsrfToken().then((csrfToken) => {
        const locationAsArray = window.location.pathname.split('/');
        // Use regex to ensure only numbers in the original string are converted to integers
        const parsedLastParam = parseInt(
          locationAsArray[locationAsArray.length - 1].replace(/[^0-9]/g, ''),
          10,
        );

        const options = {
          method: 'POST',
          headers: { 'X-CSRF-Token': csrfToken },
        };

        if (Number.isInteger(parsedLastParam)) {
          fetch(`/notifications/reads?org_id=${parsedLastParam}`, options);
        } else {
          fetch('/notifications/reads', options);
        }
      });
    }
  }, 450);
}

function fetchNotificationsCount() {
  if (
    document.getElementById('notifications-container') == null &&
    checkUserLoggedIn()
  ) {
    // Prefetch notifications page
    if (instantClick) {
      InstantClick.removeExpiredKeys('force');
      setTimeout(() => {
        const notificationsLink = document.getElementById('notifications-link');
        if (notificationsLink) {
          InstantClick.preload(notificationsLink.href, 'force');
        }
      }, 30);
    }
  }
}

function initReactions() {
  setTimeout(() => {
    const notificationsContainer = document.getElementById(
      'notifications-container',
    );
    if (notificationsContainer) {
      bindCommentQuoteReply(notificationsContainer, {
        containerSelector: '.notification__preview',
        bodySelector: '.notification__preview__inner',
      });
      let butts = document.getElementsByClassName('reaction-button');

      for (let i = 0; i < butts.length; i++) {
        const butt = butts[i];
        butt.setAttribute('aria-pressed', butt.classList.contains('reacted'));

        butt.onclick = function (event) {
          event.preventDefault();
          sendHapticMessage('medium');
          const thisButt = this;
          thisButt.classList.add('reacted');

          function successCb(response) {
            if (response.result === 'create') {
              thisButt.classList.add('reacted');
              thisButt.setAttribute('aria-pressed', true);
            } else {
              thisButt.classList.remove('reacted');
              thisButt.setAttribute('aria-pressed', false);
            }
          }

          const formData = new FormData();
          formData.append('reactable_type', thisButt.dataset.reactableType);
          formData.append('category', thisButt.dataset.category);
          formData.append('reactable_id', thisButt.dataset.reactableId);

          getCsrfToken()
            .then(sendFetch('reaction-creation', formData))
            .then((response) => {
              if (response.status === 200) {
                response.json().then(successCb);
              } else {
                showModalAfterError({
                  response,
                  element: 'reaction',
                  action_ing: 'updating',
                  action_past: 'updated',
                });
              }
            });
        };
      }

      butts = document.getElementsByClassName('toggle-reply-form');

      for (let i = 0; i < butts.length; i++) {
        const butt = butts[i];

        butt.onclick = function (event) {
          event.preventDefault();
          const thisButt = this;
          const quotedText = consumeCapturedQuote(
            thisButt,
            '.notification__preview',
            '.notification__preview__inner',
            event,
          );
          const form = document.getElementById(
            `comment-form-for-${thisButt.dataset.reactableId}`,
          );
          if (!form) {
            return;
          }
          cancelPendingReplyFocus(form);
          form.classList.remove('hidden');
          thisButt.classList.add('hidden');
          thisButt.classList.remove('inline-flex');
          const timerId = setTimeout(() => {
            pendingReplyFocusTimers.delete(form);
            if (form.classList.contains('hidden')) {
              return;
            }
            const textarea = document.getElementById(
              `comment-textarea-for-${thisButt.dataset.reactableId}`,
            );
            focusReplyWithQuote(textarea, quotedText, { preformatted: true });
          }, 30);
          pendingReplyFocusTimers.set(form, timerId);
        };
      }

      // Dismissing an inline reply form should only hide it (and restore the
      // "Reply" toggle button) so it can be reopened, rather than removing the
      // form from the DOM like the shared handleFormClose does.
      butts = document.getElementsByClassName('js-notification-reply-dismiss');

      for (let i = 0; i < butts.length; i++) {
        const butt = butts[i];

        butt.onclick = function (event) {
          event.preventDefault();
          const { reactableId } = this.dataset;

          const form = document.getElementById(
            `comment-form-for-${reactableId}`,
          );
          if (form) {
            cancelPendingReplyFocus(form);
            form.classList.add('hidden');
          }

          // Restore the matching "Reply" toggle button that was hidden when the
          // form was opened.
          const toggle = document.querySelector(
            `.toggle-reply-form[data-reactable-id="${reactableId}"]`,
          );
          if (toggle) {
            toggle.classList.remove('hidden');
            toggle.classList.add('inline-flex');
          }
        };
      }
    }
  }, 180);
}

function listenForNotificationsBellClick() {
  const notificationsNumber = document.getElementById('notifications-number');
  if (
    notificationsNumber &&
    document.getElementById('notifications-container')
  ) {
    notificationsNumber.classList.add('hidden');
  }

  const notificationsLink = document.getElementById('notifications-link');
  if (notificationsLink) {
    notificationsLink.onclick = function () {
      const badge = document.getElementById('notifications-number');
      if (badge) {
        badge.classList.add('hidden');
      }
    };
  }
}

function initFilter() {
  const notificationsFilterSelect = document.getElementById(
    'notifications-filter__select',
  );
  const changeNotifications = (event) => {
    window.location.href = event.target.value;
  };
  if (notificationsFilterSelect) {
    notificationsFilterSelect.addEventListener('change', changeNotifications);
  }
}

function initPagination() {
  // paginators appear after each block of HTML notifications sent by the server
  const paginators = document.getElementsByClassName('notifications-paginator');
  if (paginators && paginators.length > 0) {
    const paginator = paginators[paginators.length - 1];

    if (paginator) {
      window
        .fetch(paginator.dataset.paginationPath, {
          method: 'GET',
          credentials: 'same-origin',
        })
        .then((response) => {
          if (response.status === 200) {
            response.text().then((html) => {
              const markup = html.trim();

              if (markup) {
                const container = document.getElementById('articles-list');

                const newNotifications = document.createElement('div');
                newNotifications.innerHTML = markup;

                paginator.remove();
                container.append(newNotifications);

                initReactions();
              } else {
                // no more notifications to load, we hide the load more wrapper
                const button = document.getElementById('load-more-button');
                if (button) {
                  button.style.display = 'none';
                }
                paginator.remove();
              }

              initializeSubscribeButton();
            });
          }
        });
    }
  }
}

function initLoadMoreButton() {
  const button = document.getElementById('load-more-button');
  if (button) {
    button.addEventListener('click', initPagination);
  }
}

/**
 * Initializes the navbar notifications bell and `/notifications` page interactions for signed-in users.
 */
export function initializeNotifications() {
  if (!checkUserLoggedIn()) {
    return;
  }

  fetchNotificationsCount();
  listenForNotificationsBellClick();

  if (!document.getElementById('notifications-container')) {
    return;
  }

  markNotificationsAsRead();
  initReactions();
  initFilter();
  initPagination();
  initLoadMoreButton();
}
