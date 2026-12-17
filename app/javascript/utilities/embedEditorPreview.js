import { locale } from './locale';
import {
  initializeSandboxedEmbeds,
  prepareEmbedPreviewReload,
} from './pageEmbedWrapper';

function tPreview(key, fallback) {
  const translated = locale(`core.embed_sandbox.${key}`);
  return translated.startsWith('[missing ') ? fallback : translated;
}

async function getCsrfTokenValue() {
  const metaToken = document
    .querySelector('meta[name="csrf-token"]')
    ?.getAttribute('content');
  if (metaToken) return metaToken;

  if (typeof globalThis.getCsrfToken === 'function') {
    const token = await globalThis.getCsrfToken();
    if (typeof token === 'string' && token) return token;
  }
  return '';
}

export function createEmbedPreview(editor) {
  const pane = editor.querySelector('[data-embed-pane="preview"]');
  const textarea = editor.querySelector('[data-embed-input="body_html"]');
  const frame = pane.querySelector('[data-embed-preview-frame="true"]');
  const errorNotice = pane.querySelector('[data-embed-preview-error="true"]');
  let request;

  function cancel() {
    request?.abort();
    request = null;
  }

  async function load() {
    cancel();
    request = new AbortController();
    const { signal } = request;
    const source = textarea.value;
    errorNotice.hidden = true;
    errorNotice.classList.add('hidden');
    try {
      const csrfToken = await getCsrfTokenValue();
      if (signal.aborted) return;
      const response = await fetch(editor.dataset.previewUrl, {
        method: 'POST',
        signal,
        headers: {
          'Content-Type': 'application/json',
          Accept: 'application/json',
          'X-CSRF-Token': csrfToken,
        },
        credentials: 'same-origin',
        body: JSON.stringify({ body_html: source }),
      });
      const payload = await response.json();
      if (signal.aborted) return;
      if (!response.ok || typeof payload?.wrapped_html !== 'string') {
        const failure = new Error();
        if (typeof payload?.error === 'string')
          failure.serverMessage = payload.error;
        throw failure;
      }

      initializeSandboxedEmbeds(pane);
      prepareEmbedPreviewReload(pane, load);
      frame.srcdoc = payload.wrapped_html;
    } catch (err) {
      if (signal.aborted) return;
      frame.srcdoc = '';
      errorNotice.textContent =
        err.serverMessage ||
        errorNotice.dataset.defaultError ||
        tPreview(
          'preview_error',
          'Unable to render sandboxed preview right now.',
        );
      errorNotice.classList.remove('hidden');
      errorNotice.hidden = false;
    }
  }

  return { load, cancel };
}

// Two-tab editors may still be present during a rolling deploy.
export function initializeEmbedEditorPreviews(root = document) {
  if (!root || typeof root.querySelectorAll !== 'function') return;

  const editors = root.querySelectorAll('[data-embed-editor="true"]');
  editors.forEach((editor) => {
    if (editor.dataset.initialized === 'true') return;
    editor.dataset.initialized = 'true';

    const editBtn = editor.querySelector('[data-embed-tab="edit"]');
    const previewBtn = editor.querySelector('[data-embed-tab="preview"]');
    const editPane = editor.querySelector('[data-embed-pane="edit"]');
    const previewPane = editor.querySelector('[data-embed-pane="preview"]');
    const textarea = editor.querySelector('[data-embed-input="body_html"]');
    const frame = editor.querySelector('[data-embed-preview-frame="true"]');
    const errorNotice = editor.querySelector(
      '[data-embed-preview-error="true"]',
    );
    const previewUrl = editor.dataset.previewUrl;

    if (
      !editBtn ||
      !previewBtn ||
      !editPane ||
      !previewPane ||
      !textarea ||
      !frame
    ) {
      return;
    }

    if (!errorNotice || !previewUrl) return;
    const preview = createEmbedPreview(editor);
    function showPane(showPreview) {
      editPane.classList.toggle('hidden', showPreview);
      previewPane.classList.toggle('hidden', !showPreview);
      editBtn.setAttribute('aria-selected', !showPreview);
      previewBtn.setAttribute('aria-selected', showPreview);
      if (showPreview) preview.load();
      else preview.cancel();
    }

    editBtn.addEventListener('click', () => showPane(false));
    previewBtn.addEventListener('click', () => showPane(true));
  });
}
