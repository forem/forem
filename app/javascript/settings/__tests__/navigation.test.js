import '@testing-library/jest-dom';
import { initializeSettingsNavigation } from '../navigation';

// Section links scroll their card to `scroll-padding-top` + the card's
// `scroll-margin-top` below the top of the viewport (issue #25454).
const SCROLL_PADDING_TOP = 56;
const SCROLL_MARGIN_TOP = 72;

function dom() {
  document.body.innerHTML = `
    <div class="settings-page">
      <nav class="settings-nav">
        <div class="settings-nav__controls">
          <select class="crayons-select" id="org-section-selector">
            <option value="#section-profile" selected>Profile</option>
            <option value="#section-social">Social</option>
          </select>
          <label class="settings-search" hidden><input id="settings-search"></label>
        </div>
        <div id="settings-results" hidden data-sections="{}">
          <p role="status" hidden>No results</p>
        </div>
        <div class="settings-nav__links">
          <a class="settings-nav__link" href="#section-profile" data-section="profile"><span>Profile</span></a>
          <a class="settings-nav__link" href="#section-social" data-section="social"><span>Social</span></a>
        </div>
      </nav>
      <main class="settings-content">
        <div class="crayons-card--content-rows" id="section-profile"><h2>Profile</h2></div>
        <div class="crayons-card--content-rows" id="section-social"><h2>Social</h2></div>
      </main>
    </div>`;
  document.documentElement.style.scrollPaddingTop = `${SCROLL_PADDING_TOP}px`;
  document.querySelectorAll('.crayons-card--content-rows').forEach((card) => {
    card.style.scrollMarginTop = `${SCROLL_MARGIN_TOP}px`;
  });
  // jsdom reports 0, which would make every section look like the page bottom.
  Object.defineProperty(document.documentElement, 'scrollHeight', {
    value: 5000,
    configurable: true,
  });
}

function place(card, top) {
  card.getBoundingClientRect = () => ({
    top,
    bottom: top + 100,
    left: 0,
    right: 0,
    width: 0,
    height: 100,
  });
}

function render(profileTop, socialTop) {
  dom();
  place(document.getElementById('section-profile'), profileTop);
  place(document.getElementById('section-social'), socialTop);
  initializeSettingsNavigation(
    document.querySelector('.settings-page'),
    new AbortController().signal,
  );
  return {
    profile: document.querySelector('[data-section="profile"]'),
    social: document.querySelector('[data-section="social"]'),
    select: document.getElementById('org-section-selector'),
  };
}

describe('settings navigation', () => {
  it('marks the clicked section current when its card lands below the header', () => {
    const { profile, social, select } = render(
      -400,
      SCROLL_PADDING_TOP + SCROLL_MARGIN_TOP,
    );

    expect(social).toHaveAttribute('aria-current', 'location');
    expect(profile).not.toHaveAttribute('aria-current');
    expect(select.value).toBe('#section-social');
  });

  it('keeps a section current once its card is scrolled above the header line', () => {
    const { profile, social } = render(-900, 24);

    expect(social).toHaveAttribute('aria-current', 'location');
    expect(profile).not.toHaveAttribute('aria-current');
  });

  it('marks the first section current at the top of the page', () => {
    const { profile, social } = render(80, 600);

    expect(profile).toHaveAttribute('aria-current', 'location');
    expect(social).not.toHaveAttribute('aria-current');
  });
});
