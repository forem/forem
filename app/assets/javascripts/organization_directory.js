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

if (!customElements.get('org-directory-previews')) {
  customElements.define('org-directory-previews', class extends HTMLElement {
    connectedCallback() {
      if (!window.matchMedia('(hover: hover) and (pointer: fine)').matches) return;

      const directory = this.closest('#org-directory');
      const cache = new Map();
      const portal = document.createElement('div');
      portal.className = 'org-dir-preview';
      portal.setAttribute('aria-hidden', 'true');
      portal.hidden = true;
      document.body.append(portal);

      let active;
      let timer;
      let closeTimer;
      let exitPoint;
      let request;
      const inTriangle = (p, a, b, c) => {
        const s = (u, v, w) => (u.x - w.x) * (v.y - w.y) - (v.x - w.x) * (u.y - w.y);
        const d1 = s(p, a, b), d2 = s(p, b, c), d3 = s(p, c, a);
        return !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0));
      };
      const inSafeCone = (x, y) => {
        if (!exitPoint || portal.hidden) return false;
        const r = portal.getBoundingClientRect();
        const pad = 16;
        const p = { x, y };
        const leftSide = exitPoint.x <= r.left;
        const rightSide = exitPoint.x >= r.right;
        const a = exitPoint;
        const b = leftSide ? { x: r.left, y: r.top - pad }
          : rightSide ? { x: r.right, y: r.top - pad } : { x: r.left - pad, y: r.top };
        const c = leftSide ? { x: r.left, y: r.bottom + pad }
          : rightSide ? { x: r.right, y: r.bottom + pad } : { x: r.right + pad, y: r.top };
        return inTriangle(p, a, b, c);
      };
      const cancelClose = () => {
        clearTimeout(closeTimer);
        closeTimer = null;
        exitPoint = null;
      };
      const hide = () => {
        cancelClose();
        if (active) delete active.dataset.previewState;
        active = null;
        clearTimeout(timer);
        request?.abort();
        portal.hidden = true;
        portal.classList.remove('is-visible');
        window.__foremDestroySandboxedEmbeds?.(portal);
        portal.replaceChildren();
      };
      const scheduleHide = (event) => {
        cancelClose();
        if (portal.hidden) { hide(); return; }
        exitPoint = event ? { x: event.clientX, y: event.clientY } : null;
        closeTimer = setTimeout(hide, 160);
      };

      const show = (card, html) => {
        if (!card.isConnected || !card.matches(':hover') || !html) return;
        card.dataset.previewState = 'open';
        window.__foremDestroySandboxedEmbeds?.(portal);
        portal.innerHTML = html;
        window.__foremLoadSandboxedEmbeds?.(portal);
        portal.style.visibility = 'hidden';
        portal.hidden = false;
        const rect = card.getBoundingClientRect();
        const width = portal.offsetWidth;
        const height = portal.offsetHeight;
        const right = document.documentElement.clientWidth - width - 12;
        const bottom = document.documentElement.clientHeight - height - 12;
        let x = rect.right + 12;
        let y = rect.top;
        if (x > right) {
          x = rect.left - width - 12;
          if (x < 12) {
            x = rect.left;
            y = rect.bottom + 12 <= bottom || rect.top < height + 24
              ? rect.bottom + 12 : rect.top - height - 12;
          }
        }
        portal.style.left = Math.max(12, Math.min(x, right)) + 'px';
        portal.style.top = Math.max(12, Math.min(y, bottom)) + 'px';
        const reveal = () => {
          if (active !== card || portal.hidden) return;
          portal.style.visibility = '';
          portal.classList.add('is-visible');
        };
        const frame = portal.querySelector('iframe');
        if (frame) {
          frame.addEventListener('load', reveal, { once: true });
        } else {
          reveal();
        }
      };

      const events = new AbortController();
      const options = { signal: events.signal };
      directory.addEventListener('pointerover', (event) => {
        const card = event.target.closest("[data-directory-card][data-showcase='true']");
        if (!card || active === card || event.pointerType === 'touch') return;
        hide();
        active = card;
        const url = card.dataset.previewUrl;
        if (cache.has(url)) {
          show(card, cache.get(url));
          return;
        }
        card.dataset.previewState = 'loading';
        const controller = new AbortController();
        request = controller;
        const ready = new Promise((resolve) => { timer = setTimeout(resolve, 320); });
        (async () => {
          try {
            const response = await fetch(url, { signal: controller.signal });
            if (!response.ok || response.redirected) return;
            const html = await response.text();
            if (controller.signal.aborted || active !== card) return;
            if (!html.trim()) return;
            cache.set(url, html);
            await ready;
            if (controller.signal.aborted || active !== card) return;
            show(card, html);
          } catch {
            // Keep the profile link usable and retry on the next hover.
          } finally {
            if (request === controller && active === card && card.dataset.previewState === 'loading') {
              delete card.dataset.previewState;
            }
          }
        })();
      }, options);
      directory.addEventListener('pointerout', (event) => {
        if (!active || active.contains(event.relatedTarget)) return;
        if (portal.contains(event.relatedTarget)) { cancelClose(); return; }
        scheduleHide(event);
      }, options);
      portal.addEventListener('pointerenter', cancelClose, options);
      portal.addEventListener('pointerleave', (event) => {
        if (active && active.contains(event.relatedTarget)) { cancelClose(); return; }
        hide();
      }, options);
      window.addEventListener('pointermove', (event) => {
        if (!exitPoint) return;
        if (portal.contains(event.target) || (active && active.contains(event.target))) { cancelClose(); return; }
        if (inSafeCone(event.clientX, event.clientY)) {
          clearTimeout(closeTimer);
          closeTimer = setTimeout(hide, 160);
        }
      }, { ...options, passive: true });
      window.addEventListener('scroll', hide, { ...options, capture: true, passive: true });
      window.addEventListener('resize', hide, options);
      window.addEventListener('click', (event) => {
        if (!portal.contains(event.target)) hide();
      }, { ...options, capture: true });
      window.addEventListener('keydown', (event) => {
        if (event.key === 'Escape') hide();
      }, options);
      this.cleanup = () => {
        events.abort();
        hide();
        portal.remove();
      };
    }

    disconnectedCallback() {
      this.cleanup?.();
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
