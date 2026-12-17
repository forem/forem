import { Controller } from '@hotwired/stimulus';

export default class EventTreeController extends Controller {
  static targets = ['row', 'toggleAll', 'menu'];

  toggleBranch({ currentTarget }) {
    const expanded = currentTarget.getAttribute('aria-expanded') !== 'true';
    const prefix = `${currentTarget.dataset.toggleBranch}-`;
    currentTarget.setAttribute('aria-expanded', String(expanded));
    this.rowTargets.forEach((row) => {
      if (row.dataset.branchId.startsWith(prefix)) {
        row.hidden = !expanded;
        this.setToggle(row, expanded);
      }
    });
    this.updateToggleAll(this.rowTargets.some((row) => row.hidden));
  }

  toggleAllBranches() {
    const expanded =
      this.toggleAllTarget.getAttribute('aria-expanded') !== 'true';
    this.rowTargets.forEach((row) => {
      row.hidden = !expanded && row.dataset.depth !== '0';
      this.setToggle(row, expanded);
    });
    this.updateToggleAll(!expanded);
  }

  setToggle(row, expanded) {
    row
      .querySelector('[data-toggle-branch]')
      ?.setAttribute('aria-expanded', String(expanded));
  }

  updateToggleAll(hasHiddenRows) {
    const toggle = this.toggleAllTarget;
    toggle.setAttribute('aria-expanded', String(!hasHiddenRows));
    toggle.textContent = hasHiddenRows
      ? toggle.dataset.expand
      : toggle.dataset.collapse;
  }

  positionMenu({ currentTarget: menu }) {
    if (!menu.open) return;
    const { top, bottom } = menu.getBoundingClientRect();
    const panel = menu.querySelector('.admin-event-more-menu__panel');
    const spaceBelow = window.innerHeight - bottom;
    menu.classList.toggle(
      'admin-event-more-menu--above',
      spaceBelow < panel.offsetHeight + 8 && top > spaceBelow,
    );
  }

  closeMenus({ target }) {
    this.menuTargets.forEach((menu) => {
      if (menu.open && !menu.contains(target)) menu.open = false;
    });
  }

  dismissMenu({ target }) {
    const menu = target.closest('details[open]');
    if (menu) {
      menu.open = false;
      menu.querySelector('summary').focus();
    }
  }
}
