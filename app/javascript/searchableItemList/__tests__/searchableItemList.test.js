import { fetchSearch } from '../../utilities/search';
import {
  loadNextPage,
  performInitialSearch,
  search,
  selectTag,
} from '../searchableItemList';

jest.mock('../../utilities/search', () => ({ fetchSearch: jest.fn() }));

const item = (id, tags = []) => ({ id, reactable: { tag_list: tags } });

const deferred = () => {
  let resolve;
  let reject;
  const promise = new Promise((done, fail) => {
    resolve = done;
    reject = fail;
  });
  return { promise, resolve, reject };
};

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

const readingList = (state = {}) => {
  const component = {
    state: {
      query: '',
      page: 0,
      hitsPerPage: 1,
      items: [],
      itemsLoaded: false,
      searchError: null,
      showLoadMoreButton: false,
      selectedTag: '',
      statusView: 'valid,confirmed',
      ...state,
    },
    setState(updates) {
      this.state = { ...this.state, ...updates };
    },
  };
  component.search = search.bind(component);
  component.performInitialSearch = performInitialSearch.bind(component);
  component.loadNextPage = loadNextPage.bind(component);
  return component;
};

describe('reading list search requests', () => {
  beforeEach(() => {
    fetchSearch.mockReset();
  });

  it('keeps the latest search results when an older request resolves last', async () => {
    const list = readingList();
    const older = deferred();
    const newer = deferred();
    fetchSearch
      .mockReturnValueOnce(older.promise)
      .mockReturnValueOnce(newer.promise);

    const first = list.search('ruby', { page: 0 });
    const second = list.search('javascript', { page: 0 });

    newer.resolve({ result: [item(2)], total: 1 });
    await second;
    older.resolve({ result: [item(1)], total: 1 });
    await first;

    expect(list.state.query).toBe('javascript');
    expect(list.state.items).toEqual([item(2)]);
  });

  it('keeps filtered results when the initial search resolves later', async () => {
    const list = readingList();
    const initial = deferred();
    const filtered = deferred();
    fetchSearch
      .mockReturnValueOnce(initial.promise)
      .mockReturnValueOnce(filtered.promise);

    const onSuccess = jest.fn();
    const first = list.performInitialSearch({ onSuccess });
    const second = list.search('ruby', { page: 0 });

    filtered.resolve({ result: [item(2)], total: 1 });
    await second;
    initial.resolve({ result: [item(1, ['css'])], total: 2 });
    await first;

    expect(list.state.items).toEqual([item(2)]);
    expect(list.state.itemsTotal).toBe(1);
    expect(list.state.availableTags).toEqual(['css']);
    expect(list.state.itemsLoaded).toBe(true);
    expect(onSuccess).not.toHaveBeenCalled();
  });

  it('uses the pending search query when a tag is selected', async () => {
    const list = readingList({ query: 'old', page: 2 });
    const pending = deferred();
    fetchSearch
      .mockReturnValueOnce(pending.promise)
      .mockResolvedValueOnce({ result: [item(2)], total: 1 });

    const request = list.search('ruby', { page: 0 });
    selectTag.call(list, {
      target: { value: 'css', skipPushState: true },
      preventDefault: jest.fn(),
    });
    await flush();
    pending.resolve({ result: [item(1)], total: 1 });
    await request;

    expect(fetchSearch).toHaveBeenLastCalledWith(
      'reactions',
      expect.objectContaining({
        search_fields: 'ruby',
        tag_names: ['css'],
        page: 0,
      }),
    );
    expect(list.state.items).toEqual([item(2)]);
  });

  it('does not skip a page when Load more is clicked repeatedly during a request', async () => {
    const list = readingList({
      items: [item(1)],
      itemsTotal: 3,
      showLoadMoreButton: true,
    });
    const pending = deferred();
    fetchSearch.mockReturnValue(pending.promise);

    list.loadNextPage();
    list.loadNextPage();
    pending.resolve({ result: [item(2)], total: 3 });
    await flush();

    expect(fetchSearch).toHaveBeenCalledTimes(1);
    expect(list.state.page).toBe(1);
    expect(list.state.items).toEqual([item(1), item(2)]);

    fetchSearch.mockResolvedValueOnce({ result: [item(3)], total: 3 });
    list.loadNextPage();
    await flush();
    expect(fetchSearch).toHaveBeenLastCalledWith(
      'reactions',
      expect.objectContaining({ page: 2 }),
    );
    expect(list.state.items).toEqual([item(1), item(2), item(3)]);
  });

  it('does not append a previous page after the search filter changes', async () => {
    const list = readingList({
      items: [item(1)],
      itemsTotal: 3,
      showLoadMoreButton: true,
    });
    const pending = deferred();
    const filtered = deferred();
    fetchSearch
      .mockReturnValueOnce(pending.promise)
      .mockReturnValueOnce(filtered.promise);

    list.loadNextPage();
    const next = list.search('ruby', { page: 0 });
    filtered.resolve({ result: [item(3)], total: 1 });
    await next;
    pending.resolve({ result: [item(2)], total: 3 });
    await flush();

    expect(list.state.query).toBe('ruby');
    expect(list.state.page).toBe(0);
    expect(list.state.items).toEqual([item(3)]);
  });

  it('does not paginate old results after a replacement search fails', async () => {
    const list = readingList({
      query: 'old',
      items: [item(1)],
      itemsTotal: 3,
      showLoadMoreButton: true,
    });
    fetchSearch.mockRejectedValueOnce(new Error('Network error'));

    await list.search('ruby', { page: 0 });
    expect(list.state.items).toEqual([]);
    expect(list.state.loading).toBe(false);
    expect(list.state.searchError).toBe('search');
    expect(list.state.showLoadMoreButton).toBe(false);

    list.loadNextPage();
    expect(fetchSearch).toHaveBeenCalledTimes(1);

    fetchSearch.mockResolvedValueOnce({ result: [item(2)], total: 2 });
    await list.search('ruby', { page: 0 });
    expect(list.state.showLoadMoreButton).toBe(true);
    expect(list.state.searchError).toBeNull();

    fetchSearch.mockResolvedValueOnce({ result: [item(3)], total: 2 });
    await list.loadNextPage();
    expect(list.state.items).toEqual([item(2), item(3)]);
  });

  it('releases the loading state so a rejected page request can be retried', async () => {
    const list = readingList({
      items: [item(1)],
      itemsTotal: 2,
      showLoadMoreButton: true,
    });
    const pending = deferred();
    fetchSearch.mockReturnValueOnce(pending.promise);

    const request = list.search('', { page: 1, appendItems: true });
    pending.reject(new Error('Network error'));
    await request;
    expect(list.state.loading).toBe(false);
    expect(list.state.searchError).toBeNull();

    fetchSearch.mockResolvedValueOnce({ result: [item(2)], total: 2 });
    list.loadNextPage();
    await flush();
    expect(list.state.page).toBe(1);
    expect(list.state.items).toEqual([item(1), item(2)]);
  });

  it('does not show an error for a superseded request', async () => {
    const list = readingList();
    const older = deferred();
    fetchSearch
      .mockReturnValueOnce(older.promise)
      .mockResolvedValueOnce({ result: [item(2)], total: 1 });

    const first = list.search('ruby', { page: 0 });
    await list.search('javascript', { page: 0 });
    older.reject(new Error('Network error'));
    await first;

    expect(list.state.items).toEqual([item(2)]);
    expect(list.state.searchError).toBeNull();
  });
  it.each(['initial', 'filtered'])(
    'commits the results and loading state together for a successful %s request',
    async (kind) => {
      const list = readingList();
      const setState = jest.spyOn(list, 'setState');
      fetchSearch.mockResolvedValueOnce({
        result: [item(1, ['ruby'])],
        total: 1,
      });

      if (kind === 'initial') {
        await list.performInitialSearch({});
      } else {
        await list.search('ruby', { page: 0 });
      }

      expect(setState).toHaveBeenCalledTimes(2);
      expect(setState).toHaveBeenLastCalledWith(
        expect.objectContaining({
          items: [item(1, ['ruby'])],
          itemsLoaded: true,
          loading: false,
        }),
      );
    },
  );
});
