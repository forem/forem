// "written by AI engineers" is about people, not a tool
const AI =
  '(?:an? )?(?:ai|chatgpt|claude|gemini|copilot|llm|gpt)\\b(?! (?:developer|engineer|enthusiast|expert|founder|professional|researcher|student|team)s?\\b)';
const VERB =
  '(?:written|drafted|generated|edited|created|researched|polished|translated|produced|assisted|prepared)';
const HELP = '(?:(?:help|assistance|support) (?:of|from) )?';
const MADE_WITH_AI = `${VERB} (?:by|with|using) (?:the )?${HELP}${AI}`;

// "This post was written with AI assistance"
const SENTENCE = new RegExp(
  `\\b(?:this|the) (?:article|post|piece|blog post|story|tutorial|guide|draft|text|write-?up) (?:and [\\w ]{1,30} )?(?:was|is|were|has been) (?:(?!not\\b|never\\b|about\\b)[\\w-]+ ){0,2}${MADE_WITH_AI}`,
  'i',
);
// "*Drafted with help from Claude.*" on a line of its own
const LINE_PREFIX = '^[ \\t*_>(#-]*';
const LINE_START = new RegExp(`${LINE_PREFIX}${MADE_WITH_AI}`, 'im');
// Only plain authorship counts. "Edited by AI", "written by AI" with a qualifier
// such as "partially", and "written with AI" all leave room for a human author.
const FULLY_AI = new RegExp(
  `(?:^|\\b(?:was|is|were|been) )(?:(?:entirely|fully|completely|wholly|solely|primarily|mostly|automatically|autonomously) )?(?:written|generated|created|produced) by (?:the )?${AI}$`,
  'i',
);
// Text that AI chat tools leave behind when their output is pasted
const LEFTOVER =
  /utm_source=(?:chatgpt|openai|copilot|perplexity|claude|gemini)[\w.]*|oaicite|oai_citation|\bturn\d+(?:search|view|news|fetch)\d+|\[cite_start\]|\bas an ai (?:language )?model,/i;

