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
});
