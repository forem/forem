import fs from 'fs';
import path from 'path';

function loadFetchBaseData() {
  const source = fs.readFileSync(
    path.resolve(
      __dirname,
      '../../../assets/javascripts/initializers/initializeBodyData.js',
    ),
    'utf8',
  );
  // eslint-disable-next-line no-new-func
  return new Function(`${source}\nreturn fetchBaseData;`)();
}

describe('fetchBaseData', () => {
  let originalFetch;
  let consoleErrorSpy;

  beforeEach(() => {
    originalFetch = global.fetch;
    consoleErrorSpy = jest.spyOn(console, 'error').mockImplementation(() => {});
    document.head.innerHTML = '';
    document.body.innerHTML = '';
    delete document.body.dataset.loaded;
    delete document.body.dataset.user;
    delete document.body.dataset.creator;
    global.checkUserLoggedIn = jest.fn(() => false);
    global.browserStoreCache = jest.fn();
    global.applyColorMode = jest.fn();
    global.watchColorModeChanges = jest.fn();
  });

  afterEach(() => {
    global.fetch = originalFetch;
    consoleErrorSpy.mockRestore();
    delete global.checkUserLoggedIn;
    delete global.browserStoreCache;
    delete global.applyColorMode;
    delete global.watchColorModeChanges;
  });

  it('logs an actionable error and resolves cleanly on non-OK HTTP responses', async () => {
    global.fetch = jest.fn().mockResolvedValue({
      ok: false,
      status: 503,
      statusText: 'Service Unavailable',
    });

    const fetchBaseData = loadFetchBaseData();
    await expect(fetchBaseData()).resolves.toBeUndefined();

    expect(consoleErrorSpy).toHaveBeenCalledWith(
      'Error fetching base data:',
      expect.objectContaining({
        message: 'Failed to fetch /async_info/base_data (503 Service Unavailable)',
      }),
    );
    expect(document.body.dataset.loaded).toBeUndefined();
  });

  it('logs and resolves cleanly on network rejections', async () => {
    const networkError = new TypeError('Failed to fetch');
    global.fetch = jest.fn().mockRejectedValue(networkError);

    const fetchBaseData = loadFetchBaseData();
    await expect(fetchBaseData()).resolves.toBeUndefined();

    expect(consoleErrorSpy).toHaveBeenCalledWith(
      'Error fetching base data:',
      networkError,
    );
    expect(document.body.dataset.loaded).toBeUndefined();
  });

  it('populates CSRF metadata and marks body loaded on a valid response', async () => {
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      json: jest.fn().mockResolvedValue({
        token: 'csrf-token-value',
        param: 'authenticity_token',
      }),
    });

    const fetchBaseData = loadFetchBaseData();
    await fetchBaseData();

    expect(
      document.querySelector("meta[name='csrf-token']").content,
    ).toBe('csrf-token-value');
    expect(
      document.querySelector("meta[name='csrf-param']").content,
    ).toBe('authenticity_token');
    expect(document.body.dataset.loaded).toBe('true');
  });

  it('does not swallow errors thrown inside the hydration handler', async () => {
    global.checkUserLoggedIn = jest.fn(() => true);
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      json: jest.fn().mockResolvedValue({
        token: 'csrf-token-value',
        param: 'authenticity_token',
        user: '{not valid json',
      }),
    });

    const fetchBaseData = loadFetchBaseData();
    await expect(fetchBaseData()).rejects.toThrow(SyntaxError);
    expect(consoleErrorSpy).not.toHaveBeenCalled();
  });
});
