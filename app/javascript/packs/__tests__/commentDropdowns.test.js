const mockInitializeDropdown = jest.fn(() => ({ closeDropdown: jest.fn() }));
const mockRepositionListener = jest.fn();

jest.mock('@utilities/dropdownUtils', () => ({
  initializeDropdown: (...args) => mockInitializeDropdown(...args),
  getDropdownRepositionListener: () => mockRepositionListener,
}));

jest.mock('@utilities/locale', () => ({
  locale: (key) => key,
}));

jest.mock('@utilities/runtime', () => ({
  copyToClipboard: jest.fn(() => Promise.resolve()),
}));

function buildCommentHtml(id, { withPlaceholder = false } = {}) {
  const previewHtml = withPlaceholder
    ? `<span class="preview-card-placeholder" data-js-comment-user-id="${id}" data-js-dropdown-content-id="comment-profile-preview-${id}"></span>`
    : `<div id="comment-profile-preview-${id}">Preview ${id}</div>`;

  return `
    <div class="comment-node" id="comment-${id}">
      <button id="comment-dropdown-trigger-${id}" aria-controls="comment-dropdown-${id}"></button>
      <div id="comment-dropdown-${id}">
        <div class="report-abuse-link-wrapper" data-path="/report-abuse?id=${id}"></div>
        <a class="permalink-copybtn" href="/comments/${id}">Copy</a>
      </div>
      <button id="comment-profile-preview-trigger-${id}" aria-controls="comment-profile-preview-${id}"></button>
      ${previewHtml}
    </div>
  `;
}

