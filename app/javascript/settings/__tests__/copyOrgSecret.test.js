import {
  setupCopyOrgSecret,
  copyToClipboardListener,
  toggleOrgSecretVisibilityListener,
} from '../copyOrgSecret';

describe('OrgSecretCopy Tests', () => {
  let copyToClipboardMock, valueToCopy;

  const getSecretInput = () => document.getElementById('settings-org-secret');
  const getCopyBtn = () =>
    document.getElementById('settings-org-secret-copy-btn');
  const getVisibilityBtn = () =>
    document.getElementById('settings-org-secret-visibility-btn');

  beforeEach(() => {
    valueToCopy = 'abc123';

    document.body.innerHTML = `
      <input type="password" id="settings-org-secret" value="${valueToCopy}" readonly>
      <button
        id="settings-org-secret-visibility-btn"
        type="button"
        aria-label="Show organization secret code"
        aria-pressed="false"
        data-show-label="Show organization secret code"
        data-hide-label="Hide organization secret code">
        <svg class="js-org-secret-eye"></svg>
        <svg class="hidden js-org-secret-eye-off"></svg>
      </button>
      <button id="settings-org-secret-copy-btn"></button>
      <div id="copy-text-announcer" class="hidden"></div>
    `;

    // Mock window.Forem.Runtime.copyToClipboard
    copyToClipboardMock = jest.fn().mockResolvedValue({});
    global.window.Forem = {
      Runtime: {
        copyToClipboard: copyToClipboardMock,
      },
    };
  });

  it('attaches listeners to copy and visibility toggle buttons', () => {
    const spyCopyButton = jest.spyOn(getCopyBtn(), 'addEventListener');
    const spyVisibilityButton = jest.spyOn(
      getVisibilityBtn(),
      'addEventListener',
    );

    setupCopyOrgSecret();
    expect(spyCopyButton).toHaveBeenCalledWith(
      'click',
      copyToClipboardListener,
    );
    expect(spyVisibilityButton).toHaveBeenCalledWith(
      'click',
      toggleOrgSecretVisibilityListener,
    );
  });

  it('copies the secret value even while masked and shows announcer', async () => {
    setupCopyOrgSecret();
    expect(getSecretInput().type).toBe('password');

    getCopyBtn().click();

    expect(copyToClipboardMock).toHaveBeenCalledWith(valueToCopy);

    await Promise.resolve();
    const announcer = document.getElementById('copy-text-announcer');
    expect(announcer.classList.contains('hidden')).toBe(false);
  });

  it('toggles org secret visibility, aria attributes, and eye icons on click', () => {
    setupCopyOrgSecret();

    const input = getSecretInput();
    const btn = getVisibilityBtn();
    const eyeIcon = btn.querySelector('.js-org-secret-eye');
    const eyeOffIcon = btn.querySelector('.js-org-secret-eye-off');

    expect(input.type).toBe('password');
    expect(btn.getAttribute('aria-pressed')).toBe('false');
    expect(btn.getAttribute('aria-label')).toBe(
      'Show organization secret code',
    );
    expect(eyeIcon.classList.contains('hidden')).toBe(false);
    expect(eyeOffIcon.classList.contains('hidden')).toBe(true);

    // Reveal
    btn.click();
    expect(input.type).toBe('text');
    expect(btn.getAttribute('aria-pressed')).toBe('true');
    expect(btn.getAttribute('aria-label')).toBe(
      'Hide organization secret code',
    );
    expect(eyeIcon.classList.contains('hidden')).toBe(true);
    expect(eyeOffIcon.classList.contains('hidden')).toBe(false);

    // Mask again
    btn.click();
    expect(input.type).toBe('password');
    expect(btn.getAttribute('aria-pressed')).toBe('false');
    expect(btn.getAttribute('aria-label')).toBe(
      'Show organization secret code',
    );
    expect(eyeIcon.classList.contains('hidden')).toBe(false);
    expect(eyeOffIcon.classList.contains('hidden')).toBe(true);
  });

  it('remains idempotent when setupCopyOrgSecret is called multiple times', () => {
    setupCopyOrgSecret();
    setupCopyOrgSecret();

    getVisibilityBtn().click();
    expect(getSecretInput().type).toBe('text');
  });
});