// A code fence, which may sit in a quote or open on a list item's first line
const FENCE = /^[ \t>]*((?:[-*+]|\d+[.)])[ \t]+)?(`{3,}|~{3,})(.*)$/;
// Indented code, also inside block quotes (">" followed by 5 spaces). The
// lookahead keeps the quote prefix from giving back its optional space.
const INDENTED_CODE = /^(?:(?=((?:>[ \t]?)*))\1(?: {4}|\t).*(?:\n|$))+/;
const LIST_ITEM = /^[ \t>]*((?:[-*+]|\d+[.)])[ \t]+)/;
const YAML_LINE = /^(?:[a-zA-Z0-9_-]+[ \t]*:(?:[ \t]|$)|[ \t]+\S|#)/;

// Strip leading YAML front matter in O(n) without matching prose between two
// horizontal rules (--- ... ---) or backtracking on unclosed front matter.
function withoutFrontMatter(markdown) {
  if (!markdown.startsWith('---')) return markdown;
  const firstNewline = markdown.indexOf('\n');
  if (firstNewline === -1) return markdown;
  if (markdown.slice(3, firstNewline).replace(/\r$/, '').trim() !== '') {
    return markdown;
  }
  let pos = firstNewline + 1;
  let hasYamlKey = false;
  while (pos < markdown.length) {
    const nextNewline = markdown.indexOf('\n', pos);
    const end = nextNewline === -1 ? markdown.length : nextNewline;
    const line = markdown.slice(pos, end).replace(/\r$/, '');
    if (/^---[ \t]*$/.test(line)) {
      return hasYamlKey
        ? markdown.slice(nextNewline === -1 ? markdown.length : nextNewline + 1)
        : markdown;
    }
    if (line.trim() !== '') {
      if (!YAML_LINE.test(line)) return markdown;
      if (/^[a-zA-Z0-9_-]+[ \t]*:(?:[ \t]|$)/.test(line)) hasYamlKey = true;
    }
    if (nextNewline === -1) break;
    pos = nextNewline + 1;
  }
  return markdown;
}

// Finds the ">" that ends an HTML start tag, skipping quoted attribute values.
// Returns -1 when a "<" comes first (incomplete tag) and -2 when the text ends.
function startTagEnd(text, from) {
  let quote = '';
  for (let i = from; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === '\n') {
      // A start tag cannot span a blank line
      let j = i + 1;
      while (text[j] === ' ' || text[j] === '\t') j += 1;
      if (text[j] === '\n') return -1;
    }
    if (quote) {
      if (ch === quote) quote = '';
    } else if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (ch === '>') {
      return i;
    } else if (ch === '<') {
      return -1;
    }
  }
  return -2;
}

// Strip delimited spans (HTML <pre>/<code>, Liquid {% ... %}) in linear time
// without regex backtracking on unclosed openers.
function withoutDelimited(text, openRe, closeRe, isHtml, replacement) {
  let out = '';
  let pos = 0;
  let unresolved = 0;
  openRe.lastIndex = 0;
  let openMatch = openRe.exec(text);
  while (openMatch) {
    let from = openMatch.index + openMatch[0].length;
    if (isHtml) {
      const end = startTagEnd(text, from);
      if (end < 0) {
        // An incomplete start tag is plain text. Scans that run to the end of
        // the text are capped so unclosed quotes cannot make this quadratic.
        if (end === -2) unresolved += 1;
        if (unresolved > 8) break;
        openRe.lastIndex = openMatch.index + 1;
        openMatch = openRe.exec(text);
        continue;
      }
      from = end + 1;
    }
    closeRe.lastIndex = from;
    const closeMatch = closeRe.exec(text);
    if (!closeMatch) break;
    const inner = text.slice(from, closeMatch.index);
    out +=
      text.slice(pos, openMatch.index) +
      (replacement ? replacement(inner) : ' ');
    pos = closeMatch.index + closeMatch[0].length;
    openRe.lastIndex = pos;
    openMatch = openRe.exec(text);
  }
  return out + text.slice(pos);
}

// {% details Summary %} renders its argument as visible text, so keep it
const SUMMARY_TAG = /^[-+\s]*(?:details|spoiler|collapsible)\b([\s\S]*)$/i;
const liquidReplacement = (inner) => {
  const summary = inner.match(SUMMARY_TAG);
  if (!summary) return ' ';
  let end = summary[1].length;
  while (end > 0 && /[-+\s]/.test(summary[1][end - 1])) end -= 1;
  return ` ${summary[1].slice(0, end)} `;
};

// HTML comments are not rendered, so tags inside them must not pair up
function withoutHtmlComments(text) {
  let out = '';
  let pos = 0;
  // A comment ends at "-->" or at "--!>", as in the HTML specification
  const closeRe = /--!?>/g;
  let open = text.indexOf('<!--');
  while (open !== -1) {
    closeRe.lastIndex = open + 4;
    const close = closeRe.exec(text);
    if (!close) break;
    out += `${text.slice(pos, open)} `;
    pos = close.index + close[0].length;
    open = text.indexOf('<!--', pos);
  }
  return out + text.slice(pos);
}

function withoutHtmlAndLiquid(text) {
  let cleaned = withoutDelimited(
    withoutHtmlComments(text),
    /<pre(?=[\s/>])/gi,
    /<\/pre\s*>/gi,
    true,
  );
  cleaned = withoutDelimited(
    cleaned,
    /<code(?=[\s/>])/gi,
    /<\/code\s*>/gi,
    true,
  );
  return withoutDelimited(cleaned, /\{%/g, /%\}/g, false, liquidReplacement);
}

const quoteDepth = (line) => line.match(/^[ \t>]*/)[0].split('>').length - 1;
// Width of the indentation after the last quote marker, with tabs advancing to
// the next multiple-of-four column as in CommonMark
function indentWidth(prefix) {
  let col = 0;
  let base = 0;
  let afterQuote = false;
  for (const ch of prefix) {
    if (ch === '>') {
      col += 1;
      base = col;
      afterQuote = true;
    } else {
      col += ch === '\t' ? 4 - (col % 4) : 1;
      // A quote marker consumes one optional space column after it
      if (afterQuote) {
        if (ch === ' ' || ch === '\t') base += 1;
        afterQuote = false;
      }
    }
  }
  return col - base;
}
const fenceIndent = (line, fence) =>
  indentWidth(line.slice(0, line.indexOf(fence)));

// A closing fence is at least as long as the opening one, stands alone, and sits
// in the same quote without being indented far enough to be code itself
function closesFence(line, open) {
  const [, listMarker, fence, rest] = line.match(FENCE) || [];
  return (
    !listMarker &&
    fence?.startsWith(open.fence) &&
    rest.trim() === '' &&
    quoteDepth(line) === open.depth &&
    fenceIndent(line, fence) < open.indent + 4
  );
}

function withoutFencedCode(markdown) {
  let open = null;
  // Content indents of the enclosing list items, innermost last
  let listStack = [];
  let listDepth = 0;
  const lines = markdown.split(/\r?\n/).map((line) => {
    const depth = quoteDepth(line);
    // Leaving a quote also ends a fence or list inside it
    if (open && depth < open.depth) open = null;
    if (listStack.length && depth !== listDepth) listStack = [];
    if (open) {
      if (closesFence(line, open)) open = null;
      return '';
    }
    const prefix = line.match(/^[ \t>]*/)[0];
    const leading = indentWidth(prefix);
    // Leaving a list item restores the enclosing one rather than ending all.
    // A line holding only quote markers is blank and leaves the list alone.
    if (line.length > prefix.length) {
      while (listStack.length && leading < listStack[listStack.length - 1]) {
        listStack.pop();
      }
    }
    const parentIndent = listStack.length ? listStack[listStack.length - 1] : 0;
    const maxMarkerIndent = parentIndent + 3;
    const listMatch = line.match(LIST_ITEM);
    // A marker indented like code is not a list item
    const markerIndent = listMatch
      ? indentWidth(listMatch[0].replace(/(?:[-*+]|\d+[.)])[ \t]*$/, ''))
      : 0;
    const isListItem = listMatch && markerIndent <= maxMarkerIndent;
    if (isListItem) {
      listStack.push(indentWidth(listMatch[0]));
      listDepth = depth;
    }
    const [, listMarker, fence, rest] = line.match(FENCE) || [];
    const indent = fence ? fenceIndent(line, fence) : 0;
    const maxIndent = listStack.length
      ? listStack[listStack.length - 1] + 3
      : 3;
    // Indented 4+ spaces outside a list item is an indented code block, not a fence
    if (
      fence &&
      (listMarker ? isListItem : indent <= maxIndent) &&
      !(fence[0] === '`' && rest.includes('`'))
    ) {
      open = {
        fence,
        depth,
        indent,
      };
      return '';
    }
    // An ATX heading ends its block, so indented code may follow without a blank line
    return /^#{1,6}(?:[ \t]|$)/.test(line) ? `${line}\n` : line;
  });
  return lines.join('\n');
}

// Inline code ends at the next run of exactly as many backticks as opened it
function withoutInlineCode(paragraph) {
  const parts = paragraph.split(/(`+)/);
  const nextRun = {};
  const closers = {};
  for (let i = parts.length - 2; i > 0; i -= 2) {
    const { length } = parts[i];
    closers[i] = nextRun[length];
    nextRun[length] = i;
  }
  let text = '';
  for (let i = 0; i < parts.length; i += 1) {
    if (closers[i]) {
      text += ' ';
      i = closers[i];
    } else {
      text += parts[i];
    }
  }
  return text;
}

