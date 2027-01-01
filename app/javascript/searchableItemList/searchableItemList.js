// Used in the reading list
import { fetchSearch } from '../utilities/search';

export function getReadingListPath(pathname, selectedTag) {
  const query = selectedTag ? `?${new URLSearchParams({ selectedTag })}` : '';
  return `${pathname}${query}`;
}

// Starts the search when the user types in the search box
export function onSearchBoxType(event) {
  const component = this;

  const query = event.target.value;
  const { selectedTag, statusView } = component.state;

  component.setState({ page: 0 });
  component.search(query, {
    page: 0,
    tags: selectedTag ? [selectedTag] : [],
    statusView,
    appendItems: false,
  });
}

export function selectTag(event) {
  event.preventDefault();
  const { value, dataset, skipPushState } = event.target;
  const selectedTagOrAll = value ?? dataset.tag;
  const selectedTag = selectedTagOrAll?.match(/all tags/i)
    ? ''
    : selectedTagOrAll || '';
  const component = this;
  const { query, statusView } = component.state;

  component.setState({ selectedTag, page: 0, items: [] });
  component.search(query, {
    page: 0,
    tags: selectedTag ? [selectedTag] : [],
    statusView,
    appendItems: false,
  });

  // persist the selected tag in query params
  if (!skipPushState) {
    window.history.pushState(
      null,
      null,
      getReadingListPath(window.location.pathname, selectedTag),
    );
  }
}

export function clearSelectedTags(event) {
  event.preventDefault();

  const component = this;
  const { query, statusView } = component.state;
  component.setState({ selectedTag: '', page: 0, items: [] });
  component.search(query, { page: 0, tags: [], statusView, appendItems: false });
}

const activeSearches = new WeakMap();

function failSearch(component, request, error, searchError) {
  window.Honeybadger?.notify(error);
  if (activeSearches.get(component) !== request) return;
  activeSearches.delete(component);
  component.setState({
    loading: false,
    searchError,
    ...(searchError && {
      items: [],
      itemsLoaded: false,
      itemsTotal: 0,
      showLoadMoreButton: false,
    }),
  });
}

// Perform the initial search
export async function performInitialSearch({ searchOptions = {}, onSuccess }) {
  const component = this;
  const { hitsPerPage } = component.state;
  const dataHash = { page: 0, per_page: hitsPerPage };

  component.setState({ loading: true, searchError: null });

  if (searchOptions.status) {
    dataHash.status = searchOptions.status.split(',');
  }

  const responsePromise = fetchSearch('reactions', dataHash);
  activeSearches.set(component, responsePromise);
  return responsePromise
    .then((response) => {
      const reactions = response.result;
      // FIXME: [@rhymes] the list of tags in the left column of the reading list
      // is populated with only the tags belonging to items in the first page
      const availableTags = [
        ...new Set(reactions.flatMap((rxn) => rxn.reactable.tag_list)),
      ].sort();
      if (activeSearches.get(component) !== responsePromise) {
        component.setState({ availableTags });
        return;
      }
      activeSearches.delete(component);
      component.setState({
        page: 0,
        loading: false,
        items: reactions,
        itemsLoaded: true,
        itemsTotal: response.total,
        showLoadMoreButton: hitsPerPage < response.total,
        availableTags,
      });
      onSuccess?.(availableTags);
    })
    .catch((error) => failSearch(component, responsePromise, error, 'initial'));
}

// Main search function
export function search(query, { page, tags, statusView, appendItems = false }) {
  const component = this;

  component.setState({
    loading: true,
    searchError: null,
    query,
    showLoadMoreButton: appendItems && component.state.showLoadMoreButton,
  });

  // allow the page number to come from the calling function
  // we check `undefined` because page can be 0
  const newPage = page === undefined ? component.state.page : page;

  const { hitsPerPage, items: existingItems } = component.state;

  const dataHash = {
    search_fields: query,
    page: newPage,
    per_page: hitsPerPage,
  };

  if (tags && tags.length > 0) {
    dataHash.tag_names = tags;
    dataHash.tag_boolean_mode = 'all';
  }

  if (statusView) {
    dataHash.status = statusView.split(',');
  }

  const responsePromise = fetchSearch('reactions', dataHash);
  activeSearches.set(component, responsePromise);
  return responsePromise
    .then((response) => {
      if (activeSearches.get(component) !== responsePromise) return;

      const reactions = response.result;
      if (!Array.isArray(reactions)) {
        throw new Error('Invalid reading list response');
      }
      const items = appendItems ? [...existingItems, ...reactions] : reactions;

      activeSearches.delete(component);
      component.setState({
        page: newPage,
        loading: false,
        items,
        itemsLoaded: true,
        itemsTotal: response.total,
        showLoadMoreButton: items.length < response.total,
      });
    })
    .catch((error) =>
      failSearch(component, responsePromise, error, appendItems ? null : 'search'),
    );
}

// Retrieve the results in the next page
export function loadNextPage() {
  const component = this;
  if (activeSearches.has(component) || !component.state.showLoadMoreButton)
    return;

  const { query, selectedTag, page, statusView } = component.state;
  return component.search(query, {
    page: page + 1,
    tags: selectedTag ? [selectedTag] : [],
    statusView,
    appendItems: true,
  });
}

export function checkForPersistedTag(availableTags) {
  // credit: https://stackoverflow.com/a/9870540
  const params = (new URL(window.location.href)).searchParams
  const selectedTag = params.get('selectedTag');

  if (availableTags?.includes(selectedTag)) return selectedTag;
  return null;
}

