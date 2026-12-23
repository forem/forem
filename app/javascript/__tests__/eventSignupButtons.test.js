import '@testing-library/jest-dom';

jest.mock('../topNavigation/utilities', () => ({
  getInstantClick: jest.fn(() =>
    Promise.resolve({
      on: jest.fn(),
    }),
  ),
}));

const flushPromises = async () => {
  await Promise.resolve();
  await Promise.resolve();
  await new Promise((resolve) => setTimeout(resolve, 0));
};

const mockEventButton = ({
  name = 'test-event',
  variation = 'test-var',
  confirm = 'Are you sure?',
  signedUp = 'false',
} = {}) => `
  <button data-event-signup-button="true"
          data-event-name-slug="${name}"
          data-event-variation-slug="${variation}"
          data-signup-confirm-message="${confirm}"
          data-signed-up-class="btn-signed-up"
          data-unsigned-up-class="btn-unsigned-up"
          class="btn btn-unsigned-up"
          data-signed-up="${signedUp}">
    <template data-signed-up-html>
      <span>Signed Up!</span>
    </template>
    <template data-unsigned-up-html>
      <span>Sign Up</span>
    </template>
    <span>Sign Up</span>
  </button>
`;

describe('eventSignupButtons', () => {
  beforeEach(() => {
    if (window.eventSignupCleanup) {
      window.eventSignupCleanup();
    }
    jest.resetModules();
    document.body.innerHTML = `
      <meta name="csrf-token" content="mock-csrf-token" />
      ${mockEventButton()}
    `;
    document.body.dataset.userStatus = 'logged-in';
    document.body.removeAttribute('data-event-signup-handler-initialized');

    global.fetch = jest.fn().mockImplementation(() =>
      Promise.resolve({
        ok: true,
        json: () => Promise.resolve({ signed_up: false }),
      })
    );
    global.showLoginModal = jest.fn();
    window.confirm = jest.fn(() => true);
  });

  afterEach(() => {
    if (window.eventSignupCleanup) {
      window.eventSignupCleanup();
    }
    delete global.fetch;
    delete global.showLoginModal;
    delete window.confirm;
  });

  it('sets state to unsigned up without fetching if user is logged out', async () => {
    document.body.dataset.userStatus = 'logged-out';

    require('../packs/eventSignupButtons');
    await flushPromises();

    expect(global.fetch).not.toHaveBeenCalled();
    const button = document.querySelector('[data-event-signup-button]');
    expect(button.getAttribute('data-signed-up')).toBe('false');
    expect(button).toHaveTextContent('Sign Up');
  });

  it('fetches status and updates UI if user is logged in', async () => {
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: () => Promise.resolve({ signed_up: true }),
    });

    require('../packs/eventSignupButtons');
    await flushPromises();

    expect(global.fetch).toHaveBeenCalledWith('/events/test-event/test-var/signup_status', expect.any(Object));
    const button = document.querySelector('[data-event-signup-button]');
    expect(button.getAttribute('data-signed-up')).toBe('true');
    expect(button.classList.contains('btn-signed-up')).toBe(true);
    expect(button.classList.contains('btn-unsigned-up')).toBe(false);
    expect(button.querySelector('span')).toHaveTextContent('Signed Up!');
  });

  it('handles click to sign up when user is logged in', async () => {
    // Initial load fetch
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: () => Promise.resolve({ signed_up: false }),
    });

    require('../packs/eventSignupButtons');
    await flushPromises();

    const button = document.querySelector('[data-event-signup-button]');
    expect(button.getAttribute('data-signed-up')).toBe('false');

    // Click handler POST call
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: () => Promise.resolve({ signed_up: true }),
    });

    button.click();
    expect(button.disabled).toBe(true);
    await flushPromises();

    expect(global.fetch).toHaveBeenLastCalledWith(
      '/events/test-event/test-var/signup.json',
      expect.objectContaining({
        method: 'POST',
        headers: expect.objectContaining({
          'X-CSRF-Token': 'mock-csrf-token',
        }),
      }),
    );
    expect(button.disabled).toBe(false);
    expect(button.getAttribute('data-signed-up')).toBe('true');
    expect(button.querySelector('span')).toHaveTextContent('Signed Up!');
  });

  it('handles click to unregister (with confirmation) when user is logged in', async () => {
    // Initial load fetch returns signed_up: true
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: () => Promise.resolve({ signed_up: true }),
    });

    require('../packs/eventSignupButtons');
    await flushPromises();

    const button = document.querySelector('[data-event-signup-button]');
    expect(button.getAttribute('data-signed-up')).toBe('true');

    // Click handler DELETE call
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: () => Promise.resolve({ signed_up: false }),
    });

    button.click();
    expect(window.confirm).toHaveBeenCalledWith('Are you sure?');
    await flushPromises();

    expect(global.fetch).toHaveBeenLastCalledWith(
      '/events/test-event/test-var/signup.json',
      expect.objectContaining({
        method: 'DELETE',
      }),
    );
    expect(button.getAttribute('data-signed-up')).toBe('false');
  });

  it('aborts unregistering if confirmation is declined', async () => {
    window.confirm = jest.fn(() => false);

    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: () => Promise.resolve({ signed_up: true }),
    });

    require('../packs/eventSignupButtons');
    await flushPromises();

    const button = document.querySelector('[data-event-signup-button]');
    button.click();

    expect(window.confirm).toHaveBeenCalledWith('Are you sure?');
    expect(global.fetch).not.toHaveBeenCalledTimes(2); // Only the initial load fetch
    expect(button.getAttribute('data-signed-up')).toBe('true');
  });

  it('calls showLoginModal on click if user is logged out', async () => {
    document.body.dataset.userStatus = 'logged-out';

    require('../packs/eventSignupButtons');
    await flushPromises();

    const button = document.querySelector('[data-event-signup-button]');
    button.click();

    expect(global.showLoginModal).toHaveBeenCalledWith({ trigger: 'event_signup_button' });
    expect(global.fetch).not.toHaveBeenCalled();
  });

  it('allows only one pending signup for the same event across buttons', async () => {
    document.body.insertAdjacentHTML('beforeend', mockEventButton());
    require('../packs/eventSignupButtons');
    await flushPromises();
    let finishSignup;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishSignup = resolve;
        }),
    );

    const [first, second] = document.querySelectorAll(
      '[data-event-signup-button]',
    );
    first.click();
    second.click();
    expect(global.fetch).toHaveBeenCalledTimes(2);
    expect(first.disabled).toBe(true);
    expect(second.disabled).toBe(true);

    finishSignup({ ok: true, json: async () => ({ signed_up: true }) });
    await flushPromises();
    expect(first.dataset.signedUp).toBe('true');
    expect(second.dataset.signedUp).toBe('true');
    expect(first.disabled).toBe(false);
    expect(second.disabled).toBe(false);
  });

  it('does not let a pending status check undo a successful signup', async () => {
    let finishStatus;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishStatus = resolve;
        }),
    );
    require('../packs/eventSignupButtons');
    await flushPromises();

    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: async () => ({ signed_up: true }),
    });
    const button = document.querySelector('[data-event-signup-button]');
    button.click();
    await flushPromises();
    expect(button.dataset.signedUp).toBe('true');

    finishStatus({ ok: true, json: async () => ({ signed_up: false }) });
    await flushPromises();
    expect(button.dataset.signedUp).toBe('true');
    expect(button).toHaveTextContent('Signed Up!');
  });

  it('joins buttons added while a signup request is pending', async () => {
    require('../packs/eventSignupButtons');
    await flushPromises();
    let finishSignup;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishSignup = resolve;
        }),
    );

    document.querySelector('[data-event-signup-button]').click();
    document.body.insertAdjacentHTML('beforeend', mockEventButton());
    await flushPromises();
    const [first, second] = document.querySelectorAll(
      '[data-event-signup-button]',
    );
    expect(second.disabled).toBe(true);
    expect(global.fetch).toHaveBeenCalledTimes(2);

    finishSignup({ ok: true, json: async () => ({ signed_up: true }) });
    await flushPromises();
    expect(first.dataset.signedUp).toBe('true');
    expect(second.dataset.signedUp).toBe('true');
    expect(second.disabled).toBe(false);
  });
  it('coalesces status loads when a second button appears during a check', async () => {
    let finishStatus;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishStatus = resolve;
        }),
    );
    require('../packs/eventSignupButtons');
    await flushPromises();

    document.body.insertAdjacentHTML('beforeend', mockEventButton());
    await flushPromises();
    expect(global.fetch).toHaveBeenCalledTimes(1);

    finishStatus({ ok: true, json: async () => ({ signed_up: true }) });
    await flushPromises();
    const buttons = document.querySelectorAll('[data-event-signup-button]');
    expect([...buttons].map((button) => button.dataset.signedUp)).toEqual([
      'true',
      'true',
    ]);
  });

  it('unlocks matching buttons after a failed signup and allows a retry', async () => {
    document.body.insertAdjacentHTML('beforeend', mockEventButton());
    document.body.insertAdjacentHTML(
      'beforeend',
      mockEventButton({ name: 'other-event' }),
    );
    require('../packs/eventSignupButtons');
    await flushPromises();
    const originalAlert = window.alert;
    const errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {});
    window.alert = jest.fn();
    try {
      let finishSignup;
      global.fetch.mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            finishSignup = resolve;
          }),
      );
      const [first, second, other] = document.querySelectorAll(
        '[data-event-signup-button]',
      );
      first.click();
      expect(first.disabled).toBe(true);
      expect(second.disabled).toBe(true);
      expect(other.disabled).toBe(false);
      finishSignup({ ok: false });
      await flushPromises();
      expect(window.alert).toHaveBeenCalledTimes(1);
      expect(first.disabled).toBe(false);
      expect(second.disabled).toBe(false);
      expect(first.dataset.signedUp).toBe('false');

      global.fetch.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ signed_up: true }),
      });
      second.click();
      await flushPromises();
      expect(first.dataset.signedUp).toBe('true');
      expect(second.dataset.signedUp).toBe('true');
      expect(other.dataset.signedUp).toBe('false');
    } finally {
      errorSpy.mockRestore();
      window.alert = originalAlert;
    }
  });

  it('synchronizes signup controls inside billboard shadow roots', async () => {
    const host = document.createElement('div');
    host.dataset.billboardShadowHost = 'true';
    const shadow = host.attachShadow({ mode: 'open' });
    shadow.innerHTML = mockEventButton();
    document.body.appendChild(host);
    require('../packs/eventSignupButtons');
    await flushPromises();
    expect(global.fetch).toHaveBeenCalledTimes(1);
    let finishSignup;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishSignup = resolve;
        }),
    );

    const button = document.querySelector('[data-event-signup-button]');
    const shadowButton = shadow.querySelector('[data-event-signup-button]');
    shadowButton.click();
    expect(button.disabled).toBe(true);
    expect(shadowButton.disabled).toBe(true);
    finishSignup({ ok: true, json: async () => ({ signed_up: true }) });
    await flushPromises();
    expect(button.dataset.signedUp).toBe('true');
    expect(shadowButton.dataset.signedUp).toBe('true');
    expect(button.disabled).toBe(false);
    expect(shadowButton.disabled).toBe(false);
  });

  it.each([false, true])(
    'refreshes previously fetched controls after a lost signup response (signed up: %s)',
    async (wasSignedUp) => {
      const host = document.createElement('div');
      host.dataset.billboardShadowHost = 'true';
      const shadow = host.attachShadow({ mode: 'open' });
      shadow.innerHTML = mockEventButton();
      document.body.appendChild(host);
      document.body.insertAdjacentHTML(
        'beforeend',
        mockEventButton({ name: 'other-event' }),
      );
      global.fetch.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ signed_up: wasSignedUp }),
      });
      require('../packs/eventSignupButtons');
      await flushPromises();

      const [button, otherButton] = document.querySelectorAll(
        '[data-event-signup-button]',
      );
      const shadowButton = shadow.querySelector('[data-event-signup-button]');
      expect(button.dataset.fetched).toBe('true');
      expect(shadowButton.dataset.fetched).toBe('true');
      expect(button.dataset.signedUp).toBe(String(wasSignedUp));
      expect(shadowButton.dataset.signedUp).toBe(String(wasSignedUp));

      const originalAlert = window.alert;
      const errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {});
      window.alert = jest.fn();
      try {
        let rejectSignup;
        global.fetch.mockImplementationOnce(
          () =>
            new Promise((_resolve, reject) => {
              rejectSignup = reject;
            }),
        );
        global.fetch.mockResolvedValueOnce({
          ok: true,
          json: async () => ({ signed_up: !wasSignedUp }),
        });

        button.click();
        expect(global.fetch).toHaveBeenLastCalledWith(
          '/events/test-event/test-var/signup.json',
          expect.objectContaining({ method: wasSignedUp ? 'DELETE' : 'POST' }),
        );
        rejectSignup(new Error('Connection lost'));
        await flushPromises();

        expect(global.fetch).toHaveBeenCalledTimes(4);
        expect(global.fetch).toHaveBeenLastCalledWith(
          '/events/test-event/test-var/signup_status',
          expect.any(Object),
        );
        expect(button.dataset.signedUp).toBe(String(!wasSignedUp));
        expect(shadowButton.dataset.signedUp).toBe(String(!wasSignedUp));
        expect(button.disabled).toBe(false);
        expect(shadowButton.disabled).toBe(false);
        expect(otherButton.dataset.signedUp).toBe('false');
      } finally {
        errorSpy.mockRestore();
        window.alert = originalAlert;
      }
    },
  );

  it('refreshes signup status after a failed mutation supersedes a pending status request', async () => {
    let finishOldStatus;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishOldStatus = resolve;
        }),
    );
    require('../packs/eventSignupButtons');
    await flushPromises();

    const originalAlert = window.alert;
    const errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {});
    window.alert = jest.fn();
    try {
      global.fetch.mockResolvedValueOnce({ ok: false });
      global.fetch.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ signed_up: true }),
      });
      const button = document.querySelector('[data-event-signup-button]');
      button.click();
      await flushPromises();
      expect(global.fetch).toHaveBeenCalledTimes(3);
      expect(button.dataset.signedUp).toBe('true');
      finishOldStatus({ ok: true, json: async () => ({ signed_up: false }) });
      await flushPromises();
      expect(button.dataset.signedUp).toBe('true');
    } finally {
      errorSpy.mockRestore();
      window.alert = originalAlert;
    }
  });

  it.each([
    [true, true],
    [false, true],
    [true, false],
  ])(
    'refreshes controls restored after a signup settles (hydrated: %s, successful: %s)',
    async (hydrated, successful) => {
      const page = document.createElement('div');
      page.id = 'page-content';
      page.appendChild(document.querySelector('[data-event-signup-button]'));
      page.insertAdjacentHTML('beforeend', mockEventButton());
      document.body.appendChild(page);
      const [first, second] = page.querySelectorAll(
        '[data-event-signup-button]',
      );

      let finishInitialStatus;
      if (!hydrated) {
        global.fetch.mockImplementationOnce(
          () =>
            new Promise((resolve) => {
              finishInitialStatus = resolve;
            }),
        );
      }
      require('../packs/eventSignupButtons');
      await flushPromises();
      expect(first.hasAttribute('data-fetched')).toBe(hydrated);

      const originalAlert = window.alert;
      const errorSpy = jest
        .spyOn(console, 'error')
        .mockImplementation(() => {});
      window.alert = jest.fn();
      try {
        let finishSignup;
        global.fetch.mockImplementationOnce(
          () =>
            new Promise((resolve) => {
              finishSignup = resolve;
            }),
        );
        first.click();
        expect(first.disabled).toBe(true);
        expect(second.disabled).toBe(true);

        const nextPage = document.createElement('div');
        nextPage.id = 'page-content';
        page.replaceWith(nextPage);
        await flushPromises();
        finishSignup({
          ok: successful,
          json: async () => ({ signed_up: true }),
        });
        await flushPromises();

        global.fetch.mockResolvedValueOnce({
          ok: true,
          json: async () => ({ signed_up: successful }),
        });
        nextPage.replaceWith(page);
        await flushPromises();
        expect(global.fetch).toHaveBeenCalledTimes(3);
        expect(global.fetch).toHaveBeenLastCalledWith(
          '/events/test-event/test-var/signup_status',
          expect.any(Object),
        );
        expect(first.disabled).toBe(false);
        expect(second.disabled).toBe(false);
        expect(first.dataset.signedUp).toBe(String(successful));
        expect(second.dataset.signedUp).toBe(String(successful));

        if (!hydrated) {
          finishInitialStatus({
            ok: true,
            json: async () => ({ signed_up: false }),
          });
          await flushPromises();
          expect(first.dataset.signedUp).toBe('true');
        }
      } finally {
        errorSpy.mockRestore();
        window.alert = originalAlert;
      }
    },
  );

  it('locks already fetched matching controls restored while a signup is pending', async () => {
    const page = document.createElement('div');
    page.id = 'page-content';
    page.appendChild(document.querySelector('[data-event-signup-button]'));
    page.insertAdjacentHTML('beforeend', mockEventButton());
    const [restored, intentionallyDisabled] = page.querySelectorAll('button');
    intentionallyDisabled.disabled = true;
    document.body.appendChild(page);
    require('../packs/eventSignupButtons');
    await flushPromises();
    expect(restored.dataset.fetched).toBe('true');

    const nextPage = document.createElement('div');
    nextPage.id = 'page-content';
    nextPage.innerHTML = mockEventButton();
    page.replaceWith(nextPage);
    await flushPromises();
    let finishSignup;
    global.fetch.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishSignup = resolve;
        }),
    );
    nextPage.querySelector('button').click();
    nextPage.replaceWith(page);
    await flushPromises();
    expect(restored.disabled).toBe(true);
    restored.click();
    expect(global.fetch).toHaveBeenCalledTimes(3);

    finishSignup({ ok: true, json: async () => ({ signed_up: true }) });
    await flushPromises();
    expect(restored.disabled).toBe(false);
    expect(restored.dataset.signedUp).toBe('true');
    expect(intentionallyDisabled.disabled).toBe(true);
  });

  it('ignores signup controls with invalid slugs without preventing later valid requests', async () => {
    const button = document.querySelector('[data-event-signup-button]');
    button.dataset.eventNameSlug = 'bad"slug';
    require('../packs/eventSignupButtons');
    await flushPromises();
    button.click();
    expect(global.fetch).not.toHaveBeenCalled();
    expect(button.disabled).toBe(false);

    document.body.insertAdjacentHTML('beforeend', mockEventButton());
    await flushPromises();
    expect(global.fetch).toHaveBeenCalledTimes(1);
    expect(global.fetch).toHaveBeenCalledWith(
      '/events/test-event/test-var/signup_status',
      expect.any(Object),
    );
  });
});
