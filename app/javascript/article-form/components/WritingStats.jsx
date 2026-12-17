import { h } from 'preact';
import { useMemo } from 'preact/hooks';
import PropTypes from 'prop-types';
import { locale } from '@utilities/locale';

// Matches MarkdownProcessor::ReadingTime so the estimate shown while writing is
// the same "min read" readers see on the published post.
const WORDS_READ_PER_MINUTE = 275;

// The server parses out front matter (used by the basic markdown editor)
// before calculating reading time, so it never counts towards the length.
const FRONT_MATTER =
  /^\s*---[^\S\n]*\r?\n[\s\S]*?\r?\n[^\S\n]*---[^\S\n]*(?:\r?\n|$)/;
const HAS_LETTER_OR_NUMBER = /[\p{L}\p{N}]/u;

const stripFrontMatter = (markdown) =>
  (markdown || '').replace(FRONT_MATTER, '');

/**
 * Counts whitespace-separated words the way people expect a word counter to,
 * in any script, while ignoring bare Markdown syntax such as `#`, `-` or `>`.
 */
export const countWords = (markdown) =>
  stripFrontMatter(markdown)
    .split(/\s+/)
    .filter((token) => HAS_LETTER_OR_NUMBER.test(token)).length;

/**
 * Reading time in minutes, equivalent to the server's
 * `(content.split(/\W+/).count / 275.0).ceil`, including the leading empty
 * token Ruby keeps when the content starts with a non-word character.
 */
export const estimateReadingTime = (markdown) => {
  const content = stripFrontMatter(markdown);
  const wordRuns = content.match(/\w+/g)?.length ?? 0;
  if (wordRuns === 0) return 0;

  const tokens = wordRuns + (/^\w/.test(content) ? 0 : 1);
  return Math.ceil(tokens / WORDS_READ_PER_MINUTE);
};

const formatNumber = (value) =>
  value.toLocaleString(
    document.body?.dataset.locale || document.documentElement.lang || undefined,
  );

export const WritingStats = ({ markdown }) => {
  const words = useMemo(() => countWords(markdown), [markdown]);
  const minutes = useMemo(() => estimateReadingTime(markdown), [markdown]);

  return (
    <p
      data-testid="article-form__writing-stats"
      className="hidden s:block ml-auto pl-2 fs-s color-base-60 whitespace-nowrap"
    >
      {locale('core.article_form_word_count', {
        count: words,
        words: formatNumber(words),
      })}
      {/* Published posts always show at least "1 min read" */}
      {words > 0 && (
        <span>
          <span className="color-base-30"> • </span>
          {locale('core.article_form_reading_time', {
            count: Math.max(minutes, 1),
          })}
        </span>
      )}
    </p>
  );
};

WritingStats.propTypes = {
  markdown: PropTypes.string,
};

WritingStats.displayName = 'WritingStats';
