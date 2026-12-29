import { h } from 'preact';
import {
  forwardRef,
  useImperativeHandle,
  useState,
  useEffect,
  useRef,
  useMemo,
  useCallback,
} from 'preact/compat';
import PropTypes from 'prop-types';
import { locale } from '../utilities/locale';
import { ButtonNew as Button } from '@crayons';
import SearchIcon from '@images/search.svg';
import AlgoliaIcon from '@images/algolia.svg';
import { debounceAction } from '@utilities/debounceAction';
import {
  hasInstantClick,
  subscribeToSearchNavigation,
} from '../utilities/search';

export const SearchForm = forwardRef(
  (
    { searchTerm, onSubmitSearch, branding, algoliaId, algoliaSearchKey },
    ref,
  ) => {
    const env = 'production';
    const [algoliaClient, setAlgoliaClient] = useState(null);
    const [recommendClient, setRecommendClient] = useState(null);
    const articleContainer = document.getElementById('article-show-container');

    const [inputValue, setInputValue] = useState(searchTerm);
    const [suggestions, setSuggestions] = useState([]);
    const [showSuggestions, setShowSuggestions] = useState(false);
    const [activeSuggestionIndex, setActiveSuggestionIndex] = useState(-1);
    const inputRef = useRef();
    useImperativeHandle(ref, () => inputRef.current, []);
    const suggestionsRef = useRef();
    const requestVersion = useRef(0);
    const dropdownOpen = useRef(false);

    // Dynamically load Algolia and recommend, return them so we can use them immediately.
    const loadAlgoliaClients = useCallback(async () => {
      // In case ID/Key are missing, bail out
      if (!algoliaId || !algoliaSearchKey) {
        return { client: null, recommendClientInstance: null };
      }

      try {
        // If we already have both clients in state, just return them
        if (algoliaClient && recommendClient) {
          return { client: algoliaClient, recommendClientInstance: recommendClient };
        }

        // Otherwise, dynamically import
        const [algoliasearchModule, recommendModule] = await Promise.all([
          import('algoliasearch/lite'),
          import('@algolia/recommend'),
        ]);

        const algoliasearch = algoliasearchModule.default || algoliasearchModule;
        const recommend = recommendModule.default || recommendModule;

        const client = algoliasearch(algoliaId, algoliaSearchKey);
        const recommendClientInstance = recommend(algoliaId, algoliaSearchKey);

        // Update state, but also return so we can use them right away
        setAlgoliaClient(client);
        setRecommendClient(recommendClientInstance);
        return { client, recommendClientInstance };
      } catch (error) {
        console.error('Error loading Algolia or Recommend modules: ', error);
        return { client: null, recommendClientInstance: null };
      }
    }, [algoliaId, algoliaSearchKey, algoliaClient, recommendClient]);

    // Memoize the index using algoliaClient from state
    const index = useMemo(() => {
      return algoliaClient ? algoliaClient.initIndex(`Article_${env}`) : null;
    }, [algoliaClient]);

    const clearSuggestions = useCallback(() => {
      requestVersion.current += 1;
      setSuggestions([]);
      setActiveSuggestionIndex(-1);
      return requestVersion.current;
    }, []);

    const closeSuggestions = useCallback(() => {
      dropdownOpen.current = false;
      clearSuggestions();
      setShowSuggestions(false);
    }, [clearSuggestions]);

    useEffect(
      () => subscribeToSearchNavigation(closeSuggestions),
      [closeSuggestions],
    );

    const handleFocusOut = useCallback(
      (event) => {
        if (
          !inputRef.current?.contains(event.relatedTarget) &&
          !suggestionsRef.current?.contains(event.relatedTarget)
        ) {
          dropdownOpen.current = false;
          requestVersion.current += 1;
        }
      },
      [],
    );

    // Debounce requests, and ignore responses after newer input or dismissal.
    const debouncedSearch = useMemo(
      () => debounceAction((value, version) => {
        if (
          !value || !index || !dropdownOpen.current ||
          version !== requestVersion.current
        ) return;

        index.search(value, { hitsPerPage: 5, clickAnalytics: true })
          .then(({ hits, queryID }) => {
            if (version !== requestVersion.current) return;
            setSuggestions(hits.map((hit) => ({ ...hit, queryID })));
            setActiveSuggestionIndex(-1);
          })
          .catch((error) => {
            console.error('Error fetching search suggestions:', error);
            if (version === requestVersion.current) setSuggestions([]);
          });
      }, { time: 200 }),
      [index],
    );

    useEffect(() => {
      if (dropdownOpen.current) debouncedSearch(inputValue, requestVersion.current);
      return () => debouncedSearch.cancel();
    }, [inputValue, debouncedSearch]);

    useEffect(() => () => {
      requestVersion.current += 1;
      dropdownOpen.current = false;
    }, []);

    const fetchRecommendations = useCallback((recommendClientInstance, version) => {
      if (!recommendClientInstance || version !== requestVersion.current) return;
      const articleId = articleContainer?.dataset?.articleId;
      if (articleId) {
        const queryID = `recommend-${Date.now()}`;
        recommendClientInstance
          .getRelatedProducts([
            {
              indexName: `Article_${env}`,
              objectID: articleId,
              maxRecommendations: 5,
              threshold: 10,
            },
          ])
          .then(({ results }) => {
            if (version !== requestVersion.current) return;
            setSuggestions(results[0].hits.map((hit) => ({ ...hit, queryID })));
            setActiveSuggestionIndex(-1);
          })
          .catch((error) => {
            console.error('Error fetching article recommendations:', error);
            if (version === requestVersion.current) setSuggestions([]);
          });
      }
    }, [articleContainer]);

    const handleFocus = useCallback(async () => {
      if (dropdownOpen.current) return;
      dropdownOpen.current = true;
      const version = clearSuggestions();
      setShowSuggestions(true);
      const { recommendClientInstance } = await loadAlgoliaClients();
      if (version !== requestVersion.current) return;

      if (!inputValue && articleContainer) {
        fetchRecommendations(recommendClientInstance, version);
      } else {
        debouncedSearch(inputValue, version);
      }
    }, [
      articleContainer,
      inputValue,
      loadAlgoliaClients,
      fetchRecommendations,
      clearSuggestions,
      debouncedSearch,
    ]);

    const handleInputChange = useCallback(
      (e) => {
        const value = e.target.value;
        const version = clearSuggestions();
        dropdownOpen.current = true;
        setInputValue(value);
        setShowSuggestions(true);

        if (!value && articleContainer) {
          loadAlgoliaClients().then(({ recommendClientInstance }) => {
            fetchRecommendations(recommendClientInstance, version);
          });
        }
      },
      [articleContainer, fetchRecommendations, loadAlgoliaClients, clearSuggestions],
    );

    // Handle keyboard navigation and selection
    const handleKeyDown = (e) => {
      if (!showSuggestions || !suggestions.length) return;
      const activeSuggestion = suggestions[activeSuggestionIndex];
      const useInstantClick = hasInstantClick();
      if (activeSuggestion && useInstantClick) {
        InstantClick.preload(activeSuggestion.path);
      }
      if (e.key === 'ArrowDown') {
        e.preventDefault();
        const nextIndex =
          activeSuggestionIndex < suggestions.length - 1
            ? activeSuggestionIndex + 1
            : -1;
        setActiveSuggestionIndex(nextIndex);
      } else if (e.key === 'ArrowUp') {
        e.preventDefault();
        const prevIndex =
          activeSuggestionIndex > -1
            ? activeSuggestionIndex - 1
            : suggestions.length - 1;
        setActiveSuggestionIndex(prevIndex);
      } else if (e.key === 'Enter' && activeSuggestion) {
        e.preventDefault();
        setInputValue(activeSuggestion.title);
        closeSuggestions();
        if (useInstantClick) {
          InstantClick.display(activeSuggestion.path);
        } else {
          window.location.assign(activeSuggestion.path);
        }
      }
    };

    const sendInsightEvent = async (eventType, eventName, objectID, indexName, queryID, position) => {
      try {
        const response = await fetch('/insights', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]').content,
          },
          body: JSON.stringify({
            insight: {
              event_type: eventType,
              event_name: eventName,
              object_id: objectID,
              index_name: indexName,
              query_id: queryID,
              position: position,
            },
          }),
        });
    
        if (!response.ok) {
          console.error('Failed to track insight:', await response.json());
        }
      } catch (error) {
        console.error('Error sending tracking event:', error);
      }
    };

    // Close the dropdown if user clicks outside
    const handleClickOutside = useCallback(
      (event) => {
        if (
          (dropdownOpen.current || showSuggestions) &&
          !suggestionsRef.current?.contains(event.target) &&
          !inputRef.current?.contains(event.target)
        ) {
          closeSuggestions();
        }
      },
      [closeSuggestions, showSuggestions],
    );

    useEffect(() => {
      document.addEventListener('mousedown', handleClickOutside);
      return () => {
        document.removeEventListener('mousedown', handleClickOutside);
      };
    }, [handleClickOutside]);

    // On submit, run onSubmitSearch, then hide suggestions
    const handleSubmit = useCallback(
      (e) => {
        closeSuggestions();
        onSubmitSearch(e);
      },
      [onSubmitSearch, closeSuggestions],
    );

    return (
      <form
        action="/search"
        acceptCharset="UTF-8"
        method="get"
        onSubmit={handleSubmit}
        onFocusOut={handleFocusOut}
        role="search"
      >
        <input name="utf8" type="hidden" value="✓" />
        <div class="crayons-fields crayons-fields--horizontal">
          <div class="crayons-field flex-1 relative">
            <input
              id="search-input"
              ref={inputRef}
              className="crayons-header--search-input crayons-textfield"
              type="text"
              name="q"
              placeholder={
                articleContainer?.dataset?.articleId
                  ? locale('core.search_find_related_posts')
                  : locale('core.search_placeholder')
              }
              autoComplete="off"
              aria-label="Search term"
              value={inputValue}
              onChange={handleInputChange}
              onFocus={handleFocus}
              onKeyDown={handleKeyDown}
            />
            {showSuggestions &&
              algoliaId &&
              algoliaId.length > 0 &&
              suggestions.length > 0 && (
                <ul
                  id="search-typeahead"
                  className="crayons-header--search-typeahead"
                  ref={suggestionsRef}
                >
                  {suggestions.map((suggestion, idx) => (
                    <li
                      key={idx}
                      className={
                        idx === activeSuggestionIndex
                          ? 'crayons-header--search-typeahead-item-selected'
                          : ''
                      }
                    >
                      <a
                        href={suggestion.path}
                        onClick={(e) => {
                          // Send tracking event before navigating
                          e.preventDefault();
                          sendInsightEvent(
                            'click', // eventType
                            'Result Clicked', // eventName
                            suggestion.objectID, // objectID
                            `Article_${env}`, // indexName
                            suggestion.queryID, // queryID from Algolia response
                            idx + 1, // position
                          ).finally(() => {
                            // Navigate after tracking is sent
                            window.location.href = suggestion.path;
                          });
                        }}
                      >
                        <div className="crayons-header--search-typeahead-item-preheader">
                          @{suggestion.user.username}
                        </div>
                        <strong>{suggestion.title}</strong>
                        <div className="crayons-header--search-typeahead-item-subheader">
                          {suggestion.readable_publish_date}
                        </div>
                      </a>
                    </li>
                  ))}
                  <div className="crayons-header--search-typeahead-footer">
                    <span>
                      {inputValue.length > 0
                        ? locale('core.search_submit_search')
                        : locale('core.search_displaying_recommendations')}
                    </span>
                    <a
                      href="https://www.algolia.com/developers/?utm_source=devto&utm_medium=referral"
                      target="_blank"
                      rel="noopener noreferrer"
                    >
                      {locale('core.search_powered_by')}
                    </a>
                  </div>
                </ul>
              )}
            <Button
              type="submit"
              icon={SearchIcon}
              className="absolute inset-px right-auto mt-0 py-0"
              aria-label="Search"
            />
            {branding === 'algolia' ? (
              <a
                class="crayons-header--search-brand-indicator"
                href="https://www.algolia.com/developers/?utm_source=devto&utm_medium=referral"
                target="_blank"
                rel="noopener noreferrer"
              >
                {locale('core.search_powered_by')} <AlgoliaIcon />
              </a>
            ) : (
              ''
            )}
          </div>
        </div>
      </form>
    );
  },
);

SearchForm.propTypes = {
  searchTerm: PropTypes.string.isRequired,
  onSubmitSearch: PropTypes.func.isRequired,
  branding: PropTypes.string,
  algoliaId: PropTypes.string,
  algoliaSearchKey: PropTypes.string,
};
