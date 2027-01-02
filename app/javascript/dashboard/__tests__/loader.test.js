import { createLoader } from '../loader';
import { mountDashboard } from '../mount';

describe('dashboard request lifetimes', () => {
  let page;
  let load;
  let request;
  let onError;
  let setLoading;

  beforeEach(() => {
    page = new AbortController();
    load = jest.fn();
    onError = jest.fn();
    setLoading = jest.fn();
    request = createLoader(page.signal, {
      load,
      onError,
      setLoading,
      timeout: 500,
    });
  });

  afterEach(() => {
    page.abort();
    jest.useRealTimers();
  });

  it('clears the loading state on success and does not report a late timeout', async () => {
    jest.useFakeTimers();
    await request('week');
    expect(load).toHaveBeenCalledWith(expect.any(AbortSignal), 'week');
    expect(setLoading.mock.calls).toEqual([[true], [false]]);
    jest.runAllTimers();
    expect(onError).not.toHaveBeenCalled();
  });

  it('a newer request supersedes earlier work without showing an error', async () => {
    let reject;
    load.mockReturnValueOnce(
      new Promise((_, fail) => {
        reject = fail;
      }),
    );
    const first = request('week');
    await request('month');
    expect(load.mock.calls[0][0].aborted).toBe(true);
    reject(new Error('week failed'));
    await first;
    expect(onError).not.toHaveBeenCalled();
    expect(setLoading).toHaveBeenLastCalledWith(false);
  });

  it('supports retries after a timeout even if a dependency never resolves', async () => {
    jest.useFakeTimers();
    load.mockReturnValueOnce(new Promise(() => {}));
    request();
    jest.advanceTimersByTime(500);
    expect(load.mock.calls[0][0].aborted).toBe(true);
    expect(onError).toHaveBeenCalledTimes(1);
    expect(setLoading).toHaveBeenLastCalledWith(false);
    await request();
    expect(load).toHaveBeenCalledTimes(2);
    expect(load.mock.calls[1][0].aborted).toBe(false);
  });

  it('cancels a request silently and permits another request', async () => {
    jest.useFakeTimers();
    let reject;
    load.mockReturnValueOnce(
      new Promise((_, fail) => {
        reject = fail;
      }),
    );
    const first = request();
    request.cancel();
    expect(load.mock.calls[0][0].aborted).toBe(true);
    expect(setLoading).toHaveBeenLastCalledWith(false);
    jest.runAllTimers();
    expect(onError).not.toHaveBeenCalled();
    reject(new Error('Request canceled'));
    await first;
    expect(onError).not.toHaveBeenCalled();
    await request();
    expect(load.mock.calls[1][0].aborted).toBe(false);
    expect(setLoading).toHaveBeenLastCalledWith(false);
  });

  it('cancels on navigation and ignores retries from a detached page', async () => {
    jest.useFakeTimers();
    load.mockReturnValueOnce(new Promise(() => {}));
    request();
    page.abort();
    await request();
    jest.runAllTimers();
    expect(onError).not.toHaveBeenCalled();
    expect(load).toHaveBeenCalledTimes(1);
    expect(load.mock.calls[0][0].aborted).toBe(true);
  });
});

describe('dashboard page mounts', () => {
  it('guards logged-out and unrelated pages, deduplicates packs and handles InstantClick restore', () => {
    const events = {};
    window.InstantClick = {
      on: jest.fn((name, callback) => {
        events[name] = callback;
      }),
    };
    const start = jest.fn();
    const root = document.createElement('main');
    root.className = 'dashboard';
    document.body.appendChild(root);
    document.body.dataset.userStatus = 'logged-out';
    mountDashboard('main.dashboard', start);
    expect(start).not.toHaveBeenCalled();
    document.body.dataset.userStatus = 'logged-in';
    events.change();
    mountDashboard('main.dashboard', start);
    events.change();
    expect(start).toHaveBeenCalledTimes(1);
    expect(window.InstantClick.on).toHaveBeenCalledTimes(2);
    const signal = start.mock.calls[0][1];
    root.remove();
    events.change();
    expect(signal.aborted).toBe(true);
    document.body.appendChild(root);
    events.restore();
    expect(start).toHaveBeenCalledTimes(2);
    expect(start.mock.calls[1][1].aborted).toBe(false);
    window.dispatchEvent(new Event('pagehide'));
    expect(start.mock.calls[1][1].aborted).toBe(true);
    root.remove();
    delete window.InstantClick;
  });
});
