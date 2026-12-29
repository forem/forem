import { h, render } from 'preact';
import {
  activateEditorPanels,
  initializeEditorPanels,
} from '../article-form/editorPanels';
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
  const root = document.querySelector('main[data-article][data-version]');
  activateEditorPanels(root);
  if (!root) {
    return;
  }

  if (root.dataset.formInitialized) {
    return;
  }
  root.dataset.formInitialized = 'true';
  // Leave the server's recovery link usable even if the pack never downloads.
  root.querySelector('[data-editor-reload]')?.classList.add('hidden');

  // The Snackbar for the article page
  const snackZone = document.getElementById('snack-zone');

  if (snackZone) {
    render(<Snackbar lifespan={3} />, snackZone);
  }

  getUserDataAndCsrfToken()
    .then(({ currentUser, csrfToken }) => {
      if (!root.isConnected) {
        // InstantClick can restore this same node on Back.
        delete root.dataset.formInitialized;
        return;
      }
      const { editorViewerId } = root.dataset;
      // Article ownership can differ from the viewer (e.g. organization edits).
      // Never bind an old shell's account to a different viewer's editor.
      if (editorViewerId && editorViewerId !== String(currentUser?.id)) {
        throw new Error('Editor session changed while loading');
      }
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
            viewerId={editorViewerId}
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
      initializeEditorPanels(root);
    })
    .catch((error) => {
      delete root.dataset.formInitialized;
      if (!root.isConnected) return;
      root.querySelector('form')?.removeAttribute('aria-busy');
      root.querySelector('[data-editor-loading]')?.classList.add('hidden');
      root.querySelector('[data-editor-reload]')?.classList.remove('hidden');
      // Slow connections can outlast the initial user data wait. Reuse the
      // normal initialization path when Forem finishes that same request.
      document.addEventListener('forem:userDataLoaded', loadForm, {
        once: true,
      });
      console.error('Failed to load article form:', error);
    });
}

document.ready.then(() => {
  loadForm();
  window.InstantClick?.on('change', loadForm);
  window.InstantClick?.on('restore', loadForm);
});
