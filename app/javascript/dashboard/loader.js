// Each region owns its loading and error UI. A newer selection supersedes
// the previous request. Navigation cancels silently, while a timeout gives
// the user an explicit retry, even if a script or renderer never resolves.
export function createLoader(
  lifetime,
  { load, setLoading, onError, timeout = 15000 },
) {
  let current;
  lifetime.addEventListener('abort', () => current?.abort(), { once: true });

  const run = async (...args) => {
    if (lifetime.aborted) return;
    current?.abort();
    const request = new AbortController();
    current = request;
    const { signal } = request;

    function fail() {
      if (signal.aborted) return;
      request.abort();
      onError();
    }

    const timer = setTimeout(fail, timeout);
    function finish() {
      clearTimeout(timer);
      setLoading(false);
    }

    signal.addEventListener('abort', finish, { once: true });
    setLoading(true);
    try {
      await load(signal, ...args);
    } catch {
      fail();
    } finally {
      if (!signal.aborted) {
        signal.removeEventListener('abort', finish);
        finish();
      }
    }
  };
  run.cancel = () => current?.abort();
  return run;
}
