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
const INDENTED_CODE = /^(?:(?: {4}|\t).*(?:\n|$))+/;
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

// Strip delimited spans (HTML <pre>/<code>, Liquid {% ... %}) in linear time
// without regex backtracking on unclosed openers.
function withoutDelimited(text, openRe, closeRe, tagEnd) {
  let out = '';
  let pos = 0;
  openRe.lastIndex = 0;
  let openMatch = openRe.exec(text);
  while (openMatch) {
    let from = openMatch.index + openMatch[0].length;
    if (tagEnd) {
      // Without a closing ">" anywhere ahead, no later opener can complete either
      const end = text.indexOf(tagEnd, from);
      if (end === -1) break;
      from = end + tagEnd.length;
    }
    closeRe.lastIndex = from;
    const closeMatch = closeRe.exec(text);
    if (!closeMatch) break;
    out += text.slice(pos, openMatch.index) + ' ';
    pos = closeMatch.index + closeMatch[0].length;
    openRe.lastIndex = pos;
    openMatch = openRe.exec(text);
  }
  return out + text.slice(pos);
}

function withoutHtmlAndLiquid(text) {
  let cleaned = withoutDelimited(text, /<pre\b/gi, /<\/pre>/gi, '>');
  cleaned = withoutDelimited(cleaned, /<code\b/gi, /<\/code>/gi, '>');
  return withoutDelimited(cleaned, /\{%/g, /%\}/g);
}

const quoteDepth = (line) => line.match(/^[ \t>]*/)[0].split('>').length - 1;
const expandTabs = (str) => str.replace(/\t/g, '    ');
const fenceIndent = (line, fence) =>
  expandTabs(line.slice(0, line.indexOf(fence)).split('>').pop()).length;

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
  let listContentIndent = null;
  let listDepth = 0;
  const lines = markdown.split(/\r?\n/).map((line) => {
    const depth = quoteDepth(line);
    // Leaving a quote also ends a fence or list inside it
    if (open && depth < open.depth) open = null;
    if (listContentIndent !== null && depth !== listDepth) {
      listContentIndent = null;
    }
    if (open) {
      if (closesFence(line, open)) open = null;
      return '';
    }
    const listMatch = line.match(LIST_ITEM);
    if (listMatch) {
      listContentIndent = expandTabs(listMatch[0].split('>').pop()).length;
      listDepth = depth;
    } else if (line.trim() !== '') {
      const leading = expandTabs(
        line
          .match(/^[ \t>]*/)[0]
          .split('>')
          .pop(),
      ).length;
      if (listContentIndent !== null && leading < listContentIndent) {
        listContentIndent = null;
      }
    }
    const [, listMarker, fence, rest] = line.match(FENCE) || [];
    const indent = fence ? fenceIndent(line, fence) : 0;
    const maxIndent = listContentIndent !== null ? listContentIndent + 3 : 3;
    // Indented 4+ spaces outside a list item is an indented code block, not a fence
    if (
      fence &&
      (listMarker || indent <= maxIndent) &&
      !(fence[0] === '`' && rest.includes('`'))
    ) {
      open = {
        fence,
        depth,
        indent,
      };
      return '';
    }
    return line;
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
const keepClosers = (block) =>
  (block.match(/<\/(?:pre|code)>|%\}/gi) || []).join(' ');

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
