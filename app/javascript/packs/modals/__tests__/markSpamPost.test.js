jest.mock('@utilities/showModal', () => ({
  showWindowModal: jest.fn(),
  closeWindowModal: jest.fn(),
}));

jest.mock('@utilities/http', () => ({
  request: jest.fn(),
}));

describe('markSpamPost', () => {
  let assignMock;
  let originalLocation;
  let showWindowModal;
  let closeWindowModal;
  let request;
  let toggleMarkSpamPostModal;
  let unmarkSpamPost;

  beforeEach(async () => {
    jest.resetModules();

    ({ showWindowModal, closeWindowModal } =
      await import('@utilities/showModal'));
    ({ request } = await import('@utilities/http'));
    ({ toggleMarkSpamPostModal, unmarkSpamPost } =
      await import('../markSpamPost'));

    assignMock = jest.fn();
    originalLocation = window.location;
    delete window.location;
    window.location = {
      origin: 'https://dev.to',
      assign: assignMock,
    };
    window.top.addSnackbarItem = jest.fn();

    document.body.innerHTML = `
      <div id="mark-spam-post-modal" class="hidden">
        <p>Modal warning</p>
        <button id="confirm-mark-spam-post-action" type="button">Mark Post as Spam</button>
      </div>
      <div id="modal-mount"></div>
    `;

    showWindowModal.mockImplementation(({ modalContent, onOpen }) => {
      document.getElementById('modal-mount').innerHTML = modalContent;
      if (typeof onOpen === 'function') {
        onOpen();
      }
    });
  });

  afterEach(() => {
    window.location = originalLocation;
    delete window.top.addSnackbarItem;
  });

  it('opens the confirmation modal and sends PATCH admin_mark_as_spam on confirm', async () => {
    request.mockResolvedValue({
      json: async () => ({
        message: 'success',
        path: '/author/post?preview=secret',
      }),
    });

    const trigger = document.createElement('button');
    trigger.dataset.articleId = '42';
    trigger.dataset.modalTitle = 'Mark post as spam';
    trigger.dataset.modalContentSelector = '#mark-spam-post-modal';

    toggleMarkSpamPostModal({ currentTarget: trigger });

    expect(showWindowModal).toHaveBeenCalledWith(
      expect.objectContaining({
        title: 'Mark post as spam',
        size: 'small',
      }),
    );
    expect(document.getElementById('mark-spam-post-modal')).toBeNull();

    const confirmButton = document.getElementById(
      'confirm-mark-spam-post-action',
    );
    confirmButton.click();

    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(request).toHaveBeenCalledWith('/articles/42/admin_mark_as_spam', {
      method: 'PATCH',
      body: JSON.stringify({ id: '42' }),
      credentials: 'same-origin',
    });
    expect(assignMock).toHaveBeenCalledWith(
      'https://dev.to/author/post?preview=secret',
    );
    expect(closeWindowModal).toHaveBeenCalled();
  });

  it('re-enables the button and shows a snackbar error when marking fails', async () => {
    request.mockResolvedValue({
      json: async () => ({
        message: ['Something went wrong'],
      }),
    });

    const trigger = document.createElement('button');
    trigger.dataset.articleId = '42';
    trigger.dataset.modalTitle = 'Mark post as spam';
    trigger.dataset.modalContentSelector = '#mark-spam-post-modal';

    toggleMarkSpamPostModal({ currentTarget: trigger });

    const confirmButton = document.getElementById(
      'confirm-mark-spam-post-action',
    );
    confirmButton.click();

    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(window.top.addSnackbarItem).toHaveBeenCalledWith(
      expect.objectContaining({
        message: 'Error: Something went wrong',
        addCloseButton: true,
      }),
    );
    expect(confirmButton.disabled).toBe(false);
    expect(closeWindowModal).toHaveBeenCalled();
  });

  it('sends PATCH admin_unmark_as_spam when clicking Remove Spam Mark', async () => {
    request.mockResolvedValue({
      json: async () => ({
        message: 'success',
        path: '/author/post?preview=secret',
      }),
    });

    const button = document.createElement('button');
    button.dataset.articleId = '42';

    unmarkSpamPost({ currentTarget: button });

    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(request).toHaveBeenCalledWith('/articles/42/admin_unmark_as_spam', {
      method: 'PATCH',
      body: JSON.stringify({ id: '42' }),
      credentials: 'same-origin',
    });
    expect(assignMock).toHaveBeenCalledWith(
      'https://dev.to/author/post?preview=secret',
    );
  });
});
