import { h } from 'preact';
import { useLayoutEffect, useRef, useState } from 'preact/hooks';
import PropTypes from 'prop-types';
import { createLoader } from '../dashboard/loader';
import { request } from '@utilities/http';

export function SingleRepo({ githubIdCode, name, fork, featured, labels }) {
  const [selected, setSelected] = useState(featured);
  const [saving, setSaving] = useState(false);
  const [failed, setFailed] = useState(false);
  const save = useRef();

  useLayoutEffect(() => {
    const lifetime = new AbortController();
    save.current = createLoader(lifetime.signal, {
      setLoading: setSaving,
      onError: () => setFailed(true),
      async load(signal, next) {
        setFailed(false);
        const response = await request('/github_repos/update_or_create', {
          method: 'POST',
          signal,
          body: {
            github_repo: JSON.stringify({
              github_id_code: githubIdCode,
              featured: next,
            }),
          },
        });
        const data = await response.json();
        if (!response.ok || typeof data.featured !== 'boolean')
          throw new Error();
        if (!signal.aborted) setSelected(data.featured);
      },
    });
    return () => lifetime.abort();
  }, [githubIdCode]);

  const action = selected ? labels.remove : labels.select;
  return (
    <div
      className={
        selected
          ? 'github-repo-row github-repo-row-featured'
          : 'github-repo-row'
      }
    >
      <div className="settings-row">
        <div className="flex-1">
          {name}{' '}
          {fork && (
            <span className="c-indicator c-indicator--warning">
              {labels.fork}
            </span>
          )}
        </div>
        <button
          type="button"
          id={`github-repo-button-${githubIdCode}`}
          className="crayons-btn crayons-btn--secondary crayons-btn--s"
          disabled={saving}
          aria-busy={saving}
          aria-label={`${action} ${name}`}
          onClick={() => save.current(!selected)}
        >
          {action}
        </button>
      </div>
      {failed && <p role="alert">{labels.save_error}</p>}
    </div>
  );
}

SingleRepo.propTypes = {
  name: PropTypes.string.isRequired,
  githubIdCode: PropTypes.number.isRequired,
  fork: PropTypes.bool.isRequired,
  featured: PropTypes.bool.isRequired,
  labels: PropTypes.object.isRequired,
};
