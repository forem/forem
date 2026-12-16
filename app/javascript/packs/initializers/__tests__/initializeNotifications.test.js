import { initializeNotifications } from '../initializeNotifications';

// The initializer imports a handful of collaborators that reach out to the
// network / render UI. Stub them so the tests stay focused on the reply-form
// toggle behaviour.
jest.mock('../../../utilities/checkUserLoggedIn', () => ({
  checkUserLoggedIn: jest.fn(() => true),
}));
jest.mock('../../../utilities/showUserAlertModal', () => ({
  showModalAfterError: jest.fn(),
}));
jest.mock('../../subscribeButton', () => ({
  initializeSubscribeButton: jest.fn(),
}));

/**
 * Builds the DOM for a single comment notification with a (hidden) inline
 * reply form, mirroring app/views/notifications/shared/_comment_box.html.erb.
 *
 * @param {number} commentId
 * @returns {string} HTML markup
 */
function notificationMarkup(commentId) {
  return `
    <div class="crayons-card notification__preview relative">
      <div class="text-styles text-styles--tertiary notification__preview__inner">
        <p id="notification-body-${commentId}">Helpful feedback on your post.</p>
      </div>
      <footer class="comment-actions">
        <div class="notification__actions">
          <button
            class="crayons-btn toggle-reply-form inline-flex"
            data-reactable-id="${commentId}"
            aria-label="Reply"></button>
        </div>
        <form id="comment-form-for-${commentId}" class="comment-form hidden">
          <div class="comment-form__inner">
            <div class="comment-form__field">
              <textarea
                id="comment-textarea-for-${commentId}"
                class="comment-textarea crayons-textfield crayons-textfield--ghost"
                onfocus="handleFocus(event)"
                placeholder="Reply..."></textarea>
            </div>
            <div class="comment-form__buttons mb-4 flex items-center">
              <button type="submit">Submit</button>
              <button
                type="button"
                class="js-notification-reply-dismiss"
                data-reactable-id="${commentId}">Dismiss</button>
            </div>
          </div>
        </form>
      </footer>
    </div>
  `;
}

