import { h, hydrate } from 'preact';
import { useRef } from 'preact/hooks';

function ArticleOutline({ label, headings }) {
  const details = useRef(null);
  const padding = 'var(--su-2)'; // Keep the button focus ring inside the scrollable list.
  const minLevel = Math.min(...headings.map((node) => node.tagName[1]));

  function dismissOnEscape(event) {
    if (event.key === 'Escape' && details.current.open) {
      event.stopPropagation();
      details.current.open = false;
      details.current.querySelector('summary').focus();
    }
  }

  function jumpTo(heading) {
    details.current.open = false;
    // Repeated headings can have identical anchors. Focus the actual node.
    if (!heading.hasAttribute('tabindex')) heading.tabIndex = -1;
    heading.focus({ preventScroll: true });
    heading.scrollIntoView({ block: 'center' });
  }

  return (
    <details ref={details} className="crayons-card mb-4 fs-s">
      <summary
        className="cursor-pointer fw-bold px-3 py-2"
        onKeyDown={dismissOnEscape}
      >
        {`${label} (${headings.length})`}
      </summary>
      <ol
        className="overflow-y-auto"
        style={{ maxHeight: '40vh', padding, scrollPadding: padding }}
      >
        {headings.map((heading, index) => {
          const level = Number(heading.tagName[1]) - minLevel + 1;
          return (
            <li key={index}>
              <button
                type="button"
                className="c-btn flex gap-2 w-100 align-left"
                style={{ paddingInlineStart: `calc(var(--su-3) * ${level})` }}
                onClick={() => jumpTo(heading)}
                onKeyDown={dismissOnEscape}
              >
                <span className="color-base-60 shrink-0">{index + 1}.</span>
                <span className="min-w-0 break-word">
                  {heading.textContent.trim()}
                </span>
              </button>
            </li>
          );
        })}
      </ol>
    </details>
  );
}

export function init() {
  const body = document.getElementById('article-body');
  const nav = body?.previousElementSibling;
  if (nav?.id !== 'article-outline' || nav.dataset.initialized) return;

  // Skip headings nested in quotes, embeds, and other content blocks.
  const headings = Array.from(body.children).filter(
    (node) =>
      /^H[1-6]$/.test(node.tagName) &&
      !node.hidden &&
      node.getAttribute('aria-hidden') !== 'true' &&
      node.textContent.trim(),
  );
  if (headings.length < 2) {
    nav.remove();
    return;
  }

  const label = nav.getAttribute('aria-label');
  hydrate(<ArticleOutline label={label} headings={headings} />, nav);
  nav.dataset.initialized = 'true';
}

init();
