import { listenUntilAbort } from '../dashboard/mount';

// Preserve the baseline if InstantClick restores the original form node.
const originals = new WeakMap();

function values(form) {
  return JSON.stringify(
    [...new FormData(form)]
      .filter(([name]) => name !== 'authenticity_token')
      .map(([name, value]) => [
        name,
        value instanceof File
          ? [value.name, value.size, value.name ? value.lastModified : 0]
          : value,
      ]),
  );
}

export function initializeSettingsForm(root, signal) {
  const form = root.querySelector('.sticky-footer-form');
  if (!form) return;
  const footer = form.querySelector('.save-footer');
  const status = footer.querySelector('[role="status"]');
  if (!originals.has(form)) originals.set(form, values(form));

  function update() {
    const dirty = values(form) !== originals.get(form);
    footer.classList.toggle('sticky', dirty);
    status.hidden = !dirty;
  }
  listenUntilAbort(signal, form, 'input', update);
  listenUntilAbort(signal, form, 'change', update);
  update();

  if (form.id === 'org-settings-form') {
    // Keep the existing organization editor guard scoped to this visit.
    let submitting = false;
    listenUntilAbort(signal, form, 'submit', () => {
      submitting = true;
    });
    listenUntilAbort(signal, window, 'beforeunload', (event) => {
      if (submitting || values(form) === originals.get(form)) return;
      event.preventDefault();
      event.returnValue = '';
    });
  }
}
