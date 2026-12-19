import { getCursorXY } from '@utilities/textAreaUtils';

export const URL_REGEX = /^https?:\/\/\S+$/;
const POPOVER_ID = 'embed-url-popover';
const POPOVER_TIMEOUT_MS = 5000;

/**
 * Remove any existing embed popover from the DOM.
 */
/** @type {Function|null} */
let activeKeyDownCleanup = null;

function removePopover() {
  const existing = document.getElementById(POPOVER_ID);
  if (existing) existing.remove();
  if (activeKeyDownCleanup) {
    activeKeyDownCleanup();
    activeKeyDownCleanup = null;
  }
}

/**
 * Handler for when a URL is pasted into the editor.
 * Shows an inline popover near the cursor offering to convert the URL into an embed tag.
 *
 * @param {object} textAreaRef A Preact ref to the textarea element.
 */
export function handleURLPasted(textAreaRef) {
  return function (event) {
    if (!event.clipboardData) return;

    // Skip if this is a file paste (let image handler deal with it)
    if (event.clipboardData.types.includes('Files')) return;

    const pastedText = event.clipboardData.getData('text/plain').trim();
    if (!URL_REGEX.test(pastedText)) return;

    // Record cursor position before paste is applied
    const textarea = textAreaRef.current;
    if (!textarea) return;
    const insertPos = textarea.selectionStart;

    // Only offer embed when pasting on its own line — embeds are block-level content.
    // If pasting mid-paragraph, the user likely wants an inline link, not an embed.
    const textBefore = textarea.value.substring(0, insertPos);
    const lineStart = textBefore.lastIndexOf('\n') + 1;
    const textOnLineBefore = textBefore.substring(lineStart).trim();
    if (textOnLineBefore.length > 0) return;

    // Let the URL paste normally, then show the popover
    setTimeout(() => {
      removePopover();

      // Skip if the pasted URL is already inside a liquid tag (e.g. {% embed ... %})
      const currentValue = textarea.value;
      const before = currentValue.substring(0, insertPos);
      const after = currentValue.substring(insertPos + pastedText.length);
      if (before.match(/\{%\s*embed\s+$/) && after.match(/^\s*%\}/)) return;

      // Calculate position at the end of the pasted URL
      const cursorPos = insertPos + pastedText.length;
      let x = 0;
      let y = 0;
      try {
        const pos = getCursorXY({
          input: textarea,
          selectionPoint: cursorPos,
        });
        x = pos.x;
        y = pos.y;
      } catch {
        // Fallback: position below the textarea's top
        const rect = textarea.getBoundingClientRect();
        x = rect.left;
        y = rect.top + 20;
      }

      const popover = document.createElement('div');
      popover.id = POPOVER_ID;
      popover.className = 'c-autocomplete__popover absolute';
      popover.style.cssText = `
        top: calc(${y}px + 1.5rem);
        left: ${x}px;
        display: flex;
        align-items: center;
        gap: 0.5rem;
        padding: 0.375rem 0.5rem;
        width: auto;
      `;

      const label = document.createElement('span');
      label.textContent = 'Embed this link?';
      label.style.whiteSpace = 'nowrap';

      const embedBtn = document.createElement('button');
      embedBtn.textContent = 'Embed';
      embedBtn.className = 'crayons-btn crayons-btn--s';

      const dismissBtn = document.createElement('button');
      dismissBtn.textContent = 'Dismiss';
      dismissBtn.className = 'crayons-btn crayons-btn--s crayons-btn--ghost';

      const replaceWithEmbed = () => {
        const el = textAreaRef.current;
        if (!el) return;

        const { value } = el;
        const embedTag = `{% embed ${pastedText} %}`;

        // Verify the URL is still at the expected position
        if (
          value.substring(insertPos, insertPos + pastedText.length) ===
          pastedText
        ) {
          el.value =
            value.substring(0, insertPos) +
            embedTag +
            value.substring(insertPos + pastedText.length);
        } else {
          // Fallback: replace last occurrence
          const lastIndex = value.lastIndexOf(pastedText);
          if (lastIndex === -1) return;
          el.value =
            value.substring(0, lastIndex) +
            embedTag +
            value.substring(lastIndex + pastedText.length);
        }

        // Sync form state
        el.dispatchEvent(new Event('input'));
        removePopover();
      };

      embedBtn.addEventListener('click', replaceWithEmbed);
      dismissBtn.addEventListener('click', removePopover);

      popover.appendChild(label);
      popover.appendChild(embedBtn);
      popover.appendChild(dismissBtn);
      document.body.appendChild(popover);

      // Auto-dismiss after timeout
      const timeoutId = setTimeout(removePopover, POPOVER_TIMEOUT_MS);

      // Dismiss on next keypress in textarea
      const onKeyDown = () => {
        clearTimeout(timeoutId);
        removePopover();
      };
      textarea.addEventListener('keydown', onKeyDown);
      activeKeyDownCleanup = () =>
        textarea.removeEventListener('keydown', onKeyDown);
    }, 0);
  };
}

