import { h, render } from 'preact';
import { mountDashboard as mountPage } from '../dashboard/mount';
import { GithubRepos } from '../githubRepos/githubRepos';

mountPage('#github-repos-container', (root, signal) => {
  const labels = JSON.parse(root.dataset.labels);
  function mount() {
    root.replaceChildren();
    render(<GithubRepos labels={labels} />, root);
    signal.addEventListener('abort', () => render(null, root), { once: true });
  }

  if (!window.IntersectionObserver) {
    mount();
    return;
  }

  // GitHub autopages the whole account. Wait until the panel is near view.
  const observer = new IntersectionObserver(
    (entries) => {
      if (!signal.aborted && entries.some((entry) => entry.isIntersecting)) {
        observer.disconnect();
        mount();
      }
    },
    { rootMargin: '300px' },
  );
  observer.observe(root);
  signal.addEventListener('abort', () => observer.disconnect(), { once: true });
});
