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

  it('still supports prefixed destinations for the shared listings selector', () => {
    document.body.innerHTML =
      '<select id="category"><option value="jobs">Jobs</option></select>';
    selectNavigation('category', '/listings/');
    document.getElementById('category').dispatchEvent(new Event('change'));
    expect(window.InstantClick.display).toHaveBeenCalledWith('/listings/jobs');
  });
});
