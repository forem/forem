import { h, Component, Fragment } from 'preact';
import PropTypes from 'prop-types';

import {
  READING_LIST_SORT_OPTIONS,
  applyReadingListState,
  buildReadingListUrl,
  loadNextPage,
  onSearchBoxType,
  parseReadingListPath,
  performInitialSearch,
  search,
  selectSort,
  selectTag,
  tReadingList,
  checkForPersistedSort,
  checkForPersistedTag,
  clearSelectedTags,
} from '../searchableItemList/searchableItemList';
import { addSnackbarItem } from '../Snackbar';
import { ItemListItem } from './components/ItemListItem';
import { ItemListItemArchiveButton } from './components/ItemListItemArchiveButton';
import { TagList } from './components/TagList';
import { MediaQuery } from '@components/MediaQuery';
import { BREAKPOINTS } from '@components/useMediaQuery';
import { debounceAction } from '@utilities/debounceAction';
import { ButtonNew as Button, Link } from '@crayons';
import { request } from '@utilities/http';

const NO_RESULTS_WITH_FILTER_MESSAGE = 'Nothing with this filter 🤔';
const STATUS_VIEW_VALID = 'valid,confirmed';
const STATUS_VIEW_ARCHIVED = 'archived';
const READING_LIST_INSTANCES_KEY = '__foremReadingListInstances';
const READING_LIST_POPSTATE_KEY = '__foremReadingListPopstateHandler';

function getReadingListInstances() {
  if (!window[READING_LIST_INSTANCES_KEY]) {
    window[READING_LIST_INSTANCES_KEY] = new WeakMap();
  }
  return window[READING_LIST_INSTANCES_KEY];
}

function registerReadingListPopstate() {
  if (window[READING_LIST_POPSTATE_KEY]) return;
  window[READING_LIST_POPSTATE_KEY] = () => {
    const mainEl = document.getElementById('main-content');
    if (!mainEl?.isConnected) return;
    getReadingListInstances().get(mainEl)?.syncStateFromUrl();
  };
  window.addEventListener('popstate', window[READING_LIST_POPSTATE_KEY]);
}

function ItemList({ items, archiveButtonLabel, toggleArchiveStatus }) {
  return items.map((item) => {
    return (
      <ItemListItem item={item} key={item.id}>
        <ItemListItemArchiveButton
          text={archiveButtonLabel}
          onClick={(e) => toggleArchiveStatus(e, item)}
        />
      </ItemListItem>
    );
  });
}

export class ReadingList extends Component {
  constructor(props) {
    super(props);

    const { statusView } = this.props;

    this.state = {
      query: '',
      index: null,
      page: 0,
      hitsPerPage: 80,
      items: [],
      itemsLoaded: false,
      itemsTotal: 0,
      availableTags: [],
      selectedTag: checkForPersistedTag(),
      selectedSort: checkForPersistedSort(),
      showLoadMoreButton: false,
      searchPending: false,
      loadError: false,
      statusView,
    };

    this.isLoading = false;
    this.searchPending = false;
    this.retryFailedSearch = null;

    // bind and initialize all shared functions
    this.onSearchBoxType = debounceAction(onSearchBoxType.bind(this), {
      leading: true,
    });
    this.loadNextPage = loadNextPage.bind(this);
    this.performInitialSearch = performInitialSearch.bind(this);
    this.search = search.bind(this);
    this.selectSort = selectSort.bind(this);
    this.selectTag = selectTag.bind(this);
    this.clearSelectedTags = clearSelectedTags.bind(this);
  }

  componentDidMount() {
    registerReadingListPopstate();
    if (this.mainEl) {
      getReadingListInstances().set(this.mainEl, this);
    }
    this.loadInitialList();
  }

  componentWillUnmount() {
    if (this.mainEl) {
      getReadingListInstances().delete(this.mainEl);
    }
    this.onSearchBoxType?.cancel?.();
    this.searchPending = false;
    this.isLoading = false;
    this.retryFailedSearch = null;
    this.latestSearchRequestId = (this.latestSearchRequestId || 0) + 1;
  }

  setMainElRef = (el) => {
    const instances = getReadingListInstances();
    if (this.mainEl && this.mainEl !== el) {
      instances.delete(this.mainEl);
    }
    this.mainEl = el;
    if (el) {
      instances.set(el, this);
    }
  };

