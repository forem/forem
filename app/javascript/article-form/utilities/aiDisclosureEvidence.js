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

// A code fence, which may sit in a quote or a list item
const FENCE = /^[ \t>]*(?:(?:[-*+]|\d+[.)])[ \t]+)?(`{3,}|~{3,})(.*)$/;
const INDENTED_CODE = /^(?:(?: {4}|\t).*(?:\n|$))+/;

function withoutFencedCode(markdown) {
  let openFence = null;
  const lines = markdown.split(/\r?\n/).map((line) => {
    const [, fence, rest] = line.match(FENCE) || [];
    if (openFence) {
      const closes = fence?.startsWith(openFence) && rest.trim() === '';
      if (closes) openFence = null;
      return '';
    }
    // Backticks later on the line make it inline code
    if (fence && !(fence[0] === '`' && rest.includes('`'))) {
      openFence = fence;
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

function withoutCode(markdown) {
  return withoutFencedCode(markdown)
    .split(/\n(?:[ \t]*\n)+/)
    .map((paragraph) => withoutInlineCode(paragraph.replace(INDENTED_CODE, '')))
    .join('\n\n');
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
