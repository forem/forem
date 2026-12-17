import { Application } from '@hotwired/stimulus';
import { fireEvent, waitFor } from '@testing-library/dom';
import EventTreeController from '../../controllers/event_tree_controller';

describe('Event hierarchy', () => {
  let app;
  let tree;

  beforeEach(async () => {
    document.body.innerHTML = `
      <div data-controller="event-tree"
           data-action="focusin@document->event-tree#closeMenus keydown.esc->event-tree#dismissMenu">
        <button data-event-tree-target="toggleAll" data-action="event-tree#toggleAllBranches"
          data-collapse="Collapse" data-expand="Expand" aria-expanded="true">Collapse</button>
        <div data-event-tree-target="row" data-depth="0" data-branch-id="root-1">
          <button data-action="event-tree#toggleBranch" data-toggle-branch="root-1" aria-expanded="true"></button>
          <details data-event-tree-target="menu"><summary>Actions</summary><a href="/edit">Edit</a></details>
        </div>
        <div data-event-tree-target="row" data-depth="1" data-branch-id="root-1-2">
          <button data-action="event-tree#toggleBranch" data-toggle-branch="root-1-2" aria-expanded="true"></button>
        </div>
        <div data-event-tree-target="row" data-depth="2" data-branch-id="root-1-2-3"></div>
        <div data-event-tree-target="row" data-depth="0" data-branch-id="root-10"></div>
        <div data-event-tree-target="row" data-depth="1" data-branch-id="root-10-3"></div>
      </div>`;
    tree = document.body.firstElementChild;
    app = Application.start();
    app.register('event-tree', EventTreeController);
    await waitFor(() =>
      expect(
        app.getControllerForElementAndIdentifier(tree, 'event-tree'),
      ).toBeTruthy(),
    );
  });

  afterEach(() => {
    app.stop();
    document.body.innerHTML = '';
  });

  it('collapses descendants without hiding the same session under another parent', () => {
    const [all, parent, child] = tree.querySelectorAll('button');
    const hidden = () =>
      Array.from(
        tree.querySelectorAll('[hidden]'),
        (row) => row.dataset.branchId,
      );
    fireEvent.click(parent);
    expect(hidden()).toEqual(['root-1-2', 'root-1-2-3']);
    expect(child.getAttribute('aria-expanded')).toBe('false');
    expect(all.textContent).toBe('Expand');
    fireEvent.click(all);
    expect(hidden()).toEqual([]);
    expect(child.getAttribute('aria-expanded')).toBe('true');
    expect(all.textContent).toBe('Collapse');
    fireEvent.click(all);
    expect(hidden()).toEqual(['root-1-2', 'root-1-2-3', 'root-10-3']);
  });

  it('returns focus on Escape and closes the menu when focus leaves', () => {
    const menu = tree.querySelector('details');
    const link = menu.querySelector('a');
    menu.open = true;
    link.focus();
    fireEvent.keyDown(link, { key: 'Escape' });
    expect(menu.open).toBe(false);
    expect(document.activeElement).toBe(menu.querySelector('summary'));

    menu.open = true;
    link.focus();
    tree.querySelector('button').focus();
    expect(menu.open).toBe(false);
    expect(document.activeElement).toBe(tree.querySelector('button'));
  });
});
