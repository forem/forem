const SPONSORED_TYPES = ['external', 'partner'];

export function isSponsoredBillboard(ad) {
  return SPONSORED_TYPES.includes(ad.dataset.typeOf);
}

const INITIAL_FILL_TIMEOUT = 2500;
let cleanupSidebar;

function canStillFill(ad) {
  return (
    !ad.matches('.hidden, [data-placement-hidden="true"]') &&
    getComputedStyle(ad).display !== 'none'
  );
}

function rememberDisclosureChoice(event) {
  const summary = event.target.closest(
    'details[data-related-organization] > summary',
  );
  if (summary) summary.parentElement.dataset.readerToggled = 'true';
}

export function prioritizeSidebarSponsors() {
  cleanupSidebar?.();
  const primary = document.getElementById('article-show-primary-sticky-nav');
  const sidebar = primary?.parentElement;
  const group = sidebar?.querySelector(':scope > .js-bb-shuffle-group');
  const related = sidebar?.querySelector('.sidebar-bb--related');
  if (!group || !related || !window.ResizeObserver) return;
  if (!getComputedStyle(group).getPropertyValue('--supports-related-card')) {
    return;
  }

  related.addEventListener('click', rememberDisclosureChoice);
  const slots = [...group.children].filter((slot) => slot !== related);
  const pending = new Set(slots);
  let initial = true;
  let timeout;

  function positionCard() {
    if (!related.isConnected) return;
    const details = related.querySelector('details[data-related-organization]');
    if (!details) return;

    const sponsors = slots
      .map((slot) => slot.querySelector('[data-display-unit]'))
      .filter((ad) => ad && isSponsoredBillboard(ad));
    const afterAds = sponsors.some((ad) => ad.offsetHeight > 0);
    if (initial && !afterAds && (pending.size || sponsors.some(canStillFill))) {
      related.hidden = true;
      timeout ??= setTimeout(() => {
        initial = false;
        positionCard();
      }, INITIAL_FILL_TIMEOUT);
      return;
    }

    clearTimeout(timeout);
    initial = false;
    related.hidden = false;
    const parent = afterAds ? group : primary;
    if (related.parentElement === parent) return;

    const focused = related.contains(document.activeElement)
      ? document.activeElement
      : null;
    if (!details.dataset.readerToggled) {
      const needsBody = focused && !focused.closest('summary, .follow-action-button');
      details.open = !afterAds || Boolean(needsBody);
    }

    const before = afterAds
      ? null
      : primary.firstElementChild?.nextElementSibling ?? null;
    if (parent.moveBefore) {
      parent.moveBefore(related, before);
    } else {
      parent.insertBefore(related, before);
      focused?.focus({ preventScroll: true });
    }
  }

  const sidebarObserver = new ResizeObserver(positionCard);
  slots.forEach((slot) => sidebarObserver.observe(slot));
  cleanupSidebar = () => {
    clearTimeout(timeout);
    sidebarObserver.disconnect();
    related.removeEventListener('click', rememberDisclosureChoice);
    window.removeEventListener('beforeunload', cleanupSidebar);
    cleanupSidebar = null;
  };
  window.addEventListener('beforeunload', cleanupSidebar);

  return (element) => {
    if (pending.delete(element) || element === related) positionCard();
  };
}
