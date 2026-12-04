export function copyToClipboardListener() {
  const settingsOrgSecretInput = document.getElementById('settings-org-secret');
  if (settingsOrgSecretInput === null) return;

  const { value } = settingsOrgSecretInput;
  return window.Forem.Runtime.copyToClipboard(value).then(() => {
    // Show the confirmation message
    document.getElementById('copy-text-announcer').classList.remove('hidden');
  });
}

export function toggleOrgSecretVisibilityListener() {
  const settingsOrgSecretInput = document.getElementById('settings-org-secret');
  const toggleBtn = document.getElementById(
    'settings-org-secret-visibility-btn',
  );
  if (settingsOrgSecretInput === null || toggleBtn === null) return;

  const isNowVisible = settingsOrgSecretInput.type === 'password';
  settingsOrgSecretInput.type = isNowVisible ? 'text' : 'password';
  toggleBtn.setAttribute('aria-pressed', String(isNowVisible));

  const nextLabel = isNowVisible
    ? toggleBtn.dataset.hideLabel
    : toggleBtn.dataset.showLabel;
  if (nextLabel) {
    toggleBtn.setAttribute('aria-label', nextLabel);
  }

  const eyeIcon = toggleBtn.querySelector('.js-org-secret-eye');
  const eyeOffIcon = toggleBtn.querySelector('.js-org-secret-eye-off');
  eyeIcon?.classList.toggle('hidden', isNowVisible);
  eyeOffIcon?.classList.toggle('hidden', !isNowVisible);
}

export function setupCopyOrgSecret() {
  document
    .getElementById('settings-org-secret-copy-btn')
    ?.addEventListener('click', copyToClipboardListener);

  document
    .getElementById('settings-org-secret-visibility-btn')
    ?.addEventListener('click', toggleOrgSecretVisibilityListener);
}
