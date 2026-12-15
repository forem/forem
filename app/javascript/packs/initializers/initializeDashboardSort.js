function navigate(destination) {
  const path = destination.pathname + destination.search;
  if (path.startsWith('//')) return;
  if (window.InstantClick?.display) {
    window.InstantClick.preload(path);
    window.InstantClick.display(path);
  } else {
    window.location.assign(destination.href);
  }
}

function selectNavigation(select, urlPrefix = '') {
  const trigger = document.getElementById(select);
  if (!trigger || trigger.dataset.bound) return;
  trigger.dataset.bound = 'true';
  trigger.addEventListener('change', () => {
    const path = urlPrefix + trigger.value;
    if (!path.startsWith('/') || /[\\\t\r\n]/.test(path)) return;

    // Both the dashboard and listings options are paths. Only set the path
    // on a URL rooted at this site, leaving the browser to encode it.
    const destination = new URL(window.location.origin);
    destination.pathname = path;
    navigate(destination);
  });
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
      url.hash = '';
      navigate(url);
    });
  }
  selectNavigation('dashboard_author');
  selectNavigation('mobile_nav_dashboard');
}

export { selectNavigation, initializeDashboardSort };
