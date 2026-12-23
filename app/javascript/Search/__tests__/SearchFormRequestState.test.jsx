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
  it('refreshes suggestions for the current article after InstantClick navigation', async () => {
    const originalInstantClick = global.InstantClick;
    global.InstantClick = { on: jest.fn(), off: jest.fn() };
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
      const changeListener = global.InstantClick.on.mock.calls.find(
        ([event]) => event === 'change',
      )?.[1];
      act(() => changeListener?.());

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
      expect(global.InstantClick.off).toHaveBeenCalledWith(
        'change',
        changeListener,
      );
    } finally {
      article.remove();
      nextArticle.remove();
      global.InstantClick = originalInstantClick;
    }
  });

  it('retries a failed search when keyboard focus leaves and returns', async () => {
    mockSearch
      .mockRejectedValueOnce(new Error('Network error'))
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
  });
});
