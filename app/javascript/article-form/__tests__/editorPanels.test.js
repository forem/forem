import '@testing-library/jest-dom';
import { activateEditorPanels, initializeEditorPanels } from '../editorPanels';

const mountEditor = () => {
  const page = document.createElement('div');
  page.innerHTML = `
    <main data-article data-version>
      <button aria-controls="editor-guide-sidecar">Help</button>
    </main>
    <div id="editor-guide-sidecar" class="editor-panel hidden">
      <button class="editor-panel__close">Close</button>
    </div>
    <button id="editor-ai-toggle-btn">Assistant</button>
    <div id="editor-sidecar" class="editor-panel hidden">
      <button class="editor-panel__close">Close</button>
      <textarea id="ai-chat-input"></textarea>
      <button id="ai-chat-send">Send</button>
    </div>
  `;
  document.body.appendChild(page);
  const root = page.querySelector('main');
  initializeEditorPanels(root);

  return {
    page,
    root,
    launcher: page.querySelector('#editor-ai-toggle-btn'),
    assistant: page.querySelector('#editor-sidecar'),
  };
};

const pressEscape = (panel) => {
  panel.querySelector('.editor-panel__close').dispatchEvent(
    new KeyboardEvent('keydown', {
      key: 'Escape',
      bubbles: true,
      cancelable: true,
    }),
  );
};

describe('editor panel navigation', () => {
  afterEach(() => {
    activateEditorPanels(null);
    document.body.replaceChildren();
  });

  it('closes the current assistant after navigating from an editor with an open panel', () => {
    const first = mountEditor();
    first.launcher.click();
    first.page.remove();

    const second = mountEditor();
    second.launcher.click();
    expect(second.assistant).not.toHaveClass('hidden');

    pressEscape(second.assistant);

    expect(second.assistant).toHaveClass('hidden');
  });

  it('restores the listeners for an editor cached during navigation', () => {
    const first = mountEditor();
    first.launcher.click();
    first.page.remove();
    activateEditorPanels(null);

    const second = mountEditor();
    second.launcher.click();
    second.page.remove();

    document.body.appendChild(first.page);
    activateEditorPanels(first.root);
    pressEscape(first.assistant);

    expect(first.assistant).toHaveClass('hidden');
    expect(second.assistant).not.toHaveClass('hidden');
  });
});
