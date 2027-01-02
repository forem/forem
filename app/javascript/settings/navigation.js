import { listenUntilAbort } from '../dashboard/mount';

function normalize(text) {
  return text
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .trim();
}

// Only headings and field labels are searchable. Never copy input values,
// API keys, emails, or organization secrets into the results.
function searchLinks(root, links, results) {
  const sections = JSON.parse(results.dataset.sections);
  const entries = new Map();
  const content = root.querySelector('.settings-content');

  function add(href, title, group, keywords = []) {
    const link = document.createElement('a');
    link.href = href;
    link.setAttribute('data-no-instant', '');
    link.textContent = title;
    if (group) {
      const subtitle = document.createElement('small');
      subtitle.textContent = group;
      link.append(subtitle);
    }
    entries.set(href, {
      link,
      text: normalize([title, group, ...keywords].join(' ')),
    });
  }

  links.forEach((link) => {
    const label = link.querySelector('span').textContent;
    const path = link.getAttribute('href');
    if (!link.hasAttribute('aria-current') || path.startsWith('#'))
      add(path, label);
    const tab = sections[link.dataset.section] || {};
    Object.entries(tab).forEach(([id, [title, ...keywords]]) => {
      if (!content.contains(document.getElementById(id))) {
        add(`${path}#${id}`, title, label, keywords);
      }
    });
  });

  const current = root.querySelector('[aria-current="page"] span')?.textContent;
  content
    .querySelectorAll('.crayons-card--content-rows[id]')
    .forEach((card) => {
      const heading = card.querySelector('h2');
      if (!heading) return;
      const labels = Array.from(
        card.querySelectorAll('label, legend, input[aria-label]'),
        (field) => field.getAttribute('aria-label') || field.textContent,
      );
      const href = `#${card.id}`;
      const section = entries.get(href)?.link.textContent;
      add(href, section || heading.textContent.trim(), current, [
        heading.textContent,
        ...labels,
      ]);
    });
  return [...entries.values()];
}

function setupSearch(root, links, signal) {
  const input = root.querySelector('#settings-search');
  const results = root.querySelector('#settings-results');
  const empty = results.querySelector('[role="status"]');
  const navigation = root.querySelector('.settings-nav__links');
  let index;

  function search() {
    const query = normalize(input.value);
    navigation.hidden = Boolean(query);
    results.hidden = !query;
    if (!query) return;
    index ||= searchLinks(root, links, results);
    const words = query.split(/\s+/);
    const matches = index.filter(({ text }) =>
      words.every((word) => text.includes(word)),
    );
    empty.hidden = matches.length > 0;
    results.replaceChildren(empty, ...matches.map(({ link }) => link));
  }

  function clear() {
    input.value = '';
    search();
  }

  input.parentElement.hidden = false;
  listenUntilAbort(signal, input, 'input', search);
  listenUntilAbort(signal, results, 'click', (event) => {
    if (event.target.closest('a')?.getAttribute('href').startsWith('#'))
      clear();
  });
  listenUntilAbort(
    signal,
    root.querySelector('.settings-nav'),
    'keydown',
    (event) => {
      if (event.isComposing || results.hidden) return;
      if (event.key === 'Escape') {
        clear();
        input.focus();
      } else if (event.target === input && event.key === 'Enter') {
        event.preventDefault();
        results.querySelector('a')?.click();
      }
    },
  );
  search();
}

// Section links land their card at the scroll container's `scroll-padding-top` plus the
// card's `scroll-margin-top` (see `:root` in article-show.scss and `.crayons-card--content-rows`
// in settings_page.scss). Use that same line to decide which section is current: a hardcoded
// offset marked the previous section as current right after every jump (issue #25454).
// Read the offsets on every update: settings_page.css is scoped to #page-content and may
// still be loading during an InstantClick transition, and CSS variable changes (e.g. zen
// mode hiding the header) also move the line.
function sectionLine(card, scrollPaddingTop) {
  const scrollMarginTop =
    parseFloat(getComputedStyle(card).scrollMarginTop) || 0;
  // 1px tolerance for subpixel rounding when the browser lands exactly on the line.
  return scrollPaddingTop + scrollMarginTop + 1;
}

