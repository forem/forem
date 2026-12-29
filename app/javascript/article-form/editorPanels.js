const panelListenersByRoot = new WeakMap();
let activePanelListeners;

export function activateEditorPanels(root) {
  const listeners = root ? panelListenersByRoot.get(root) : undefined;
  if (activePanelListeners === listeners) return;

  if (activePanelListeners) {
    document.removeEventListener(
      'toggle-editor-guide',
      activePanelListeners.toggleGuide,
    );
    document.removeEventListener('keydown', activePanelListeners.closeOnEscape);
  }

  activePanelListeners = listeners;
  if (listeners) {
    document.addEventListener('toggle-editor-guide', listeners.toggleGuide);
    document.addEventListener('keydown', listeners.closeOnEscape);
  }
}

function initializePrompts(panel) {
  const input = panel.querySelector('#ai-chat-input');
  const send = panel.querySelector('#ai-chat-send');
  input.addEventListener('input', () => {
    send.disabled = !input.value.trim();
  });
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && !event.isComposing && !event.shiftKey) {
      event.preventDefault();
      if (!send.disabled) send.click();
    }
  });
  panel.querySelectorAll('.editor-chat__prompt').forEach((button) => {
    button.addEventListener('click', () => {
      // Suggestions are editable. Preserve any question already in progress.
      const prompt = button.textContent.trim();
      input.value = input.value.trim() ? `${input.value}\n${prompt}` : prompt;
      input.dispatchEvent(new Event('input'));
      input.focus();
    });
  });
}

// The panels sit outside the Preact form so chat can submit independently.
export function initializeEditorPanels(root) {
  if (panelListenersByRoot.has(root)) {
    activateEditorPanels(root);
    return;
  }

  const guide = document.querySelector('#editor-guide-sidecar.editor-panel');
  if (!guide) return;

  const assistant = document.getElementById('editor-sidecar');
  const launcher = document.getElementById('editor-ai-toggle-btn');
  if (assistant) initializePrompts(assistant);
  let active;
  let opener;

  function show(panel) {
    if (active) {
      active.classList.add('hidden');
      active.classList.remove('editor-sidecar--open');
    }
    active = panel;
    root.classList.toggle('article-editor--panel-open', Boolean(active));
    launcher?.setAttribute('aria-expanded', String(active === assistant));
    if (panel) {
      panel.classList.remove('hidden');
      panel.classList.add('editor-sidecar--open');
      panel.querySelector('.editor-panel__close').focus();
    } else {
      // On phones the Help button disappears with its overflow menu.
      const triggers = [
        opener,
        ...root.querySelectorAll('[aria-controls="editor-guide-sidecar"]'),
        document.getElementById('overflow-menu-button'),
      ];
      triggers.find((button) => button?.getClientRects().length)?.focus();
    }
  }

  function toggleGuide() {
    if (!active) {
      opener = root.querySelector('[aria-controls="editor-guide-sidecar"]');
    }
    show(active === guide ? null : guide);
  }

  launcher?.addEventListener('click', () => {
    opener = launcher;
    show(assistant);
  });
  for (const panel of [guide, assistant].filter(Boolean)) {
    panel
      .querySelector('.editor-panel__close')
      .addEventListener('click', () => show(null));
    panel
      .querySelector('.editor-panel__switch')
      ?.addEventListener('click', () => {
        show(panel === guide ? assistant : guide);
      });
  }
  // The launcher is server-rendered before the authenticated form mounts.
  launcher?.removeAttribute('disabled');
  const closeOnEscape = (event) => {
    if (
      active &&
      event.key === 'Escape' &&
      !event.defaultPrevented &&
      !event.target.closest?.('#overflow-menu, [role="dialog"]')
    ) {
      event.preventDefault();
      show(null);
    }
  };
  panelListenersByRoot.set(root, { toggleGuide, closeOnEscape });
  activateEditorPanels(root);
}
