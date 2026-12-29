import { setupBillboardInteractivity, ensurePersistentMinimizedBillboardContainer } from '../utilities/billboardInteractivity';
import {
  observeBillboards,
  executeBBScripts,
  initializeBillboardVisibility,
  implementSpecialBehavior,
} from './billboardAfterRenderActions';
import { syncAnonymousVisitor } from '../utilities/anonymousVisitor';
import { isEmbeddedBrowserContext } from '../utilities/runtime';
import {
  cleanupBillboardShadowHostsIn,
  cleanupDisconnectedBillboardSandboxes,
} from '../utilities/billboardShadowDom';
import { cleanupDisconnectedStreamEmbedObservers } from '../utilities/syncStreamEmbedDomains';
import { prioritizeSidebarSponsors } from '../utilities/billboardSponsors';

// Primary and secondary placements share a group (e.g. post_sidebar and
// post_sidebar_secondary). Randomize their order so neither is always on top.
export function shuffleBillboardGroups() {
  document.querySelectorAll('.js-bb-shuffle-group').forEach((group) => {
    if (group.dataset.shuffled === 'true') return;

    group.dataset.shuffled = 'true';
    const slots = [...group.children];
    if (slots.length === 2 && Math.random() < 0.5) {
      group.insertBefore(slots[1], slots[0]);
    }
  });
}

export async function getBillboard() {
  shuffleBillboardGroups();
  const sidebarSlotLoaded = prioritizeSidebarSponsors();
  const placeholderElements = document.querySelectorAll(
    '.js-bb-c, .js-billboard-container, .new-bb-container, .sidebar-bb, .below-post-bb, .feed-bb-c'
  );

  const promises = [...placeholderElements].map(async (element) => {
    await generateBillboard(element);
    sidebarSlotLoaded?.(element);
  });
  await Promise.all(promises);

  // Billboards tell us whether the visitor's region allows an anonymous ID.
  // See utilities/anonymousVisitor.js for what this does and when it's allowed.
  syncAnonymousVisitor();
}

