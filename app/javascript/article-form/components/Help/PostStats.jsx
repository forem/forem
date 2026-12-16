import { h } from 'preact';
import { useContext, useEffect, useState } from 'preact/hooks';
import PropTypes from 'prop-types';
import { EditorLabels } from '../../EditorLabels';
import { Icon } from '@crayons/Icons';
import PostIcon from '@images/post.svg';
import BookIcon from '@images/book.svg';

// Estimate from the draft, using the pace in MarkdownProcessor::ReadingTime.
// Never parse or rewrite the author's Markdown to produce the saved article.
const WORDS_PER_MINUTE = 275;

// Older webviews must still be able to load the editor if they can't parse
// Unicode property escapes. In that case, approximate with whitespace.
const wordPattern = (() => {
  try {
    return new RegExp("[\\p{L}\\p{N}][\\p{L}\\p{M}\\p{N}'’_-]*", 'gu');
  } catch {
    return /\S+/g;
  }
})();

const countWords = (markdown, version) => {
  if (typeof markdown !== 'string') return 0;

  // Only skip a complete front matter block at the start of a classic post.
  const body =
    version === 'v1'
      ? markdown.replace(
          /^---[ \t]*\r?\n(?:[\s\S]*?\n)?---[ \t]*(?:\r?\n|$)/,
          '',
        )
      : markdown;
  return body.match(wordPattern)?.length || 0;
};

export const PostStats = ({ bodyMarkdown, version }) => {
  const labels = useContext(EditorLabels);
  const [words, setWords] = useState(0);

  // Keep counting off the input path, including when pasting a long article.
  useEffect(() => {
    const timer = setTimeout(
      () => setWords(countWords(bodyMarkdown, version)),
      300,
    );
    return () => clearTimeout(timer);
  }, [bodyMarkdown, version]);

  return (
    <dl className="article-editor__stats">
      <div>
        <dt>
          <Icon src={PostIcon} aria-hidden="true" />
          {labels.words}
        </dt>
        <dd>{words.toLocaleString()}</dd>
      </div>
      <div>
        <dt>
          <Icon src={BookIcon} aria-hidden="true" />
          {labels.read_time}
        </dt>
        <dd>
          {Math.ceil(words / WORDS_PER_MINUTE)} <span>{labels.minutes}</span>
        </dd>
      </div>
    </dl>
  );
};

PostStats.propTypes = {
  bodyMarkdown: PropTypes.string.isRequired,
  version: PropTypes.string.isRequired,
};
