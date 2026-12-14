// Used in the reading list
import { locale } from '../utilities/locale';
import { fetchSearch } from '../utilities/search';

export const DEFAULT_READING_LIST_SORT = 'newest';
export const READING_LIST_SORT_OPTIONS = [
  { value: 'newest', labelKey: 'sort_newest', fallbackLabel: 'Recently saved' },
  { value: 'oldest', labelKey: 'sort_oldest', fallbackLabel: 'Oldest saved' },
  { value: 'shortest', labelKey: 'sort_shortest', fallbackLabel: 'Shortest read' },
  { value: 'longest', labelKey: 'sort_longest', fallbackLabel: 'Longest read' },
];

export function tReadingList(key, fallback) {
  const translated = locale(`core.reading_list.${key}`);
  return translated.startsWith('[missing ') ? fallback : translated;
}

const VALID_SORT_VALUES = new Set(READING_LIST_SORT_OPTIONS.map(({ value }) => value));
const READING_LIST_PATH_REGEX = /^(\/locale\/[^/]+)?\/readinglist(\/archive)?\/?$/;
const normalizeSort = (sort) => (VALID_SORT_VALUES.has(sort) ? sort : DEFAULT_READING_LIST_SORT);
const extractAvailableTags = (reactions, existingTags = []) =>
  [...new Set([...existingTags, ...reactions.flatMap((rxn) => rxn.reactable?.tag_list || [])])].sort();
const getUrlParam = (key) => {
  try {
    return new URL(window.location.href).searchParams.get(key);
  } catch {
    return null;
  }
};

export function parseReadingListPath(pathname = window.location.pathname) {
  const match = READING_LIST_PATH_REGEX.exec(pathname);
  if (!match) return null;
  return {
    localePrefix: match[1] || '',
    isArchive: Boolean(match[2]),
  };
}

function applySortParam(dataHash, sort) {
  const normalizedSort = normalizeSort(sort);
  if (normalizedSort !== DEFAULT_READING_LIST_SORT) dataHash.sort = normalizedSort;
}

export function buildReadingListUrl({ statusView, selectedTag, sort, pathname } = {}) {
  const localePrefix = parseReadingListPath(pathname)?.localePrefix || '';
  const basePath = `${localePrefix}${statusView === 'archived' ? '/readinglist/archive' : '/readinglist'}`;
  const params = new URLSearchParams();
  if (selectedTag) params.set('selectedTag', selectedTag);
  const normalizedSort = normalizeSort(sort);
  if (normalizedSort !== DEFAULT_READING_LIST_SORT) params.set('sort', normalizedSort);
  const queryString = params.toString();
  return queryString ? `${basePath}?${queryString}` : basePath;
}

export function applyReadingListState(component, next = {}, historyMethod = null, options = {}) {
  const statusView = next.statusView ?? component.state.statusView;
  const selectedTag = next.selectedTag ?? component.state.selectedTag;
  const selectedSort = next.selectedSort ?? component.state.selectedSort;
  const query = component.latestQuery ?? component.state.query;

  component.onSearchBoxType?.cancel?.();
  component.searchPending = false;
  component.setState({
    statusView,
    selectedTag,
    selectedSort,
    page: 0,
    items: [],
    searchPending: false,
    loadError: false,
  });

  return component.search(query, {
    page: 0,
    tags: selectedTag ? [selectedTag] : [],
    statusView,
    sort: selectedSort,
    historyMethod,
    fallbackOnEmpty: options.fallbackOnEmpty,
  });
}

// Starts the search when the user types in the search box
export function onSearchBoxType(event) {
  const component = this;
  const query = event.target.value;
  const { selectedTag, statusView } = component.state;

  component.searchPending = false;
  component.setState({ query, page: 0, searchPending: false });
  component.search(query, { page: 0, tags: selectedTag ? [selectedTag] : [], statusView });
}

export function selectTag(event) {
  event.preventDefault();
  const { value, dataset, skipPushState } = event.target;
  const selectedTagOrAll = value ?? dataset?.tag;
  const selectedTag = !selectedTagOrAll || selectedTagOrAll.match(/all tags/i) ? '' : selectedTagOrAll;
  applyReadingListState(this, { selectedTag }, skipPushState ? null : 'pushState');
}

export function selectSort(event) {
  const { value, skipPushState } = event.target;
  applyReadingListState(this, { selectedSort: normalizeSort(value) }, skipPushState ? null : 'pushState');
}

export function clearSelectedTags(event) {
  event.preventDefault();
  applyReadingListState(this, { selectedTag: '' });
}

