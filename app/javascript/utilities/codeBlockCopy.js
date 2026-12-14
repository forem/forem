import { locale } from '@utilities/locale';
import { copyToClipboard } from '@utilities/runtime';

const COPY_RESET_MS = 2000;
const COPY_FAILED_RESET_MS = 4000;
const SVG_NS = 'http://www.w3.org/2000/svg';
const COPY_ICON_PATH =
  'M7 6V3a1 1 0 011-1h12a1 1 0 011 1v14a1 1 0 01-1 1h-3v3c0 .552-.45 1-1.007 1H4.007A1 1 0 013 21l.003-14c0-.552.45-1 1.007-1H7zm2 0h8v10h2V4H9v2zm-2 5v2h6v-2H7zm0 4v2h6v-2H7z';
const CHECK_ICON_PATH =
  'M10 15.172l9.192-9.193 1.415 1.414L10 18l-6.364-6.364 1.414-1.414 4.95 4.95z';

const resetTimers = new WeakMap();
const requestIds = new WeakMap();

function tCopy(key, fallback) {
  const translated = locale(`core.${key}`);
  return translated.startsWith('[missing ') ? fallback : translated;
}

function getCopyStrings() {
  return {
    copyLabel: tCopy('copy_code', 'Copy code'),
    copiedLabel: tCopy('copied_code', 'Copied code'),
    copiedShort: tCopy('copied_code_short', 'Copied'),
    copiedStatus: tCopy('code_copied_status', 'Code copied to clipboard'),
    failedLabel: tCopy('copy_code_failed', 'Copy failed — copy manually'),
    failedStatus: tCopy(
      'copy_code_failed_status',
      'Unable to copy code. Select the code and copy manually.',
    ),
  };
}

function createIcon(pathData, modifierClass) {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('width', '20');
  svg.setAttribute('height', '20');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', `highlight-action crayons-icon ${modifierClass}`);
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('focusable', 'false');
  const path = document.createElementNS(SVG_NS, 'path');
  path.setAttribute('d', pathData);
  svg.appendChild(path);
  return svg;
}

function createCopyButton() {
  const { copyLabel } = getCopyStrings();
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'highlight__panel-action js-copy-code-action';
  button.setAttribute('aria-label', copyLabel);
  button.setAttribute('title', copyLabel);

  const label = document.createElement('span');
  label.className = 'highlight-action__label';
  label.setAttribute('aria-hidden', 'true');
  label.textContent = copyLabel;

  const status = document.createElement('span');
  status.className = 'screen-reader-only js-copy-code-status';
  status.setAttribute('role', 'status');
  status.setAttribute('aria-live', 'polite');

  button.append(
    createIcon(COPY_ICON_PATH, 'highlight-action--copy'),
    createIcon(CHECK_ICON_PATH, 'highlight-action--copied'),
    label,
    status,
  );
  return button;
}

export function extractCodeText(codeBlock) {
  const codeEl = codeBlock?.querySelector('pre code, pre');
  return typeof codeEl?.textContent === 'string'
    ? codeEl.textContent.replace(/\r?\n$/, '')
    : '';
}

function clearCopyTimer(button) {
  const timer = resetTimers.get(button);
  if (timer) {
    clearTimeout(timer);
    resetTimers.delete(button);
  }
}

function setCopyState(button, state) {
  const panel = button.closest('.highlight__panel');
  const labelEl = button.querySelector('.highlight-action__label');
  const status = button.querySelector('.js-copy-code-status');
  const strings = getCopyStrings();
  const isCopied = state === 'copied';
  const isFailed = state === 'failed';

  let accessibleLabel = strings.copyLabel;
  let visibleLabel = strings.copyLabel;
  let statusText = '';

  if (isCopied) {
    accessibleLabel = strings.copiedLabel;
    visibleLabel = strings.copiedShort;
    statusText = strings.copiedStatus;
  } else if (isFailed) {
    accessibleLabel = strings.failedStatus;
    visibleLabel = strings.failedLabel;
    statusText = strings.failedStatus;
  }

  button.classList.toggle('is-copied', isCopied);
  button.classList.toggle('is-copy-failed', isFailed);
  panel?.classList.toggle('highlight__panel--copied', isCopied);
  panel?.classList.toggle('highlight__panel--failed', isFailed);
  button.setAttribute('aria-label', accessibleLabel);
  button.setAttribute('title', accessibleLabel);
  if (labelEl) labelEl.textContent = visibleLabel;
  if (status) status.textContent = statusText;
}

function markCopyState(button, state, resetAfterMs) {
  clearCopyTimer(button);
  setCopyState(button, state);
  resetTimers.set(
    button,
    setTimeout(() => {
      setCopyState(button, 'idle');
      resetTimers.delete(button);
    }, resetAfterMs),
  );
}

export function resetCodeBlockCopyState(root) {
  if (typeof root?.querySelectorAll !== 'function') return;

  for (const button of root.querySelectorAll('.js-copy-code-action')) {
    clearCopyTimer(button);
    requestIds.delete(button);
    setCopyState(button, 'idle');
  }
}

function handleCopyClick(event) {
  if (event.codeBlockCopyHandled) return;
  const button = event.target?.closest?.('.js-copy-code-action');
  if (!button) return;

  event.codeBlockCopyHandled = true;
  event.preventDefault();

  const code = extractCodeText(button.closest('.js-code-highlight'));
  if (!code.trim()) return;

  const nextRequestId = (requestIds.get(button) || 0) + 1;
  requestIds.set(button, nextRequestId);

  copyToClipboard(code).then(
    () => {
      if (requestIds.get(button) !== nextRequestId) return;
      markCopyState(button, 'copied', COPY_RESET_MS);
    },
    () => {
      if (requestIds.get(button) !== nextRequestId) return;
      markCopyState(button, 'failed', COPY_FAILED_RESET_MS);
    },
  );
}

export function initializeCodeBlockCopy(root = document) {
  if (typeof root?.querySelectorAll !== 'function') return;

  for (const panel of root.querySelectorAll(
    '.js-code-highlight .highlight__panel',
  )) {
    if (panel.querySelector('.js-copy-code-action')) continue;
    if (!extractCodeText(panel.closest('.js-code-highlight')).trim()) continue;
    panel.prepend(createCopyButton());
  }

  const doc = root === document ? document : root.ownerDocument;
  const target =
    root === document || root.isConnected
      ? doc?.documentElement || doc?.body || root
      : root;
  if (!target || target.dataset?.codeBlockCopyBound === 'true') return;

  if (target.dataset) target.dataset.codeBlockCopyBound = 'true';
  target.addEventListener('click', handleCopyClick);
}
