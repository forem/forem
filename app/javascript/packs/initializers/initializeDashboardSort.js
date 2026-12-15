function navigate(path) {
  // All options here and in the shared listings selector are site paths.
  // Reject network paths and characters a URL parser can turn into one.
  if (!path.startsWith('/') || path.startsWith('//') || /[\\\t\r\n]/.test(path))
    return;

  if (window.InstantClick?.display) {
    window.InstantClick.preload(path);
    window.InstantClick.display(path);
  } else {
    window.location.assign(window.location.origin + path);
  }
}

function selectNavigation(select, urlPrefix = '') {
  const trigger = document.getElementById(select);
  if (!trigger || trigger.dataset.bound) return;
  trigger.dataset.bound = 'true';
  trigger.addEventListener('change', () => navigate(urlPrefix + trigger.value));
}

function initializeDashboardSort() {
  const sort = document.getElementById('dashboard_sort');
  if (sort && !sort.dataset.bound) {
    sort.dataset.bound = 'true';
    sort.addEventListener('change', () => {
      const url = new URL(window.location.href);
      url.searchParams.set('sort', sort.value);
      url.searchParams.delete('page');
      url.searchParams.delete('i');
      navigate(url.pathname + url.search);
    });
  }
  selectNavigation('dashboard_author');
  selectNavigation('mobile_nav_dashboard');
}

export { selectNavigation, initializeDashboardSort };
