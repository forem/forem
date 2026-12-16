import { h, render } from 'preact';
import { ArticleForm } from '../article-form/articleForm';
import { EditorLabels } from '../article-form/EditorLabels';
import { Snackbar } from '../Snackbar';
import { createRootFragment } from '../shared/preact/preact-root-fragment';
import { getUserDataAndCsrfToken } from '@utilities/getUserDataAndCsrfToken';

HTMLDocument.prototype.ready = new Promise((resolve) => {
  if (document.readyState !== 'loading') {
    return resolve();
  }
  document.addEventListener('DOMContentLoaded', () => resolve());
  return null;
});

function loadForm() {
  const root = document.querySelector('main');
  if (!root) {
    return;
  }

  if (root.dataset.formInitialized) {
    return;
  }
  root.dataset.formInitialized = 'true';

  // The Snackbar for the article page
  const snackZone = document.getElementById('snack-zone');

  if (snackZone) {
    render(<Snackbar lifespan={3} />, snackZone);
  }

  getUserDataAndCsrfToken()
    .then(({ currentUser, csrfToken }) => {
      window.currentUser = currentUser;
      window.csrfToken = csrfToken;

      const {
        article,
        organizations,
        version,
        siteLogo,
        schedulingEnabled,
        coverImageHeight,
        coverImageCrop,
        aiAvailable,
        aiDisclosureEnabled,
        coAuthorInvitationsEnabled,
        coAuthorInvitations,
        coAuthorInvitationsMax,
      } = root.dataset;
      render(
        <EditorLabels.Provider
          value={JSON.parse(root.dataset.editorLabels || '{}')}
        >
          <ArticleForm
            article={article}
            organizations={organizations}
            version={version}
            siteLogo={siteLogo}
            coverImageHeight={coverImageHeight}
            coverImageCrop={coverImageCrop}
            schedulingEnabled={schedulingEnabled == 'true'}
            aiAvailable={aiAvailable === 'true'}
            aiDisclosureEnabled={aiDisclosureEnabled === 'true'}
            coAuthorInvitationsEnabled={coAuthorInvitationsEnabled === 'true'}
            coAuthorInvitations={coAuthorInvitations}
            coAuthorInvitationsMax={coAuthorInvitationsMax}
          />
        </EditorLabels.Provider>,
        createRootFragment(root, root.firstElementChild),
      );
    })
    .catch((error) => {
      delete root.dataset.formInitialized;
      console.error('Failed to load article form:', error);
    });
}

document.ready.then(() => {
  loadForm();
  window.InstantClick.on('change', () => {
    if (document.getElementById('article-form')) {
      loadForm();
    }
  });
});