// Indented code inside an HTML block is still part of that block, so keep its
// closing tags for the HTML pass
const keepClosers = (block) => {
  const closers = block.match(/<\/(?:pre|code)\s*>|%\}|--!?>/gi);
  return closers ? `${closers.join(' ')}\n` : '';
};

function withoutCode(markdown) {
  const prose = withoutFencedCode(withoutFrontMatter(markdown))
    .split(/\n(?:[ \t]*\n)+/)
    .map((paragraph) =>
      withoutInlineCode(paragraph.replace(INDENTED_CODE, keepClosers)),
    )
    .join('\n\n');
  return withoutHtmlAndLiquid(prose);
}

/**
 * Finds text in a post which plainly says or shows that AI was involved. This is
 * deliberately not an AI-writing detector: it never judges style, so every
 * suggestion can be backed by quoting the author's own post.
 *
 * @param {string} bodyMarkdown
 * @returns {{level: string, excerpt: string} | null}
 */
export function findAiEvidence(bodyMarkdown) {
  const text = withoutCode(bodyMarkdown || '');
  const statement = text.match(SENTENCE) || text.match(LINE_START);
  if (statement) {
    const excerpt = statement[0].replace(new RegExp(LINE_PREFIX), '');
    return {
      level: FULLY_AI.test(excerpt) ? 'fully_autonomous' : 'some_ai',
      excerpt,
    };
  }
  const leftover = text.match(LEFTOVER);
  return leftover ? { level: 'some_ai', excerpt: leftover[0] } : null;
}
