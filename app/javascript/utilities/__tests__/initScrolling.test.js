import '@testing-library/jest-dom';
import fs from 'fs';
import path from 'path';

const source = fs.readFileSync(
  path.resolve(
    __dirname,
    '../../../assets/javascripts/initializers/initScrolling.js',
  ),
  'utf8',
);

// The legacy asset is loaded by Sprockets. Isolate its page state per example.
function loadScrolling() {
  const bookmarks = jest.fn();
  const favorites = jest.fn();
  // eslint-disable-next-line no-new-func
  const start = new Function(
    'userData',
    'buildArticleHTML',
    'insertAfter',
    'initializeReadingListIcons',
    'initializeFavoritedMarkers',
    `var nextPage = 1; var fetching = false; var done = false;
     ${source}
     return { initScrolling, fetchNextPageIfNearBottom };`,
  );
  const handlers = start(
    () => null,
    ({ id }) =>
      `<article class="crayons-story" id="article-link-${id}"></article>`,
    (node, anchor) => anchor.after(node),
    bookmarks,
    favorites,
  );
  return { ...handlers, bookmarks, favorites };
}

const response = (data) => ({ json: async () => data });
const flushRequests = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('shared infinite scrolling', () => {
  const originalFetch = window.fetch;
  beforeEach(() => {
    window.fetch = jest.fn();
    document.body.innerHTML = `
      <main id="main-content">
        <div id="index-container" data-params="{}"></div>
        <div id="substories"><article class="crayons-story"></article></div>
        <div id="loading-articles"></div>
      </main>`;
  });

  afterEach(() => {
    window.fetch = originalFetch;
    localStorage.removeItem('current_feed');
    document.body.innerHTML = '';
    jest.restoreAllMocks();
  });

  it.each([
    [
      'dashboard follows',
      '<main id="user-dashboard"><div id="following-wrapper"></div></main>',
    ],
    [
      'disabled pagination',
      '<div id="index-container" data-disable-infinite-scroll="true"></div>',
    ],
  ])('does not poll %s', (_context, html) => {
    document.body.innerHTML = html;
    const timer = jest.spyOn(window, 'setInterval');
    loadScrolling().initScrolling();
    expect(timer).not.toHaveBeenCalled();
    expect(window.fetch).not.toHaveBeenCalled();
  });

  it.each([
    ['latest', 'following', '/stories/feed/latest/?page=3&type_of=following'],
    ['base-feed', 'discover', '/stories/feed/?page=3&type_of=discover'],
  ])(
    'paginates the %s home feed once and stops at the end',
    async (feed, type, url) => {
      Object.assign(document.getElementById('index-container').dataset, {
        feed,
        feedUseStoriesEndpoint: 'true',
        feedContextType: 'home',
      });
      localStorage.setItem('current_feed', type);
      window.fetch
        .mockResolvedValueOnce(response([{ id: 24 }]))
        .mockResolvedValueOnce(response([]));
      const { fetchNextPageIfNearBottom, bookmarks, favorites } =
        loadScrolling();

      fetchNextPageIfNearBottom();
      fetchNextPageIfNearBottom();
      await flushRequests();
      expect(window.fetch).toHaveBeenCalledTimes(1);
      expect(window.fetch).toHaveBeenCalledWith(
        url,
        expect.objectContaining({ credentials: 'same-origin' }),
      );
      expect(
        document.querySelector('.paged-stories #article-link-24'),
      ).toBeInTheDocument();
      expect(bookmarks).toHaveBeenCalledTimes(1);
      expect(favorites).toHaveBeenCalledTimes(1);

      fetchNextPageIfNearBottom();
      await flushRequests();
      expect(window.fetch.mock.calls[1][0]).toBe(
        url.replace('page=3', 'page=4'),
      );
      expect(document.getElementById('loading-articles')).not.toBeVisible();
      fetchNextPageIfNearBottom();
      expect(window.fetch).toHaveBeenCalledTimes(2);
    },
  );

  it('keeps tag filters and approval requirements on search-backed feeds', async () => {
    Object.assign(document.getElementById('index-container').dataset, {
      feed: 'latest',
      tag: 'ruby',
      requiresApproval: 'true',
      feedUseStoriesEndpoint: 'true',
    });
    window.fetch.mockResolvedValueOnce(response({ result: [{ id: 42 }] }));
    loadScrolling().fetchNextPageIfNearBottom();
    await flushRequests();

    const { pathname, searchParams } = new URL(
      window.fetch.mock.calls[0][0],
      window.location.href,
    );
    expect(pathname).toBe('/search/feed_content');
    expect(searchParams.getAll('tag_names[]')).toEqual(['ruby']);
    expect(searchParams.get('approved')).toBe('true');
    expect(searchParams.get('page')).toBe('1');
    expect(
      document.querySelector('.paged-stories #article-link-42'),
    ).toBeInTheDocument();
  });

  it('sorts top timeframe feeds by score with a cutoff', async () => {
    const articlesSince = '2026-12-13T00:00:00Z';
    Object.assign(document.getElementById('index-container').dataset, {
      feed: 'week',
      tag: 'api',
      articlesSince,
      params: JSON.stringify({
        sort_by: 'hotness_score',
        sort_direction: 'desc',
      }),
    });
    window.fetch.mockResolvedValueOnce(response({ result: [{ id: 77 }] }));
    loadScrolling().fetchNextPageIfNearBottom();
    await flushRequests();

    const { pathname, searchParams } = new URL(
      window.fetch.mock.calls[0][0],
      window.location.href,
    );
    expect(pathname).toBe('/search/feed_content');
    expect(searchParams.get('sort_by')).toBe('score');
    expect(searchParams.get('sort_direction')).toBe('desc');
    expect(searchParams.get('published_at[gte]')).toBe(articlesSince);
    expect(searchParams.getAll('tag_names[]')).toEqual(['api']);
  });

  it('sorts infinity top feeds by score without a cutoff', async () => {
    Object.assign(document.getElementById('index-container').dataset, {
      feed: 'infinity',
      tag: 'api',
      articlesSince: '2021-12-20T00:00:00Z',
      params: JSON.stringify({
        sort_by: 'hotness_score',
        sort_direction: 'desc',
      }),
    });
    window.fetch.mockResolvedValueOnce(response({ result: [{ id: 88 }] }));
    loadScrolling().fetchNextPageIfNearBottom();
    await flushRequests();

    const { pathname, searchParams } = new URL(
      window.fetch.mock.calls[0][0],
      window.location.href,
    );
    expect(pathname).toBe('/search/feed_content');
    expect(searchParams.get('sort_by')).toBe('score');
    expect(searchParams.get('published_at[gte]')).toBeNull();
  });

  it('appends tagged videos once and skips videos already on the page', async () => {
    Object.assign(document.getElementById('index-container').dataset, {
      which: 'videos',
      params: JSON.stringify({ tag: 'ruby' }),
    });
    document.getElementById('main-content').innerHTML +=
      '<div class="js-video-collection"><a id="video-article-1"></a></div>';
    const video = {
      id: 2,
      video: 'https://www.youtube.com/embed/demo',
      path: '/alex/demo',
      title: 'A & B <b>talk</b>',
      user: { name: 'Alex' },
    };
    window.fetch
      .mockResolvedValueOnce(response([{ ...video, id: 1 }, video]))
      .mockResolvedValueOnce(response([]));
    const { fetchNextPageIfNearBottom } = loadScrolling();
    fetchNextPageIfNearBottom();
    fetchNextPageIfNearBottom();
    await flushRequests();
    expect(window.fetch).toHaveBeenCalledTimes(1);
    const { pathname, searchParams } = new URL(
      window.fetch.mock.calls[0][0],
      window.location.href,
    );
    expect(pathname).toBe('/api/videos');
    expect(searchParams.get('tag')).toBe('ruby');
    expect(searchParams.get('page')).toBe('1');
    expect(document.querySelectorAll('.js-video-collection a')).toHaveLength(2);
    expect(document.getElementById('video-article-2')).toHaveAttribute(
      'href',
      video.path,
    );
    expect(document.querySelector('#video-article-2 h2')).toHaveTextContent(
      video.title,
    );

    fetchNextPageIfNearBottom();
    await flushRequests();
    fetchNextPageIfNearBottom();
    expect(window.fetch).toHaveBeenCalledTimes(2);
    expect(document.getElementById('loading-articles')).not.toBeVisible();
  });
});
