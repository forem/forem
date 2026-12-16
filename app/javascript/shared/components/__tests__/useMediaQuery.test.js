import { renderHook } from '@testing-library/preact-hooks';
import { act, cleanup } from '@testing-library/preact';
import { useMediaQuery } from '@components/useMediaQuery';

describe('useMediaQuery', () => {
  const originalMatchMedia = window.matchMedia;

  afterEach(() => {
    window.matchMedia = originalMatchMedia;
  });

  it('keeps the listener during parent renders and resubscribes when the query changes', () => {
    const phone = {
      matches: false,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    };
    const desktop = {
      matches: false,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    };
    window.matchMedia = jest.fn((query) =>
      query === '(max-width: 767px)' ? phone : desktop,
    );
    const { result, rerender, unmount } = renderHook(
      (query) => useMediaQuery(query),
      { initialProps: '(max-width: 767px)' },
    );

    rerender('(max-width: 767px)');
    expect(phone.removeListener).not.toHaveBeenCalled();
    const listener = phone.addListener.mock.calls[0][0];
    phone.matches = true;
    act(() => listener());
    expect(result.current).toBe(true);
    expect(phone.addListener).toHaveBeenCalledTimes(1);

    rerender('(min-width: 768px)');
    expect(phone.removeListener).toHaveBeenCalledWith(listener);
    expect(result.current).toBe(false);
    unmount();
    expect(desktop.removeListener).toHaveBeenCalledTimes(1);
  });

  it('should return false if the media query is not matched', () => {
    const addListener = jest.fn();
    const removeListener = jest.fn();

    global.window.matchMedia = jest.fn((query) => {
      return {
        matches: false,
        media: query,
        addListener,
        removeListener,
      };
    });

    const { result } = renderHook(() => useMediaQuery('some media query'));

    expect(addListener).toHaveBeenCalledTimes(1);
    expect(result.current).toEqual(false);

    cleanup();
    expect(removeListener).toHaveBeenCalledTimes(1);
  });

  it('should return true if the media query is matched', () => {
    const addListener = jest.fn();
    const removeListener = jest.fn();

    global.window.matchMedia = jest.fn((query) => {
      return {
        matches: true,
        media: query,
        addListener,
        removeListener,
      };
    });

    const { result } = renderHook(() => useMediaQuery('some media query'));

    expect(addListener).toHaveBeenCalledTimes(1);
    expect(result.current).toEqual(true);

    cleanup();
    expect(removeListener).toHaveBeenCalledTimes(1);
  });
});
