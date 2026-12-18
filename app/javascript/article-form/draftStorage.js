function readDraft(key) {
  const raw = localStorage.getItem(key);
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    // A malformed entry should not prevent the next write from repairing it.
    return null;
  }
}

// Keep the URL and payload compatible with already-open editors. Use a
// separate key only when another viewer owns the draft at the original URL.
export function createDraftStorage(version, viewerId, url) {
  const key = `editor-${version}-${url}`;
  const viewerKey = `editor-${version}-${viewerId}-${url}`;

  // Check again before writing or clearing. Another tab may have saved since
  // this one mounted, or the original draft may since have been published.
  function entry() {
    const separate = viewerId && readDraft(viewerKey);
    if (separate) return { key: viewerKey, draft: separate };
    const draft = readDraft(key);
    if (draft?.viewerId && draft.viewerId !== viewerId) {
      return { key: viewerKey, draft: null };
    }
    return { key, draft };
  }

  return {
    read() {
      try {
        const { draft } = entry();
        if (viewerId && draft?.updatedAt && !draft.viewerId) {
          // Older drafts have no owner metadata. Preserve the timestamp and
          // contents for older builds when recording the first viewer.
          try {
            localStorage.setItem(key, JSON.stringify({ ...draft, viewerId }));
          } catch {
            // The existing entry is still readable when storage is full.
          }
        }
        return draft || {};
      } catch {
        // Browser settings may block access to localStorage entirely.
        return {};
      }
    },

    write(draft) {
      try {
        if (sessionStorage.getItem('isSigningOut') === 'true') {
          sessionStorage.removeItem('isSigningOut');
          return false;
        }
        localStorage.setItem(
          entry().key,
          JSON.stringify({ ...draft, viewerId }),
        );
        return true;
      } catch {
        // Browser storage is optional. Server-side saves still work.
        return false;
      }
    },

    remove() {
      try {
        localStorage.removeItem(entry().key);
      } catch {
        // Let a successful server save finish even if storage is blocked.
      }
    },
  };
}
