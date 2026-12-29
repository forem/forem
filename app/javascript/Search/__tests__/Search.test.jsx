import { h } from 'preact';
import { render, fireEvent, waitFor } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';

import { axe } from 'jest-axe';
import { Search } from '../Search';
import { locale } from '../../utilities/locale';

describe('<Search />', () => {
  beforeEach(() => {
    global.filterXSS = jest.fn();
    global.InstantClick = jest.fn(() => ({
      supported: true,
      on: jest.fn(),
      off: jest.fn(),
      preload: jest.fn(),
      display: jest.fn(),
    }))();
    global.instantClick = jest.fn(() => ({}))();
  });

  it('should have no a11y violations', async () => {
    const props = {
      searchTerm: 'fish',
      setSearchTerm: jest.fn(),
      branding: 'dark',
    };
    const { container } = render(<Search {...props} />);

    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  it('should have a search textbox', () => {
    const props = {
      searchTerm: 'fish',
      setSearchTerm: jest.fn(),
      branding: 'dark',
    };

    const { getByRole } = render(<Search {...props} />);

    const searchInput = getByRole('textbox', { name: /search/i });

    expect(searchInput.value).toEqual('fish');
    expect(searchInput.getAttribute('placeholder')).toEqual(locale('core.search_placeholder'));
    expect(searchInput.getAttribute('autocomplete')).toEqual('off');
  });

  it('should contain text the user entered in the search textbox', async () => {
    const props = {
      searchTerm: 'fish',
      setSearchTerm: jest.fn(),
      branding: 'dark',
    };
    const { getByRole, findByRole } = render(<Search {...props} />);

    let searchInput = getByRole('textbox', { name: /search/i });

    expect(searchInput.value).toEqual('fish');

    fireEvent.change(searchInput, { target: { value: 'hello' } });

    searchInput = await findByRole('textbox', { name: /search/i });

    expect(searchInput.value).toEqual('hello');
  });

  it('keeps the typed value in the input until navigation', async () => {
    const props = {
      searchTerm: '',
      setSearchTerm: jest.fn(),
      branding: 'light',
    };
    const { getByRole } = render(<Search {...props} />);

    const searchInput = getByRole('textbox', { name: /search/i });

    expect(searchInput.value).toEqual('');

    await userEvent.type(searchInput, 'hello');

    await waitFor(() => {
      expect(searchInput.value).toEqual('hello');
      expect(props.setSearchTerm).not.toHaveBeenCalledWith('hello');
    });
  });

  it('keeps native submission when InstantClick does not support the browser', () => {
    global.InstantClick.supported = false;
    const setSearchTerm = jest.fn();
    const { getByRole } = render(
      <Search searchTerm="fish" setSearchTerm={setSearchTerm} />,
    );
    fireEvent.change(getByRole('textbox', { name: /search/i }), {
      target: { value: 'ruby' },
    });

    const form = getByRole('search');
    expect(fireEvent.submit(form)).toBe(true);
    expect(new FormData(form).get('q')).toBe('ruby');
    expect(global.InstantClick.preload).not.toHaveBeenCalled();
    expect(global.InstantClick.display).not.toHaveBeenCalled();
    expect(setSearchTerm).not.toHaveBeenCalledWith('ruby');
  });

  it('keeps native submission when InstantClick is absent', () => {
    delete global.InstantClick;
    const setSearchTerm = jest.fn();
    const { getByRole } = render(
      <Search searchTerm="fish" setSearchTerm={setSearchTerm} />,
    );
    fireEvent.change(getByRole('textbox', { name: /search/i }), {
      target: { value: 'ruby' },
    });

    const form = getByRole('search');
    expect(fireEvent.submit(form)).toBe(true);
    expect(new FormData(form).get('q')).toBe('ruby');
    expect(setSearchTerm).not.toHaveBeenCalledWith('ruby');
  });

  it.each([true, false])(
    'preserves filters and sorting on a changed search when InstantClick support is %s',
    (supported) => {
      global.InstantClick.supported = supported;
      const originalLocation = window.location;
      const originalHref = originalLocation.href;
      window.history.replaceState(
        {},
        '',
        '/search?q=fish&filters=class_name%3AArticle%26tag_names%3Aruby%23rails&sort_by=published_at&sort_direction=desc',
      );
      const assign = jest.fn();
      delete window.location;
      window.location = {
        href: originalLocation.href,
        origin: originalLocation.origin,
        search: originalLocation.search,
        assign,
      };
      try {
        const setSearchTerm = jest.fn();
        const { getByRole } = render(
          <Search searchTerm="fish" setSearchTerm={setSearchTerm} />,
        );
        fireEvent.change(getByRole('textbox', { name: /search/i }), {
          target: { value: ' ruby ' },
        });

        expect(fireEvent.submit(getByRole('search'))).toBe(false);
        const expected = `${window.location.origin}/search?q=%20ruby%20&filters=class_name%3AArticle%26tag_names%3Aruby%23rails&sort_by=published_at&sort_direction=desc`;
        expect(assign).toHaveBeenCalledTimes(1);
        expect(assign).toHaveBeenCalledWith(expected);
        expect(global.InstantClick.preload).not.toHaveBeenCalled();
        expect(global.InstantClick.display).not.toHaveBeenCalled();
        expect(setSearchTerm).not.toHaveBeenCalledWith(' ruby ');
      } finally {
        window.location = originalLocation;
        window.history.replaceState({}, '', originalHref);
      }
    },
  );

  it('does not intercept submission when the term has not changed', () => {
    const setSearchTerm = jest.fn();
    const { getByRole } = render(
      <Search searchTerm="fish" setSearchTerm={setSearchTerm} />,
    );

    const form = getByRole('search');
    expect(fireEvent.submit(form)).toBe(true);
    expect(new FormData(form).get('q')).toBe('fish');
    expect(global.InstantClick.preload).not.toHaveBeenCalled();
    expect(global.InstantClick.display).not.toHaveBeenCalled();
  });

  it('should be listening for history state changes', async () => {
    jest.spyOn(window, 'addEventListener');

    const props = {
      searchTerm: '',
      setSearchTerm: jest.fn(),
      branding: 'default',
    };
    render(<Search {...props} />);

    expect(window.addEventListener).toHaveBeenNthCalledWith(
      1,
      'popstate',
      expect.any(Function),
    );
  });

  it('should stop listening for history state changes when the component is destroyed', async () => {
    jest.spyOn(window, 'removeEventListener');

    const props = {
      searchTerm: '',
      setSearchTerm: jest.fn(),
      branding: 'classic',
    };
    const { unmount } = render(<Search {...props} />);

    unmount();

    expect(window.removeEventListener).toHaveBeenNthCalledWith(
      1,
      'popstate',
      expect.any(Function),
    );
  });
});
