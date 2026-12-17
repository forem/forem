import {
  initializeDashboardSort,
  selectNavigation,
} from '../initializeDashboardSort';

describe('initializeDashboardSort', () => {
  beforeEach(() => {
    window.InstantClick = { preload: jest.fn(), display: jest.fn() };
    document.body.innerHTML = `
      <select id="dashboard_sort"><option value="views-desc">Most Views</option></select>
      <select id="dashboard_author"><option value="/dashboard/organization/37">Team</option></select>
      <select id="mobile_nav_dashboard"><option value="/dashboard/hidden_tags">Hidden tags</option></select>
    `;
  });

  afterEach(() => {
    window.history.replaceState({}, '', '/');
    delete window.InstantClick;
    document.body.replaceChildren();
  });

  it('keeps the article scope, filters and exact search on sort while resetting pagination', () => {
    window.history.replaceState(
      {},
      '',
      '/dashboard/cleo?state=status&q=C%2B%2B&filter=archived&page=4&sort=created-desc&i=i',
    );
    initializeDashboardSort();
    document
      .getElementById('dashboard_sort')
      .dispatchEvent(new Event('change'));
    const path =
      '/dashboard/cleo?state=status&q=C%2B%2B&filter=archived&sort=views-desc';
    expect(window.InstantClick.preload).toHaveBeenCalledWith(path);
    expect(window.InstantClick.display).toHaveBeenCalledWith(path);
  });

  it.each([
    ['dashboard_author', '/dashboard/organization/37'],
    ['mobile_nav_dashboard', '/dashboard/hidden_tags'],
  ])('binds %s once and uses its original destination', (id, path) => {
    initializeDashboardSort();
    initializeDashboardSort();
    document.getElementById(id).dispatchEvent(new Event('change'));
    expect(window.InstantClick.preload).toHaveBeenCalledTimes(1);
    expect(window.InstantClick.display).toHaveBeenCalledTimes(1);
    expect(window.InstantClick.display).toHaveBeenCalledWith(path);
  });

  it.each([
    'https://example.org/',
    '//example.org/',
    '/\\example.org/',
    '/\t/example.org/',
    'relative',
    '/dashboard/..//example.org/',
  ])('ignores non-local or ambiguous options (%s)', (value) => {
    const select = document.getElementById('mobile_nav_dashboard');
    select.options[0].value = value;
    initializeDashboardSort();
    select.dispatchEvent(new Event('change'));
    expect(window.InstantClick.preload).not.toHaveBeenCalled();
    expect(window.InstantClick.display).not.toHaveBeenCalled();
  });

  it('keeps fallback navigation on the current origin when InstantClick is unavailable', () => {
    const { location } = window;
    const assign = jest.fn();
    delete window.InstantClick;
    delete window.location;
    window.location = { origin: location.origin, assign };
    try {
      initializeDashboardSort();
      const select = document.getElementById('dashboard_author');
      select.dispatchEvent(new Event('change'));
      expect(assign).toHaveBeenCalledWith(
        `${location.origin}/dashboard/organization/37`,
      );
      select.options[0].value = '/dashboard/author name/<posts>';
      select.dispatchEvent(new Event('change'));
      expect(assign).toHaveBeenLastCalledWith(
        `${location.origin}/dashboard/author%20name/%3Cposts%3E`,
      );
      select.options[0].value = '//example.org/';
      select.dispatchEvent(new Event('change'));
      expect(assign).toHaveBeenCalledTimes(2);
    } finally {
      window.location = location;
    }
  });

  it('preserves encoded listing slugs and encodes raw path characters', () => {
    document.body.innerHTML =
      '<select id="mobile_nav_listings"><option></option></select>';
    const select = document.getElementById('mobile_nav_listings');
    selectNavigation('mobile_nav_listings');
    select.options[0].value = '/listings/one%20two';
    select.dispatchEvent(new Event('change'));
    expect(window.InstantClick.display).toHaveBeenLastCalledWith(
      '/listings/one%20two',
    );
    select.options[0].value = '/listings/c#';
    select.dispatchEvent(new Event('change'));
    expect(window.InstantClick.display).toHaveBeenLastCalledWith(
      '/listings/c%23',
    );
  });

  it('still supports prefixed destinations for the shared listings selector', () => {
    document.body.innerHTML =
      '<select id="category"><option value="jobs">Jobs</option></select>';
    selectNavigation('category', '/listings/');
    document.getElementById('category').dispatchEvent(new Event('change'));
    expect(window.InstantClick.display).toHaveBeenCalledWith('/listings/jobs');
  });
});
