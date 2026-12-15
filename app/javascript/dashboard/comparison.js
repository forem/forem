import { dashboardNumber } from './numbers';

// The totals are for the whole account. The bars compare published posts
// on this page, in list order, using only numbers visible in the rows.
export function initializeComparison(root) {
  const cards = root.querySelectorAll('[data-metric]');
  const note = root.querySelector('[data-dashboard-comparison]');

  cards.forEach((card) => {
    const { metric, activeLabel } = card.dataset;
    const stats = Array.from(
      root.querySelectorAll(
        `.dashboard-story:not(.hidden) [data-stat="${metric}"]:not([data-value=""])`,
      ),
    );
    const max = Math.max(...stats.map((stat) => Number(stat.dataset.value)));
    if (stats.length < 2 || max <= 0) return;

    const bars = card.querySelector('.dashboard-metric__bars');
    stats.forEach((stat) => {
      const story = stat.closest('.dashboard-story');
      const percent = (Number(stat.dataset.value) / max) * 100;
      const bar = document.createElement('span');
      bar.style.height = `${percent}%`;
      bar.title = `${story.querySelector('h3').textContent.trim()} · ${dashboardNumber(Number(stat.dataset.value))}`;
      bars.appendChild(bar);
      stat.style.setProperty('--share', `${percent}%`);
      story.addEventListener('pointerenter', () =>
        bar.classList.add('is-active'),
      );
      story.addEventListener('pointerleave', () =>
        bar.classList.remove('is-active'),
      );
    });

    card.disabled = false;
    const description = card.querySelector(`#compare-${metric}`);
    card.title = description.textContent;
    card.setAttribute('aria-describedby', description.id);
    card.setAttribute('aria-pressed', 'false');
    card.addEventListener('click', () => {
      const active = root.dataset.compare !== metric;
      root.dataset.compare = active ? metric : '';
      cards.forEach((item) => {
        if (!item.disabled)
          item.setAttribute('aria-pressed', active && item === card);
      });
      note.hidden = !active;
      note.textContent = active ? activeLabel : '';
    });
  });
}
