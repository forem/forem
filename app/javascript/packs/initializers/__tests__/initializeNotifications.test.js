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

const realSetTimeout = setTimeout;
const flushPage = () => new Promise((resolve) => realSetTimeout(resolve, 0));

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

describe('initializeNotifications', () => {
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

  describe('pagination', () => {
    const pageMarkup =
      '<div data-notification-id="30">Older notification</div>';
    const pageResponse = () => ({
      status: 200,
      text: () => Promise.resolve(pageMarkup),
    });

    beforeEach(() => {
      const list = document.getElementById('articles-list');
      list.insertAdjacentHTML(
        'beforeend',
        '<div class="notifications-paginator" data-pagination-path="/notifications?offset=31"></div>',
      );
      list.insertAdjacentHTML(
        'afterend',
        '<button id="load-more-button">Load more</button>',
      );
    });

    it('does not request the same page again while it is loading', async () => {
      const requests = [];
      global.fetch.mockImplementation(
        () => new Promise((resolve) => requests.push(resolve)),
      );

      initializeNotifications();
      const button = document.getElementById('load-more-button');
      button.click();
      button.click();

      requests.forEach((resolve) => resolve(pageResponse()));
      await flushPage();

      expect(global.fetch).toHaveBeenCalledTimes(1);
      expect(
        document.querySelectorAll('[data-notification-id="30"]'),
      ).toHaveLength(1);
    });

    it('does not append a response to a different page after navigation', async () => {
      let resolvePage;
      global.fetch.mockImplementation(
        () =>
          new Promise((resolve) => {
            resolvePage = resolve;
          }),
      );

      initializeNotifications();
      document.body.innerHTML = '<div id="articles-list">Other page</div>';
      resolvePage(pageResponse());
      await flushPage();

      expect(document.getElementById('articles-list').textContent).toBe(
        'Other page',
      );
    });

    it('allows a failed page request to be retried', async () => {
      global.fetch
        .mockResolvedValueOnce({ status: 503 })
        .mockResolvedValueOnce(pageResponse());

      initializeNotifications();
      await flushPage();
      document.getElementById('load-more-button').click();
      await flushPage();

      expect(global.fetch).toHaveBeenCalledTimes(2);
      expect(
        document.querySelectorAll('[data-notification-id="30"]'),
      ).toHaveLength(1);
    });

    it('allows a rejected fetch to be retried', async () => {
      const error = new Error('Network error');
      const report = jest.spyOn(console, 'error').mockImplementation(() => {});
      global.fetch
        .mockRejectedValueOnce(error)
        .mockResolvedValueOnce(pageResponse());

      try {
        initializeNotifications();
        await flushPage();
        document.getElementById('load-more-button').click();
        await flushPage();

        expect(global.fetch).toHaveBeenCalledTimes(2);
        expect(
          document.querySelectorAll('[data-notification-id="30"]'),
        ).toHaveLength(1);
        expect(report).toHaveBeenCalledWith(
          'Failed to load notifications:',
          error,
        );
      } finally {
        report.mockRestore();
      }
    });
  });
});
