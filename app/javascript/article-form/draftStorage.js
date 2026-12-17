// Keep the original URL (including template and prefill) for the lifetime of
// this editor. A later history change must not redirect a pending draft write.
export function createDraftStorage(version, viewerId, url) {
  const legacyKey = `editor-${version}-${url}`;
  const key = viewerId ? `editor-${version}-${viewerId}-${url}` : legacyKey;

  return {
    read() {
      try {
        const raw = localStorage.getItem(key);
        if (raw || !viewerId) return JSON.parse(raw) || {};

        // Pre-upgrade drafts were keyed only by URL. Move them once, and
        // only remove the original after the account-specific write succeeds.
        const legacy = localStorage.getItem(legacyKey);
        if (!legacy) return {};
        const draft = JSON.parse(legacy);
        if (draft?.updatedAt) {
          try {
            localStorage.setItem(key, legacy);
            localStorage.removeItem(legacyKey);
          } catch {
            // Storage may be full. Keep the draft available in the editor.
          }
        }
        return draft || {};
      } catch {
        // A corrupt entry or blocked storage must not prevent editing.
        return {};
      }
    },

    write(draft) {
      try {
        if (sessionStorage.getItem('isSigningOut') === 'true') {
          sessionStorage.removeItem('isSigningOut');
          return false;
        }
        localStorage.setItem(key, JSON.stringify(draft));
        return true;
      } catch {
        // Browser storage is optional. Server-side saves still work.
        return false;
      }
    },

    remove() {
      try {
        localStorage.removeItem(key);
      } catch {
        // Let a successful server save finish even if storage is blocked.
      }
    },
  };
}
