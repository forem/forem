import { initializeMetricBars } from '../bars';

function card(key, href = '/dashboard/analytics') {
  return `<a href="${href}" data-metric="${key}">
    <span class="dashboard-metric__bars"></span>
  </a>`;
}

function story(title, views, reactions, className = '') {
  return `<div class="dashboard-story ${className}">
    <h3>${title}</h3>
    <span data-stat="views" data-value="${views}"><span>${views || '&lt; 25'}</span></span>
    <span data-stat="reactions" data-value="${reactions}"><span>${reactions}</span></span>
  </div>`;
}

describe('dashboard metric bars', () => {
  let root;
  let views;
  let reactions;

  beforeEach(() => {
    root = document.createElement('main');
    root.innerHTML = `
      ${card('views')}${card('reactions')}
      ${story('First', 50, 0)}
      ${story('Low', '', 5)}
      ${story('Archived', 800, 13, 'hidden')}
      ${story('Last', 200, 1)}
      <div class="dashboard-story"><h3>Draft</h3></div>
    `;
    views = root.querySelector('[data-metric="views"]');
    reactions = root.querySelector('[data-metric="reactions"]');
  });

  it('scales only visible values, preserves row order, and keeps cards as analytics links', () => {
    initializeMetricBars(root);
    const bars = views.querySelectorAll('.dashboard-metric__bars span');
    expect(Array.from(bars, (bar) => bar.style.height)).toEqual([
      '25%',
      '100%',
    ]);
    expect(bars[0].title).toBe('First · 50');
    expect(views.getAttribute('href')).toBe('/dashboard/analytics');
    expect(views.hasAttribute('aria-pressed')).toBe(false);

    const first = root.querySelector('.dashboard-story');
    first.dispatchEvent(new Event('pointerenter'));
    expect(bars[0].classList.contains('is-active')).toBe(true);
    first.dispatchEvent(new Event('pointerleave'));
    expect(bars[0].classList.contains('is-active')).toBe(false);
  });

  it('skips bars with only one reported value or all zeroes while keeping links intact', () => {
    root.querySelector('[data-value="200"]').dataset.value = '';
    root.querySelectorAll('[data-stat="reactions"]').forEach((node) => {
      node.dataset.value = '0';
    });
    initializeMetricBars(root);
    expect(views.getAttribute('href')).toBe('/dashboard/analytics');
    expect(reactions.getAttribute('href')).toBe('/dashboard/analytics');
    expect(root.querySelector('.dashboard-metric__bars span')).toBeNull();
  });
});
