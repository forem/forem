import { addFullScreenModeControl } from '../utilities/codeFullscreenModeSwitcher';
import { initializeCodeBlockCopy } from '../utilities/codeBlockCopy';
import { initializePageEmbedFullscreen } from '../utilities/pageEmbedFullscreen';
import { initializeDropdown } from '../utilities/dropdownUtils';
import { setupBillboardInteractivity } from '../utilities/billboardInteractivity';
import { embedGists } from '../utilities/gist';
import { isNativeAndroid, copyToClipboard } from '@utilities/runtime';
import { initializeImageLightbox } from '../utilities/imageLightbox';

// Open in new tab backfill
// We added this behavior on rendering, so this is a backfill for the existing articles
function backfillLinkTarget() {
  const links = document.querySelectorAll('a[href]');
  const appDomain = window.location.hostname;

  links.forEach((link) => {
    const href = link.getAttribute('href');

    if (href && (href.startsWith('http://') || href.startsWith('https://')) && !href.includes(appDomain)) {
      link.setAttribute('target', '_blank');

      const existingRel = link.getAttribute('rel');
      const newRelValues = ["noopener", "noreferrer"];

      if (existingRel) {
        const existingRelValues = existingRel.split(" ");
        const mergedRelValues = [...new Set([...existingRelValues, ...newRelValues])].join(" ");
        link.setAttribute('rel', mergedRelValues);
      } else {
        link.setAttribute('rel', newRelValues.join(" "));
      }
    }
  });
}

// Bind page embed fullscreen first: it only needs delegated clicks, so a
// missing element further down (e.g. no share button on draft previews) must
// never prevent it from initializing.
initializePageEmbedFullscreen(document);

const fullscreenActionElements = document.getElementsByClassName(
  'js-fullscreen-code-action',
);

if (fullscreenActionElements) {
  addFullScreenModeControl(fullscreenActionElements);
}

initializeCodeBlockCopy(document);

const multiReactionDrawerTrigger = document.getElementById(
  'reaction-drawer-trigger',
);

if (
  multiReactionDrawerTrigger &&
  multiReactionDrawerTrigger.dataset.initialized !== 'true'
) {
  initializeDropdown({
    triggerElementId: 'reaction-drawer-trigger',
    dropdownContentId: 'reaction-drawer',
  });
}

// Dropdown accessibility
function hideCopyLinkAnnouncerIfVisible() {
  document.getElementById('article-copy-link-announcer').hidden = true;
}

// Initialize the share options
const shareDropdownButton = document.getElementById('article-show-more-button');

if (shareDropdownButton && shareDropdownButton.dataset.initialized !== 'true') {
  if (isNativeAndroid('shareText')) {
    // Android native apps have enhanced sharing capabilities for Articles and don't use our standard dropdown
    shareDropdownButton.addEventListener('click', () =>
      AndroidBridge.shareText(location.href),
    );
  } else {
    const { closeDropdown } = initializeDropdown({
      triggerElementId: 'article-show-more-button',
      dropdownContentId: 'article-show-more-dropdown',
      onClose: hideCopyLinkAnnouncerIfVisible,
    });

    // We want to close the dropdown on link select (since they open in a new tab)
    document
      .querySelectorAll('#article-show-more-dropdown [href]')
      .forEach((link) => {
        link.addEventListener('click', (event) => {
          closeDropdown(event);
        });
      });
  }

  shareDropdownButton.dataset.initialized = 'true';
}

// Initialize the copy to clipboard functionality
function showAnnouncer() {
  document.getElementById('article-copy-link-announcer').hidden = false;
}

function focusOnComments() {
  if (location.hash === '#comments') {
    //handle focus event on text area
    const element = document.getElementById('text-area');
    const event = new FocusEvent('focus');
    element?.dispatchEvent(event);
  }
}

function renderBottomContent() {
  const bottomContent = document.getElementById('aync-bottom-content');
  const articleContainer = document.getElementById('article-show-container');
  const commentsElement = document.getElementById('comments');

  // Early return if bottom content container doesn't exist (SKIP_BOTTOM_CONTENT enabled)
  if (!bottomContent || !commentsElement || !articleContainer) {
    return;
  }

  const observer = new IntersectionObserver((entries) => {
    entries.forEach((entry) => {
      if (entry.isIntersecting) {
        // This returns HTML
        window.fetch(`/bottom_items?article_id=${articleContainer.dataset.articleId}`).then((response) => {
          response.text().then((html) => {
            bottomContent.innerHTML = html;
            // Format dates in bottom content using user's local timezone
            if (typeof formatAllTimeElements === 'function') {
              formatAllTimeElements(bottomContent);
            }
          });
        });
        observer.unobserve(commentsElement);
      }
    });
  });

  observer.observe(commentsElement);
}

function copyArticleLink() {
  const postUrlValue = document
    .getElementById('copy-post-url-button')
    .getAttribute('data-postUrl');
  copyToClipboard(postUrlValue).then(() => {
    showAnnouncer();
  });
}
document
  .getElementById('copy-post-url-button')
  ?.addEventListener('click', copyArticleLink);

const targetNode = document.querySelector('#comments');
targetNode && embedGists(targetNode);

setupBillboardInteractivity();
focusOnComments();
// Temporary Ahoy Stats for comment section clicks on controls
backfillLinkTarget();
renderBottomContent();

// Open article body images in the in-page lightbox instead of navigating to the CDN URL
initializeImageLightbox(document);
