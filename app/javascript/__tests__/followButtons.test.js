import '@testing-library/jest-dom';
import {
  FOLLOW_BUTTON_STATUS_CACHE_KEY,
} from '../utilities/followButtonStatusCache';

jest.mock('../topNavigation/utilities', () => ({
  getInstantClick: jest.fn(() =>
    Promise.resolve({
      on: jest.fn(),
    }),
  ),
}));

jest.mock('../utilities/waitOnBaseData', () => ({
  waitOnBaseData: jest.fn(() => Promise.resolve()),
}));

const flushPromises = async () => {
  await Promise.resolve();
  await Promise.resolve();
  await new Promise((resolve) => setTimeout(resolve, 0));
};

const bulkFollowButton = ({ id = 42, name = 'Sloan', style = 'default' } = {}) =>
  `<div data-follow-button-container>
    <button
      class="crayons-btn whitespace-nowrap follow-action-button follow-user"
      data-info='{"id":${id},"className":"User","name":"${name}","style":"${style}"}'
    >
      Follow
    </button>
  </div>`;

describe('followButtons', () => {
  beforeEach(() => {
    jest.resetModules();
    window.localStorage.clear();
    document.head.innerHTML = '';
    document.body.replaceWith(document.createElement('body'));
    document.body.innerHTML = `
      <div
        id="i18n-translations"
        data-translations='{"en":{"core":{"follow":"Follow","follow_back":"Follow back","following":"Following","edit_profile":"Edit profile"}}}'
      ></div>
      ${bulkFollowButton()}
    `;
    document.body.dataset.userStatus = 'logged-in';
    document.body.dataset.loaded = 'true';
    document.body.dataset.locale = 'en';
    document.body.removeAttribute('data-follow-handler-initialized');

    global.fetch = jest.fn();
    global.browserStoreCache = jest.fn();
    global.showLoginModal = jest.fn();
    global.showModalAfterError = jest.fn();
    global.userData = jest.fn(() => ({ followed_tags: '[]' }));
    global.getCsrfToken = jest.fn(() => Promise.resolve('csrf-token'));
    global.sendFetch = jest.fn(() => jest.fn(() => Promise.resolve({ status: 200 })));
  });

  afterEach(() => {
    delete global.browserStoreCache;
    delete global.fetch;
    delete global.getCsrfToken;
    delete global.sendFetch;
    delete global.showLoginModal;
    delete global.showModalAfterError;
    delete global.userData;
    window.localStorage.clear();
  });

  it('shows a cached non-default status immediately, then swaps to the fetched default state', async () => {
    window.localStorage.setItem(
      FOLLOW_BUTTON_STATUS_CACHE_KEY,
      JSON.stringify({
        'User:42': { status: 'mutual', updatedAt: Date.now() },
      }),
    );

    let resolveFetch;
    global.fetch.mockImplementation(
      () =>
        new Promise((resolve) => {
          resolveFetch = resolve;
        }),
    );

    require('../packs/followButtons');

    const button = document.querySelector('.follow-action-button');
    await flushPromises();
    expect(button).toHaveTextContent('Following');

    resolveFetch({
      json: () =>
        Promise.resolve({
          42: 'false',
        }),
    });

    await flushPromises();

    expect(button).toHaveTextContent('Follow');
    expect(window.localStorage.getItem(FOLLOW_BUTTON_STATUS_CACHE_KEY)).toBeNull();
  });

  it('clears the cached follow status when a follow button is clicked', async () => {
    global.fetch.mockResolvedValue({
      json: () =>
        Promise.resolve({
          42: 'false',
        }),
    });

    require('../packs/followButtons');
    const button = document.querySelector('.follow-action-button');
    await flushPromises();

    // Simulate a cache entry that might exist from a previous page load
    window.localStorage.setItem(
      FOLLOW_BUTTON_STATUS_CACHE_KEY,
      JSON.stringify({
        'User:42': { status: 'mutual', updatedAt: Date.now() },
      }),
    );

    expect(window.localStorage.getItem(FOLLOW_BUTTON_STATUS_CACHE_KEY)).not.toBeNull();

    button.click();

    // After clicking, the cache entry for this followable should have been removed
    // to prevent stale state on the next page load
    const cacheAfterClick = window.localStorage.getItem(FOLLOW_BUTTON_STATUS_CACHE_KEY);
    expect(cacheAfterClick === null || !JSON.parse(cacheAfterClick)['User:42']).toBe(true);

    await flushPromises();
  });

  it.each([
    ['mutual', 'true'],
    ['follow-back', 'false'],
  ])(
    'clears cached %s context after receiving status %s',
    async (cachedStatus, fetchedStatus) => {
      window.localStorage.setItem(
        FOLLOW_BUTTON_STATUS_CACHE_KEY,
        JSON.stringify({
          'User:42': { status: cachedStatus, updatedAt: Date.now() },
        }),
      );
      global.fetch.mockResolvedValue({
        json: () => Promise.resolve({ 42: fetchedStatus }),
      });

      require('../packs/followButtons');
      const button = document.querySelector('.follow-action-button');
      await flushPromises();

      if (fetchedStatus === 'false') {
        button.click();
        await flushPromises();
        expect(button.textContent).toBe('Following');
      }

      button.click();
      await flushPromises();
      expect(button.textContent).toBe('Follow');
      expect(button).toHaveAttribute('aria-label', 'Follow user: Sloan');
    },
  );

  it('still offers Follow back after unfollowing a mutual follower', async () => {
    global.fetch.mockResolvedValue({
      json: () => Promise.resolve({ 42: 'mutual' }),
    });
    require('../packs/followButtons');
    const button = document.querySelector('.follow-action-button');
    await flushPromises();

    button.click();
    await flushPromises();

    expect(button.textContent).toBe('Follow back');
    expect(button).toHaveAttribute('aria-label', 'Follow user back: Sloan');
  });

  it('fetches non-bulk follow status only once when mutations fire before waitOnBaseData resolves', async () => {
    let resolveBaseData;
    const baseDataPromise = new Promise((resolve) => {
      resolveBaseData = resolve;
    });
    const { waitOnBaseData } = require('../utilities/waitOnBaseData');
    waitOnBaseData.mockReturnValue(baseDataPromise);

    document.body.innerHTML = `
      <div
        id="i18n-translations"
        data-translations='{"en":{"core":{"follow":"Follow","follow_back":"Follow back","following":"Following","edit_profile":"Edit profile"}}}'
      ></div>
      <header>
        <button
          class="crayons-btn whitespace-nowrap follow-action-button"
          data-info='{"id":77,"className":"Organization","name":"Lang-Klein","style":"default"}'
        >
          Follow
        </button>
      </header>
      <main id="articles-list" data-follow-button-container="true">
        <div id="substories"></div>
      </main>
    `;

    global.fetch.mockResolvedValue({
      text: () => Promise.resolve('true'),
    });

    require('../packs/followButtons');

    // Simulate multiple DOM mutations inside #articles-list before waitOnBaseData resolves
    const substories = document.getElementById('substories');
    for (let i = 0; i < 4; i += 1) {
      const node = document.createElement('div');
      node.textContent = `item-${i}`;
      substories.appendChild(node);
    }
    await flushPromises();

    expect(global.fetch).not.toHaveBeenCalled();

    resolveBaseData();
    await flushPromises();

    const orgCalls = global.fetch.mock.calls.filter(([url]) =>
      String(url).includes('/follows/77?followable_type=Organization'),
    );
    expect(orgCalls).toHaveLength(1);

    const orgButton = document.querySelector('.follow-action-button');
    expect(orgButton).toHaveTextContent('Following');
    expect(orgButton.dataset.fetched).toBe('fetched');
  });

  it('hydrates follow buttons appended into a data-follow-button-container', async () => {
    document.body.innerHTML = `
      <div
        id="i18n-translations"
        data-translations='{"en":{"core":{"follow":"Follow","follow_back":"Follow back","following":"Following","edit_profile":"Edit profile"}}}'
      ></div>
      <main id="articles-list" data-follow-button-container="true">
        <div id="substories"></div>
      </main>
    `;

    global.fetch.mockResolvedValue({
      json: () => Promise.resolve({ 11: 'self' }),
    });

    require('../packs/followButtons');
    await flushPromises();
    expect(global.fetch).not.toHaveBeenCalled();

    const card = document.createElement('article');
    card.innerHTML = `
      <button
        class="crayons-btn whitespace-nowrap follow-action-button follow-user"
        data-info='{"id":11,"className":"User","name":"Admin McAdmin","style":"full"}'
      >
        Follow
      </button>
    `;
    document.getElementById('substories').appendChild(card);
    await flushPromises();

    const appendedButton = card.querySelector('.follow-action-button');
    expect(global.fetch).toHaveBeenCalledTimes(1);
    expect(appendedButton).toHaveTextContent('Edit profile');
    expect(appendedButton.dataset.verb).toBe('self');
  });

  it('hydrates a detached non-bulk button when waitOnBaseData resolves so InstantClick restore works', async () => {
    let resolveBaseData;
    const baseDataPromise = new Promise((resolve) => {
      resolveBaseData = resolve;
    });
    const { waitOnBaseData } = require('../utilities/waitOnBaseData');
    waitOnBaseData.mockReturnValue(baseDataPromise);

    document.body.innerHTML = `
      <div
        id="i18n-translations"
        data-translations='{"en":{"core":{"follow":"Follow","follow_back":"Follow back","following":"Following","edit_profile":"Edit profile"}}}'
      ></div>
      <header id="org-header">
        <button
          class="crayons-btn whitespace-nowrap follow-action-button"
          data-info='{"id":77,"className":"Organization","name":"Lang-Klein","style":"default"}'
        >
          Follow
        </button>
      </header>
    `;

    global.fetch.mockResolvedValue({
      text: () => Promise.resolve('true'),
    });

    require('../packs/followButtons');

    const header = document.getElementById('org-header');
    const orgButton = header.querySelector('.follow-action-button');
    expect(orgButton.dataset.fetched).toBe('pending');
    expect(global.fetch).not.toHaveBeenCalled();

    // Simulate InstantClick detaching #page-content into history cache before base data resolves
    header.remove();

    resolveBaseData();
    await flushPromises();

    // Simulate InstantClick restoring the cached node on Back navigation
    document.body.appendChild(header);

    const orgCalls = global.fetch.mock.calls.filter(([url]) =>
      String(url).includes('/follows/77?followable_type=Organization'),
    );
    expect(orgCalls).toHaveLength(1);
    expect(orgButton).toHaveTextContent('Following');
    expect(orgButton.dataset.fetched).toBe('fetched');
  });
});
