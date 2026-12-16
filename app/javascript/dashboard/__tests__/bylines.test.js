import '@testing-library/jest-dom';
import '../../packs/dashboards/convertCoauthorIdsToUsernameInputs';

function menu(id) {
  return `<div class="js-ellipsis-menu">
    <button type="button" aria-expanded="false">More</button>
    <form class="dashboard-byline">
      <select name="article[user_id]"><option value="1">Author</option></select>
      <div>
        <input type="hidden" id="co-authors-${id}" class="article_org_co_author_ids_list"
               data-fetch-users="/team/members.json" data-label="Add co-authors">
      </div>
      <span data-coauthors-loading>Loading</span>
      <div data-coauthors-error hidden><button type="button" data-coauthors-retry>Retry</button></div>
      <button type="submit" disabled>Save</button>
    </form>
  </div>`;
}

const members = {
  ok: true,
  json: async () => [{ name: 'Author', id: 1, username: 'author' }],
};
const flushRequests = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('organization bylines', () => {
  const originalFetch = window.fetch;
  let triggers;
  let submit;
  beforeEach(() => {
    window.fetch = jest.fn().mockResolvedValue(members);
    document.body.dataset.userStatus = 'logged-in';
    document.body.innerHTML = `<section class="dashboard-posts">
      <template id="dashboard-authors"></template>
      ${menu(1)}${menu(2)}
    </section>`;
    triggers = document.querySelectorAll('.js-ellipsis-menu > button');
    submit = document.querySelectorAll('button[type=submit]');
  });

  afterEach(() => {
    window.dispatchEvent(new Event('pagehide'));
    document.body.replaceChildren();
    delete document.body.dataset.userStatus;
    window.fetch = originalFetch;
  });

  it('shares one roster across menus, fetching only when needed', async () => {
    window.dispatchEvent(new Event('pageshow'));
    expect(window.fetch).not.toHaveBeenCalled();
    triggers[0].click();
    triggers[0].click();
    triggers[1].click();
    expect(submit[0]).toBeDisabled();
    expect(window.fetch).toHaveBeenCalledTimes(1);
    await flushRequests();
    expect(submit[0]).toBeEnabled();
    expect(submit[1]).toBeEnabled();
    triggers[0].click();
    expect(
      document.querySelectorAll('[placeholder="Add co-authors..."]'),
    ).toHaveLength(2);
    expect(window.fetch).toHaveBeenCalledTimes(1);
  });

  it('recovers an already open menu after a failed request without saving stale authors', async () => {
    window.fetch.mockResolvedValueOnce({ ok: false });
    triggers[0].setAttribute('aria-expanded', 'true');
    window.dispatchEvent(new Event('pageshow'));
    await flushRequests();
    expect(submit[0]).toBeDisabled();
    const error = document.querySelector('[data-coauthors-error]');
    expect(error).toBeVisible();
    error.querySelector('button').click();
    expect(error).not.toBeVisible();
    expect(submit[0]).toBeDisabled();
    await flushRequests();
    expect(submit[0]).toBeEnabled();
    expect(submit[1]).toBeDisabled();
    expect(window.fetch).toHaveBeenCalledTimes(2);
  });

  it('ignores late results from a previous page and reloads on restore', async () => {
    window.dispatchEvent(new Event('pageshow'));
    triggers[0].click();
    window.dispatchEvent(new Event('pagehide'));
    await flushRequests();
    expect(window.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    expect(submit[0]).toBeDisabled();
    expect(document.querySelector('[data-coauthors-error]')).not.toBeVisible();
    window.dispatchEvent(new Event('pageshow'));
    triggers[0].click();
    await flushRequests();
    expect(submit[0]).toBeEnabled();
    expect(window.fetch).toHaveBeenCalledTimes(2);
  });
});