async function generateBillboard(element) {
  // Callback to process attribute mutations
  function handleAttributeMutations(mutations) {
    mutations.forEach(mutation => {
      if (mutation.type === "attributes") {
        const { attributeName, target } = mutation;
        const allowedAttributes = new Set([
          "class",
          "style",
          "data-display-unit",
          "data-id",
          "data-category-click",
          "data-category-impression",
          "data-context-type",
          "data-special",
          "data-article-id",
          "data-impression-recorded",
          "data-type-of",
          "data-dismissal-sku",
          "data-browser-context",
          "data-page-id",
          "data-is-billboard-visible",
          "data-event-id",
          "data-polling-interval-id",
          "data-click-recorded",
          "data-placement-area",
          "data-placement-hidden"
        ]);
        if (!allowedAttributes.has(attributeName)) {
          // Remove any attribute that isn't allowed
          target.removeAttribute(attributeName);
        }
      }
    });
  }

  // Attach a MutationObserver to a specific billboard element
  function observeThisBillboard(element) {
    // Avoid attaching multiple observers to the same element
    if (element.__billboardObserverAttached) return;
    const observerConfig = { attributes: true };
    const observer = new MutationObserver(handleAttributeMutations);
    observer.observe(element, observerConfig);
    // Mark the element so we don't attach another observer in the future
    element.__billboardObserverAttached = true;
  }

  let { asyncUrl } = element.dataset;
  const currentParams = window.location.href.split('?')[1];
  const cookieStatus = localStorage.getItem('cookie_status');
  if (currentParams && currentParams.includes('bb_test_placement_area')) {
    asyncUrl = `${asyncUrl}?${currentParams}`;
  }

  if (cookieStatus === 'allowed') {
    asyncUrl += `${asyncUrl.includes('?') ? '&' : '?'}cookies_allowed=true`;
  }


  if (asyncUrl) {
    try {
      // When context is digest or an embedded/wrapped app browser we don't show this billboard
      // This is a hardcoded feature which should become more dynamic later.
      const contentElement = document.getElementById('page-content-inner');
      const isInternalNav = contentElement && contentElement.dataset.internalNav === 'true';
      if (
        asyncUrl?.includes('post_fixed_bottom') &&
        (currentParams?.includes('context=digest') || isEmbeddedBrowserContext())
      ) {
        return;
      }

      const response = await window.fetch(asyncUrl);
      const htmlContent = await response.text();
      if (!element.isConnected) return;

      const generatedElement = document.createElement('div');
      generatedElement.innerHTML = htmlContent;

      const fetchedBillboardEl = generatedElement.querySelector('.js-billboard');

      if (isInternalNav && asyncUrl?.includes('post_fixed_bottom')) {
        if (fetchedBillboardEl && fetchedBillboardEl.dataset.special === 'persistent') {
          const template = fetchedBillboardEl.querySelector('.js-minimized-template');
          let sidebarContainer = document.getElementById('persistent-minimized-billboard-container');
          if (!sidebarContainer) {
            sidebarContainer = ensurePersistentMinimizedBillboardContainer();
          }
          if (template && sidebarContainer) {
            cleanupBillboardShadowHostsIn(sidebarContainer);
            sidebarContainer.innerHTML = template.innerHTML;
            sidebarContainer.classList.remove('hidden');
            initializeBillboardVisibility(sidebarContainer);
            executeBBScripts(sidebarContainer);
            sidebarContainer.querySelectorAll('.js-billboard').forEach(observeThisBillboard);
            observeBillboards();
            setupBillboardInteractivity();
          }
        }
        cleanupBillboardShadowHostsIn(element);
        element.style.display = 'none';
        element.innerHTML = '';
        return;
      }

      cleanupBillboardShadowHostsIn(element);
      element.innerHTML = '';
      element.appendChild(generatedElement);

      // Set article ID from article container if present. Fully cached placement areas are
      // served without the article, and plain-template billboards have no .js-billboard class.
      const articleContainer = document.getElementById('article-show-container');
      if (articleContainer && articleContainer.dataset.articleId) {
        element.querySelectorAll('[data-display-unit]').forEach((billboardElement) => {
          billboardElement.dataset.articleId = articleContainer.dataset.articleId;
        });
      }

      element.querySelectorAll('img').forEach((img) => {
        img.onerror = function () {
          this.style.display = 'none';
        };
      });

      const billboardEl = element.querySelector('.js-billboard');
      if (billboardEl && billboardEl.dataset.special === 'persistent') {
        ensurePersistentMinimizedBillboardContainer();
      }

      const dismissalSku =
        element.querySelector('.js-billboard')?.dataset.dismissalSku;
      if (localStorage && dismissalSku && dismissalSku.length > 0) {
        const skuArray =
          JSON.parse(localStorage.getItem('dismissal_skus_triggered')) || [];
        if (skuArray.includes(dismissalSku)) {
          if (billboardEl && billboardEl.dataset.special === 'persistent') {
            const template = billboardEl.querySelector('.js-minimized-template');
            let sidebarContainer = document.getElementById('persistent-minimized-billboard-container');
            if (!sidebarContainer) {
              sidebarContainer = ensurePersistentMinimizedBillboardContainer();
            }
            if (template && sidebarContainer) {
              cleanupBillboardShadowHostsIn(sidebarContainer);
              sidebarContainer.innerHTML = template.innerHTML;
              sidebarContainer.classList.remove('hidden');
              initializeBillboardVisibility(sidebarContainer);
              executeBBScripts(sidebarContainer);
            }
          }
          cleanupBillboardShadowHostsIn(element);
          element.style.display = 'none';
          element.innerHTML = '';
        }
      }

      // Billboards arrive after the page-level visibility pass has already run,
      // so apply the member's "display sponsors" setting to this one as well.
      initializeBillboardVisibility(element);
      executeBBScripts(element);
      implementSpecialBehavior(element);
      setupBillboardInteractivity();
      // This is called here because the ad is loaded asynchronously.
      // The original code is still in the asset pipeline, so is not importable.
      // This could be refactored to be importable as we continue that migration.
      // eslint-disable-next-line no-undef

      document.querySelectorAll('.billboard-readmore-button').forEach((button) => {
        // If the card is shorter than 100vh - 200px we immediately hide the button and related classes
        if (button.closest('.crayons-card').querySelector('.text-styles').offsetHeight < window.innerHeight - 200) {
          button.closest('.crayons-card').querySelector('.text-styles').classList.remove('long-bb-body');
          button.closest('.crayons-card').querySelector('.long-bb-bottom').classList.add('hidden');
          button.closest('.crayons-card').querySelector('.billboard-readmore-button').classList.add('hidden');
        }

        button.addEventListener('click', () => {
          button.closest('.crayons-card').querySelector('.text-styles').classList.remove('long-bb-body');
          button.closest('.crayons-card').querySelector('.long-bb-bottom').classList.add('hidden');
          button.closest('.crayons-card').querySelector('.billboard-readmore-button').classList.add('hidden');
        });
      });


      // *** Beginning of where we guard against disallowed attributes
      // Initially attach observers to all existing billboard elements
      document.querySelectorAll('.js-billboard').forEach(observeThisBillboard);

      // To handle new billboard elements that are added dynamically,
      // observe the document body for added nodes.
      const bodyObserver = new MutationObserver(mutations => {
        mutations.forEach(mutation => {
          if (mutation.type === "childList") {
            mutation.addedNodes.forEach(node => {
              if (node.nodeType === Node.ELEMENT_NODE) {
                // If the added node itself is a billboard, attach an observer
                if (node.matches('.js-billboard')) {
                  observeThisBillboard(node);
                }
                // Also check if any descendants are billboards
                node.querySelectorAll && node.querySelectorAll('.js-billboard').forEach(observeThisBillboard);
              }
            });
          }
        });
      });

      bodyObserver.observe(document.body, { childList: true, subtree: true });

      // *** End of guarding against disallowed attributes

      observeBillboards();
    } catch (error) {
      if (!/NetworkError/i.test(error.message)) {
        Honeybadger.notify(error);
      }
    }
  }
}

export function cleanupStaleLiveStreamIntervals() {
  if (!window.liveStreamIntervals) return;

  Object.keys(window.liveStreamIntervals).forEach((key) => {
    const hasActiveElement =
      document.getElementById(`overlay-feed-${key}`) ||
      document.getElementById(`overlay-post-${key}`) ||
      document.getElementById(`overlay-minimized-${key}`);
    if (!hasActiveElement) {
      clearInterval(window.liveStreamIntervals[key]);
      delete window.liveStreamIntervals[key];
    }
  });
}

if (!window._billboardChangeRegistered) {
  getBillboard();
}

if (window.InstantClick && !window._billboardChangeRegistered) {
  window.InstantClick.on('change', () => {
    cleanupStaleLiveStreamIntervals();
    cleanupDisconnectedBillboardSandboxes();
    cleanupDisconnectedStreamEmbedObservers();

    const sidebarContainer = document.getElementById('persistent-minimized-billboard-container');
    if (sidebarContainer) {
      cleanupBillboardShadowHostsIn(sidebarContainer);
      sidebarContainer.remove();
    }

    getBillboard();
  });
  window._billboardChangeRegistered = true;
}
