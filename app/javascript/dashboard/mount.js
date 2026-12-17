import { checkUserLoggedIn } from '@utilities/checkUserLoggedIn';

// InstantClick swaps #page-content, runs its packs again, and can restore an
// earlier DOM. Keep a single subscription per surface across pack executions.
export function mountDashboard(selector, initialize) {
  const mounts = (window.dashboardMounts ||= new Map());
  if (mounts.has(selector)) {
    mounts.get(selector)();
    return;
  }

  let root;
  let lifetime;
  function unmount() {
    lifetime?.abort();
    lifetime = null;
    root = null;
  }

  function mount() {
    const next = checkUserLoggedIn() && document.querySelector(selector);
    if (root === next) return;
    unmount();
    if (!next) return;

    root = next;
    lifetime = new AbortController();
    initialize(root, lifetime.signal);
  }

  mounts.set(selector, mount);
  window.InstantClick?.on('change', mount);
  window.InstantClick?.on('restore', mount);
  window.addEventListener('pagehide', unmount);
  window.addEventListener('pageshow', mount);
  mount();
}

// Some event targets accept the options object but ignore its signal. Remove
// the handler explicitly so a restored page never retains an earlier binding.
export function listenUntilAbort(signal, target, type, handler) {
  if (!target || signal.aborted) return;
  target.addEventListener(type, handler);
  signal.addEventListener(
    'abort',
    () => target.removeEventListener(type, handler),
    { once: true },
  );
}
