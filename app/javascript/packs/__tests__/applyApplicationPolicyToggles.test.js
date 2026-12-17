import '@testing-library/jest-dom';

const mockGetUserDataAndCsrfTokenSafely = jest.fn();

jest.mock('@utilities/getUserDataAndCsrfToken', () => ({
  getUserDataAndCsrfTokenSafely: (...args) =>
    mockGetUserDataAndCsrfTokenSafely(...args),
}));

describe('applyApplicationPolicyToggles pack', () => {
  let changeListeners;

  beforeEach(() => {
    jest.resetModules();
    mockGetUserDataAndCsrfTokenSafely.mockReset();
    changeListeners = [];
    delete window.__foremPolicyTogglesListenerAttached;
    window.InstantClick = {
      on: jest.fn((event, callback) => {
        if (event === 'change') {
          changeListeners.push(callback);
        }
      }),
    };
    document.body.innerHTML = `
      <div class="js-policy-comment-create hidden" id="comment-form-wrapper"></div>
      <div class="js-policy-article-create" id="create-post-wrapper"></div>
    `;
  });

  afterEach(() => {
    delete window.InstantClick;
    delete window.__foremPolicyTogglesListenerAttached;
  });

  it('toggles visibility on load, InstantClick change, and fresh user data arrival', async () => {
    mockGetUserDataAndCsrfTokenSafely.mockResolvedValueOnce({
      currentUser: {
        policies: [
          { dom_class: 'js-policy-comment-create', visible: false },
          { dom_class: 'js-policy-article-create', visible: false },
        ],
      },
    });

    await import('../applyApplicationPolicyToggles');
    await Promise.resolve();

    expect(document.getElementById('comment-form-wrapper')).toHaveClass(
      'hidden',
    );
    expect(document.getElementById('create-post-wrapper')).toHaveClass(
      'hidden',
    );
    expect(window.InstantClick.on).toHaveBeenCalledTimes(1);

    mockGetUserDataAndCsrfTokenSafely.mockResolvedValueOnce({
      currentUser: {
        policies: [
          { dom_class: 'js-policy-comment-create', visible: true },
          { dom_class: 'js-policy-article-create', visible: true },
        ],
      },
    });
    document.dispatchEvent(new CustomEvent('forem:userDataLoaded'));
    await Promise.resolve();

    expect(document.getElementById('comment-form-wrapper')).not.toHaveClass(
      'hidden',
    );
    expect(document.getElementById('create-post-wrapper')).not.toHaveClass(
      'hidden',
    );

    document.body.innerHTML = `
      <div class="js-policy-comment-create hidden" id="next-page-comment-form"></div>
    `;
    mockGetUserDataAndCsrfTokenSafely.mockResolvedValueOnce({
      currentUser: {
        policies: [{ dom_class: 'js-policy-comment-create', visible: true }],
      },
    });
    await changeListeners[0]();

    expect(document.getElementById('next-page-comment-form')).not.toHaveClass(
      'hidden',
    );
  });
});
