const SPONSORED_TYPES = ['external', 'partner'];

export function isSponsoredBillboard(ad) {
  return SPONSORED_TYPES.includes(ad.dataset.typeOf);
}

let sidebarObserver;

function rememberDisclosureChoice(event) {
  const summary = event.target.closest(
    'details[data-related-organization] > summary',
  );
  if (summary) summary.parentElement.dataset.readerToggled = 'true';
}

export function prioritizeSidebarSponsors() {
  sidebarObserver?.disconnect();
  sidebarObserver = null;
  const primary = document.getElementById('article-show-primary-sticky-nav');
  const sidebar = primary?.parentElement;
  const group = sidebar?.querySelector(':scope > .js-bb-shuffle-group');
  const related = sidebar?.querySelector('.sidebar-bb--related');
  if (!group || !related || !window.ResizeObserver) return;

  related.addEventListener('click', rememberDisclosureChoice);
  const slots = [...group.children].filter((slot) => slot !== related);
  sidebarObserver = new ResizeObserver(() => {
    if (!related.isConnected) return;

    const hasSponsor = slots.some((slot) => {
      const ad = slot.querySelector('[data-display-unit]');
      return ad && isSponsoredBillboard(ad) && ad.offsetHeight > 0;
    });
    const details = related.querySelector('details[data-related-organization]');
    const afterAds = hasSponsor && details;
    const parent = afterAds ? group : primary;
    if (related.parentElement === parent) return;

    const focused = related.contains(document.activeElement)
      ? document.activeElement
      : null;
    if (details && !details.dataset.readerToggled) {
      details.open =
        !afterAds || Boolean(focused && !focused.closest('summary'));
    }

    const before = afterAds
      ? null
      : primary.firstElementChild.nextElementSibling;
    if (parent.moveBefore) {
      parent.moveBefore(related, before);
    } else {
      parent.insertBefore(related, before);
      focused?.focus({ preventScroll: true });
    }
  });
  slots.forEach((slot) => sidebarObserver.observe(slot));
  sidebarObserver.observe(related);
}
