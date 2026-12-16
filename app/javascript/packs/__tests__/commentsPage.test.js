describe('commentsPage quote-reply integration', () => {
  beforeEach(() => {
    jest.useFakeTimers();
    document.head.innerHTML = '<meta name="csrf-token" content="test-csrf" />';
    document.body.setAttribute('data-user-status', 'logged-in');
    document.body.innerHTML = `
      <div id="comments-container" data-commentable-id="10" data-commentable-type="Article" data-has-recent-comment-activity="false">
        <div class="comment single-comment-node" id="comment-node-42" data-comment-id="42">
          <div class="comment__inner">
            <div class="inner-comment comment__details">
              <div class="comment__content">
                <div class="comment__body"><p id="body-42">Insightful comment</p></div>
              </div>
              <footer class="comment__footer">
                <button type="button" class="toggle-reply-form" id="reply-42" data-comment-id="42">Reply</button>
              </footer>
            </div>
          </div>
        </div>
      </div>
    `;

    global.userData = jest.fn(() => ({
      id: 1,
      checked_code_of_conduct: true,
      codeOfConduct: true,
      commentCount: 5,
    }));
    global.showLoginModal = jest.fn();
    global.XMLHttpRequest = jest.fn(() => ({
      open: jest.fn(),
      send: jest.fn(),
    }));

    require('../commentsPage');
  });

  afterEach(() => {
    jest.clearAllTimers();
    jest.useRealTimers();
    jest.restoreAllMocks();
    window.getSelection().removeAllRanges();
    document.head.innerHTML = '';
    document.body.innerHTML = '';
    document.body.removeAttribute('data-user-status');
    delete document.documentElement.dataset.commentQuoteShortcutBound;
    delete window.__foremPendingCommentQuotes;
    delete window.Forem;
    delete global.userData;
    delete global.showLoginModal;
    delete global.XMLHttpRequest;
  });

  it('quotes selected text into the dynamically built reply form and activates submit/preview buttons', async () => {
    let now = 5000;
    jest.spyOn(Date, 'now').mockImplementation(() => now);
    window.Forem = {
      initializeEnhancedCommentTextArea: jest.fn((orig) =>
        Promise.resolve().then(() => {
          if (!orig.isConnected) return;
          const enhanced = document.createElement('textarea');
          enhanced.id = orig.id;
          enhanced.value = orig.value;
          orig.replaceWith(enhanced);
          enhanced.focus();
          enhanced.setSelectionRange(0, 0);
        }),
      ),
    };

    window.initializeCommentsPage();

    const textNode = document.getElementById('body-42').firstChild;
    const range = document.createRange();
    range.setStart(textNode, 0);
    range.setEnd(textNode, textNode.textContent.length);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(range);

    const replyButton = document.getElementById('reply-42');
    replyButton.dispatchEvent(new Event('pointerdown', { bubbles: true }));
    window.getSelection().removeAllRanges();
    now += 200;
    replyButton.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    replyButton.click();

    jest.advanceTimersByTime(35);
    await Promise.resolve();
    await Promise.resolve();

    const textarea = document.getElementById('textarea-for-42');
    expect(textarea.value).toBe('> Insightful comment\n\n');
    expect(textarea.selectionStart).toBe(textarea.value.length);
    expect(
      document.querySelector(
        '[data-tracking-name="comment_reply_submit_button"]',
      ).disabled,
    ).toBe(false);
    expect(
      document.querySelector(
        '[data-tracking-name="comment_reply_preview_button"]',
      ).disabled,
    ).toBe(false);
  });

  it('does not trigger login modal on r shortcut when signed out, while preserving Reply click login prompt', () => {
    document.body.setAttribute('data-user-status', 'logged-out');
    window.initializeCommentsPage();

    const textNode = document.getElementById('body-42').firstChild;
    const range = document.createRange();
    range.setStart(textNode, 0);
    range.setEnd(textNode, textNode.textContent.length);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(range);

    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    expect(global.showLoginModal).not.toHaveBeenCalled();

    document.getElementById('reply-42').click();
    expect(global.showLoginModal).toHaveBeenCalledWith({
      referring_source: 'comment',
      trigger: 'reply',
    });
  });

  it('prevents duplicate reply forms while waiting for CSRF token and clears pending state on timeout', () => {
    window.Forem = {
      initializeEnhancedCommentTextArea: jest.fn(),
    };
    document.head.innerHTML = '';
    window.initializeCommentsPage();

    const textNode = document.getElementById('body-42').firstChild;
    const range = document.createRange();
    range.setStart(textNode, 0);
    range.setEnd(textNode, textNode.textContent.length);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(range);

    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    document.dispatchEvent(
      new KeyboardEvent('keydown', {
        key: 'r',
        repeat: true,
        cancelable: true,
      }),
    );
    document.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'r', cancelable: true }),
    );
    document.getElementById('reply-42').click();

    jest.advanceTimersByTime(10);
    document.head.innerHTML = '<meta name="csrf-token" content="test-csrf" />';
    jest.advanceTimersByTime(35);

    const forms = document.querySelectorAll('#comment-node-42 form');
    expect(forms).toHaveLength(1);
    expect(document.getElementById('textarea-for-42').value).toBe(
      '> Insightful comment\n\n',
    );
    expect(
      document.querySelector('#comment-node-42 .comment__details').dataset
        .replyPending,
    ).toBeUndefined();

    // If waiting for CSRF times out, pending state is cleared so the user can retry.
    forms[0].remove();
    document
      .querySelector('#comment-node-42 .comment__details')
      .classList.remove('replying');
    document.head.innerHTML = '';
    document.getElementById('reply-42').click();
    expect(
      document.querySelector('#comment-node-42 .comment__details').dataset
        .replyPending,
    ).toBe('true');

    jest.advanceTimersByTime(8000);
    expect(
      document.querySelector('#comment-node-42 .comment__details').dataset
        .replyPending,
    ).toBeUndefined();

    document.head.innerHTML = '<meta name="csrf-token" content="test-csrf" />';
    document.getElementById('reply-42').click();
    jest.advanceTimersByTime(35);
    expect(document.querySelectorAll('#comment-node-42 form')).toHaveLength(1);
  });
});