const CODE_FENCE_REGEX = /^ {0,3}(?:`{3,}|~{3,})/gm;

// Inside a fenced code block, inline code span or liquid tag, a pasted URL
// belongs verbatim.
function isInsideCodeOrLiquidTag(value, position) {
  const textBefore = value.substring(0, position);
  const fences = textBefore.match(CODE_FENCE_REGEX) || [];
  const lineBefore = textBefore.substring(textBefore.lastIndexOf('\n') + 1);
  const backticks = lineBefore.match(/`/g) || [];
  return (
    fences.length % 2 === 1 ||
    backticks.length % 2 === 1 ||
    lineBefore.lastIndexOf('{%') > lineBefore.lastIndexOf('%}')
  );
}

/**
 * Builds the Markdown link that replaces the selection when a URL is pasted
 * over it, keeping whitespace the selection picked up (e.g. from a double-click)
 * outside the brackets. Returns null when the URL should be pasted as-is:
 * nothing is selected, or the selection spans lines, is already a URL or link,
 * or sits inside code or a liquid tag.
 */
export function getMarkdownLinkForSelection(
  { value, selectionStart, selectionEnd },
  url,
) {
  const selectedText = value.substring(selectionStart, selectionEnd);
  const linkText = selectedText.trim();

  if (
    !linkText ||
    linkText.includes('\n') ||
    linkText.includes('](') ||
    URL_REGEX.test(linkText) ||
    isInsideCodeOrLiquidTag(value, selectionStart)
  ) {
    return null;
  }

  const [leadingSpace] = selectedText.match(/^\s*/);
  const [trailingSpace] = selectedText.match(/\s*$/);
  return `${leadingSpace}[${linkText}](${url})${trailingSpace}`;
}

// execCommand keeps the edit on the browser's undo stack, so Ctrl/Cmd + Z
// brings back the selected text.
function replaceSelection(textarea, text) {
  let inserted = false;
  try {
    inserted = document.execCommand('insertText', false, text);
  } catch {
    // Fall back to updating the value directly below.
  }
  if (inserted) return;

  const { selectionStart, selectionEnd, value } = textarea;
  const caret = selectionStart + text.length;
  textarea.value =
    value.substring(0, selectionStart) + text + value.substring(selectionEnd);
  textarea.setSelectionRange(caret, caret);
  textarea.dispatchEvent(new Event('input', { bubbles: true }));
}

/**
 * Turns a URL pasted over selected text into a Markdown link: pasting
 * https://example.com over "the docs" gives [the docs](https://example.com).
 * Pasting as plain text (Ctrl/Cmd + Shift + V) still pastes the bare URL.
 * Attach it before the textarea's other paste listeners: a linked paste calls
 * preventDefault() so they can skip it. Returns a function that detaches it.
 *
 * @param {HTMLTextAreaElement} textarea
 */
export function enableLinkPasteOverSelection(textarea) {
  let plainTextPasteRequested = false;

  const onKeyDown = (event) => {
    plainTextPasteRequested =
      event.shiftKey &&
      (event.ctrlKey || event.metaKey) &&
      event.key?.toLowerCase() === 'v';
  };

  const onPaste = (event) => {
    const pasteAsPlainText = plainTextPasteRequested;
    plainTextPasteRequested = false;

    // Files are left to the image paste handler.
    const { clipboardData } = event;
    if (pasteAsPlainText || !clipboardData) return;
    if (clipboardData.types?.includes?.('Files')) return;

    const url = (clipboardData.getData('text/plain') || '').trim();
    const link =
      URL_REGEX.test(url) && getMarkdownLinkForSelection(textarea, url);
    if (!link) return;

    event.preventDefault();
    replaceSelection(textarea, link);
  };

  textarea.addEventListener('keydown', onKeyDown);
  textarea.addEventListener('paste', onPaste);

  return () => {
    textarea.removeEventListener('keydown', onKeyDown);
    textarea.removeEventListener('paste', onPaste);
  };
}
