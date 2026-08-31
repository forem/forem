// "written by AI engineers" is about people, not a tool
const AI =
  '(?:an? )?(?:ai|chatgpt|claude|gemini|copilot|llm|gpt)\\b(?! (?:developer|engineer|enthusiast|expert|founder|professional|researcher|student|team)s?\\b)';
const VERB =
  '(?:written|drafted|generated|edited|created|researched|polished|translated|produced|assisted|prepared)';
const HELP = '(?:(?:help|assistance|support) (?:of|from) )?';
const MADE_WITH_AI = `${VERB} (by|with|using) (?:the )?${HELP}${AI}`;

// "This post was written with AI assistance"
const SENTENCE = new RegExp(
  `\\b(?:this|the) (?:article|post|piece|blog post|story|tutorial|guide|draft|text|write-?up) (?:and [\\w ]{1,30} )?(?:was|is|were|has been) (?:(?!not\\b|never\\b|about\\b)[\\w-]+ ){0,2}${MADE_WITH_AI}`,
  'i',
);
// "*Drafted with help from Claude.*" on a line of its own
const LINE_START = new RegExp(`^[\\s*_>(#-]*${MADE_WITH_AI}`, 'im');
// Text that AI chat tools leave behind when their output is pasted
const LEFTOVER =
  /utm_source=(?:chatgpt|openai|copilot|perplexity|claude|gemini)[\w.]*|oaicite|oai_citation|\bturn\d+(?:search|view|news|fetch)\d+|\[cite_start\]|\bas an ai (?:language )?model,/i;

const CODE = /```[\s\S]*?(?:```|$)|`[^`\n]*`/g;

/**
 * Finds text in a post which plainly says or shows that AI was involved. This is
 * deliberately not an AI-writing detector: it never judges style, so every
 * suggestion can be backed by quoting the author's own post.
 *
 * @param {string} bodyMarkdown
 * @returns {{level: string, excerpt: string} | null}
 */
export function findAiEvidence(bodyMarkdown) {
  const text = (bodyMarkdown || '').replace(CODE, ' ');
  const statement = text.match(SENTENCE) || text.match(LINE_START);
  if (statement) {
    return {
      level:
        statement[1].toLowerCase() === 'by' ? 'fully_autonomous' : 'some_ai',
      excerpt: statement[0].replace(/^[\s*_>(#-]+/, ''),
    };
  }
  const leftover = text.match(LEFTOVER);
  return leftover ? { level: 'some_ai', excerpt: leftover[0] } : null;
}
