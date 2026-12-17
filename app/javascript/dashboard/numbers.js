export function dashboardNumber(value, compactAt = Infinity) {
  // Forem sets the translated page locale on the body, even when the
  // document's language is the site default.
  const locale =
    document.body?.dataset.locale || document.documentElement.lang || undefined;
  if (Math.abs(value) < compactAt) return value.toLocaleString(locale);
  return value.toLocaleString(locale, {
    notation: 'compact',
    maximumSignificantDigits: 3,
  });
}

// Keep an exact, localized equivalent of compact counts for assistive
// technology and for anyone hovering over an abbreviated value.
export function setDashboardText(node, visible, exact) {
  if (visible === exact) {
    node.removeAttribute('title');
    node.textContent = exact;
    return;
  }

  const short = document.createElement('span');
  short.setAttribute('aria-hidden', 'true');
  short.textContent = visible;
  const full = document.createElement('span');
  full.className = 'screen-reader-only';
  full.textContent = exact;
  node.title = exact;
  node.replaceChildren(short, full);
}

export function setDashboardNumber(node, value, compactAt = 100_000_000) {
  const visible = dashboardNumber(value, compactAt);
  setDashboardText(node, visible, dashboardNumber(value));
  node.style.setProperty('--digits', visible.length);
}