  loadInitialList = async () => {
    const { statusView, selectedSort, selectedTag } = this.state;

    const initialPayload = await this.performInitialSearch({
      searchOptions: {
        status: `${statusView}`,
        sort: selectedSort,
        deferItems: Boolean(selectedTag),
        onRetry: this.loadInitialList,
      },
    });

    if (initialPayload && selectedTag) {
      applyReadingListState(this, { selectedTag }, null, {
        fallbackOnEmpty: initialPayload,
      });
    }
  };

  handleRetry = () => {
    if (this.retryFailedSearch) {
      this.retryFailedSearch();
    } else {
      this.loadInitialList();
    }
  };

  handleSearchKeyUp = (event) => {
    this.latestQuery = event.target.value;
    this.searchPending = true;
    this.onSearchBoxType(event);
    if (this.searchPending && !this.state.searchPending) {
      this.setState({ searchPending: true });
    }
  };

  syncStateFromUrl = () => {
    if (this.mainEl && !this.mainEl.isConnected) return;
    const parsedPath = parseReadingListPath(window.location.pathname);
    if (!parsedPath) return;
    const statusView = parsedPath.isArchive ? STATUS_VIEW_ARCHIVED : STATUS_VIEW_VALID;
    const selectedTag = checkForPersistedTag();
    const selectedSort = checkForPersistedSort();
    if (
      !this.state.loadError &&
      statusView === this.state.statusView &&
      selectedTag === (this.state.selectedTag || '') &&
      selectedSort === this.state.selectedSort
    ) return;
    applyReadingListState(this, { statusView, selectedTag, selectedSort });
  };

  toggleStatusView = (event) => {
    event.preventDefault();
    const statusView = this.statusViewValid() ? STATUS_VIEW_ARCHIVED : STATUS_VIEW_VALID;
    applyReadingListState(this, { statusView }, 'replaceState');
  };

  toggleArchiveStatus = (event, item) => {
    event.preventDefault();

    const { statusView, items, itemsTotal } = this.state;
    const isStatusViewValid = this.statusViewValid();

    request(`/reading_list_items/${item.id}`, {
      method: 'PUT',
      body: { current_status: statusView },
    });

    const newItems = items;
    newItems.splice(newItems.indexOf(item), 1);
    this.setState({
      items: newItems,
      itemsTotal: itemsTotal - 1,
    });

    addSnackbarItem({
      message: isStatusViewValid ? 'Archiving...' : 'Unarchiving...',
    });
  };

  statusViewValid() {
    const { statusView } = this.state;
    return statusView === STATUS_VIEW_VALID;
  }

  renderEmptyItems() {
    const { itemsLoaded, selectedTag = '', query } = this.state;
    const showMessage = selectedTag.length === 0 && query.length === 0;

    if (itemsLoaded && this.statusViewValid()) {
      return (
        <section className="align-center p-9 py-10 color-base-80">
          <h2 className="fw-bold fs-l">
            {showMessage
              ? 'Your reading list is empty'
              : NO_RESULTS_WITH_FILTER_MESSAGE}
          </h2>
          <p class="color-base-60 pt-2">
            Click the{' '}
            <span class="fw-bold">
              bookmark reaction
              <svg
                width="24"
                height="24"
                viewBox="0 0 24 24"
                className="crayons-icon mx-1"
                xmlns="http://www.w3.org/2000/svg"
                role="img"
              >
                <path d="M5 2h14a1 1 0 011 1v19.143a.5.5 0 01-.766.424L12 18.03l-7.234 4.536A.5.5 0 014 22.143V3a1 1 0 011-1zm13 2H6v15.432l6-3.761 6 3.761V4z" />
              </svg>
            </span>
            when viewing a post to add it to your reading list.
          </p>
        </section>
      );
    }

    return (
      <h2 className="align-center p-9 py-10 color-base-80 fw-bold fs-l">
        {showMessage
          ? 'Your Archive is empty...'
          : NO_RESULTS_WITH_FILTER_MESSAGE}
      </h2>
    );
  }

  renderLoadError() {
    return (
      <section role="alert" className="align-center p-9 py-10 color-base-80">
        <p className="fw-bold fs-l mb-4">
          {tReadingList('load_error', 'Unable to load your reading list. Please try again.')}
        </p>
        <Button onClick={this.handleRetry}>
          {tReadingList('retry', 'Try again')}
        </Button>
      </section>
    );
  }

