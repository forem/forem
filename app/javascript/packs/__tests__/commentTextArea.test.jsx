import { h } from 'preact';
import { render, fireEvent, waitFor } from '@testing-library/preact';
import { loadEmojiPopupPicker } from '@utilities/emojiPickerLoader';
import { CommentTextArea } from '../CommentTextArea/CommentTextArea';

jest.mock('@utilities/emojiPickerLoader');

describe('CommentTextArea emoji picker', () => {
  const originalExecCommand = document.execCommand;

  beforeEach(() => {
    window.Runtime = {
      getOSKeyboardModifierKeyString: () => 'cmd',
      isNativeIOS: () => false,
    };
    window.matchMedia = jest.fn((query) => ({
      matches: false,
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
  });

  afterEach(() => {
    document.execCommand = originalExecCommand;
    document.getElementById('comment-body')?.remove();
  });

  it('inserts the selected emoji when the native edit command fails', async () => {
    document.execCommand = jest.fn(() => false);
    const picker = {
      addEventListener: jest.fn(),
      toggle: jest.fn(),
      close: jest.fn(),
    };
    loadEmojiPopupPicker.mockResolvedValue(() => picker);
    const original = document.createElement('textarea');
    original.id = 'comment-body';
    original.value = 'hi there';
    document.body.appendChild(original);
    const { getByLabelText } = render(
      <CommentTextArea vanillaTextArea={original} />,
    );
    const textarea = document.getElementById('comment-body');
    textarea.focus();
    textarea.setSelectionRange(2, 2);
    fireEvent.click(getByLabelText('Insert Emoji'));
    await waitFor(() => expect(picker.toggle).toHaveBeenCalledTimes(1));
    const onSelect = picker.addEventListener.mock.calls.find(
      ([event]) => event === 'emoji:select',
    )[1];
    onSelect({ emoji: '😊' });
    await waitFor(() => expect(textarea.value).toBe('hi😊 there'));
  });
});
