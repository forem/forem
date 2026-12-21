import { getCSRFToken } from '@utilities/http/csrfToken';

describe('getCSRFToken', () => {
  let originalHoneybadger;

  beforeEach(() => {
    document.head.innerHTML = '';
    originalHoneybadger = global.Honeybadger;
    global.Honeybadger = { notify: jest.fn() };
    localStorage.clear();
  });

  afterEach(() => {
    jest.useRealTimers();
    global.Honeybadger = originalHoneybadger;
    localStorage.clear();
  });

  it('resolves immediately when the CSRF meta tag is already present', async () => {
    jest.useFakeTimers();
    document.head.innerHTML =
      '<meta name="csrf-token" content="this-is-a-csrf-token">';

    const data = await getCSRFToken();
    expect(data).toBe('this-is-a-csrf-token');
    expect(jest.getTimerCount()).toBe(0);
  });

  it('polls until the CSRF meta tag appears', async () => {
    jest.useFakeTimers();

    const promise = getCSRFToken();
    jest.advanceTimersByTime(250);

    document.head.innerHTML =
      '<meta name="csrf-token" content="delayed-csrf-token">';
    jest.advanceTimersByTime(250);

    await expect(promise).resolves.toBe('delayed-csrf-token');
  });

  it('rejects on timeout and notifies without including localStorage user data', async () => {
    jest.useFakeTimers();
    localStorage.setItem(
      'current_user',
      JSON.stringify({ id: 42, blocked_user_ids: [99] }),
    );

    const promise = getCSRFToken();
    jest.advanceTimersByTime(30 * 250);

    await expect(promise).rejects.toThrow(
      'Could not locate CSRF meta tag on the page.',
    );
    expect(global.Honeybadger.notify).toHaveBeenCalledWith(
      'Could not locate CSRF metatag',
    );
  });
});
