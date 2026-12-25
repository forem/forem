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

const controllers = [];

afterEach(() => {
  controllers.forEach((controller) => controller.abort());
  controllers.length = 0;
});

function render(profileTop, socialTop) {
  dom();
  place(document.getElementById('section-profile'), profileTop);
  place(document.getElementById('section-social'), socialTop);
  const controller = new AbortController();
  controllers.push(controller);
  initializeSettingsNavigation(
    document.querySelector('.settings-page'),
    controller.signal,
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

  it('uses the current offsets when they change after init', () => {
    // 80px from the top is past the initial 129px line, so Social is current.
    const { profile, social } = render(-400, 80);
    expect(social.getAttribute('aria-current')).toBe('location');

    // Zen mode hides the header and shrinks the offsets, moving the line to 17px.
    document.documentElement.style.scrollPaddingTop = '0px';
    document.querySelectorAll('.crayons-card--content-rows').forEach((card) => {
      card.style.scrollMarginTop = '16px';
    });
    window.dispatchEvent(new Event('scroll'));

    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(social.getAttribute('aria-current')).toBeNull();

    place(document.getElementById('section-social'), 16);
    window.dispatchEvent(new Event('scroll'));

    expect(social.getAttribute('aria-current')).toBe('location');
    expect(profile.getAttribute('aria-current')).toBeNull();
  });

  it('re-syncs when the page stylesheet finishes loading after mount', () => {
    dom();
    // settings_page.css is scoped to #page-content: on InstantClick navigations it has not
    // applied yet when the page mounts, so the cards have no scroll margin.
    const stylesheet = document.createElement('link');
    stylesheet.rel = 'stylesheet';
    document.querySelector('.settings-page').prepend(stylesheet);
    document.querySelectorAll('.crayons-card--content-rows').forEach((card) => {
      card.style.scrollMarginTop = '0px';
    });
    place(document.getElementById('section-profile'), -400);
    place(
      document.getElementById('section-social'),
      SCROLL_PADDING_TOP + SCROLL_MARGIN_TOP,
    );
    const controller = new AbortController();
    controllers.push(controller);
    initializeSettingsNavigation(
      document.querySelector('.settings-page'),
      controller.signal,
    );
    const profile = document.querySelector('[data-section="profile"]');
    const social = document.querySelector('[data-section="social"]');

    // Before the stylesheet applies, 128px is below the 57px line.
    expect(profile.getAttribute('aria-current')).toBe('location');

    // The stylesheet applies and its <link> fires load; no scroll event is needed.
    document.querySelectorAll('.crayons-card--content-rows').forEach((card) => {
      card.style.scrollMarginTop = `${SCROLL_MARGIN_TOP}px`;
    });
    stylesheet.dispatchEvent(new Event('load'));

    expect(social.getAttribute('aria-current')).toBe('location');
    expect(profile.getAttribute('aria-current')).toBeNull();
    expect(document.getElementById('org-section-selector').value).toBe(
      '#section-social',
    );
  });

  it('keeps a clicked section current when the page bottom prevents it reaching the line', () => {
    dom();
    Object.defineProperty(document.documentElement, 'scrollHeight', {
      value: 500,
      configurable: true,
    });
    place(document.getElementById('section-profile'), 300);
    place(document.getElementById('section-social'), 500);
    const controller = new AbortController();
    controllers.push(controller);
    initializeSettingsNavigation(
      document.querySelector('.settings-page'),
      controller.signal,
    );
    const profile = document.querySelector('[data-section="profile"]');
    const social = document.querySelector('[data-section="social"]');
    const select = document.getElementById('org-section-selector');

    // At the bottom of the page the last section is current while scrolling.
    expect(social.getAttribute('aria-current')).toBe('location');

    // Clicking an earlier section whose card can't reach the line keeps it current.
    profile.click();
    // Browsers update the URL and fire popstate for the fragment navigation before scrolling.
    window.location.hash = '#section-profile';
    window.dispatchEvent(new PopStateEvent('popstate'));
    window.dispatchEvent(new Event('scroll'));
    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(social.getAttribute('aria-current')).toBeNull();
    expect(select.value).toBe('#section-profile');

    // The next user-initiated scroll hands control back to the scroll position.
    window.dispatchEvent(new Event('wheel'));
    window.dispatchEvent(new Event('scroll'));
    expect(social.getAttribute('aria-current')).toBe('location');
    expect(profile.getAttribute('aria-current')).toBeNull();
  });

  it('ignores modified clicks that open another tab', () => {
    const { profile, social, select } = render(-400, 300);
    expect(profile.getAttribute('aria-current')).toBe('location');

    social.dispatchEvent(
      new MouseEvent('click', {
        bubbles: true,
        cancelable: true,
        ctrlKey: true,
      }),
    );
    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(social.getAttribute('aria-current')).toBeNull();
    expect(select.value).toBe('#section-profile');

    const canceled = new MouseEvent('click', {
      bubbles: true,
      cancelable: true,
    });
    canceled.preventDefault();
    social.dispatchEvent(canceled);
    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(social.getAttribute('aria-current')).toBeNull();
  });

  it('releases the clicked-section pin on history traversal', () => {
    dom();
    Object.defineProperty(document.documentElement, 'scrollHeight', {
      value: 500,
      configurable: true,
    });
    place(document.getElementById('section-profile'), 300);
    place(document.getElementById('section-social'), 500);
    const controller = new AbortController();
    controllers.push(controller);
    initializeSettingsNavigation(
      document.querySelector('.settings-page'),
      controller.signal,
    );
    const profile = document.querySelector('[data-section="profile"]');
    const social = document.querySelector('[data-section="social"]');
    const select = document.getElementById('org-section-selector');
    expect(social.getAttribute('aria-current')).toBe('location');

    profile.click();
    window.location.hash = '#section-profile';
    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(select.value).toBe('#section-profile');

    // Back to the previous entry restores its scroll position and updates the URL.
    window.location.hash = '#section-social';
    window.dispatchEvent(new PopStateEvent('popstate'));
    expect(social.getAttribute('aria-current')).toBe('location');
    expect(profile.getAttribute('aria-current')).toBeNull();
    expect(select.value).toBe('#section-social');
  });

  it('does not stay pinned away from the page bottom, e.g. after a scrollbar drag', () => {
    const { profile, social } = render(-400, 300);
    expect(profile.getAttribute('aria-current')).toBe('location');

    social.click();
    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(social.getAttribute('aria-current')).toBeNull();

    // Scroll down to Social, then back up without wheel/key/mousedown events.
    place(document.getElementById('section-social'), 128);
    window.dispatchEvent(new Event('scroll'));
    expect(social.getAttribute('aria-current')).toBe('location');

    place(document.getElementById('section-social'), 300);
    window.dispatchEvent(new Event('scroll'));
    expect(profile.getAttribute('aria-current')).toBe('location');
    expect(social.getAttribute('aria-current')).toBeNull();
  });

  it('does not resurrect an earlier clicked section when scrolling to the bottom without input events', () => {
    const { profile, social, select } = render(-400, 300);
    expect(profile.getAttribute('aria-current')).toBe('location');

    // Click Profile, then jump to the bottom like a native scrollbar drag that fires
    // no wheel/keydown/mousedown events.
    profile.click();
    Object.defineProperty(document.documentElement, 'scrollHeight', {
      value: 500,
      configurable: true,
    });
    place(document.getElementById('section-profile'), -400);
    place(document.getElementById('section-social'), 50);
    window.dispatchEvent(new Event('scroll'));

    expect(social.getAttribute('aria-current')).toBe('location');
    expect(profile.getAttribute('aria-current')).toBeNull();
    expect(select.value).toBe('#section-social');
  });
});
