import { h } from 'preact';
import { fireEvent, render, screen } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { axe } from 'jest-axe';
import fetch from 'jest-fetch-mock';
import { ReadingList } from '../readingList';

describe('<ReadingList />', () => {
  beforeAll(() => {
    global.window.matchMedia = jest.fn((query) => {
      return {
        matches: false,
        media: query,
        addListener: jest.fn(),
        removeListener: jest.fn(),
      };
    });
  });

  const getMockResponse = () =>
    JSON.stringify({
      result: [
        {
          id: 1234567,
          category: 'readinglist',
          status: 'valid',
          user_id: 1234,
          reactable: {
            id: 123456,
            body_text: 'Some body text',
            class_name: 'Article',
            path: '/bobbytables/what-s-in-your-database-2d3f',
            readable_publish_date_string: 'Jun 22',
            reading_time: 0,
            tags: [
              {
                name: 'css',
                keywords_for_search: null,
              },
              {
                name: 'discuss',
                keywords_for_search: '',
              },
            ],
            title: "What's in your database?",
            user: {
              id: 318840,
              name: 'Bobby Tables',
              profile_image_90: 'https://picsum.photos/90/90',
              username: 'bobbytables',
            },
          },
          last_indexed_at: '2019-06-22T22:03:21.556Z',
        },
      ],
      total: 1,
    });

  beforeEach(() => {
    fetch.resetMocks();
    global.fetch = fetch;
    const csrf = document.createElement('meta');
    csrf.name = 'csrf-token';
    csrf.content = 'this-is-a-csrf-token';
    document.head.append(csrf);
  });

  afterEach(() => {
    delete global.fetch;
    document.querySelector('meta[name="csrf-token"]').remove();
  });

  it('should have no a11y violations', async () => {
    fetch.mockResponse(getMockResponse());

    const { container } = render(<ReadingList availableTags={['discuss']} />);
    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  it.each([
    ['valid,confirmed', 'Your reading list is empty'],
    ['archived', 'Your Archive is empty...'],
  ])(
    'retries a failed initial search in the %s view',
    async (statusView, emptyMessage) => {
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

      fetch
        .mockResponseOnce('Service unavailable', { status: 503 })
        .mockResponseOnce(JSON.stringify({ result: [], total: 0 }));

      try {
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
      } finally {
        translations.remove();
      }
    },
  );
});
