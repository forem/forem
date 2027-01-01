import { h, createRef } from 'preact';
import { act, fireEvent, render, waitFor } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { SearchForm } from '../SearchForm';

const mockSearch = jest.fn();
const mockRecommend = jest.fn();
jest.mock('algoliasearch/lite', () => ({
  __esModule: true,
  default: () => ({ initIndex: () => ({ search: mockSearch }) }),
}));
jest.mock('@algolia/recommend', () => ({
  __esModule: true,
  default: () => ({ getRelatedProducts: mockRecommend }),
}));

const deferred = () => {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
};
const result = (name) => ({
  hits: [{ title: name, path: '/' + name, user: { username: 'user' } }],
  queryID: name,
});

describe('header typeahead requests', () => {
  beforeEach(() => {
    mockSearch.mockReset();
    mockRecommend.mockReset();
  });

  afterEach(() => {
    jest.restoreAllMocks();
  });
  it('ignores older results after a newer search completes', async () => {
    const older = deferred();
    const newer = deferred();
    mockSearch
      .mockReturnValueOnce(older.promise)
      .mockReturnValueOnce(newer.promise);
    const { getByRole, findByText, queryByText } = render(
      <SearchForm
        ref={createRef()}
        searchTerm=""
        onSubmitSearch={jest.fn()}
        algoliaId="test"
        algoliaSearchKey="test"
        branding="default"
      />,
    );
    const textbox = getByRole('textbox', { name: /search term/i });
    act(() => textbox.focus());
    fireEvent.focusIn(textbox);
    fireEvent.change(textbox, { target: { value: 'ruby' } });
    await waitFor(() =>
      expect(mockSearch).toHaveBeenCalledWith('ruby', expect.any(Object)),
    );
    fireEvent.change(textbox, { target: { value: 'rails' } });
    await waitFor(() =>
      expect(mockSearch).toHaveBeenCalledWith('rails', expect.any(Object)),
    );
    await act(async () => newer.resolve(result('rails-result')));
    await findByText('rails-result');
    await act(async () => older.resolve(result('ruby-result')));
    expect(queryByText('rails-result')).toBeInTheDocument();
    expect(queryByText('ruby-result')).not.toBeInTheDocument();
  });
  it('does not replace typed results with late article recommendations', async () => {
    const article = document.createElement('div');
    article.id = 'article-show-container';
    article.dataset.articleId = '123';
    document.body.appendChild(article);
    const pendingRecommendation = deferred();
    mockRecommend.mockReturnValueOnce(pendingRecommendation.promise);
    mockSearch.mockResolvedValueOnce(result('typed-result'));
    try {
      const { getByRole, findByText, queryByText } = render(
        <SearchForm
          ref={createRef()}
          searchTerm=""
          onSubmitSearch={jest.fn()}
          algoliaId="test"
          algoliaSearchKey="test"
          branding="default"
        />,
      );
      const textbox = getByRole('textbox', { name: /search term/i });
      act(() => textbox.focus());
      await waitFor(() => expect(mockRecommend).toHaveBeenCalledTimes(1));
      fireEvent.change(textbox, { target: { value: 'ruby' } });
      await findByText('typed-result');
      await act(async () =>
        pendingRecommendation.resolve({
          results: [{ hits: result('related-result').hits }],
        }),
      );
      expect(queryByText('typed-result')).toBeInTheDocument();
      expect(queryByText('related-result')).not.toBeInTheDocument();
    } finally {
      article.remove();
    }
  });

  it.each([undefined, jest.fn()])(
    'dismisses suggestions on blur and outside clicks with ref %p',
    async (ref) => {
      mockSearch.mockResolvedValueOnce(result('suggestion'));
      const { getByRole, findByText, queryByText } = render(
        <SearchForm
          ref={ref}
          searchTerm=""
          onSubmitSearch={jest.fn()}
          algoliaId="test"
          algoliaSearchKey="test"
          branding="default"
        />,
      );
      const textbox = getByRole('textbox', { name: /search term/i });
      if (ref) expect(ref).toHaveBeenCalledWith(textbox);
      act(() => textbox.focus());
      fireEvent.change(textbox, { target: { value: 'ruby' } });
      await findByText('suggestion');
      fireEvent.mouseDown(textbox);
      expect(queryByText('suggestion')).toBeInTheDocument();
      act(() => textbox.blur());
      fireEvent.mouseDown(document.body);
      expect(queryByText('suggestion')).not.toBeInTheDocument();
    },
  );

  it('does not reopen suggestions when a request resolves after clicking outside', async () => {
    const pending = deferred();
    mockSearch.mockReturnValueOnce(pending.promise);
    const { getByRole, queryByText, findByText } = render(
      <SearchForm
        ref={createRef()}
        searchTerm=""
        onSubmitSearch={jest.fn()}
        algoliaId="test"
        algoliaSearchKey="test"
        branding="default"
      />,
    );
    const textbox = getByRole('textbox', { name: /search term/i });
    act(() => textbox.focus());
    fireEvent.change(textbox, { target: { value: 'ruby' } });
    await waitFor(() =>
      expect(mockSearch).toHaveBeenCalledWith('ruby', expect.any(Object)),
    );
    fireEvent.mouseDown(document.body);
    await act(async () => pending.resolve(result('hidden-result')));
    expect(queryByText('hidden-result')).not.toBeInTheDocument();

    mockSearch.mockResolvedValueOnce(result('fresh-result'));
    fireEvent.focusIn(textbox);
    await findByText('fresh-result');
  });

  it('passes the submit event to the surrounding search component', () => {
    const onSubmitSearch = jest.fn((event) => event.preventDefault());
    const { getByRole } = render(
      <SearchForm
        ref={createRef()}
        searchTerm="ruby"
        onSubmitSearch={onSubmitSearch}
        branding="default"
      />,
    );
    fireEvent.submit(getByRole('search'));
    expect(onSubmitSearch).toHaveBeenCalledWith(
      expect.objectContaining({ type: 'submit' }),
    );
  });

  it.each(['supported', 'unsupported', 'absent'])(
    'selects a suggestion by keyboard when InstantClick is %s',
    async (mode) => {
      const originalInstantClick = global.InstantClick;
      const originalLocation = window.location;
      const assign = jest.fn();
      delete window.location;
      window.location = { ...originalLocation, assign };
      const preload = jest.fn();
      const display = jest.fn();
      if (mode === 'absent') {
        delete global.InstantClick;
      } else {
        global.InstantClick = {
          supported: mode === 'supported',
          on: jest.fn(),
          preload,
          display,
        };
      }
      const onSubmitSearch = jest.fn();
      mockSearch.mockResolvedValueOnce(result('article-result'));
      try {
        const { getByRole, findByText, unmount } = render(
          <SearchForm
            ref={createRef()}
            searchTerm=""
            onSubmitSearch={onSubmitSearch}
            algoliaId="test"
            algoliaSearchKey="test"
            branding="default"
          />,
        );
        const textbox = getByRole('textbox', { name: /search term/i });
        act(() => textbox.focus());
        fireEvent.change(textbox, { target: { value: 'ruby' } });
        await findByText('article-result');
        fireEvent.keyDown(textbox, { key: 'ArrowDown' });
        expect(fireEvent.keyDown(textbox, { key: 'Enter' })).toBe(false);

        if (mode === 'supported') {
          expect(preload).toHaveBeenCalledWith('/article-result');
          expect(display).toHaveBeenCalledWith('/article-result');
          expect(assign).not.toHaveBeenCalled();
        } else {
          expect(preload).not.toHaveBeenCalled();
          expect(display).not.toHaveBeenCalled();
          expect(assign).toHaveBeenCalledWith('/article-result');
        }
        expect(onSubmitSearch).not.toHaveBeenCalled();
        unmount();
      } finally {
        global.InstantClick = originalInstantClick;
        window.location = originalLocation;
      }
    },
  );

  it('ignores an in-flight search when keyboard focus leaves the form', async () => {
    const pending = deferred();
    mockSearch.mockReturnValueOnce(pending.promise);
    const { getByRole, queryByText, findByText } = render(
      <div>
        <SearchForm
          ref={createRef()}
          searchTerm=""
          onSubmitSearch={jest.fn()}
          algoliaId="test"
          algoliaSearchKey="test"
          branding="default"
        />
        <button>Outside</button>
      </div>,
    );
    const textbox = getByRole('textbox', { name: /search term/i });
    act(() => textbox.focus());
    fireEvent.change(textbox, { target: { value: 'ruby' } });
    await waitFor(() => expect(mockSearch).toHaveBeenCalledTimes(1));

    act(() => getByRole('button', { name: 'Outside' }).focus());
    await act(async () => pending.resolve(result('stale-result')));
    expect(queryByText('stale-result')).not.toBeInTheDocument();

    mockSearch.mockResolvedValueOnce(result('fresh-result'));
    act(() => textbox.focus());
    await findByText('fresh-result');
  });

  it('ignores pending article recommendations after focus leaves the form', async () => {
    const article = document.createElement('div');
    article.id = 'article-show-container';
    article.dataset.articleId = '1';
    document.body.appendChild(article);
    const pending = deferred();
    mockRecommend.mockReturnValueOnce(pending.promise);

    try {
      const { getByRole, queryByText, findByText } = render(
        <div>
          <SearchForm
            ref={createRef()}
            searchTerm=""
            onSubmitSearch={jest.fn()}
            algoliaId="test"
            algoliaSearchKey="test"
            branding="default"
          />
          <button>Outside</button>
        </div>,
      );
      const textbox = getByRole('textbox', { name: /search term/i });
      act(() => textbox.focus());
      await waitFor(() => expect(mockRecommend).toHaveBeenCalledTimes(1));

      act(() => getByRole('button', { name: 'Outside' }).focus());
      await act(async () =>
        pending.resolve({
          results: [{ hits: result('stale-recommendation').hits }],
        }),
      );
      expect(queryByText('stale-recommendation')).not.toBeInTheDocument();

      mockRecommend.mockResolvedValueOnce({
        results: [{ hits: result('fresh-recommendation').hits }],
      });
      act(() => textbox.focus());
      await findByText('fresh-recommendation');

      // The link should remain mounted when a click moves focus out of the input.
      fireEvent.focusOut(textbox, { relatedTarget: null });
      expect(queryByText('fresh-recommendation')).toBeInTheDocument();
    } finally {
      article.remove();
    }
  });

  it('does not add navigation listeners each time a form is remounted', () => {
    const originalInstantClick = global.InstantClick;
    global.InstantClick = { on: jest.fn() };
    const form = () => (
      <SearchForm
        ref={createRef()}
        searchTerm=""
        onSubmitSearch={jest.fn()}
        branding="default"
      />
    );
    try {
      const first = render(form());
      first.unmount();
      const second = render(form());
      second.unmount();

      expect(global.InstantClick.on).toHaveBeenCalledTimes(2);
    } finally {
      global.InstantClick = originalInstantClick;
    }
  });

  it.each(['change', 'restore'])(
    'refreshes suggestions for the current article after InstantClick %s',
    async (eventName) => {
      const originalInstantClick = global.InstantClick;
      global.InstantClick = { on: jest.fn() };
      const article = document.createElement('div');
      article.id = 'article-show-container';
      article.dataset.articleId = '1';
      const nextArticle = article.cloneNode();
      nextArticle.dataset.articleId = '2';
      document.body.appendChild(article);

      mockRecommend
        .mockResolvedValueOnce({
          results: [{ hits: result('first-article').hits }],
        })
        .mockResolvedValueOnce({
          results: [{ hits: result('second-article').hits }],
        });
      try {
        const { getByRole, findByText, queryByText, unmount } = render(
          <SearchForm
            ref={createRef()}
            searchTerm=""
            onSubmitSearch={jest.fn()}
            algoliaId="test"
            algoliaSearchKey="test"
            branding="default"
          />,
        );
        const textbox = getByRole('textbox', { name: /search term/i });
        act(() => textbox.focus());
        await findByText('first-article');
        textbox.blur();
        document.getElementById('search-typeahead').classList.add('hidden');
        article.replaceWith(nextArticle);
        const navigationListener = global.InstantClick.on.mock.calls.find(
          ([event]) => event === eventName,
        )?.[1];
        act(() => navigationListener?.());

        fireEvent.focusIn(textbox);
        await findByText('second-article');
        expect(document.getElementById('search-typeahead')).not.toHaveClass(
          'hidden',
        );
        expect(queryByText('first-article')).not.toBeInTheDocument();
        expect(
          mockRecommend.mock.calls.map(([requests]) => requests[0].objectID),
        ).toEqual(['1', '2']);
        unmount();
      } finally {
        article.remove();
        nextArticle.remove();
        global.InstantClick = originalInstantClick;
      }
    },
  );

  it('retries a failed search when keyboard focus leaves and returns', async () => {
    const error = new Error('Network error');
    const logError = jest.spyOn(console, 'error').mockImplementation(() => {});
    mockSearch
      .mockRejectedValueOnce(error)
      .mockResolvedValueOnce(result('retry-result'));
    const { getByRole, findByText } = render(
      <div>
        <SearchForm
          ref={createRef()}
          searchTerm=""
          onSubmitSearch={jest.fn()}
          algoliaId="test"
          algoliaSearchKey="test"
          branding="default"
        />
        <button>Outside</button>
      </div>,
    );
    const textbox = getByRole('textbox', { name: /search term/i });
    act(() => textbox.focus());
    fireEvent.change(textbox, { target: { value: 'ruby' } });
    await waitFor(() => expect(mockSearch).toHaveBeenCalledTimes(1));

    act(() => getByRole('button', { name: 'Outside' }).focus());
    act(() => textbox.focus());
    await findByText('retry-result');
    expect(mockSearch).toHaveBeenCalledTimes(2);
    expect(logError).toHaveBeenCalledWith(
      'Error fetching search suggestions:',
      error,
    );
  });

  it('retries failed recommendations when keyboard focus leaves and returns', async () => {
    const article = document.createElement('div');
    article.id = 'article-show-container';
    article.dataset.articleId = '1';
    document.body.appendChild(article);
    const error = new Error('Network error');
    const logError = jest.spyOn(console, 'error').mockImplementation(() => {});
    mockRecommend.mockRejectedValueOnce(error).mockResolvedValueOnce({
      results: [{ hits: result('retry-recommendation').hits }],
    });

    try {
      const { getByRole, findByText } = render(
        <div>
          <SearchForm
            ref={createRef()}
            searchTerm=""
            onSubmitSearch={jest.fn()}
            algoliaId="test"
            algoliaSearchKey="test"
            branding="default"
          />
          <button>Outside</button>
        </div>,
      );
      const textbox = getByRole('textbox', { name: /search term/i });
      act(() => textbox.focus());
      await waitFor(() =>
        expect(logError).toHaveBeenCalledWith(
          'Error fetching article recommendations:',
          error,
        ),
      );

      act(() => getByRole('button', { name: 'Outside' }).focus());
      act(() => textbox.focus());
      await findByText('retry-recommendation');
      expect(mockRecommend).toHaveBeenCalledTimes(2);
    } finally {
      article.remove();
    }
  });
});
