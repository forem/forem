import { h } from 'preact';
import { fireEvent, render, screen } from '@testing-library/preact';
import '@testing-library/jest-dom';
import fetch from 'jest-fetch-mock';
import { ReadingList } from '../readingList';

describe('Reading list initial search', () => {
  beforeEach(() => {
    fetch.resetMocks();
    global.fetch = fetch;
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

      fireEvent.click(screen.getByRole('button', { name: 'Try again' }));

      expect(
        await screen.findByRole('heading', { name: emptyMessage }),
      ).toBeInTheDocument();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
      expect(fetch).toHaveBeenCalledTimes(2);
      expect(fetch.mock.calls[1][0]).toBe(fetch.mock.calls[0][0]);
    },
  );
});
