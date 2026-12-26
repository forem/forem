import { h } from 'preact';
import { act, fireEvent, render, screen, waitFor } from '@testing-library/preact';
import '@testing-library/jest-dom';
import fetch from 'jest-fetch-mock';
import { ReadingList } from '../readingList';

const itemResponse = (id, title, tags = [], total = 1) =>
  JSON.stringify({
    result: [
      {
        id,
        reactable: {
          path: `/author/${id}`,
          title,
          tag_list: tags,
          tags: tags.map((name) => ({ name })),
          reading_time: 1,
          readable_publish_date_string: 'Jun 22',
          user: { username: 'author', name: 'Author', profile_image_90: '' },
        },
      },
    ],
    total,
  });

const flush = () => act(() => new Promise((resolve) => setTimeout(resolve, 0)));

describe('Reading list search retries', () => {
  beforeEach(() => {
    fetch.resetMocks();
    global.fetch = fetch;
    window.history.replaceState(null, null, '/readinglist');
    global.Honeybadger = { notify: jest.fn() };
    global.window.matchMedia = jest.fn((query) => ({
      matches: false,
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));

    const csrf = document.createElement('meta');
    csrf.name = 'csrf-token';
    csrf.content = 'this-is-a-csrf-token';
    document.head.append(csrf);

    const translations = document.createElement('div');
    translations.id = 'i18n-translations';
    translations.dataset.locale = 'en';
    translations.dataset.translations = JSON.stringify({
      en: {
        core: {
          reading_list_load_error: 'Could not load your reading list.',
          retry: 'Try again',
        },
      },
    });
    document.body.append(translations);
  });

  afterEach(() => {
    delete global.fetch;
    delete global.Honeybadger;
    delete global.window.matchMedia;
    document.querySelector('meta[name="csrf-token"]').remove();
    document.getElementById('i18n-translations').remove();
  });

  it.each([
    ['valid,confirmed', 'Your reading list is empty'],
    ['archived', 'Your Archive is empty...'],
  ])(
    'retries a failed initial search in the %s view',
    async (statusView, emptyMessage) => {
      fetch
        .mockResponseOnce('Service unavailable', { status: 503 })
        .mockResponseOnce(JSON.stringify({ result: [], total: 0 }));

      render(<ReadingList availableTags={[]} statusView={statusView} />);

      expect(await screen.findByRole('alert')).toHaveTextContent(
        'Could not load your reading list.',
      );
      expect(screen.queryByText(/is empty/i)).not.toBeInTheDocument();
      expect(Honeybadger.notify).toHaveBeenCalledTimes(1);

      fireEvent.click(screen.getByRole('button', { name: 'Try again' }));

      expect(
        await screen.findByRole('heading', { name: emptyMessage }),
      ).toBeInTheDocument();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
      expect(fetch).toHaveBeenCalledTimes(2);
      expect(fetch.mock.calls[1][0]).toBe(fetch.mock.calls[0][0]);
    },
  );

  it.each([false, true])(
    'handles an empty mobile all-tags selection (failed: %s)',
    async (fails) => {
      window.matchMedia.mockImplementation((query) => ({
        matches: query.includes('max-width'),
        media: query,
        addListener: jest.fn(),
        removeListener: jest.fn(),
      }));
      fetch
        .mockResponseOnce(itemResponse(1, 'Initial item', ['css']))
        .mockResponseOnce(itemResponse(2, 'CSS item', ['css']))
        .mockResponseOnce(
          fails ? 'Service unavailable' : JSON.stringify({ result: [], total: 0 }),
          { status: fails ? 503 : 200 },
        );

      render(<ReadingList availableTags={[]} />);
      await screen.findByRole('heading', { name: 'Initial item' });
      await flush();

      const tagFilter = screen.getByRole('combobox', { name: 'Filter by tag' });
      fireEvent.change(tagFilter, { target: { value: 'css' } });
      await screen.findByRole('heading', { name: 'CSS item' });
      fireEvent.change(tagFilter, { target: { value: 'all tags' } });

      if (fails) {
        expect(await screen.findByRole('alert')).toHaveTextContent(
          'Could not load your reading list.',
        );
        expect(screen.queryByText(/is empty/i)).not.toBeInTheDocument();
        fetch.mockResponseOnce(JSON.stringify({ result: [], total: 0 }));
        fireEvent.click(screen.getByRole('button', { name: 'Try again' }));
      }
      expect(
        await screen.findByRole('heading', { name: 'Your reading list is empty' }),
      ).toBeInTheDocument();
    },
  );

  it('keeps focus on the results region while retrying and after the results load', async () => {
    let resolveRetry;
    const retryResponse = new Promise((resolve) => {
      resolveRetry = resolve;
    });
    fetch
      .mockResponseOnce('Service unavailable', { status: 503 })
      .mockResponseOnce(() => retryResponse);

    render(<ReadingList availableTags={[]} />);
    const retry = await screen.findByRole('button', { name: 'Try again' });
    retry.focus();
    fireEvent.click(retry);
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));

    expect(document.body).not.toHaveFocus();
    const results = screen.getByRole('region', { name: 'Reading list' });
    expect(results).toHaveFocus();

    await act(async () => {
      resolveRetry(itemResponse(1, 'Restored item'));
    });
    expect(
      await screen.findByRole('heading', { name: 'Restored item' }),
    ).toBeInTheDocument();
    expect(results).toHaveFocus();
  });

  it('retries a failed text search with the same query and paginates those results', async () => {
    fetch
      .mockResponseOnce('Service unavailable', { status: 503 })
      .mockResponseOnce('Service unavailable', { status: 503 })
      .mockResponseOnce(itemResponse(2, 'Ruby result', [], 2))
      .mockResponseOnce(itemResponse(3, 'More Ruby', [], 2));

    render(<ReadingList availableTags={[]} />);
    await screen.findByRole('alert');
    fireEvent.keyUp(
      screen.getByRole('textbox', { name: 'Filter reading list by text' }),
      { target: { value: 'ruby' } },
    );
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
    await flush();
    expect(Honeybadger.notify).toHaveBeenCalledTimes(2);

    fireEvent.click(await screen.findByRole('button', { name: 'Try again' }));
    await screen.findByRole('heading', { name: 'Ruby result' });
    expect(fetch.mock.calls[2][0]).toBe(fetch.mock.calls[1][0]);

    fireEvent.click(screen.getByRole('button', { name: 'Load more' }));
    expect(
      await screen.findByRole('heading', { name: 'More Ruby' }),
    ).toBeInTheDocument();
    const params = new URL(fetch.mock.calls[3][0], window.location.origin)
      .searchParams;
    expect(params.get('search_fields')).toBe('ruby');
    expect(params.get('page')).toBe('1');
  });

  it('retries a failed replacement search with the selected tag and query', async () => {
    window.matchMedia.mockImplementation((query) => ({
      matches: query.includes('max-width'),
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
    fetch
      .mockResponseOnce(itemResponse(1, 'Initial item', ['css']))
      .mockResponseOnce(itemResponse(2, 'CSS item', ['css'], 2))
      .mockResponseOnce(JSON.stringify({ error: 'Service unavailable' }), {
        status: 503,
      })
      .mockResponseOnce(itemResponse(3, 'CSS and Ruby result', ['css']));

    render(<ReadingList availableTags={[]} statusView="archived" />);
    await screen.findByRole('heading', { name: 'Initial item' });
    fireEvent.change(screen.getByRole('combobox', { name: 'Filter by tag' }), {
      target: { value: 'css' },
    });
    await screen.findByRole('heading', { name: 'CSS item' });
    fireEvent.keyUp(
      screen.getByRole('textbox', { name: 'Filter reading list by text' }),
      { target: { value: 'ruby' } },
    );

    expect(await screen.findByRole('alert')).toHaveTextContent(
      'Could not load your reading list.',
    );
    expect(screen.queryByRole('heading', { name: 'CSS item' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Load more' })).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(await screen.findByRole('heading', { name: 'CSS and Ruby result' })).toBeInTheDocument();
    expect(fetch.mock.calls[3][0]).toBe(fetch.mock.calls[2][0]);
    const params = new URL(fetch.mock.calls[3][0], window.location.origin)
      .searchParams;
    expect(params.get('search_fields')).toBe('ruby');
    expect(params.getAll('tag_names[]')).toEqual(['css']);
    expect(params.getAll('status[]')).toEqual(['archived']);
  });

  it('does not restore a persisted tag over a newer text search during an initial retry', async () => {
    window.history.replaceState(null, null, '/readinglist?selectedTag=css');
    window.matchMedia.mockImplementation((query) => ({
      matches: query.includes('min-width'),
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
    let resolveRetry;
    const retry = new Promise((resolve) => {
      resolveRetry = resolve;
    });
    fetch
      .mockResponseOnce('Service unavailable', { status: 503 })
      .mockResponseOnce(() => retry)
      .mockResponseOnce(itemResponse(2, 'Newer search'))
      .mockResponseOnce(itemResponse(3, 'Persisted tag search'));

    render(<ReadingList availableTags={[]} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Try again' }));
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2));
    fireEvent.keyUp(
      screen.getByRole('textbox', { name: 'Filter reading list by text' }),
      { target: { value: 'ruby' } },
    );
    await screen.findByRole('heading', { name: 'Newer search' });

    await act(async () => {
      resolveRetry(itemResponse(1, 'Initial retry', ['css']));
    });
    await screen.findByRole('link', { name: '#css' });
    await flush();

    expect(fetch).toHaveBeenCalledTimes(3);
    expect(screen.getByRole('heading', { name: 'Newer search' })).toBeInTheDocument();
  });
});
