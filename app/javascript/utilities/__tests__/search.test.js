import fetch from 'jest-fetch-mock';
import {
  getSearchTermFromUrl,
  preloadSearchResults,
  hasInstantClick,
  displaySearchResults,
  fetchSearch,
  subscribeToSearchNavigation,
} from '../search';
import '../../../assets/javascripts/lib/xss';

const csrfToken = 'this-is-a-csrf-token';
jest.mock('../../utilities/http/csrfToken', () => ({
  getCSRFToken: jest.fn(() => Promise.resolve(csrfToken)),
}));

/* global globalThis */
describe('Search utilities', () => {
  beforeAll(() => {
    globalThis.fetch = fetch;
  });
  afterAll(() => {
    delete globalThis.fetch;
  });

  describe('getSearchTermFromUrl', () => {
    describe(`When the querystring key 'q' has a value`, () => {
      it(`should return the querystring key q's value`, () => {
        const expected = 'hello';
        const querystring = `?q=${expected}`;
        const actual = getSearchTermFromUrl(querystring);
        expect(actual).toEqual(expected);
      });
    });

    describe(`When the querystring key 'q' has a + character representing a space`, () => {
      it(`should return the querystring key q's decoded value with + characters replaced by a space`, () => {
        const expected = `my visual studio setup`;
        const querystring = `?q=my+visual+studio+setup`;
        const actual = getSearchTermFromUrl(querystring);
        expect(actual).toEqual(expected);
      });
    });

    describe(`When the querystring key 'q' has an encoded value with markup`, () => {
      it(`should return the querystring key q's decoded value`, () => {
        const expected = `<script>alert('XSS!');</script>`;
        const querystring = `?q=<script>alert(%27XSS!%27);</script>`;
        const actual = getSearchTermFromUrl(querystring);
        expect(actual).toEqual(expected);
      });
    });

    describe(`When the querystring key 'q' has no value`, () => {
      it(`should return an empty string`, () => {
        const expected = '';
        const querystring = `?q=`;
        const actual = getSearchTermFromUrl(querystring);
        expect(actual).toEqual(expected);
      });

      it(`should return an empty string when the search term is not defined`, () => {
        /* eslint-disable-next-line no-global-assign */
        filterXSS = jest.fn(() => undefined);
        const querystring = `?q=`;

        const actual = getSearchTermFromUrl(querystring);
        expect(actual).toEqual('');
      });
    });

    describe(`When the querystring key 'q' does not exist`, () => {
      it(`should return an empty string`, () => {
        const expected = '';
        const querystring = '?';
        const actual = getSearchTermFromUrl(querystring);
        expect(actual).toEqual(expected);
      });
    });
  });

  describe('preloadSearchResults', () => {
    beforeEach(() => {
      global.InstantClick = {
        preload: (url) => url,
      };
      jest.spyOn(InstantClick, 'preload');
    });

    afterEach(() => {
      jest.restoreAllMocks();
      delete global.InstantClick;
    });

    it('should call InstantClick.preLoad', () => {
      const location = {
        origin: 'http://localhost',
        href: 'http://localhost',
      };
      preloadSearchResults({
        location,
        searchTerm: 'hello',
      });

      expect(InstantClick.preload).toHaveBeenCalledTimes(1);
    });

    describe('When a search term is passed in', () => {
      it('should call InstantClick.preLoad with the search term value in the URL', () => {
        const location = {
          origin: 'http://localhost',
          href: 'http://localhost',
        };
        const searchTerm = 'hello';
        const expected = `${location.origin}/search?q=${searchTerm}`;

        preloadSearchResults({ searchTerm, location });

        expect(InstantClick.preload).toBeCalledWith(expected);
      });

      it('should call InstantClick.preLoad with the encoded value for the search term', () => {
        const location = {
          origin: 'http://localhost',
          href: 'http://localhost',
        };

        const searchTerm = 'hello+everybody!';
        const expected = `${location.origin}/search?q=hello%2Beverybody%21`;

        preloadSearchResults({ searchTerm, location });

        expect(InstantClick.preload).toBeCalledWith(expected);
      });

      it('should call InstantClick.preLoad if the search term is empty', () => {
        const location = {
          origin: 'http://localhost',
          href: 'http://localhost',
        };
        const searchTerm = '';

        preloadSearchResults({ searchTerm, location });

        expect(InstantClick.preload).toHaveBeenCalledTimes(1);
      });
    });
  });

  describe('hasInstantClick', () => {
    afterEach(() => {
      delete global.InstantClick;
    });

    it('returns true when InstantClick supports the browser', () => {
      global.InstantClick = { supported: true };
      expect(hasInstantClick()).toBe(true);
    });

    it('returns false when InstantClick does not support the browser', () => {
      global.InstantClick = { supported: false };
      expect(hasInstantClick()).toBe(false);
    });

    it('returns false when InstantClick is absent', () => {
      expect(hasInstantClick()).toBe(false);
    });
  });

  describe('subscribeToSearchNavigation', () => {
    afterEach(() => {
      delete global.InstantClick;
    });

    it('shares one listener per navigation event and only invokes active subscribers', () => {
      global.InstantClick = { on: jest.fn() };
      const first = jest.fn();
      const second = jest.fn();
      const unsubscribeFirst = subscribeToSearchNavigation(first);
      const unsubscribeSecond = subscribeToSearchNavigation(second);
      expect(global.InstantClick.on).toHaveBeenCalledTimes(2);
      const listeners = Object.fromEntries(global.InstantClick.on.mock.calls);

      unsubscribeFirst();
      listeners.change();
      listeners.restore();
      expect(first).not.toHaveBeenCalled();
      expect(second).toHaveBeenCalledTimes(2);

      unsubscribeSecond();
      listeners.restore();
      expect(second).toHaveBeenCalledTimes(2);
    });
  });

  describe('displaySearchResults', () => {
    beforeEach(() => {
      global.InstantClick = {
        display: (url) => url,
      };
      jest.spyOn(InstantClick, 'display');
    });

    afterEach(() => {
      jest.restoreAllMocks();
      delete global.InstantClick;
    });

    it('should call InstantClick.display if search term is empty', () => {
      displaySearchResults({ searchTerm: '', location: { href: '' } });

      expect(InstantClick.display).toHaveBeenCalledTimes(1);
    });

    it('should call InstantClick.display once', () => {
      displaySearchResults({ searchTerm: 'hello', location: { href: '' } });

      expect(InstantClick.display).toHaveBeenCalledTimes(1);
    });

    it('should call InstantClick.display with the correct search URL', () => {
      const searchTerm = 'hello';
      const location = {
        origin: 'http://localhost',
      };

      displaySearchResults({ searchTerm, location });

      expect(InstantClick.display).toBeCalledWith(
        `${location.origin}/search?q=${searchTerm}`,
      );
    });

    it('should call InstantClick.display with an encoded search term', () => {
      const searchTerm = '#hello%';
      const sanitizedSearchTerm = '%23hello%25';
      const location = {
        origin: 'http://localhost',
      };

      displaySearchResults({ searchTerm, location });

      expect(InstantClick.display).toBeCalledWith(
        `${location.origin}/search?q=${sanitizedSearchTerm}`,
      );
    });

    it('should call InstantClick.display with filters, if present', () => {
      const searchTerm = '#hello%';
      const sanitizedSearchTerm = '%23hello%25';
      const filterParameters = 'class_name:Article';
      const location = {
        origin: 'http://localhost',
        href: `http://localhost?filters=${filterParameters}`,
      };

      displaySearchResults({ searchTerm, location });

      expect(InstantClick.display).toBeCalledWith(
        `${location.origin}/search?q=${sanitizedSearchTerm}&filters=${encodeURIComponent(filterParameters)}`,
      );
    });

    it('preserves encoded filter and sort values as individual query parameters in both destinations', () => {
      const filters = 'class_name:Article&tag_names:ruby#rails';
      const sortBy = 'published_at&secondary';
      const sortDirection = 'desc#literal';
      const origin = 'http://localhost';
      const location = {
        origin,
        href: `${origin}/search?filters=${encodeURIComponent(filters)}&sort_by=${encodeURIComponent(sortBy)}&sort_direction=${encodeURIComponent(sortDirection)}`,
      };
      global.InstantClick.preload = jest.fn();

      preloadSearchResults({ searchTerm: 'ruby', location });
      displaySearchResults({ searchTerm: 'ruby', location });
      const destination = InstantClick.display.mock.calls[0][0];
      expect(InstantClick.preload).toHaveBeenCalledWith(destination);
      const url = new URL(destination);
      expect(Array.from(url.searchParams.keys())).toEqual([
        'q',
        'filters',
        'sort_by',
        'sort_direction',
      ]);
      expect(url.searchParams.get('filters')).toBe(filters);
      expect(url.searchParams.get('sort_by')).toBe(sortBy);
      expect(url.searchParams.get('sort_direction')).toBe(sortDirection);
      expect(url.hash).toBe('');
    });

    it('should not call InstantClick.display with filters, if filter querystring key is present, but has no value', () => {
      const searchTerm = '#hello%';
      const sanitizedSearchTerm = '%23hello%25';
      const location = {
        origin: 'http://localhost',
        href: 'http://localhost?filters=',
      };

      displaySearchResults({ searchTerm, location });

      expect(InstantClick.display).toBeCalledWith(
        `${location.origin}/search?q=${sanitizedSearchTerm}`,
      );
    });
  });

  describe('fetchSearch', () => {
    it('should return response formatted as JSON', async () => {
      const expected = { results: [] };

      fetch.mockResponse(JSON.stringify({ results: [] }));

      const response = await fetchSearch('tags', { name: 'jav' });

      expect(response).toBeInstanceOf(Object);
      expect(response).toMatchObject(expected);
    });
  });
});