  render() {
    const {
      items = [],
      itemsTotal,
      itemsLoaded,
      availableTags = [],
      selectedTag = '',
      selectedSort,
      showLoadMoreButton,
      loading = false,
      searchPending = false,
      loadError = false,
    } = this.state;

    const isStatusViewValid = this.statusViewValid();
    const archiveButtonLabel = isStatusViewValid ? 'Archive' : 'Unarchive';
    const toggleStatusHref = buildReadingListUrl({
      statusView: isStatusViewValid ? STATUS_VIEW_ARCHIVED : STATUS_VIEW_VALID,
      selectedTag,
      sort: selectedSort,
    });
    const visibleTags =
      itemsLoaded && selectedTag && !availableTags.includes(selectedTag)
        ? [...availableTags, selectedTag]
        : availableTags;

    return (
      <main
        ref={this.setMainElRef}
        id="main-content"
        className="crayons-layout crayons-layout--header-inside crayons-layout--2-cols"
      >
        <header className="crayons-page-header block s:flex">
          <div className="flex justify-between items-center flex-1 mb-2 s:mb-0">
            <h1 class="crayons-title flex-1">
              {isStatusViewValid ? 'Reading list' : 'Archive'}
              {itemsLoaded ? ` (${itemsTotal})` : ''}
            </h1>
            <Link
              onClick={(e) => this.toggleStatusView(e)}
              href={toggleStatusHref}
              className="whitespace-nowrap ml-auto s:w-auto"
              block
              data-no-instant
            >
              {isStatusViewValid ? 'View archive' : 'View reading list'}
            </Link>
          </div>
          <fieldset className="m:flex justify-end s:pl-2 w-100 s:w-auto gap-2">
            <legend className="hidden">
              {tReadingList('filter_and_sort', 'Filter and sort')}
            </legend>
            <input
              aria-label="Filter reading list by text"
              onKeyUp={this.handleSearchKeyUp}
              type="text"
              placeholder="Search..."
              className="crayons-textfield mb-2 m:mb-0"
            />
            <select
              aria-label={tReadingList('sort_aria_label', 'Sort reading list')}
              className="crayons-select mb-2 m:mb-0 m:w-auto"
              value={selectedSort}
              onChange={this.selectSort}
            >
              {READING_LIST_SORT_OPTIONS.map(({ value, labelKey, fallbackLabel }) => (
                <option key={value} value={value}>
                  {tReadingList(labelKey, fallbackLabel)}
                </option>
              ))}
            </select>
            <MediaQuery
              query={`(max-width: ${BREAKPOINTS.Medium - 1}px)`}
              render={(matches) => {
                return (
                  matches && (
                    <TagList
                      availableTags={visibleTags}
                      selectedTag={selectedTag}
                      onSelectTag={this.selectTag}
                      isMobile={true}
                    />
                  )
                );
              }}
            />
          </fieldset>
        </header>
        <MediaQuery
          query={`(min-width: ${BREAKPOINTS.Medium}px)`}
          render={(matches) => {
            return (
              <Fragment>
                {matches && (
                  <div className="crayons-layout__sidebar-left">
                    <TagList
                      availableTags={visibleTags}
                      selectedTag={selectedTag}
                      onSelectTag={this.selectTag}
                    />
                  </div>
                )}
                <section className="crayons-layout__content crayons-card pb-4" style={{ minHeight: 'calc(100vh - 146px)' }}>
                  {items.length > 0 ? (
                    <Fragment>
                      <ItemList
                        items={items}
                        archiveButtonLabel={archiveButtonLabel}
                        toggleArchiveStatus={this.toggleArchiveStatus}
                      />
                      {loadError && (
                        <p role="alert" className="align-center color-base-70 my-2">
                          {tReadingList('load_error', 'Unable to load your reading list. Please try again.')}
                        </p>
                      )}
                      {showLoadMoreButton && (
                        <div className="flex justify-center my-2">
                          <Button
                            onClick={this.loadNextPage}
                            disabled={loading || searchPending}
                            className="w-max"
                          >
                            Load more
                          </Button>
                        </div>
                      )}
                    </Fragment>
                  ) : loading ? null : loadError ? (
                    this.renderLoadError()
                  ) : (
                    this.renderEmptyItems()
                  )}
                </section>
              </Fragment>
            );
          }}
        />
      </main>
    );
  }
}

ReadingList.defaultProps = {
  statusView: STATUS_VIEW_VALID,
};

ReadingList.propTypes = {
  availableTags: PropTypes.arrayOf(PropTypes.string).isRequired,
  statusView: PropTypes.oneOf([STATUS_VIEW_VALID, STATUS_VIEW_ARCHIVED]),
};
