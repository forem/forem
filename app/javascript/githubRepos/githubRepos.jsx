import { h } from 'preact';
import PropTypes from 'prop-types';
import { useState, useEffect } from 'preact/hooks';
import { createLoader } from '../dashboard/loader';
import { SingleRepo } from './singleRepo';
import { request } from '@utilities/http';

export const GithubRepos = ({ labels }) => {
  const [repos, setRepos] = useState(null);
  const [error, setError] = useState(null);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    const lifetime = new AbortController();
    let message = '';
    const load = createLoader(lifetime.signal, {
      setLoading(loading) {
        if (loading) setError(null);
      },
      onError() {
        setError(message);
        window.Honeybadger?.notify(new Error(message || labels.error));
      },
      async load(signal) {
        try {
          const response = await request('/github_repos', {
            signal,
            csrfToken: '',
          });
          const data = await response.json().catch(() => null);
          if (!response.ok || !Array.isArray(data)) {
            throw new Error(
              data?.error || response.statusText || String(response.status),
            );
          }
          if (!signal.aborted) setRepos(data);
        } catch (reason) {
          message = reason instanceof Error ? reason.message : String(reason);
          throw reason;
        }
      },
    });
    load();
    return () => lifetime.abort();
  }, [attempt, labels]);

  if (error !== null) {
    return (
      <div className="github-repos-state">
        <p role="alert">
          {labels.error} {error}
        </p>
        <button
          type="button"
          className="crayons-btn crayons-btn--secondary"
          onClick={() => setAttempt(attempt + 1)}
        >
          {labels.retry}
        </button>
      </div>
    );
  }
  if (!repos?.length) {
    return (
      <div
        role="status"
        className="github-repos-state"
        title={repos ? undefined : labels.loading}
      >
        {repos ? labels.empty : labels.loading}
      </div>
    );
  }
  return (
    <div className="github-repos" data-testid="github-repos-list">
      {repos.map((repo) => (
        <SingleRepo
          key={repo.github_id_code}
          githubIdCode={repo.github_id_code}
          name={repo.name}
          fork={repo.fork}
          featured={Boolean(repo.featured)}
          labels={labels}
        />
      ))}
    </div>
  );
};

GithubRepos.propTypes = { labels: PropTypes.object.isRequired };
GithubRepos.displayName = 'GitHub Repositories Wrapper';
