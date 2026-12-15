import { initializeComparison } from '../comparison';

function card(key) {
  return `<button data-metric="${key}" data-active-label="Comparing ${key}" disabled>
    <span id="compare-${key}" hidden>Compare ${key}</span>
    <span class="dashboard-metric__bars"></span>
  </button>`;
}

function story(title, views, reactions, className = '') {
  return `<div class="dashboard-story ${className}">
    <h3>${title}</h3>
    <span data-stat="views" data-value="${views}"><span>${views || '&lt; 25'}</span></span>
    <span data-stat="reactions" data-value="${reactions}"><span>${reactions}</span></span>
  </div>`;
}

describe('post comparisons', () => {
  let root;
  let views;
  let reactions;

  beforeEach(() => {
    root = document.createElement('main');
    root.innerHTML = `
      ${card('views')}${card('reactions')}
      <p data-dashboard-comparison hidden></p>
      ${story('First', 50, 0)}
      ${story('Low', '', 5)}
      ${story('Archived', 800, 13, 'hidden')}
      ${story('Last', 200, 1)}
      <div class="dashboard-story"><h3>Draft</h3></div>
    `;
    views = root.querySelector('[data-metric="views"]');
    reactions = root.querySelector('[data-metric="reactions"]');
  });

  it('scales only visible values and preserves the order of eligible rows', () => {
    initializeComparison(root);
    const bars = views.querySelectorAll('.dashboard-metric__bars span');
    expect(Array.from(bars, (bar) => bar.style.height)).toEqual([
      '25%',
      '100%',
    ]);
    expect(bars[0].title).toBe('First · 50');
    expect(
      root.querySelector('[data-value=""]').style.getPropertyValue('--share'),
    ).toBe('');
    const first = root.querySelector('.dashboard-story');
    first.dispatchEvent(new Event('pointerenter'));
    expect(bars[0].classList.contains('is-active')).toBe(true);
    first.dispatchEvent(new Event('pointerleave'));
    expect(bars[0].classList.contains('is-active')).toBe(false);
  });

  it('announces one selection at a time, with a second press to clear', () => {
    initializeComparison(root);
    const note = root.querySelector('[data-dashboard-comparison]');
    views.click();
    expect(views.getAttribute('aria-pressed')).toBe('true');
    expect(root.dataset.compare).toBe('views');
    reactions.click();
    expect(views.getAttribute('aria-pressed')).toBe('false');
    expect(note.textContent).toBe('Comparing reactions');
    expect(note.hidden).toBe(false);
    reactions.click();
    expect(reactions.getAttribute('aria-pressed')).toBe('false');
    expect(note.hidden).toBe(true);
    expect(root.dataset.compare).toBe('');
  });

  it('disables comparisons with only one reported value or all zeroes', () => {
    root.querySelector('[data-value="200"]').dataset.value = '';
    root.querySelectorAll('[data-stat="reactions"]').forEach((node) => {
      node.dataset.value = '0';
    });
    initializeComparison(root);
    expect(views.disabled).toBe(true);
    expect(reactions.disabled).toBe(true);
    expect(root.querySelector('.dashboard-metric__bars span')).toBeNull();
  });
});
