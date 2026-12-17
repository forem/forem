import { dashboardNumber } from './numbers';

// The totals are for the whole account. The bars show the relative distribution
// of published posts on this page, in list order, using only numbers visible in the rows.
export function initializeMetricBars(root) {
  root.querySelectorAll('[data-metric]').forEach((card) => {
    const { metric } = card.dataset;
    const stats = Array.from(
      root.querySelectorAll(
        `.dashboard-story:not(.hidden) [data-stat="${metric}"]:not([data-value=""])`,
      ),
    );
    const max = Math.max(...stats.map((stat) => Number(stat.dataset.value)));
    if (stats.length < 2 || max <= 0) return;

    const bars = card.querySelector('.dashboard-metric__bars');
    if (!bars) return;
    stats.forEach((stat) => {
      const story = stat.closest('.dashboard-story');
      const percent = (Number(stat.dataset.value) / max) * 100;
      const bar = document.createElement('span');
      bar.style.height = `${percent}%`;
      bar.title = `${story.querySelector('h3').textContent.trim()} · ${dashboardNumber(Number(stat.dataset.value))}`;
      bars.appendChild(bar);
      story.addEventListener('pointerenter', () =>
        bar.classList.add('is-active'),
      );
      story.addEventListener('pointerleave', () =>
        bar.classList.remove('is-active'),
      );
    });
  });
}