export function initializeSettingsNavigation(root, signal) {
  const links = [...root.querySelectorAll('.settings-nav__link')];
  setupSearch(root, links, signal);
  const select = root.querySelector('select.crayons-select');
  // Undo the user's last selection when Back restores the old page.
  select.value = select.querySelector('option[selected]').value;
  select.hidden = false;
  root.querySelector('.settings-nav__links').classList.add('hidden', 'm:block');
  if (select.id !== 'org-section-selector') return;

  listenUntilAbort(signal, select, 'change', () => {
    const link = links.find(
      (item) => item.getAttribute('href') === select.value,
    );
    link?.click();
  });
  const sections = links
    .filter((link) => link.getAttribute('href').startsWith('#'))
    .map((link) => [link, document.getElementById(link.hash.slice(1))])
    .filter(([, card]) => card);
  if (!sections.length) return;

  // At maximum scroll the bottom rule below picks the last section. If the user just
  // clicked an earlier section whose card cannot reach the activation line because the
  // page ends, keep the clicked section current until the next user-initiated scroll.
  // The pin only applies while at the bottom and only until a later section has crossed
  // the activation line, so native scrollbar drags that fire no wheel/key/mousedown event
  // still hand control back to the scroll position.
  const isAtBottom = () =>
    window.scrollY + window.innerHeight >=
    document.documentElement.scrollHeight - 1;
  let clickedLink = null;
  sections.forEach(([link]) => {
    listenUntilAbort(signal, link, 'click', (event) => {
      // Modified clicks and canceled clicks (e.g. open in a new tab) never navigate this page.
      if (
        event.defaultPrevented ||
        event.button !== 0 ||
        event.metaKey ||
        event.ctrlKey ||
        event.shiftKey ||
        event.altKey
      ) {
        return;
      }
      clickedLink = link;
      updateSection();
    });
  });
  const clearClickedLink = () => {
    clickedLink = null;
  };
  listenUntilAbort(signal, window, 'mousedown', clearClickedLink);
  listenUntilAbort(signal, window, 'wheel', clearClickedLink);
  listenUntilAbort(signal, window, 'touchmove', clearClickedLink);
  listenUntilAbort(signal, window, 'keydown', clearClickedLink);
  // Same-document Back/Forward restores a scroll position without any of those events.
  listenUntilAbort(signal, window, 'popstate', () => {
    // A fragment click fires popstate before its scroll; keep that click's pin.
    if (clickedLink && window.location.hash === clickedLink.hash) return;
    clickedLink = null;
    updateSection();
  });

  function updateSection() {
    const bottom = isAtBottom();
    let active;
    if (bottom && !clickedLink) {
      active = sections[sections.length - 1];
    } else {
      const scrollPaddingTop =
        parseFloat(
          getComputedStyle(document.documentElement).scrollPaddingTop,
        ) || 0;
      const reached = sections.filter(
        ([, card]) =>
          card.getBoundingClientRect().top <=
          sectionLine(card, scrollPaddingTop),
      );
      const clicked =
        bottom &&
        clickedLink &&
        sections.find(([link]) => link === clickedLink);
      if (
        clicked &&
        (!reached.length ||
          sections.indexOf(clicked) >=
            sections.indexOf(reached[reached.length - 1]))
      ) {
        active = clicked;
      } else {
        active =
          (bottom ? sections[sections.length - 1] : reached.pop()) ||
          sections[0];
      }
    }
    if (active[0].hasAttribute('aria-current')) return;
    sections.forEach(([link]) => link.removeAttribute('aria-current'));
    active[0].setAttribute('aria-current', 'location');
    select.value = active[0].hash;
  }
  // On InstantClick navigations the page stylesheet can still be loading when this runs,
  // so re-check once it has applied.
  const stylesheet = root.querySelector('link[rel="stylesheet"]');
  if (stylesheet && !stylesheet.sheet) {
    listenUntilAbort(signal, stylesheet, 'load', updateSection);
  }
  listenUntilAbort(signal, window, 'scroll', () => {
    if (!isAtBottom()) clickedLink = null;
    updateSection();
  });
  listenUntilAbort(signal, window, 'resize', updateSection);
  updateSection();
}
