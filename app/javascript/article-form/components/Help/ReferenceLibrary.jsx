import { h } from 'preact';
import { useEffect, useRef, useState } from 'preact/hooks';
import PropTypes from 'prop-types';
import { Icon, Modal } from '@crayons';
import SearchIcon from '@images/search.svg';
import CopyIcon from '@images/copy.svg';
import CloseIcon from '@images/x.svg';

const normalize = (value) =>
  value
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase();

// Prefer a direct name or syntax match over a mention in another entry's notes.
const searchGroups = (groups, terms) => {
  const rank = (entry, title) => {
    const fields = [
      entry.title,
      entry.code,
      entry.variants,
      title,
      entry.description,
    ].map((value) => normalize(value || ''));
    const positions = terms.map((term) =>
      fields.findIndex((field) => field.includes(term)),
    );
    return positions.includes(-1) ? Infinity : Math.max(...positions);
  };

  return groups
    .map((group) => {
      const hits = group.entries
        .map((entry) => ({ entry, rank: rank(entry, group.title) }))
        .filter((hit) => Number.isFinite(hit.rank))
        .sort((a, b) => a.rank - b.rank);
      return {
        ...group,
        entries: hits.map((hit) => hit.entry),
        rank: hits[0]?.rank,
      };
    })
    .filter((group) => group.entries.length)
    .sort((a, b) => a.rank - b.rank);
};

const Example = ({ entry, labels }) => {
  const [feedback, setFeedback] = useState('');
  const timer = useRef();
  useEffect(() => () => clearTimeout(timer.current), []);

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(entry.code);
      setFeedback(labels.copied);
    } catch {
      setFeedback(labels.select);
    }
    clearTimeout(timer.current);
    timer.current = setTimeout(() => setFeedback(''), 3000);
  };

  return (
    <section className="reference-example">
      <div className="reference-example__heading">
        <h4>{entry.title}</h4>
        <button
          type="button"
          onClick={copy}
          aria-label={`${labels.copy} · ${entry.title}`}
        >
          <Icon src={CopyIcon} aria-hidden="true" />
          {feedback === labels.copied ? labels.copied : labels.copy}
        </button>
      </div>
      {entry.description && <p>{entry.description}</p>}
      <pre>
        <code>{entry.code}</code>
      </pre>
      {entry.variants && (
        <p className="reference-example__options">
          <strong>{labels.variants}</strong> · {entry.variants}
        </p>
      )}
      <span
        role="status"
        className={feedback === labels.select ? '' : 'screen-reader-only'}
      >
        {feedback}
      </span>
    </section>
  );
};

Example.propTypes = {
  entry: PropTypes.object.isRequired,
  labels: PropTypes.object.isRequired,
};

export const ReferenceLibrary = ({ library, markdown, onClose }) => {
  const { labels, groups } = library;
  const [query, setQuery] = useState('');
  const [category, setCategory] = useState('');
  const results = useRef(null);
  const search = useRef(null);
  const terms = normalize(query.trim()).split(/\s+/).filter(Boolean);
  const sections = groups.filter((group) => group.markdown === markdown);
  // Search across both guides, even when starting from a specific category.
  const matches = terms.length
    ? searchGroups(groups, terms)
    : sections.filter((group) => !category || category === group.title);
  const count = matches.reduce(
    (total, group) => total + group.entries.length,
    0,
  );

  useEffect(() => {
    search.current.focus();
  }, []);

  const resetSearch = () => {
    setQuery('');
    setCategory('');
    results.current.scrollTop = 0;
    search.current.focus();
  };

  return (
    <Modal
      title={markdown ? labels.markdown : labels.embeds}
      className="article-editor__library"
      size="large"
      noPadding
      backdropDismissible
      onClose={onClose}
    >
      <div className="reference-tools">
        <div className="reference-search">
          <Icon src={SearchIcon} aria-hidden="true" />
          <input
            maxLength={160}
            type="search"
            ref={search}
            value={query}
            aria-label={labels.search}
            placeholder={labels.search}
            autoComplete="off"
            onInput={(event) => {
              // The parent form tracks any bubbling input as a draft edit.
              event.stopPropagation();
              setQuery(event.currentTarget.value);
              results.current.scrollTop = 0;
            }}
            onKeyDown={(event) => {
              if (event.isComposing) return;
              if (event.key === 'Escape') {
                event.preventDefault();
                event.stopPropagation();
                if (query) resetSearch();
                else onClose();
              } else if (event.key === 'Enter' || event.key === 'ArrowDown') {
                event.preventDefault();
                results.current.querySelector('button')?.focus();
              }
            }}
          />
          {query && (
            <button
              type="button"
              onClick={resetSearch}
              aria-label={labels.clear}
            >
              <Icon src={CloseIcon} aria-hidden="true" />
            </button>
          )}
        </div>
        {!terms.length && (
          <div className="reference-filters">
            {['', ...sections.map((group) => group.title)].map((title) => (
              <button
                type="button"
                key={title}
                aria-pressed={category === title}
                onClick={() => {
                  setCategory(title);
                  results.current.scrollTop = 0;
                }}
              >
                {title || labels.all}
              </button>
            ))}
          </div>
        )}
        <div
          role="status"
          className={terms.length ? 'reference-count' : 'screen-reader-only'}
        >
          {labels.results} · {count}
        </div>
      </div>
      <div ref={results} className="reference-results">
        {matches.map((group) => (
          <section key={group.title}>
            <h3>
              {group.title} <span>{group.entries.length}</span>
            </h3>
            {group.intro && <p className="reference-intro">{group.intro}</p>}
            {group.entries.map((entry) => (
              <Example key={entry.title} entry={entry} labels={labels} />
            ))}
          </section>
        ))}
        {!count && (
          <div className="reference-empty">
            <h3>{labels.empty}</h3>
            <p>{labels.tip}</p>
            <button type="button" onClick={resetSearch}>
              {labels.clear}
            </button>
          </div>
        )}
      </div>
    </Modal>
  );
};

ReferenceLibrary.propTypes = {
  library: PropTypes.object.isRequired,
  markdown: PropTypes.bool.isRequired,
  onClose: PropTypes.func.isRequired,
};
