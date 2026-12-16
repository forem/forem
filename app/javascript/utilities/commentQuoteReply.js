import { checkUserLoggedIn } from './checkUserLoggedIn';
import { isFormField } from './keyboardShortcuts';

const QUOTE_TTL_MS = 2000;
export const MAX_QUOTE_LENGTH = 20000;
const QUOTE_BODY_SELECTOR = '.comment__body, .notification__preview__inner';
const IGNORED_ELEMENT_SELECTOR =
  'script, style, .hidden, [hidden], .highlight__panel';
const LIQUID_TOKEN_REGEX = /(\{%.*?%\}|\{\{.*?\}\}|\{%|\{\{)/g;
const HTML_ENTITY_REGEX = /&(?=#?(?:[A-Za-z][A-Za-z0-9]*|\d+|x[0-9A-Fa-f]+);)/g;
const PARAGRAPH_BLOCK_TAGS = new Set(
  'P BLOCKQUOTE PRE H1 H2 H3 H4 H5 H6 UL OL TABLE FIGURE'.split(' '),
);
const LINE_BLOCK_TAGS = new Set(
  'DIV LI TR DT DD SECTION ARTICLE HEADER FOOTER DETAILS SUMMARY FIGCAPTION HR'.split(
    ' ',
  ),
);

function getPendingQuotes() {
  if (!(window.__foremPendingCommentQuotes instanceof WeakMap)) {
    window.__foremPendingCommentQuotes = new WeakMap();
  }
  return window.__foremPendingCommentQuotes;
}

function elementForNode(node) {
  return node?.nodeType === Node.ELEMENT_NODE ? node : node?.parentElement;
}

function isAsciiAlnum(ch) {
  if (!ch) return false;
  const code = ch.charCodeAt(0);
  return (
    (code >= 48 && code <= 57) ||
    (code >= 65 && code <= 90) ||
    (code >= 97 && code <= 122)
  );
}

function wrapInlineCode(text) {
  if (!text.includes('`')) return `\`${text}\``;
  if (!text.includes('``')) {
    const pad = text.startsWith('`') || text.endsWith('`') ? ' ' : '';
    return `\`\`${pad}${text}${pad}\`\``;
  }
  return null;
}

function escapePlainMarkdownChunk(chunk) {
  let result = chunk
    .replace(/[\\`*[\]<|]/g, '\\$&')
    .replace(/~{2,}/g, (match) => '\\~'.repeat(match.length))
    .replace(HTML_ENTITY_REGEX, '\\&');

  if (!result.includes('_')) return result;
  let out = '';
  for (let i = 0; i < result.length; i += 1) {
    const needsEscape =
      result[i] === '_' &&
      (!isAsciiAlnum(result[i - 1]) || !isAsciiAlnum(result[i + 1]));
    out += needsEscape ? '\\_' : result[i];
  }
  return out;
}

function escapeMarkdownInline(text) {
  if (!text.includes('{%') && !text.includes('{{')) {
    return escapePlainMarkdownChunk(text);
  }
  return text
    .split(LIQUID_TOKEN_REGEX)
    .map((part, index) => {
      if (index % 2 === 0) return escapePlainMarkdownChunk(part);
      return (
        wrapInlineCode(part) ||
        `\`${part.slice(0, 2)}\`${escapePlainMarkdownChunk(part.slice(2))}`
      );
    })
    .join('');
}

function escapeMarkdownLineStart(line) {
  const result = line.replace(/^(?:[ ]{4,}|[ \t]*\t[ \t]*)/, '   ');
  if (/^[ \t]*[#>-]/.test(result)) {
    return result.replace(/^([ \t]*)([#>-])/, '$1\\$2');
  }
  if (/^[ \t]*\+(?=[ \t]|$)/.test(result)) {
    return result.replace(/^([ \t]*)\+/, '$1\\+');
  }
  if (/^[ \t]*=+[ \t]*$/.test(result)) {
    return result.replace(/^([ \t]*)(=+[ \t]*)$/, '$1\\$2');
  }
  if (/^[ \t]*\d+\.(?=[ \t]|$)/.test(result)) {
    return result.replace(/^([ \t]*\d+)\./, '$1\\.');
  }
  return result;
}

function renderSegmentValue(type, raw, isLineStart) {
  if (!raw) return '';
  if (type === 'code') {
    if (!raw.trim()) return raw;
    const wrapped = wrapInlineCode(raw);
    if (wrapped) return wrapped;
  }
  const escaped = escapeMarkdownInline(raw);
  return isLineStart && raw.trim() ? escapeMarkdownLineStart(escaped) : escaped;
}

function normalizeSegmentLines(rawLines) {
  const cleaned = rawLines.map((line) => {
    const merged = [];
    for (const seg of line) {
      if (!seg.value) continue;
      const prev = merged[merged.length - 1];
      if (prev && prev.type === seg.type) {
        prev.value += seg.value;
      } else {
        merged.push({ type: seg.type, value: seg.value });
      }
    }
    while (merged.length && !merged[merged.length - 1].value.trim()) {
      merged.pop();
    }
    if (!merged.length) return [];
    const last = merged[merged.length - 1];
    last.value = last.value.replace(/[ \t]+$/g, '');
    if (!last.value) merged.pop();
    if (!merged.some((seg) => seg.value.trim())) return [];
    if (merged[0].type === 'text') {
      merged[0].value = merged[0].value.replace(
        /^(?:[ ]{4,}|[ \t]*\t[ \t]*)/,
        '   ',
      );
    }
    return merged;
  });

  while (cleaned.length && !cleaned[0].length) cleaned.shift();
  while (cleaned.length && !cleaned[cleaned.length - 1].length) cleaned.pop();
  if (!cleaned.length) return [];

  if (cleaned.length === 1) {
    const line = cleaned[0];
    while (line.length && line[0].type === 'text' && !line[0].value.trim()) {
      line.shift();
    }
    if (line.length && line[0].type === 'text') {
      line[0] = {
        type: 'text',
        value: line[0].value.replace(/^[ \t]+/g, ''),
      };
    }
  }

  const normalized = [];
  for (const line of cleaned) {
    const isBlank = !line.length;
    if (isBlank && normalized[normalized.length - 1]?.length === 0) continue;
    normalized.push(isBlank ? [] : line);
  }
  return normalized;
}

function renderSegmentLine(segments) {
  let out = '';
  let seenNonEmpty = false;
  for (const seg of segments) {
    if (!seg.value) continue;
    out += renderSegmentValue(seg.type, seg.value, !seenNonEmpty);
    if (seg.value.trim()) seenNonEmpty = true;
  }
  return out;
}

function sliceSafeUtf16(str, maxLen) {
  if (str.length <= maxLen) return str;
  if (maxLen <= 0) return '';
  const code = str.charCodeAt(maxLen - 1);
  return str.slice(0, code >= 0xd800 && code <= 0xdbff ? maxLen - 1 : maxLen);
}

function renderTruncatedLine(segments, maxContentLen) {
  let out = '';
  let seenNonEmpty = false;

  for (const seg of segments) {
    if (!seg.value) continue;
    const remaining = maxContentLen - out.length;
    if (remaining <= 0) break;

    const isLineStart = !seenNonEmpty;
    const full = renderSegmentValue(seg.type, seg.value, isLineStart);
    if (full.length <= remaining) {
      out += full;
      if (seg.value.trim()) seenNonEmpty = true;
      continue;
    }

    let lo = 0;
    let hi = seg.value.length;
    let best = '';
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      const candidateRaw = sliceSafeUtf16(seg.value, mid).replace(
        /[ \t]+$/g,
        '',
      );
      const candidate = candidateRaw
        ? renderSegmentValue(seg.type, candidateRaw, isLineStart)
        : '';
      if (candidate.length <= remaining) {
        best = candidate;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    out += best;
    break;
  }

  return out.replace(/[ \t]+$/g, '');
}

function formatLinesAsBlockquote(rawLines, maxLength = MAX_QUOTE_LENGTH) {
  const lines = normalizeSegmentLines(rawLines);
  if (!lines.length) return '';

  const renderedLines = lines.map((segs) =>
    segs.length ? `> ${renderSegmentLine(segs)}` : '>',
  );
  const full = `${renderedLines.join('\n')}\n\n`;
  if (full.length <= maxLength) return full;

  const kept = [];
  let usedLen = 0;
  for (let i = 0; i < renderedLines.length; i += 1) {
    const sepLen = kept.length ? 1 : 0;
    const line = renderedLines[i];
    if (usedLen + sepLen + line.length + 8 <= maxLength) {
      kept.push(line);
      usedLen += sepLen + line.length;
      continue;
    }

    const remainingForLine = maxLength - usedLen - sepLen - 7;
    if (lines[i].length && (kept.length === 0 || remainingForLine >= 24)) {
      const truncated = renderTruncatedLine(
        lines[i],
        Math.max(0, remainingForLine),
      );
      if (truncated) {
        kept.push(`> ${truncated}...`);
        return `${kept.join('\n')}\n\n`;
      }
    }
    break;
  }

  while (kept.length && kept[kept.length - 1] === '>') kept.pop();
  return kept.length ? `${kept.join('\n')}\n> ...\n\n` : '> ...\n\n';
}

export function formatMarkdownBlockquote(text, maxLength = MAX_QUOTE_LENGTH) {
  if (typeof text !== 'string') return '';
  const rawLines = text
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line) => (line ? [{ type: 'text', value: line }] : []));
  return formatLinesAsBlockquote(rawLines, maxLength);
}

function nextNodeAfter(node, root) {
  let current = node;
  while (current && current !== root) {
    if (current.nextSibling) return current.nextSibling;
    current = current.parentNode;
  }
  return null;
}

function hasOnlyEmptyTrailingBoundary(bodyElement, range) {
  const { endContainer, endOffset } = range;
  if (!endContainer || !bodyElement.parentNode) return false;

  const pos = bodyElement.compareDocumentPosition(endContainer);
  const endIsAncestor = Boolean(pos & Node.DOCUMENT_POSITION_CONTAINS);
  const endFollows = Boolean(pos & Node.DOCUMENT_POSITION_FOLLOWING);
  if (!endIsAncestor && !(endFollows && endOffset === 0)) return false;

  const stopNode = endIsAncestor
    ? endContainer.childNodes[endOffset] || null
    : endContainer;
  let root;
  try {
    const tail = document.createRange();
    tail.setStartAfter(bodyElement);
    const { startContainer, startOffset } = tail;
    tail.setEnd(endContainer, endOffset);
    if (
      tail.startContainer !== startContainer ||
      tail.startOffset !== startOffset
    ) {
      return false;
    }
    if (tail.collapsed) return true;
    root = tail.commonAncestorContainer;
  } catch {
    return false;
  }

  let node = nextNodeAfter(bodyElement, root);
  while (node) {
    if (node === stopNode) return true;
    if (node.nodeType === Node.ELEMENT_NODE) {
      if (node.matches(IGNORED_ELEMENT_SELECTOR)) {
        if (stopNode && node.contains(stopNode)) return true;
        node = nextNodeAfter(node, root);
        continue;
      }
      if (node.firstChild) {
        node = node.firstChild;
        continue;
      }
    } else if (node.nodeType === Node.TEXT_NODE && node.nodeValue?.trim()) {
      return false;
    }
    node = nextNodeAfter(node, root);
  }
  return endIsAncestor && stopNode === null;
}

function isRangeWithin(range, bodyElement) {
  if (!range || !bodyElement.contains(range.startContainer)) return false;
  if (
    range.startContainer === bodyElement &&
    range.startOffset >= bodyElement.childNodes.length
  ) {
    return false;
  }
  if (bodyElement.contains(range.endContainer)) return true;
  return hasOnlyEmptyTrailingBoundary(bodyElement, range);
}

function getValidatedSelection(bodyElement) {
  if (!bodyElement || typeof window.getSelection !== 'function') return null;
  const selection = window.getSelection();
  if (!selection || selection.isCollapsed || !selection.rangeCount) return null;

  for (let i = 0; i < selection.rangeCount; i += 1) {
    if (!isRangeWithin(selection.getRangeAt(i), bodyElement)) {
      return null;
    }
  }
  return selection;
}

export function getSelectedTextWithin(bodyElement) {
  const selection = getValidatedSelection(bodyElement);
  if (!selection) return '';
  const text = selection.toString();
  return text.trim() ? text : '';
}

function isRangeEntirelyWithinCode(range) {
  const startCode = elementForNode(range.startContainer)?.closest?.(
    'code, pre',
  );
  if (!startCode) return false;
  if (startCode.contains(range.endContainer)) return true;
  return hasOnlyEmptyTrailingBoundary(startCode, range);
}

function collectCodeText(node) {
  if (node.nodeType === Node.TEXT_NODE) return node.nodeValue || '';
  if (node.nodeType !== Node.ELEMENT_NODE) return '';
  if (node.matches(IGNORED_ELEMENT_SELECTOR)) return '';
  if (node.tagName === 'BR') return '\n';

  let out = '';
  for (const child of node.childNodes) out += collectCodeText(child);
  return out;
}

function rangeTouchesCode(range, bodyElement) {
  if (elementForNode(range.startContainer)?.closest?.('code, pre')) return true;

  const endInBody = bodyElement.contains(range.endContainer);
  const endEl =
    endInBody &&
    (range.endOffset > 0 || range.endContainer === range.startContainer)
      ? elementForNode(range.endContainer)
      : null;
  if (endEl?.closest?.('code, pre')) return true;

  const commonEl = elementForNode(range.commonAncestorContainer);
  if (!commonEl) return false;
  if (commonEl.closest?.('code, pre')) return true;
  if (!commonEl.querySelector?.('code, pre')) return false;

  const fragment = range.cloneContents();
  return Array.from(fragment.querySelectorAll?.('code, pre') || []).some(
    (el) =>
      !el.closest?.(IGNORED_ELEMENT_SELECTOR) && collectCodeText(el).trim(),
  );
}

function appendFragmentToLines(fragment, lines) {
  const currentLine = () => lines[lines.length - 1];
  const hasContent = (line) => line.some((seg) => seg.value.trim());
  const startNewLine = () => {
    if (hasContent(currentLine())) lines.push([]);
  };
  const startNewParagraph = () => {
    startNewLine();
    if (
      lines.length >= 2 &&
      !hasContent(currentLine()) &&
      hasContent(lines[lines.length - 2])
    ) {
      lines.push([]);
    }
  };

  const walk = (node) => {
    if (node.nodeType === Node.TEXT_NODE) {
      const normalized = (node.nodeValue || '')
        .replace(/[\r\n]+/g, ' ')
        .replace(/[ \t]{2,}/g, ' ');
      if (!normalized || (!normalized.trim() && !currentLine().length)) return;
      currentLine().push({ type: 'text', value: normalized });
      return;
    }

    if (node.nodeType !== Node.ELEMENT_NODE) {
      for (const child of node.childNodes) walk(child);
      return;
    }
    if (node.matches(IGNORED_ELEMENT_SELECTOR)) return;

    const { tagName } = node;
    if (tagName === 'BR') {
      lines.push([]);
      return;
    }
    if (tagName === 'PRE' || tagName === 'CODE') {
      if (tagName === 'PRE') startNewParagraph();
      collectCodeText(node)
        .replace(/\r\n?/g, '\n')
        .split('\n')
        .forEach((codeLine, idx) => {
          if (idx > 0) lines.push([]);
          if (codeLine) currentLine().push({ type: 'code', value: codeLine });
        });
      if (tagName === 'PRE') startNewParagraph();
      return;
    }

    const isParagraph = PARAGRAPH_BLOCK_TAGS.has(tagName);
    const isBlock = LINE_BLOCK_TAGS.has(tagName);
    if (isParagraph) startNewParagraph();
    else if (isBlock) startNewLine();
    for (const child of node.childNodes) walk(child);
    if (isParagraph) startNewParagraph();
    else if (isBlock) startNewLine();
  };

  walk(fragment);
}

export function getSelectedBlockquoteWithin(
  bodyElement,
  maxLength = MAX_QUOTE_LENGTH,
) {
  const selection = getValidatedSelection(bodyElement);
  if (!selection) return '';

  const plainText = selection.toString();
  if (!plainText.trim()) return '';

  let anyTouchesCode = false;
  let allWithinCode = true;
  for (let i = 0; i < selection.rangeCount; i += 1) {
    const range = selection.getRangeAt(i);
    if (rangeTouchesCode(range, bodyElement)) anyTouchesCode = true;
    if (!isRangeEntirelyWithinCode(range)) allWithinCode = false;
  }

  if (!anyTouchesCode) {
    return formatMarkdownBlockquote(plainText, maxLength);
  }
  if (allWithinCode) {
    const rawLines = plainText
      .replace(/\r\n?/g, '\n')
      .split('\n')
      .map((line) => (line ? [{ type: 'code', value: line }] : []));
    return formatLinesAsBlockquote(rawLines, maxLength);
  }

  const lines = [[]];
  for (let i = 0; i < selection.rangeCount; i += 1) {
    if (i > 0 && lines[lines.length - 1].length) lines.push([]);
    const range = selection.getRangeAt(i);
    if (isRangeEntirelyWithinCode(range)) {
      range
        .toString()
        .replace(/\r\n?/g, '\n')
        .split('\n')
        .forEach((codeLine, idx) => {
          if (idx > 0) lines.push([]);
          if (codeLine) {
            lines[lines.length - 1].push({ type: 'code', value: codeLine });
          }
        });
    } else {
      appendFragmentToLines(range.cloneContents(), lines);
    }
  }
  return formatLinesAsBlockquote(lines, maxLength);
}

function clearPendingQuote(replyButton) {
  if (!replyButton) return;
  const pendingQuotes = getPendingQuotes();
  const existing = pendingQuotes.get(replyButton);
  if (existing) {
    existing.cleanup?.();
    pendingQuotes.delete(replyButton);
  }
}

function setPendingQuote(replyButton, entry) {
  clearPendingQuote(replyButton);
  const pendingQuotes = getPendingQuotes();

  if (entry.via === 'pointerdown' || entry.via === 'mousedown') {
    const upEvent = entry.via === 'pointerdown' ? 'pointerup' : 'mouseup';
    const cleanup = () => {
      window.removeEventListener(upEvent, onRelease, true);
      if (entry.via === 'pointerdown') {
        window.removeEventListener('pointercancel', onCancel, true);
      }
    };
    const deleteIfCurrent = () => {
      cleanup();
      if (pendingQuotes.get(replyButton) === entry) {
        pendingQuotes.delete(replyButton);
      }
    };
    const matchesPointer = (event) =>
      entry.via !== 'pointerdown' ||
      entry.pointerId == null ||
      event?.pointerId === entry.pointerId;
    const onCancel = (event) => {
      if (matchesPointer(event)) deleteIfCurrent();
    };
    const onRelease = (event) => {
      if (!matchesPointer(event)) return;
      if (
        !(event.target instanceof Node) ||
        !replyButton.contains(event.target)
      ) {
        deleteIfCurrent();
      } else {
        cleanup();
      }
    };

    entry.cleanup = cleanup;
    window.addEventListener(upEvent, onRelease, true);
    if (entry.via === 'pointerdown') {
      window.addEventListener('pointercancel', onCancel, true);
    }
  }

  pendingQuotes.set(replyButton, entry);
}

function captureQuoteForButton(
  replyButton,
  containerSelector,
  bodySelector,
  via,
  pointerId = null,
) {
  const now = Date.now();
  const existing = getPendingQuotes().get(replyButton);
  if (
    via === 'mousedown' &&
    existing?.via === 'pointerdown' &&
    now - existing.capturedAt <= QUOTE_TTL_MS
  ) {
    return;
  }

  const body = replyButton
    .closest(containerSelector)
    ?.querySelector(bodySelector);
  const blockquote = getSelectedBlockquoteWithin(body);
  if (blockquote) {
    setPendingQuote(replyButton, {
      blockquote,
      text: getSelectedTextWithin(body),
      capturedAt: now,
      via,
      pointerId,
    });
  } else {
    clearPendingQuote(replyButton);
  }
}

function isNonPointerActivationEvent(event) {
  return Boolean(
    event?.isTrusted &&
    event.detail === 0 &&
    (!event.pointerType || event.pointerType === ''),
  );
}

export function consumeCapturedQuote(
  replyButton,
  containerSelector,
  bodySelector,
  event = null,
) {
  const entry = replyButton ? getPendingQuotes().get(replyButton) : null;
  if (replyButton) clearPendingQuote(replyButton);

  if (
    entry &&
    Date.now() - entry.capturedAt <= QUOTE_TTL_MS &&
    !(entry.via !== 'keyboard' && isNonPointerActivationEvent(event))
  ) {
    return entry.blockquote || formatMarkdownBlockquote(entry.text);
  }

  const body = replyButton
    ?.closest(containerSelector)
    ?.querySelector(bodySelector);
  return getSelectedBlockquoteWithin(body);
}

export function applyQuotedReply(
  textarea,
  selectedText,
  { preformatted = false } = {},
) {
  if (!textarea || !selectedText || textarea.value.trim()) return false;

  const blockquote = preformatted
    ? selectedText
    : formatMarkdownBlockquote(selectedText);
  if (!blockquote) return false;

  textarea.value = blockquote;
  textarea.setSelectionRange?.(blockquote.length, blockquote.length);
  textarea.dispatchEvent(new Event('input', { bubbles: true }));
  window.getSelection?.()?.removeAllRanges?.();
  return true;
}

export function focusReplyWithQuote(textarea, quotedText, options = {}) {
  if (!textarea) return;
  const textareaId = textarea.id;
  const originalForm = textarea.closest?.('form') || null;
  const didQuote = applyQuotedReply(textarea, quotedText, options);
  const insertedQuote = didQuote ? textarea.value : '';
  textarea.focus();

  let trackedSelection = didQuote
    ? { start: insertedQuote.length, end: insertedQuote.length }
    : null;

  const getLiveTextarea = () =>
    (textareaId && document.getElementById(textareaId)) || textarea;

  const isReplacementTarget = (el) =>
    el === textarea ||
    (textareaId && el.id === textareaId) ||
    (originalForm &&
      el.tagName === 'TEXTAREA' &&
      el.closest?.('form') === originalForm);

  const restoreCaret = (requireActive) => {
    const liveTextarea = getLiveTextarea();
    if (
      !liveTextarea?.isConnected ||
      liveTextarea.value !== insertedQuote ||
      (requireActive && document.activeElement !== liveTextarea)
    ) {
      return;
    }
    const start = trackedSelection
      ? trackedSelection.start
      : liveTextarea.value.length;
    const end = trackedSelection
      ? trackedSelection.end
      : liveTextarea.value.length;
    liveTextarea.setSelectionRange?.(start, end);
  };

  let enhanceResult;
  if (typeof window.Forem?.initializeEnhancedCommentTextArea === 'function') {
    enhanceResult = window.Forem.initializeEnhancedCommentTextArea(textarea);
  }

  if (didQuote) {
    restoreCaret(false);
  }

  if (
    enhanceResult &&
    typeof enhanceResult.then === 'function' &&
    textarea.isConnected
  ) {
    let originalWasActive = document.activeElement === textarea;
    const isFocusableTarget = (el) =>
      el instanceof Element &&
      typeof el.focus === 'function' &&
      !isReplacementTarget(el);
    let focusTarget =
      !originalWasActive && isFocusableTarget(document.activeElement)
        ? document.activeElement
        : null;

    const captureSelection = () => {
      if (
        textarea.isConnected &&
        typeof textarea.selectionStart === 'number' &&
        typeof textarea.selectionEnd === 'number'
      ) {
        trackedSelection = {
          start: textarea.selectionStart,
          end: textarea.selectionEnd,
        };
      }
    };
    const onBlur = (event) => {
      if (!textarea.isConnected) return;
      captureSelection();
      originalWasActive = false;
      focusTarget = isFocusableTarget(event.relatedTarget)
        ? event.relatedTarget
        : null;
    };
    const onFocus = () => {
      if (!textarea.isConnected) return;
      originalWasActive = true;
      focusTarget = null;
    };
    const onDocumentFocusIn = (event) => {
      if (
        !textarea.isConnected ||
        originalWasActive ||
        !isFocusableTarget(event.target)
      ) {
        return;
      }
      focusTarget = event.target;
    };
    const onDocumentFocusOut = (event) => {
      if (
        !textarea.isConnected ||
        originalWasActive ||
        event.target !== focusTarget
      ) {
        return;
      }
      focusTarget = isFocusableTarget(event.relatedTarget)
        ? event.relatedTarget
        : null;
    };
    const cleanup = () => {
      textarea.removeEventListener('blur', onBlur);
      textarea.removeEventListener('focus', onFocus);
      textarea.removeEventListener('select', captureSelection);
      textarea.removeEventListener('keyup', captureSelection);
      textarea.removeEventListener('mouseup', captureSelection);
      document.removeEventListener('focusin', onDocumentFocusIn, true);
      document.removeEventListener('focusout', onDocumentFocusOut, true);
    };

    textarea.addEventListener('blur', onBlur);
    textarea.addEventListener('focus', onFocus);
    textarea.addEventListener('select', captureSelection);
    textarea.addEventListener('keyup', captureSelection);
    textarea.addEventListener('mouseup', captureSelection);
    document.addEventListener('focusin', onDocumentFocusIn, true);
    document.addEventListener('focusout', onDocumentFocusOut, true);

    Promise.resolve(enhanceResult).then(
      () => {
        cleanup();
        const liveTextarea = getLiveTextarea();
        if (!originalWasActive) {
          if (
            liveTextarea !== textarea &&
            liveTextarea?.isConnected &&
            document.activeElement === liveTextarea
          ) {
            if (focusTarget?.isConnected) {
              focusTarget.focus({ preventScroll: true });
            } else {
              liveTextarea.blur();
            }
          }
          return;
        }
        if (didQuote) {
          restoreCaret(true);
        }
      },
      () => {
        cleanup();
      },
    );
  } else if (
    didQuote &&
    enhanceResult &&
    typeof enhanceResult.then === 'function'
  ) {
    Promise.resolve(enhanceResult).then(
      () => restoreCaret(true),
      () => {},
    );
  }
}

function handleQuoteReplyShortcut(event) {
  if (
    !checkUserLoggedIn() ||
    event.defaultPrevented ||
    event.repeat ||
    event.ctrlKey ||
    event.metaKey ||
    event.altKey ||
    event.shiftKey ||
    event.key?.toLowerCase() !== 'r' ||
    (event.target instanceof Node && isFormField(event.target))
  ) {
    return;
  }

  const selection = window.getSelection?.();
  if (!selection || selection.isCollapsed || !selection.rangeCount) return;

  const range = selection.getRangeAt(0);
  const body =
    elementForNode(range.commonAncestorContainer)?.closest?.(
      QUOTE_BODY_SELECTOR,
    ) || elementForNode(range.startContainer)?.closest?.(QUOTE_BODY_SELECTOR);
  const blockquote = getSelectedBlockquoteWithin(body);
  if (!blockquote) return;

  const container = body.closest(
    body.matches('.notification__preview__inner')
      ? '.notification__preview'
      : '.comment__details',
  );
  if (
    !container ||
    container.classList.contains('replying') ||
    container.dataset.replyPending === 'true'
  ) {
    return;
  }

  const replyButton = container.querySelector('.toggle-reply-form');
  if (
    !replyButton ||
    replyButton.disabled ||
    replyButton.closest('.hidden, [hidden]')
  ) {
    return;
  }

  setPendingQuote(replyButton, {
    blockquote,
    text: getSelectedTextWithin(body),
    capturedAt: Date.now(),
    via: 'keyboard',
  });
  event.preventDefault();
  replyButton.click();
}

export function bindCommentQuoteReply(
  rootElement,
  { containerSelector, bodySelector },
) {
  if (rootElement && rootElement.dataset.quoteReplyBound !== 'true') {
    rootElement.dataset.quoteReplyBound = 'true';
    const capturePointer = (via) => (event) => {
      if (typeof event.button === 'number' && event.button !== 0) return;
      const replyButton = event.target?.closest?.('.toggle-reply-form');
      if (replyButton && rootElement.contains(replyButton)) {
        captureQuoteForButton(
          replyButton,
          containerSelector,
          bodySelector,
          via,
          via === 'pointerdown' && typeof event.pointerId === 'number'
            ? event.pointerId
            : null,
        );
      }
    };
    const clearOnKeyboardActivation = (event) => {
      if (
        event.ctrlKey ||
        event.metaKey ||
        event.altKey ||
        (event.key !== 'Enter' && event.key !== ' ')
      ) {
        return;
      }
      const replyButton = event.target?.closest?.('.toggle-reply-form');
      if (replyButton && rootElement.contains(replyButton)) {
        clearPendingQuote(replyButton);
      }
    };
    rootElement.addEventListener('pointerdown', capturePointer('pointerdown'));
    rootElement.addEventListener('mousedown', capturePointer('mousedown'));
    rootElement.addEventListener('keydown', clearOnKeyboardActivation);
  }

  if (document.documentElement.dataset.commentQuoteShortcutBound !== 'true') {
    document.documentElement.dataset.commentQuoteShortcutBound = 'true';
    document.addEventListener('keydown', handleQuoteReplyShortcut);
  }
}
