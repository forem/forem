import { h } from 'preact';
import { fireEvent, render, waitFor } from '@testing-library/preact';
import { axe } from 'jest-axe';
import fetch from 'jest-fetch-mock';
import { ReadingList } from '../readingList';

jest.mock('@utilities/http/csrfToken', () => ({
  getCSRFToken: jest.fn(() => Promise.resolve('this-is-a-csrf-token')),
}));

describe('<ReadingList />', () => {
  const mockViewport = (desktop = true) => {
    global.window.matchMedia = jest.fn((query) => ({
      matches: query.includes(desktop ? 'min-width' : 'max-width'),
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
  };

  const buildItem = ({ id = 1234567, title = "What's in your database?", tagList = ['css', 'discuss'] } = {}) => ({
    id,
    category: 'readinglist',
    status: 'valid',
    user_id: 1234,
    reactable: {
      id: id + 1000,
      body_text: 'Some body text',
      class_name: 'Article',
      path: `/bobbytables/post-${id}`,
      readable_publish_date_string: 'Jun 22',
      reading_time: 0,
      tag_list: tagList,
      tags: tagList.map((name) => ({ name, keywords_for_search: '' })),
      title,
      user: {
        id: 318840,
        name: 'Bobby Tables',
        profile_image_90: 'https://picsum.photos/90/90',
        username: 'bobbytables',
      },
    },
    last_indexed_at: '2019-06-22T22:03:21.556Z',
  });

  const getMockResponse = ({ title = "What's in your database?", tagList = ['css', 'discuss'], total = 1, empty = false, items } = {}) =>
    JSON.stringify({
      result: empty ? [] : items || [buildItem({ title, tagList })],
      total,
    });

  const deferredResponse = (opts) => {
    let resolve;
    let reject;
    const promise = new Promise((res, rej) => {
      resolve = () => res({ ok: true, json: () => Promise.resolve(JSON.parse(getMockResponse(opts))) });
      reject = (err = new Error('Network error')) => rej(err);
    });
    return { promise, resolve, reject };
  };

  const popstateTo = (url) => {
    window.history.replaceState(null, '', url);
    window.dispatchEvent(new PopStateEvent('popstate'));
  };

  const setLocaleTranslations = (loc, readingListStrings) => {
    let el = document.getElementById('i18n-translations');
    if (!el) {
      el = document.createElement('div');
      el.id = 'i18n-translations';
      document.body.appendChild(el);
    }
    el.dataset.locale = loc;
    el.dataset.translations = JSON.stringify({
      [loc]: { core: { reading_list: readingListStrings } },
    });
  };

  beforeEach(() => {
    mockViewport(true);
    fetch.resetMocks();
    window.history.replaceState(null, '', '/readinglist');
    document.getElementById('i18n-translations')?.remove();
    delete document.body.dataset.locale;
    global.fetch = fetch;
    global.getCsrfToken = jest.fn(() => 'this-is-a-csrf-token');
  });

  afterEach(() => {
    document.getElementById('i18n-translations')?.remove();
    delete global.fetch;
    delete global.getCsrfToken;
  });

  it('should have no a11y violations', async () => {
    fetch.mockResponse(getMockResponse());

    const { container } = render(<ReadingList availableTags={['discuss']} />);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1));
    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  it('sorts items, syncs URL/archive hrefs, handles invalid sort, and restores history on popstate', async () => {
    window.history.replaceState(null, '', '/readinglist?sort=unexpected');
    fetch.mockResponse(getMockResponse());
    const { getByLabelText, getByText, unmount } = render(<ReadingList availableTags={['discuss']} />);
    const sortSelect = getByLabelText('Sort reading list');
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1));
    expect(sortSelect.value).toBe('newest');
    expect(fetch.mock.calls[0][0]).not.toContain('sort=');
    fireEvent.change(sortSelect, { target: { value: 'shortest' } });
    await waitFor(() => expect(window.location.search).toBe('?sort=shortest'));
    expect(fetch.mock.calls[1][0]).toContain('sort=shortest');
    expect(getByText('View archive').getAttribute('href')).toBe('/readinglist/archive?sort=shortest');
    fireEvent.change(sortSelect, { target: { value: 'longest' } });
    await waitFor(() => expect(window.location.search).toBe('?sort=longest'));
    expect(fetch.mock.calls[2][0]).toContain('sort=longest');
    // Browser Back restores previous sort state without pushing history
    popstateTo('/readinglist?sort=shortest');
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(4));
    expect(sortSelect.value).toBe('shortest');
    expect(fetch.mock.calls[3][0]).toContain('sort=shortest');
    fireEvent.click(getByText('View archive'));
    await waitFor(() => expect(window.location.pathname).toBe('/readinglist/archive'));
    expect(fetch.mock.calls[4][0]).toContain('sort=shortest');
    expect(getByText('View reading list').getAttribute('href')).toBe('/readinglist?sort=shortest');
    fireEvent.change(sortSelect, { target: { value: 'newest' } });
    await waitFor(() => expect(window.location.search).toBe(''));
    expect(fetch.mock.calls[5][0]).not.toContain('sort=');
    unmount();
    popstateTo('/readinglist?sort=oldest');
    expect(fetch).toHaveBeenCalledTimes(6);
  });

  it('preserves /locale/:locale prefixes in URLs/popstate and renders localized sort copy', async () => {
    setLocaleTranslations('fr', {
      filter_and_sort: 'Filtrer et trier',
      sort_aria_label: 'Trier la liste de lecture',
      sort_newest: 'Enregistrés récemment',
      sort_oldest: 'Enregistrés en premier',
      sort_shortest: 'Lecture la plus courte',
      sort_longest: 'Lecture la plus longue',
    });
    window.history.replaceState(null, '', '/locale/fr/readinglist/archive?sort=shortest');
    fetch.mockResponse(getMockResponse());

    const { getByLabelText, getByText } = render(<ReadingList availableTags={[]} statusView="archived" />);
    const sortSelect = getByLabelText('Trier la liste de lecture');
    expect(getByText('Filtrer et trier')).toBeTruthy();
    expect(Array.from(sortSelect.options).map((o) => o.textContent)).toEqual([
      'Enregistrés récemment',
      'Enregistrés en premier',
      'Lecture la plus courte',
      'Lecture la plus longue',
    ]);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1));
    expect(getByText('View reading list').getAttribute('href')).toBe('/locale/fr/readinglist?sort=shortest');

    fireEvent.change(sortSelect, { target: { value: 'longest' } });
    await waitFor(() => expect(window.location.pathname + window.location.search).toBe('/locale/fr/readinglist/archive?sort=longest'));

    popstateTo('/locale/fr/readinglist/archive?sort=shortest');
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3));
    expect(sortSelect.value).toBe('shortest');
    expect(fetch.mock.calls[2][0]).toContain('sort=shortest');

    fireEvent.click(getByText('View reading list'));
    await waitFor(() => expect(window.location.pathname + window.location.search).toBe('/locale/fr/readinglist?sort=shortest'));
  });

  it('restores a valid URL tag beyond page 1 and falls back to all tags when a persisted URL tag has zero matches', async () => {
    // Valid URL tag placed beyond page 1 by sorting
    window.history.replaceState(null, '', '/readinglist?selectedTag=ruby&sort=shortest');
    fetch
      .mockResponseOnce(getMockResponse({ title: 'Short CSS Post', tagList: ['css'], total: 81 }))
      .mockResponseOnce(getMockResponse({ title: 'Long Ruby Post', tagList: ['ruby'], total: 1 }));
    const first = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(first.getByText('Long Ruby Post')).toBeTruthy());
    expect(fetch.mock.calls[1][0]).toContain('tag_names%5B%5D=ruby');
    expect(fetch.mock.calls[1][0]).toContain('sort=shortest');
    expect(first.getByText('#ruby', { selector: 'nav a' }).className).toContain('crayons-link--current');
    expect(first.queryByText('Short CSS Post')).toBeNull();
    first.unmount();

    // Removed/empty URL tag falls back to all saved articles without pushing history (PR #20762)
    fetch.resetMocks();
    const pushStateSpy = jest.spyOn(window.history, 'pushState');
    window.history.replaceState(null, '', '/readinglist?selectedTag=removed&sort=shortest');
    fetch
      .mockResponseOnce(getMockResponse({ title: 'Saved CSS Post', tagList: ['css'], total: 10 }))
      .mockResponseOnce(getMockResponse({ empty: true, total: 0 }));
    const second = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(second.getByText('Saved CSS Post')).toBeTruthy());
    expect(second.getByText('Reading list (10)')).toBeTruthy();
    expect(second.getByLabelText('Sort reading list').value).toBe('shortest');
    expect(second.queryByText('#removed')).toBeNull();
    expect(pushStateSpy).not.toHaveBeenCalled();
    second.unmount();

    // Same all-tags fallback on mobile viewport without injecting removed tag into select
    mockViewport(false);
    fetch.resetMocks();
    window.history.replaceState(null, '', '/readinglist?selectedTag=removed&sort=shortest');
    fetch
      .mockResponseOnce(getMockResponse({ title: 'Saved CSS Post', tagList: ['css'], total: 10 }))
      .mockResponseOnce(getMockResponse({ empty: true, total: 0 }));
    const third = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(third.getByText('Saved CSS Post')).toBeTruthy());
    expect(Array.from(third.getByLabelText('Filter by tag').options).map((o) => o.value)).toEqual(['all tags', 'css']);
    expect(pushStateSpy).not.toHaveBeenCalled();
    pushStateSpy.mockRestore();
  });

  it('keeps a restored missing tag visible and clearable in the mobile filter, including on popstate', async () => {
    mockViewport(false);
    window.history.replaceState(null, '', '/readinglist?selectedTag=ruby&sort=shortest');
    fetch.mockResponse((req) => {
      if (req.url.includes('ruby')) {
        return Promise.resolve(getMockResponse({ title: 'Long Ruby Post', tagList: ['ruby'], total: 1 }));
      }
      if (req.url.includes('alpha')) {
        return Promise.resolve(getMockResponse({ empty: true, total: 0 }));
      }
      return Promise.resolve(getMockResponse({ title: 'Short CSS Post', tagList: ['css'], total: 1 }));
    });
    const { getByLabelText } = render(<ReadingList availableTags={[]} />);
    const tagSelect = getByLabelText('Filter by tag');
    await waitFor(() => expect(tagSelect.value).toBe('ruby'));
    fireEvent.change(tagSelect, { target: { value: 'all tags' } });
    await waitFor(() => expect(window.location.search).toBe('?sort=shortest'));
    expect(tagSelect.value).toBe('all tags');
    expect(fetch.mock.calls[2][0]).not.toContain('tag_names');
    expect(Array.from(tagSelect.options).map((o) => o.value)).toEqual(['all tags', 'css', 'ruby']);
    fireEvent.change(tagSelect, { target: { value: 'css' } });
    await waitFor(() => expect(window.location.search).toBe('?selectedTag=css&sort=shortest'));
    popstateTo('/readinglist?selectedTag=alpha&sort=shortest');
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(5));
    expect(tagSelect.value).toBe('alpha');
    expect(fetch.mock.calls[4][0]).toContain('tag_names%5B%5D=alpha');
    fireEvent.change(tagSelect, { target: { value: 'all tags' } });
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(6));
    expect(tagSelect.value).toBe('all tags');
    expect(fetch.mock.calls[5][0]).not.toContain('tag_names');
    expect(Array.from(tagSelect.options).map((o) => o.value)).toEqual(['all tags', 'css', 'ruby']);
  });

  it('preserves pending text filter when changing sort before a delayed response arrives', async () => {
    const delayedSearch = deferredResponse({ title: 'Stale Ruby Post' });
    fetch
      .mockResponseOnce(getMockResponse({ title: 'Initial Post' }))
      .mockImplementationOnce(() => delayedSearch.promise)
      .mockResponseOnce(getMockResponse({ title: 'Ruby Shortest Post' }));
    const { getByLabelText, getByText, queryByText } = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1));
    const searchInput = getByLabelText('Filter reading list by text');
    searchInput.value = 'ruby';
    fireEvent.keyUp(searchInput);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
    fireEvent.change(getByLabelText('Sort reading list'), { target: { value: 'shortest' } });
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3));
    expect(fetch.mock.calls[2][0]).toContain('search_fields=ruby');
    expect(fetch.mock.calls[2][0]).toContain('sort=shortest');
    delayedSearch.resolve();
    await waitFor(() => expect(getByText('Ruby Shortest Post')).toBeTruthy());
    expect(queryByText('Stale Ruby Post')).toBeNull();
  });

  it('initializes itemsLoaded and availableTags when a sort change supersedes initial load', async () => {
    const delayedInitial = deferredResponse({ title: 'Stale Initial', tagList: ['stale'], total: 9 });
    fetch
      .mockImplementationOnce(() => delayedInitial.promise)
      .mockResponseOnce(getMockResponse({ title: 'Sorted Post', tagList: ['css'], total: 1 }));
    const { getByLabelText, getByText, queryByText } = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1));
    fireEvent.change(getByLabelText('Sort reading list'), { target: { value: 'shortest' } });
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
    delayedInitial.resolve();
    await waitFor(() => expect(getByText('Sorted Post')).toBeTruthy());
    expect(getByText('Reading list (1)')).toBeTruthy();
    expect(getByText('#css', { selector: 'nav a' })).toBeTruthy();
    expect(queryByText('Stale Initial')).toBeNull();
  });

  it('prevents loadNextPage from racing with double-clicks or a debounced/in-flight text search', async () => {
    // 1. Rapid double-click on Load more only fetches page 1 once, then page 2 cleanly hides Load more
    const page1 = deferredResponse({ items: [buildItem({ id: 3, title: 'Item 3' }), buildItem({ id: 4, title: 'Item 4' })], total: 6 });
    const page2 = deferredResponse({ items: [buildItem({ id: 5, title: 'Item 5' }), buildItem({ id: 6, title: 'Item 6' })], total: 6 });
    fetch
      .mockResponseOnce(getMockResponse({ items: [buildItem({ id: 1, title: 'Item 1' }), buildItem({ id: 2, title: 'Item 2' })], total: 6 }))
      .mockImplementationOnce(() => page1.promise)
      .mockImplementationOnce(() => page2.promise);

    const first = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(first.getByText('Load more')).toBeTruthy());
    const loadMoreBtn = first.getByText('Load more');
    fireEvent.click(loadMoreBtn);
    fireEvent.click(loadMoreBtn);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
    expect(fetch.mock.calls[1][0]).toContain('page=1');
    await waitFor(() => expect(first.getByText('Load more').disabled).toBe(true));

    page1.resolve();
    await waitFor(() => expect(first.getByText('Item 4')).toBeTruthy());
    expect(first.getByText('Load more').disabled).toBe(false);

    fireEvent.click(first.getByText('Load more'));
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3));
    expect(fetch.mock.calls[2][0]).toContain('page=2');
    page2.resolve();
    await waitFor(() => expect(first.getByText('Item 6')).toBeTruthy());
    expect(first.queryByText('Load more')).toBeNull();
    first.unmount();

    // 2. Clicking Load more during debounced or in-flight text search is ignored
    fetch.resetMocks();
    const searchDeferred = deferredResponse({ items: [buildItem({ id: 99, title: 'Ruby Match' })], total: 1 });
    fetch
      .mockResponseOnce(getMockResponse({ items: [buildItem({ id: 10, title: 'Stale Row' })], total: 10 }))
      .mockImplementationOnce(() => searchDeferred.promise);

    const second = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(second.getByText('Load more')).toBeTruthy());
    const searchInput = second.getByLabelText('Filter reading list by text');
    searchInput.value = 'ruby';
    fireEvent.keyUp(searchInput);
    // Before 200ms debounce fires, Load more must be blocked
    fireEvent.click(second.getByText('Load more'));
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(fetch).toHaveBeenCalledTimes(1);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
    expect(fetch.mock.calls[1][0]).toContain('search_fields=ruby');
    expect(fetch.mock.calls[1][0]).toContain('page=0');
    // While page=0 search is in flight, Load more must remain blocked
    fireEvent.click(second.getByText('Load more'));
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(fetch).toHaveBeenCalledTimes(2);

    searchDeferred.resolve();
    await waitFor(() => expect(second.getByText('Ruby Match')).toBeTruthy());
    expect(second.queryByText('Stale Row')).toBeNull();
    expect(second.getByText('Reading list (1)')).toBeTruthy();
    expect(second.queryByText('Load more')).toBeNull();
  });

  it('handles failed sort requests with retry recovery and ignores stale failures after a newer success', async () => {
    fetch
      .mockResponseOnce(getMockResponse({ title: 'Initial Post', total: 1 }))
      .mockResponseOnce(JSON.stringify({ error: 'You need to sign in' }), { status: 401 })
      .mockResponseOnce(getMockResponse({ title: 'Shortest Post', total: 1 }));

    const { getByLabelText, getByRole, getByText, queryByRole } = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(getByText('Initial Post')).toBeTruthy());

    const sortSelect = getByLabelText('Sort reading list');
    fireEvent.change(sortSelect, { target: { value: 'shortest' } });
    await waitFor(() => expect(getByRole('alert')).toBeTruthy());
    expect(window.location.search).toBe('');
    expect(getByRole('heading', { level: 1 }).textContent).toBe('Reading list');

    fireEvent.click(getByText('Try again'));
    await waitFor(() => expect(getByText('Shortest Post')).toBeTruthy());
    expect(queryByRole('alert')).toBeNull();
    expect(window.location.search).toBe('?sort=shortest');

    const staleFailure = deferredResponse();
    fetch
      .mockImplementationOnce(() => staleFailure.promise)
      .mockResponseOnce(getMockResponse({ title: 'Longest Post', total: 1 }));

    fireEvent.change(sortSelect, { target: { value: 'oldest' } });
    fireEvent.change(sortSelect, { target: { value: 'longest' } });
    await waitFor(() => expect(getByText('Longest Post')).toBeTruthy());

    staleFailure.reject(new Error('Network down'));
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(getByText('Longest Post')).toBeTruthy();
    expect(queryByRole('alert')).toBeNull();
    expect(window.location.search).toBe('?sort=longest');
  });

  it('recovers from an initial load failure via Try again', async () => {
    fetch
      .mockRejectOnce(new Error('Offline'))
      .mockResponseOnce(getMockResponse({ title: 'Recovered Post', total: 1 }));

    const { getByRole, getByText, queryByRole } = render(<ReadingList availableTags={[]} />);
    await waitFor(() => expect(getByRole('alert')).toBeTruthy());
    expect(getByRole('heading', { level: 1 }).textContent).toBe('Reading list');

    fireEvent.click(getByText('Try again'));
    await waitFor(() => expect(getByText('Recovered Post')).toBeTruthy());
    expect(queryByRole('alert')).toBeNull();
    expect(getByText('Reading list (1)')).toBeTruthy();
  });

  it('uses a single window popstate listener across InstantClick mounts and syncs restored cached roots', async () => {
    if (window.__foremReadingListPopstateHandler) {
      window.removeEventListener('popstate', window.__foremReadingListPopstateHandler);
      delete window.__foremReadingListPopstateHandler;
    }
    const addListenerSpy = jest.spyOn(window, 'addEventListener');
    fetch.mockResponse(getMockResponse());

    const containerA = document.createElement('div');
    const containerB = document.createElement('div');
    document.body.appendChild(containerA);
    const renderedA = render(<ReadingList availableTags={[]} />, { container: containerA });
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1));

    // Simulate InstantClick replacing the page without unmounting Instance A
    containerA.remove();
    document.body.appendChild(containerB);
    const renderedB = render(<ReadingList availableTags={[]} />, { container: containerB });
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));

    const popstateCalls = addListenerSpy.mock.calls.filter(([event]) => event === 'popstate');
    expect(popstateCalls).toHaveLength(1);

    popstateTo('/readinglist?sort=shortest');
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3));
    expect(renderedB.getByLabelText('Sort reading list').value).toBe('shortest');
    expect(renderedA.getByLabelText('Sort reading list').value).toBe('newest');

    // Simulate InstantClick restoring cached root A on Back
    containerB.remove();
    document.body.appendChild(containerA);
    popstateTo('/readinglist?sort=longest');
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(4));
    expect(renderedA.getByLabelText('Sort reading list').value).toBe('longest');

    renderedA.unmount();
    renderedB.unmount();
    containerA.remove();
    containerB.remove();
    addListenerSpy.mockRestore();
  });
});
