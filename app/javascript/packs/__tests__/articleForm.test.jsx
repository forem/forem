import '@testing-library/jest-dom';

const mockGetUserDataAndCsrfToken = jest.fn();
const mockArticleForm = jest.fn(() => null);

jest.mock('@utilities/getUserDataAndCsrfToken', () => ({
  getUserDataAndCsrfToken: mockGetUserDataAndCsrfToken,
}));
jest.mock('../../article-form/articleForm', () => ({
  ArticleForm: mockArticleForm,
}));
jest.mock('../../Snackbar', () => ({ Snackbar: () => null }));

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('articleForm pack', () => {
  beforeEach(() => {
    jest.resetModules();
    mockGetUserDataAndCsrfToken.mockReset();
    mockArticleForm.mockClear();
    window.InstantClick = { on: jest.fn() };
    document.body.innerHTML = `
      <main data-article="{}" data-version="v2">
        <form aria-busy="true">
          <span data-editor-loading>Loading</span>
          <a data-editor-reload>Reload</a>
        </form>
      </main>`;
  });

  afterEach(() => {
    jest.restoreAllMocks();
    delete HTMLDocument.prototype.ready;
    delete window.InstantClick;
    delete window.currentUser;
    delete window.csrfToken;
    document.body.innerHTML = '';
  });

  it('offers a reload and mounts once when user data arrives after timeout', async () => {
    jest.spyOn(console, 'error').mockImplementation(() => {});
    mockGetUserDataAndCsrfToken
      .mockRejectedValueOnce(new Error('timeout'))
      .mockResolvedValueOnce({ currentUser: { id: 1 }, csrfToken: 'token' });

    await import('../articleForm');
    await flush();
    expect(mockArticleForm).not.toHaveBeenCalled();
    expect(document.querySelector('form')).not.toHaveAttribute('aria-busy');
    expect(document.querySelector('[data-editor-loading]')).toHaveClass(
      'hidden',
    );
    expect(document.querySelector('[data-editor-reload]')).not.toHaveClass(
      'hidden',
    );

    document.dispatchEvent(new CustomEvent('forem:userDataLoaded'));
    await flush();
    document.dispatchEvent(new CustomEvent('forem:userDataLoaded'));
    await flush();
    expect(mockArticleForm).toHaveBeenCalledTimes(1);
    expect(mockGetUserDataAndCsrfToken).toHaveBeenCalledTimes(2);
  });

  it('retries a detached loading shell once when InstantClick restores it', async () => {
    let resolve;
    const data = { currentUser: { id: 1 }, csrfToken: 'token' };
    mockGetUserDataAndCsrfToken
      .mockImplementationOnce(
        () =>
          new Promise((done) => {
            resolve = done;
          }),
      )
      .mockResolvedValueOnce(data);
    await import('../articleForm');
    await flush();
    const root = document.querySelector('main');
    root.remove();
    resolve(data);
    await flush();
    expect(mockArticleForm).not.toHaveBeenCalled();
    expect(root).not.toHaveAttribute('data-form-initialized');

    const [, restore] = window.InstantClick.on.mock.calls.find(
      ([event]) => event === 'restore',
    );
    document.body.appendChild(root);
    restore();
    await flush();
    restore();
    await flush();
    expect(mockArticleForm).toHaveBeenCalledTimes(1);
    expect(mockGetUserDataAndCsrfToken).toHaveBeenCalledTimes(2);
  });

  it('can mount without InstantClick on a standalone page', async () => {
    delete window.InstantClick;
    mockGetUserDataAndCsrfToken.mockResolvedValueOnce({
      currentUser: { id: 1 },
      csrfToken: 'token',
    });
    await import('../articleForm');
    await flush();
    expect(mockArticleForm).toHaveBeenCalledTimes(1);
  });

  it('disables panel events while away and restores them on Back', async () => {
    document.body.insertAdjacentHTML(
      'beforeend',
      `<div id="editor-guide-sidecar" class="editor-panel hidden">
        <button class="editor-panel__close">Close</button>
      </div>`,
    );
    mockGetUserDataAndCsrfToken.mockResolvedValueOnce({
      currentUser: { id: 1 },
      csrfToken: 'token',
    });
    await import('../articleForm');
    await flush();

    const [, change] = window.InstantClick.on.mock.calls.find(
      ([event]) => event === 'change',
    );
    const [, restore] = window.InstantClick.on.mock.calls.find(
      ([event]) => event === 'restore',
    );
    const root = document.querySelector('main');
    const guide = document.getElementById('editor-guide-sidecar');
    const toggleGuide = () =>
      document.dispatchEvent(new CustomEvent('toggle-editor-guide'));

    try {
      toggleGuide();
      expect(guide).not.toHaveClass('hidden');
      document.body.replaceChildren();
      change();
      toggleGuide();
      expect(guide).not.toHaveClass('hidden');

      document.body.append(root, guide);
      restore();
      toggleGuide();
      expect(guide).toHaveClass('hidden');
      expect(mockArticleForm).toHaveBeenCalledTimes(1);
    } finally {
      document.body.replaceChildren();
      change();
    }
  });

  it('waits for matching account data without confusing the viewer with the author', async () => {
    jest.spyOn(console, 'error').mockImplementation(() => {});
    const root = document.querySelector('main');
    root.dataset.editorViewerId = '42';
    root.dataset.article = JSON.stringify({ user_id: 4 });
    mockGetUserDataAndCsrfToken
      .mockResolvedValueOnce({ currentUser: { id: 4 }, csrfToken: 'old' })
      .mockResolvedValueOnce({ currentUser: { id: 42 }, csrfToken: 'new' });
    await import('../articleForm');
    await flush();
    expect(mockArticleForm).not.toHaveBeenCalled();
    expect(window.csrfToken).toBeUndefined();
    expect(root.querySelector('[data-editor-reload]')).toBeVisible();

    document.dispatchEvent(new CustomEvent('forem:userDataLoaded'));
    await flush();
    expect(mockArticleForm).toHaveBeenCalledTimes(1);
    expect(mockArticleForm.mock.calls[0][0].viewerId).toBe('42');
    expect(window.csrfToken).toBe('new');
  });

  it('does not initialize a different page after navigation', async () => {
    jest.spyOn(console, 'error').mockImplementation(() => {});
    mockGetUserDataAndCsrfToken.mockRejectedValueOnce(new Error('timeout'));
    await import('../articleForm');
    await flush();
    document.body.innerHTML = '<main>Dashboard</main>';
    document.dispatchEvent(new CustomEvent('forem:userDataLoaded'));
    await flush();
    expect(mockGetUserDataAndCsrfToken).toHaveBeenCalledTimes(1);
    expect(mockArticleForm).not.toHaveBeenCalled();
    expect(document.querySelector('main')).not.toHaveAttribute(
      'data-form-initialized',
    );
  });
});
