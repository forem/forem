function navigate(url) {
  if (window.InstantClick?.display) {
    window.InstantClick.preload(url);
    window.InstantClick.display(url);
  } else {
    window.location.assign(url);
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
