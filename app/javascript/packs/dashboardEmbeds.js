import { listenUntilAbort, mountDashboard } from '../dashboard/mount';
import { copyToClipboard } from '@utilities/runtime';

export function initializeEmbedCopy(root, signal) {
  root.querySelectorAll('[data-copy-embed]').forEach((button) => {
    const card = button.closest('.dashboard-embed');
    const code = card.querySelector('code');
    const label = button.querySelector('[role="status"]');
    const initial = label.textContent;
    const error = card.querySelector('[role="alert"]');
    let timer;

    function reset() {
      clearTimeout(timer);
      label.textContent = initial;
      error.hidden = true;
    }

    signal.addEventListener('abort', reset, { once: true });
    listenUntilAbort(signal, button, 'click', async () => {
      reset();
      try {
        await copyToClipboard(code.textContent);
        if (signal.aborted) return;
        label.textContent = button.dataset.copied;
        timer = setTimeout(reset, 1800);
      } catch {
        if (signal.aborted) return;
        window.getSelection()?.selectAllChildren(code);
        error.textContent = button.dataset.error;
        error.hidden = false;
      }
    });
  });
}

mountDashboard('.dashboard-embeds', initializeEmbedCopy);
