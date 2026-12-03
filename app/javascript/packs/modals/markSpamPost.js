import { closeWindowModal, showWindowModal } from '@utilities/showModal';
import { request } from '@utilities/http';

/* eslint-disable no-restricted-globals */
async function updateSpamMark(id, action, triggerButton) {
  if (triggerButton) {
    triggerButton.disabled = true;
  }

  try {
    const response = await request(`/articles/${id}/${action}`, {
      method: 'PATCH',
      body: JSON.stringify({ id }),
      credentials: 'same-origin',
    });

    const outcome = await response.json();

    if (outcome.message === 'success') {
      window.top.location.assign(`${window.location.origin}${outcome.path}`);
      return true;
    }

    top.addSnackbarItem({
      message: `Error: ${outcome.message}`,
      addCloseButton: true,
    });
  } catch (error) {
    top.addSnackbarItem({
      message: `Error: ${error}`,
      addCloseButton: true,
    });
  }

  if (triggerButton) {
    triggerButton.disabled = false;
  }
  return false;
}
/* eslint-enable no-restricted-globals */

let modalContents;

/**
 * Caches the hidden modal content from the article page and removes the original, since the
 * modal helper duplicates the HTML and the content relies on IDs.
 *
 * @param {string} modalContentSelector The CSS selector used to identify the modal content
 */
function getModalContents(modalContentSelector) {
  if (!modalContents) {
    const modalContentElement =
      window.parent.document.querySelector(modalContentSelector);
    if (!modalContentElement) {
      return '';
    }
    modalContents = modalContentElement.innerHTML;
    modalContentElement.remove();
  }

  return modalContents;
}

/**
 * Shows the confirmation modal for marking a post as spam.
 */
export function toggleMarkSpamPostModal(event) {
  const { articleId, modalTitle, modalContentSelector } =
    event.currentTarget.dataset;

  showWindowModal({
    document: window.parent.document,
    modalContent: getModalContents(modalContentSelector),
    title: modalTitle,
    size: 'small',
    onOpen: () => {
      const confirmButton = window.parent.document.getElementById(
        'confirm-mark-spam-post-action',
      );
      confirmButton?.addEventListener('click', async () => {
        await updateSpamMark(articleId, 'admin_mark_as_spam', confirmButton);
        closeWindowModal(window.parent.document);
      });
    },
  });
}

/**
 * Removes the spam mark from a post. The post stays unpublished.
 */
export function unmarkSpamPost(event) {
  const button = event.currentTarget;
  updateSpamMark(button.dataset.articleId, 'admin_unmark_as_spam', button);
}
