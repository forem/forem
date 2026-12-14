describe('admin/users/controls lazy filtersModal loader', () => {
  beforeEach(() => {
    jest.resetModules();
    document.head.innerHTML =
      '<meta name="admin-users-filters-modal-script" content="/assets/admin/users/filtersModal-abc123.js">';
    document.body.innerHTML =
      '<button type="button" class="js-open-filter-modal-btn">Filter</button>';
    delete window.Forem;
  });

  afterEach(() => {
    document.head.innerHTML = '';
    document.body.innerHTML = '';
    delete window.Forem;
  });

  it('does not load filtersModal until the filter button is clicked, then loads and opens it', async () => {
    const controls = require('../controls');
    controls.resetFiltersModalLoaderForTests();

    // Nothing injected on initial page load
    expect(
      document.querySelector('script[data-admin-users-filters-modal-bundle]'),
    ).toBeNull();

    const button = document.querySelector('.js-open-filter-modal-btn');
    button.click();

    const injectedScript = document.querySelector(
      'script[data-admin-users-filters-modal-bundle="true"]',
    );
    expect(injectedScript).not.toBeNull();
    expect(injectedScript.getAttribute('src')).toBe(
      '/assets/admin/users/filtersModal-abc123.js',
    );

    const openSpy = jest.fn();
    window.Forem = { openAdminUsersFiltersModal: openSpy };
    injectedScript.dispatchEvent(new Event('load'));

    await Promise.resolve();
    await Promise.resolve();

    expect(openSpy).toHaveBeenCalledTimes(1);

    // Subsequent clicks reuse the already-loaded handler without injecting another script
    button.click();
    await Promise.resolve();
    expect(openSpy).toHaveBeenCalledTimes(2);
    expect(
      document.querySelectorAll('script[data-admin-users-filters-modal-bundle]')
        .length,
    ).toBe(1);
  });

  it('removes a failed script element so a retry click can succeed', async () => {
    const controls = require('../controls');
    controls.resetFiltersModalLoaderForTests();

    const button = document.querySelector('.js-open-filter-modal-btn');
    button.click();

    const firstScript = document.querySelector(
      'script[data-admin-users-filters-modal-bundle="true"]',
    );
    firstScript.dispatchEvent(new Event('error'));

    await Promise.resolve();
    await Promise.resolve();

    expect(
      document.querySelector('script[data-admin-users-filters-modal-bundle]'),
    ).toBeNull();

    button.click();
    const retryScript = document.querySelector(
      'script[data-admin-users-filters-modal-bundle="true"]',
    );
    expect(retryScript).not.toBeNull();

    const openSpy = jest.fn();
    window.Forem = { openAdminUsersFiltersModal: openSpy };
    retryScript.dispatchEvent(new Event('load'));

    await Promise.resolve();
    await Promise.resolve();
    expect(openSpy).toHaveBeenCalledTimes(1);
  });
});
