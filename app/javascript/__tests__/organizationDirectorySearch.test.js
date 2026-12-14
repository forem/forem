describe('organization directory type-ahead', () => {
  const originalFetch = window.fetch;

  afterEach(() => {
    document.body.replaceChildren();
    window.fetch = originalFetch;
    jest.restoreAllMocks();
    jest.useRealTimers();
  });

  it('debounces input, discards stale responses, and preserves focus and filters', async () => {
    jest.useFakeTimers();
    document.body.innerHTML = `<main><form action="/orgs">
      <input type="hidden" name="status" value="verified">
      <input type="hidden" name="category" value="devops_platform">
      <org-directory-search><input type="search" name="q"></org-directory-search>
      </form><div data-directory-results>Original</div></main>`;
    require('../../assets/javascripts/organization_directory');
    const input = document.querySelector('[name=q]');
    const results = document.querySelector('[data-directory-results]');
    const replace = jest.spyOn(history, 'replaceState');
    const pending = [];
    window.fetch = jest.fn(() => new Promise(resolve => pending.push(resolve)));
    function type(value) {
      input.value = value;
      input.dispatchEvent(new Event('input', { bubbles: true }));
    }
    async function respond(index, content) {
      pending[index]({ ok: true, text: async () => `<div data-directory-results>${content}</div>` });
      await Promise.resolve();
      await Promise.resolve();
    }

    input.focus();
    type('a');
    jest.advanceTimersByTime(200);
    type('ab');
    jest.advanceTimersByTime(279);
    expect(window.fetch).toHaveBeenCalledTimes(0);
    jest.advanceTimersByTime(1);
    expect(window.fetch).toHaveBeenCalledTimes(1);
    const signal = window.fetch.mock.calls[0][1].signal;
    type('abc');
    expect(signal.aborted).toBe(true);
    input.setSelectionRange(1, 1);
    jest.advanceTimersByTime(280);
    await respond(1, 'New');
    await respond(0, 'Stale');
    expect(results.textContent).toBe('New');
    expect(document.activeElement).toBe(input);
    expect(input.selectionStart).toBe(1);
    const url = window.fetch.mock.calls[1][0];
    expect(url.pathname).toBe('/orgs');
    expect(Object.fromEntries(url.searchParams)).toEqual({
      q: 'abc', status: 'verified', category: 'devops_platform',
    });
    expect(replace).toHaveBeenCalledTimes(1);
    expect(replace).toHaveBeenCalledWith(null, '', url);
    type('');
    jest.advanceTimersByTime(280);
    expect(window.fetch.mock.calls[2][0].searchParams.has('q')).toBe(false);
  });
});
