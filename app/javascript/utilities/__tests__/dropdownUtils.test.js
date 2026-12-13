import { initializeDropdown } from '@utilities/dropdownUtils';

describe('dropdownUtils', () => {
  beforeEach(() => {
    document.body.innerHTML = `
      <div>
        <button id="dropdown-trigger" type="button">Menu</button>
        <div id="dropdown-content" style="display: none;">
          <a id="dropdown-item" href="/settings">Settings</a>
          <button id="dropdown-close" type="button">Close</button>
        </div>
        <div id="outside-non-interactive">Outside text</div>
        <button id="outside-button" type="button">
          <svg id="outside-svg" aria-hidden="true"><path id="outside-path" d="M0 0h10v10H0z" /></svg>
          <span id="outside-span">Save</span>
        </button>
        <a id="outside-link" href="/new">
          <span id="outside-link-span">Create Post</span>
        </a>
      </div>
    `;
  });

  afterEach(() => {
    document.body.innerHTML = '';
  });

  it('opens and closes the dropdown on trigger click and Escape', () => {
    const onOpen = jest.fn();
    const onClose = jest.fn();

    initializeDropdown({
      triggerElementId: 'dropdown-trigger',
      dropdownContentId: 'dropdown-content',
      dropdownContentCloseButtonId: 'dropdown-close',
      onOpen,
      onClose,
    });

    const trigger = document.getElementById('dropdown-trigger');
    const content = document.getElementById('dropdown-content');
    const firstItem = document.getElementById('dropdown-item');

    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(trigger.getAttribute('aria-controls')).toBe('dropdown-content');
    expect(trigger.getAttribute('aria-haspopup')).toBe('true');

    trigger.click();

    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    expect(content.style.display).toBe('block');
    expect(document.activeElement).toBe(firstItem);
    expect(onOpen).toHaveBeenCalledTimes(1);

    document.dispatchEvent(new KeyboardEvent('keyup', { key: 'Escape' }));

    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(content.style.display).toBe('');
    expect(document.activeElement).toBe(trigger);
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('returns focus to trigger when clicking a non-interactive outside element', () => {
    initializeDropdown({
      triggerElementId: 'dropdown-trigger',
      dropdownContentId: 'dropdown-content',
    });

    const trigger = document.getElementById('dropdown-trigger');
    const outsideNonInteractive = document.getElementById(
      'outside-non-interactive',
    );

    trigger.click();
    expect(trigger.getAttribute('aria-expanded')).toBe('true');

    outsideNonInteractive.click();

    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(trigger);
  });

  it('does not steal focus when clicking directly on an outside button', () => {
    initializeDropdown({
      triggerElementId: 'dropdown-trigger',
      dropdownContentId: 'dropdown-content',
    });

    const trigger = document.getElementById('dropdown-trigger');
    const outsideButton = document.getElementById('outside-button');

    trigger.click();
    outsideButton.focus();
    outsideButton.click();

    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(outsideButton);
  });

  it('does not steal focus when clicking a nested SVG or span inside an outside button or link', () => {
    initializeDropdown({
      triggerElementId: 'dropdown-trigger',
      dropdownContentId: 'dropdown-content',
    });

    const trigger = document.getElementById('dropdown-trigger');
    const outsideButton = document.getElementById('outside-button');
    const outsidePath = document.getElementById('outside-path');
    const outsideLink = document.getElementById('outside-link');
    const outsideLinkSpan = document.getElementById('outside-link-span');

    trigger.click();
    outsideButton.focus();
    outsidePath.dispatchEvent(new MouseEvent('click', { bubbles: true }));

    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(outsideButton);

    trigger.click();
    outsideLink.focus();
    outsideLinkSpan.click();

    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(outsideLink);
  });

  it('handles non-Element click targets without throwing', () => {
    initializeDropdown({
      triggerElementId: 'dropdown-trigger',
      dropdownContentId: 'dropdown-content',
    });

    const trigger = document.getElementById('dropdown-trigger');
    const outsideNonInteractiveText = document.getElementById(
      'outside-non-interactive',
    ).firstChild;
    const outsideSpanText = document.getElementById('outside-span').firstChild;
    const outsideButton = document.getElementById('outside-button');

    trigger.click();
    expect(() => {
      outsideNonInteractiveText.dispatchEvent(
        new MouseEvent('click', { bubbles: true }),
      );
    }).not.toThrow();
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(trigger);

    trigger.click();
    outsideButton.focus();
    expect(() => {
      outsideSpanText.dispatchEvent(new MouseEvent('click', { bubbles: true }));
    }).not.toThrow();
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(outsideButton);
  });

  it('closes on Tab away from the dropdown and on internal close button click', () => {
    initializeDropdown({
      triggerElementId: 'dropdown-trigger',
      dropdownContentId: 'dropdown-content',
      dropdownContentCloseButtonId: 'dropdown-close',
    });

    const trigger = document.getElementById('dropdown-trigger');
    const content = document.getElementById('dropdown-content');
    const closeButton = document.getElementById('dropdown-close');
    const outsideButton = document.getElementById('outside-button');

    trigger.click();
    expect(trigger.getAttribute('aria-expanded')).toBe('true');

    outsideButton.focus();
    document.dispatchEvent(new KeyboardEvent('keyup', { key: 'Tab' }));
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(content.style.display).toBe('');

    trigger.click();
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    closeButton.click();
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(trigger);
  });
});