// Perform the initial search
export async function performInitialSearch({ searchOptions = {} }) {
  const component = this;
  const { hitsPerPage } = component.state;
  const dataHash = { page: 0, per_page: hitsPerPage };
  const requestId = (component.latestSearchRequestId || 0) + 1;
  component.latestSearchRequestId = requestId;
  component.isLoading = true;
  component.retryFailedSearch = null;

  component.setState({ loading: true, loadError: false });

  if (searchOptions.status) dataHash.status = searchOptions.status.split(',');
  applySortParam(dataHash, searchOptions.sort);

  try {
    const response = await fetchSearch('reactions', dataHash);
    if (component.latestSearchRequestId !== requestId) return null;
    if (!Array.isArray(response?.result)) {
      throw new Error('Invalid reading list response');
    }

    const reactions = response.result;
    const total = typeof response.total === 'number' ? response.total : reactions.length;
    // FIXME: [@rhymes] the list of tags in the left column of the reading list
    // is populated with only the tags belonging to items in the first page
    const availableTags = extractAvailableTags(reactions);

    if (searchOptions.deferItems) {
      component.setState({ availableTags, loadError: false });
      return { reactions, total, availableTags };
    }

    component.isLoading = false;
    component.setState({
      page: 0,
      items: reactions,
      itemsLoaded: true,
      itemsTotal: total,
      showLoadMoreButton: reactions.length < total,
      availableTags,
      loading: false,
      loadError: false,
    });
    return { reactions, total, availableTags };
  } catch {
    if (component.latestSearchRequestId !== requestId) return null;
    component.isLoading = false;
    component.retryFailedSearch = searchOptions.onRetry || null;
    component.setState({
      loading: false,
      loadError: true,
      itemsLoaded: false,
      showLoadMoreButton: false,
    });
    return null;
  }
}

// Main search function
export function search(
  query,
  { page, tags, statusView, sort, appendItems = false, historyMethod = null, fallbackOnEmpty = null },
) {
  const component = this;
  const requestId = (component.latestSearchRequestId || 0) + 1;
  component.latestSearchRequestId = requestId;
  component.latestQuery = query;
  component.isLoading = true;
  component.retryFailedSearch = null;

  component.setState({ query, loading: true, loadError: false });

  // allow the page number to come from the calling function
  // we check `undefined` because page can be 0
  const newPage = page === undefined ? component.state.page : page;
  const { hitsPerPage, selectedSort } = component.state;
  const effectiveSort = normalizeSort(sort ?? selectedSort);
  const dataHash = { search_fields: query, page: newPage, per_page: hitsPerPage };

  if (tags && tags.length > 0) {
    dataHash.tag_names = tags;
    dataHash.tag_boolean_mode = 'all';
  }
  if (statusView) dataHash.status = statusView.split(',');
  applySortParam(dataHash, effectiveSort);

  const retryOptions = {
    page: newPage,
    tags,
    statusView,
    sort: effectiveSort,
    appendItems,
    historyMethod,
    fallbackOnEmpty,
  };

  return fetchSearch('reactions', dataHash)
    .then((response) => {
      if (component.latestSearchRequestId !== requestId) return;
      if (!Array.isArray(response?.result)) {
        throw new Error('Invalid reading list response');
      }

      const reactions = response.result;
      const total = typeof response.total === 'number' ? response.total : reactions.length;
      component.isLoading = false;

      if (fallbackOnEmpty && !query && !appendItems && reactions.length === 0 && total === 0) {
        component.setState({
          query: '',
          page: 0,
          selectedTag: '',
          items: fallbackOnEmpty.reactions,
          itemsLoaded: true,
          itemsTotal: fallbackOnEmpty.total,
          showLoadMoreButton: fallbackOnEmpty.reactions.length < fallbackOnEmpty.total,
          availableTags: fallbackOnEmpty.availableTags,
          loading: false,
          loadError: false,
        });
        return;
      }

      component.setState((prevState) => {
        const items = appendItems ? [...prevState.items, ...reactions] : reactions;
        const nextState = {
          query,
          page: newPage,
          items,
          itemsLoaded: true,
          itemsTotal: total,
          showLoadMoreButton: items.length < total,
          loading: false,
          loadError: false,
        };
        if (!prevState.itemsLoaded || prevState.availableTags.length === 0) {
          nextState.availableTags = extractAvailableTags(reactions, prevState.availableTags);
        }
        return nextState;
      });

      if (historyMethod) {
        const nextUrl = buildReadingListUrl({
          statusView,
          selectedTag: tags?.[0] || '',
          sort: effectiveSort,
        });
        const currentUrl = `${window.location.pathname}${window.location.search}`;
        if (historyMethod !== 'pushState' || nextUrl !== currentUrl) {
          window.history[historyMethod](null, null, nextUrl);
        }
      }
    })
    .catch(() => {
      if (component.latestSearchRequestId !== requestId) return;
      component.isLoading = false;
      component.retryFailedSearch = () =>
        appendItems ? component.loadNextPage() : component.search(query, retryOptions);
      component.setState((prevState) =>
        appendItems
          ? { loading: false, loadError: true }
          : {
              items: [],
              itemsLoaded: false,
              showLoadMoreButton: false,
              loading: false,
              loadError: true,
              availableTags: prevState.availableTags,
            },
      );
    });
}

// Retrieve the results in the next page
export function loadNextPage() {
  const component = this;
  if (
    component.isLoading ||
    component.state.loading ||
    component.searchPending ||
    component.state.searchPending ||
    (component.latestQuery !== undefined && component.latestQuery !== component.state.query)
  ) {
    return;
  }

  const { query, selectedTag, page, statusView } = component.state;
  component.search(query, {
    page: page + 1,
    tags: selectedTag ? [selectedTag] : [],
    statusView,
    appendItems: true,
  });
}

export function checkForPersistedTag() {
  const selectedTag = getUrlParam('selectedTag')?.trim();
  return selectedTag && !selectedTag.match(/all tags/i) ? selectedTag : '';
}

export const checkForPersistedSort = () => normalizeSort(getUrlParam('sort'));

