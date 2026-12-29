import { h } from 'preact';
import { fireEvent, render, within } from '@testing-library/preact';
import { axe } from 'jest-axe';
import fetch from 'jest-fetch-mock';
import { ReadingList } from '../readingList';

describe('<ReadingList />', () => {
  let csrfMeta;

  beforeEach(() => {
    global.window.matchMedia = jest.fn((query) => {
      return {
        matches: query.includes('min-width'),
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
            tag_list: ['css', 'discuss'],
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
    global.fetch = fetch;
    global.getCsrfToken = jest.fn(() => 'this-is-a-csrf-token');
    csrfMeta = document.createElement('meta');
    csrfMeta.name = 'csrf-token';
    csrfMeta.content = 'this-is-a-csrf-token';
    document.head.appendChild(csrfMeta);
    window.history.replaceState(null, null, '/readinglist');
  });

  afterEach(() => {
    delete global.fetch;
    delete global.getCsrfToken;
    csrfMeta.remove();
    window.history.replaceState(null, null, '/');
  });

  it('should have no a11y violations', async () => {
    fetch.mockResponse(getMockResponse());

    const { container } = render(<ReadingList availableTags={['discuss']} />);
    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  it('keeps the archive path when selecting and clearing a tag', async () => {
    window.history.replaceState(null, null, '/readinglist/archive');
    fetch.mockResponse(getMockResponse());
    const { getByRole, findByText } = render(
      <ReadingList availableTags={[]} statusView="archived" />,
    );
    const filters = within(getByRole('navigation', { name: 'Filter by tag' }));

    fireEvent.click(await filters.findByRole('link', { name: '#discuss' }));
    expect(window.location.pathname).toBe('/readinglist/archive');
    expect(window.location.search).toBe('?selectedTag=discuss');

    await findByText("What's in your database?");
    fireEvent.click(filters.getByRole('link', { name: 'All tags' }));
    expect(window.location.pathname).toBe('/readinglist/archive');
    expect(window.location.search).toBe('');
    await findByText("What's in your database?");
  });

  it('keeps the selected tag in the URL when switching views', async () => {
    fetch.mockResponse(getMockResponse());
    const { getByRole, findByText } = render(<ReadingList availableTags={[]} />);
    const filters = within(getByRole('navigation', { name: 'Filter by tag' }));

    fireEvent.click(await filters.findByRole('link', { name: '#discuss' }));
    expect(window.location.search).toBe('?selectedTag=discuss');
    await findByText("What's in your database?");

    fireEvent.click(getByRole('link', { name: 'View archive' }));
    expect(window.location.pathname).toBe('/readinglist/archive');
    expect(window.location.search).toBe('?selectedTag=discuss');
    await findByText("What's in your database?");

    fireEvent.click(getByRole('link', { name: 'View reading list' }));
    expect(window.location.pathname).toBe('/readinglist');
    expect(window.location.search).toBe('?selectedTag=discuss');
    await findByText("What's in your database?");
  });
});
