(() => {
  const images = '.org-dir-card__art img';

  function recoverImage(image) {
    image.parentElement.remove();
  }

  if (!document.documentElement.hasAttribute('data-directory-images-ready')) {
    document.documentElement.setAttribute('data-directory-images-ready', '');
    document.addEventListener('error', (event) => {
      if (event.target.matches?.(images)) recoverImage(event.target);
    }, true);
  }

  document.querySelectorAll(images).forEach((image) => {
    if (image.complete && !image.naturalWidth) recoverImage(image);
  });
})();

// Category links also work as an ordinary scrollable navigation without JavaScript.
if ('ResizeObserver' in window && !customElements.get('org-category-filter')) {
  customElements.define('org-category-filter', class extends HTMLElement {
    connectedCallback() {
      this.frame = requestAnimationFrame(() => {
        const rail = this.querySelector('nav');
        const [previous, next] = this.querySelectorAll('button');
        if (!rail || !next) return;

        this.events = new AbortController();
        const options = { signal: this.events.signal };
        const updateEdges = () => {
          const overflow = rail.scrollWidth > this.clientWidth + 1;
          previous.hidden = !overflow || rail.scrollLeft <= 1;
          next.hidden = !overflow || rail.scrollLeft + rail.clientWidth >= rail.scrollWidth - 1;
        };
        const layout = () => {
          const overflow = rail.scrollWidth > this.clientWidth + 1;
          this.toggleAttribute('data-scrollable', overflow);
          const selected = rail.querySelector('[aria-current="page"]');
          if (selected && overflow) {
            const item = selected.getBoundingClientRect();
            const bounds = rail.getBoundingClientRect();
            if (item.left < bounds.left || item.right > bounds.right) {
              rail.scrollLeft += item.left - bounds.left - (bounds.width - item.width) / 2;
            }
          }
          updateEdges();
        };
        for (const button of [previous, next]) {
          button.addEventListener('click', () => {
            rail.scrollBy({ left: Number(button.dataset.step) * rail.clientWidth * 0.8 });
          }, options);
        }
        rail.addEventListener('scroll', updateEdges, options);
        this.resize = new ResizeObserver(layout);
        this.resize.observe(this);
        layout();
      });
    }

    disconnectedCallback() {
      cancelAnimationFrame(this.frame);
      this.resize?.disconnect();
      this.events?.abort();
    }
  });
}

if ('IntersectionObserver' in window && !customElements.get('org-directory-more')) {
  customElements.define('org-directory-more', class extends HTMLElement {
    connectedCallback() {
      this.observer = new IntersectionObserver((entries) => {
        if (!entries.some(entry => entry.isIntersecting)) return;
        this.observer.disconnect();
        this.appendCards();
      }, { rootMargin: '600px 0px' });
      this.observer.observe(this);
    }

    disconnectedCallback() {
      this.observer.disconnect();
      this.request?.abort();
    }

    async appendCards() {
      const request = new AbortController();
      this.request = request;
      try {
        const response = await fetch(this.dataset.src, { signal: request.signal });
        if (!response.ok || response.redirected) return;
        const template = document.createElement('template');
        template.innerHTML = await response.text();
        if (request.signal.aborted) return;
        if (template.content.firstElementChild && !template.content.firstElementChild.matches('li[data-directory-card]')) return;
        this.parentElement.replaceWith(template.content);
      } catch {
        // The next page link remains available if the request fails.
      }
    }
  });
}

if (!customElements.get('org-directory-search')) {
  customElements.define('org-directory-search', class extends HTMLElement {
    connectedCallback() {
      this.oninput = () => {
        this.cancelSearch();
        this.timer = setTimeout(() => this.search(), 280);
      };
    }

    disconnectedCallback() {
      this.cancelSearch();
    }

    cancelSearch() {
      clearTimeout(this.timer);
      this.request?.abort();
    }

    async search() {
      const form = this.closest('form');
      const results = form.closest('main').querySelector('[data-directory-results]');
      const url = new URL(form.action);
      const params = new URLSearchParams(new FormData(form));
      if (!params.get('q')?.trim()) params.delete('q');
      url.search = params.toString();

      const request = new AbortController();
      this.request = request;
      results.style.minHeight = `${results.getBoundingClientRect().height}px`;
      results.dataset.loading = '';
      try {
        const response = await fetch(url, { signal: request.signal });
        if (!response.ok || response.redirected) return;
        const html = await response.text();
        if (request.signal.aborted) return;
        const next = new DOMParser().parseFromString(html, 'text/html').querySelector('[data-directory-results]');
        if (!next) return;
        results.replaceChildren(...next.childNodes);
        history.replaceState(null, '', url);
      } catch {
        // Keep the previous results and the native GET form on network failure.
      } finally {
        if (this.request === request) {
          results.style.minHeight = '';
          delete results.dataset.loading;
        }
      }
    }
  });
}

(() => {
  const directory = document.getElementById('org-directory');
  if (!directory || directory.dataset.telemetryReady) return;
  directory.dataset.telemetryReady = 'true';

  const form = directory.querySelector('form.org-dir-inputs');
  const inputValue = (name) => form?.querySelector(`input[name="${name}"]`)?.value;
  const context = () => ({
    category: inputValue('category') || null,
    has_query: Boolean(inputValue('q')?.trim()),
  });

  function isInstantClickNavigation() {
    if (window.__orgDirInitialLoadTracked) return true;
    const navEntry = window.performance?.getEntriesByType?.('navigation')?.[0];
    if (!navEntry?.name) return false;
    try {
      return new URL(navEntry.name).pathname !== window.location.pathname;
    } catch {
      return false;
    }
  }

  function referrerHost() {
    if (isInstantClickNavigation()) return window.location.hostname || null;
    window.__orgDirInitialLoadTracked = true;
    if (!document.referrer) return null;
    try {
      return new URL(document.referrer).hostname || null;
    } catch {
      return null;
    }
  }

  window.ahoy?.track?.('Org directory view', {
    referrer_host: referrerHost(),
    status: inputValue('status') || 'all',
    ...context(),
  });

  directory.addEventListener('click', (event) => {
    const link = event.target.closest('a');
    if (!link) return;
    const card = link.closest('[data-directory-card]');
    if (card) {
      window.ahoy?.track?.('Org directory card click', {
        slug: link.pathname.slice(1),
        section: card.closest('.org-dir-section--featured') ? 'featured' : 'more',
        showcase: card.dataset.showcase === 'true',
        verified: card.dataset.verified === 'true',
        ...context(),
      });
    } else if (link.closest('.org-dir-tabs, .org-dir-pills')) {
      const kind = link.closest('.org-dir-tabs') ? 'status' : 'category';
      window.ahoy?.track?.('Org directory filter click', {
        kind, value: new URL(link.href).searchParams.get(kind) || 'all',
      });
    }
  });
})();