describe('commentDropdowns pack', () => {
  let originalFetch;

  beforeEach(() => {
    jest.resetModules();
    mockInitializeDropdown.mockClear();
    mockRepositionListener.mockClear();
    originalFetch = window.fetch;
    global.InstantClick = { on: jest.fn() };
    document.body.innerHTML = '';
  });

  afterEach(() => {
    window.fetch = originalFetch;
    delete global.InstantClick;
    jest.restoreAllMocks();
  });

  it('initializes existing dropdowns before observing so report-abuse injection triggers zero rescans', async () => {
    const commentsHtml = Array.from({ length: 25 }, (_, i) =>
      buildCommentHtml(i + 1),
    ).join('');
    document.body.innerHTML = `<div id="comment-trees-container">${commentsHtml}</div>`;

    const querySpy = jest.spyOn(document, 'querySelectorAll');

    jest.isolateModules(() => {
      require('../commentDropdowns');
    });

    // Flush MutationObserver microtasks
    await Promise.resolve();
    await Promise.resolve();

    expect(querySpy).toHaveBeenCalledTimes(1);
    expect(mockInitializeDropdown).toHaveBeenCalledTimes(50);

    const firstAbuseLink = document.querySelector(
      '#comment-dropdown-1 .report-abuse-link-wrapper a',
    );
    expect(firstAbuseLink).not.toBeNull();
    expect(firstAbuseLink.getAttribute('href')).toBe('/report-abuse?id=1');
  });

  it('coalesces multiple added comment mutations into one scan and initializes fetched preview cards', async () => {
    document.body.innerHTML = `<div id="comment-trees-container">${buildCommentHtml(1)}</div>`;

    window.fetch = jest.fn(() =>
      Promise.resolve({
        ok: true,
        text: () => Promise.resolve('<div class="preview-card">Loaded</div>'),
      }),
    );

    const querySpy = jest.spyOn(document, 'querySelectorAll');

    jest.isolateModules(() => {
      require('../commentDropdowns');
    });

    await Promise.resolve();
    expect(querySpy).toHaveBeenCalledTimes(1);
    expect(mockInitializeDropdown).toHaveBeenCalledTimes(2);

    querySpy.mockClear();
    mockInitializeDropdown.mockClear();

    const container = document.getElementById('comment-trees-container');
    for (let id = 2; id <= 11; id += 1) {
      const wrapper = document.createElement('div');
      wrapper.innerHTML = buildCommentHtml(id, { withPlaceholder: true });
      container.appendChild(wrapper.firstElementChild);
    }

    // First MutationObserver batch: 10 added comments -> coalesced into 1 scan
    await Promise.resolve();
    expect(querySpy).toHaveBeenCalledTimes(1);
    // 10 comment options dropdowns initialized now; profile preview triggers wait for fetch
    expect(mockInitializeDropdown).toHaveBeenCalledTimes(10);
    expect(window.fetch).toHaveBeenCalledTimes(10);

    // Wait for async preview card fetches and replaceChild mutations to complete
    await new Promise((resolve) => {
      setTimeout(resolve, 0);
    });

    // All 10 profile preview triggers are now initialized after placeholder replacement
    expect(mockInitializeDropdown).toHaveBeenCalledTimes(20);
    for (let id = 2; id <= 11; id += 1) {
      expect(
        document.getElementById(`comment-profile-preview-trigger-${id}`).dataset
          .initialized,
      ).toBe('true');
    }
  });

  it('ignores pure node removals without rescanning dropdowns', async () => {
    document.body.innerHTML = `<div id="comment-trees-container">${buildCommentHtml(1)}${buildCommentHtml(2)}</div>`;

    const querySpy = jest.spyOn(document, 'querySelectorAll');

    jest.isolateModules(() => {
      require('../commentDropdowns');
    });

    await Promise.resolve();
    querySpy.mockClear();

    document.getElementById('comment-2').remove();
    await Promise.resolve();
    await Promise.resolve();

    expect(querySpy).not.toHaveBeenCalled();
  });

  it.each([
    [
      'an HTTP error',
      {
        ok: false,
        text: async () => '<div class="error-page">Service unavailable</div>',
      },
    ],
    [
      'a redirect',
      {
        ok: true,
        redirected: true,
        text: async () => '<div class="error-page">Sign in</div>',
      },
    ],
    ['an empty response', { ok: true, text: async () => '' }],
  ])(
    'does not install %s as a profile preview',
    async (_description, response) => {
      document.body.innerHTML = '<div id="comment-trees-container"></div>';
      window.fetch = jest.fn().mockResolvedValue(response);
      jest.isolateModules(() => {
        require('../commentDropdowns');
      });
      const container = document.getElementById('comment-trees-container');
      container.insertAdjacentHTML(
        'beforeend',
        buildCommentHtml(1, { withPlaceholder: true }),
      );
      await new Promise((resolve) => setTimeout(resolve, 0));
      expect(
        container.querySelector('.preview-card-placeholder'),
      ).not.toBeNull();
      expect(container.querySelector('.error-page')).toBeNull();
      expect(
        document.getElementById('comment-profile-preview-trigger-1').dataset
          .initialized,
      ).toBeUndefined();
    },
  );

  it('ignores a fetched profile card after the associated comment disappears', async () => {
    document.body.innerHTML = '<div id="comment-trees-container"></div>';
    let resolveFetch;
    window.fetch = jest.fn(
      () =>
        new Promise((resolve) => {
          resolveFetch = resolve;
        }),
    );
    jest.isolateModules(() => {
      require('../commentDropdowns');
    });
    const container = document.getElementById('comment-trees-container');
    container.insertAdjacentHTML(
      'beforeend',
      buildCommentHtml(1, { withPlaceholder: true }),
    );
    await Promise.resolve();
    const comment = document.getElementById('comment-1');
    comment.remove();
    resolveFetch({
      ok: true,
      text: async () => '<div class="preview-card">Loaded</div>',
    });
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(comment.querySelector('.preview-card-placeholder')).not.toBeNull();
    expect(comment.querySelector('.preview-card')).toBeNull();
  });

  it('leaves the comment intact when loading the preview fails', async () => {
    document.body.innerHTML = '<div id="comment-trees-container"></div>';
    window.fetch = jest.fn().mockRejectedValue(new Error('Network error'));
    jest.isolateModules(() => {
      require('../commentDropdowns');
    });
    const container = document.getElementById('comment-trees-container');
    container.insertAdjacentHTML(
      'beforeend',
      buildCommentHtml(1, { withPlaceholder: true }),
    );
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(container.querySelector('.preview-card-placeholder')).not.toBeNull();
    expect(
      document.getElementById('comment-dropdown-trigger-1').dataset.initialized,
    ).toBe('true');
  });
});