describe('initializeNotifications reply form toggle', () => {
  let initializeEnhancedCommentTextArea;

  beforeEach(() => {
    jest.useFakeTimers();

    document.body.setAttribute('data-user-status', 'logged-in');
    document.body.innerHTML = `
      <div id="notifications-container">
        <div id="articles-list">
          ${notificationMarkup(31)}
        </div>
      </div>
    `;

    // Collaborators invoked by unrelated branches of the initializer.
    global.getCsrfToken = jest.fn(() => Promise.resolve('csrf'));
    global.sendFetch = jest.fn(() => jest.fn());
    global.instantClick = undefined;
    global.InstantClick = { removeExpiredKeys: jest.fn(), preload: jest.fn() };

    // Mounting helper that commentsPage normally registers on window.Forem.
    initializeEnhancedCommentTextArea = jest.fn();
    window.Forem = { initializeEnhancedCommentTextArea };
    window.handleFocus = jest.fn();

    // Keep markNotificationsAsRead's fetch from throwing.
    global.fetch = jest.fn(() => Promise.resolve({ status: 200 }));
    Object.defineProperty(window.navigator, 'userAgent', {
      value: 'jest',
      configurable: true,
    });
  });

  afterEach(() => {
    jest.clearAllTimers();
    jest.useRealTimers();
    delete window.Forem;
    delete window.handleFocus;
    delete global.getCsrfToken;
    delete global.sendFetch;
    delete global.InstantClick;
    delete global.instantClick;
    document.body.removeAttribute('data-user-status');
    window.getSelection().removeAllRanges();
    delete document.documentElement.dataset.commentQuoteShortcutBound;
    delete window.__foremPendingCommentQuotes;
  });

  const openReplyForm = () => {
    initializeNotifications();
    // initReactions wires up handlers inside a 180ms timeout.
    jest.advanceTimersByTime(180);
    document.querySelector('.toggle-reply-form').click();
    // The textarea focus + toolbar mount happen inside a nested 30ms timeout.
    jest.advanceTimersByTime(30);
  };

  it('reveals the hidden reply form and hides the toggle button when "Reply" is clicked', () => {
    openReplyForm();

    const form = document.getElementById('comment-form-for-31');
    const toggle = document.querySelector('.toggle-reply-form');

    expect(form.classList.contains('hidden')).toBe(false);
    expect(toggle.classList.contains('hidden')).toBe(true);
    expect(toggle.classList.contains('inline-flex')).toBe(false);
  });

  it('mounts the enhanced comment textarea (toolbar) on the revealed reply form', () => {
    openReplyForm();

    const textarea = document.getElementById('comment-textarea-for-31');
    expect(initializeEnhancedCommentTextArea).toHaveBeenCalledTimes(1);
    expect(initializeEnhancedCommentTextArea).toHaveBeenCalledWith(textarea);
  });

  it('does not throw when the enhancement helper is unavailable', () => {
    window.Forem = {};

    // Inline handlers report exceptions through window "error" events rather
    // than throwing, so collect them to detect failures in the onfocus handler.
    const reportedErrors = [];
    const onError = (event) => {
      event.preventDefault();
      reportedErrors.push(event.error);
    };
    window.addEventListener('error', onError);
    window.handleFocus = jest.fn();

    try {
      expect(() => openReplyForm()).not.toThrow();
    } finally {
      window.removeEventListener('error', onError);
    }

    // The production onfocus handler ran and reported no errors.
    expect(window.handleFocus).toHaveBeenCalledTimes(1);
    expect(reportedErrors).toEqual([]);
    delete window.handleFocus;

    // Form is still revealed even though the toolbar could not be mounted.
    expect(
      document.getElementById('comment-form-for-31').classList.contains('hidden'),
    ).toBe(false);
  });

  it('re-hides the reply form and restores the toggle button on dismiss', () => {
    openReplyForm();

    document.querySelector('.js-notification-reply-dismiss').click();

    const form = document.getElementById('comment-form-for-31');
    const toggle = document.querySelector('.toggle-reply-form');

    expect(form.classList.contains('hidden')).toBe(true);
    expect(toggle.classList.contains('hidden')).toBe(false);
    expect(toggle.classList.contains('inline-flex')).toBe(true);
  });

  it('quotes selected notification comment text into the inline reply form', () => {
    initializeNotifications();
    jest.advanceTimersByTime(180);

    const textNode = document.getElementById('notification-body-31').firstChild;
    const range = document.createRange();
    range.setStart(textNode, 0);
    range.setEnd(textNode, textNode.textContent.length);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(range);

    const toggle = document.querySelector('.toggle-reply-form');
    toggle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    toggle.click();
    jest.advanceTimersByTime(30);

    const textarea = document.getElementById('comment-textarea-for-31');
    expect(textarea.value).toBe('> Helpful feedback on your post.\n\n');
    expect(textarea.selectionStart).toBe(textarea.value.length);
  });

  it('cancels deferred quote insertion on dismiss and replaces stale pending quotes on quick reopen', () => {
    initializeNotifications();
    jest.advanceTimersByTime(180);

    const textNode = document.getElementById('notification-body-31').firstChild;
    const selectSlice = (start, end) => {
      const range = document.createRange();
      range.setStart(textNode, start);
      range.setEnd(textNode, end);
      window.getSelection().removeAllRanges();
      window.getSelection().addRange(range);
    };

    const toggle = document.querySelector('.toggle-reply-form');
    const dismiss = document.querySelector('.js-notification-reply-dismiss');
    const textarea = document.getElementById('comment-textarea-for-31');

    // Dismissing before the 30ms timeout cancels deferred insertion into a blank textarea.
    selectSlice(0, 7);
    toggle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    toggle.click();
    jest.advanceTimersByTime(10);
    dismiss.click();
    jest.advanceTimersByTime(30);
    expect(textarea.value).toBe('');

    // Reopening quickly with a new quote applies only the newer quote.
    selectSlice(0, 7);
    toggle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    toggle.click();
    jest.advanceTimersByTime(10);
    dismiss.click();

    selectSlice(8, 16);
    toggle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    toggle.click();
    jest.advanceTimersByTime(30);
    expect(textarea.value).toBe('> feedback\n\n');

    // Existing drafts already written remain preserved on dismiss and reopen.
    textarea.value = 'Existing draft';
    dismiss.click();
    selectSlice(0, 7);
    toggle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    toggle.click();
    jest.advanceTimersByTime(30);
    expect(textarea.value).toBe('Existing draft');
  });
});
