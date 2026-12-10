import { initCharts, destroyCharts } from '../analytics/dashboard';

export function initDashboardArticle() {
  const article = document.getElementById('article');
  if (!article || !document.getElementById('week-button')) {
    destroyCharts();
    return;
  }

  const { articleId, organizationId } = article.dataset;
  initCharts({ articleId, organizationId });
}

if (window.InstantClick && !window._analyticsChangeRegistered) {
  window._analyticsChangeRegistered = true;
  window.InstantClick.on('change', () => {
    destroyCharts();
  });
}

initDashboardArticle();
