import { h } from 'preact';
import { render, fireEvent, waitFor } from '@testing-library/preact';
import { loadEmojiPopupPicker } from '@utilities/emojiPickerLoader';
import { fetchSearch } from '@utilities/search';
import { CommentTextArea } from '../CommentTextArea/CommentTextArea';

jest.mock('@utilities/emojiPickerLoader');

jest.mock('@utilities/search', () => ({
  fetchSearch: jest.fn(async () => ({ result: [] })),
}));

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
    original.value = 'hi there @alex';
    document.body.appendChild(original);
    const { getByLabelText } = render(
      <CommentTextArea vanillaTextArea={original} />,
    );
    const textarea = document.getElementById('comment-body');
    const inputSelection = jest.fn();
    textarea.addEventListener('input', () =>
      inputSelection(textarea.selectionStart, textarea.selectionEnd),
    );
    textarea.focus();
    textarea.setSelectionRange(2, 2);
    fireEvent.click(getByLabelText('Insert Emoji'));
    await waitFor(() => expect(picker.toggle).toHaveBeenCalledTimes(1));
    const onSelect = picker.addEventListener.mock.calls.find(
      ([event]) => event === 'emoji:select',
    )[1];
    onSelect({ emoji: '😊' });
    await waitFor(() => expect(textarea.value).toBe('hi😊 there @alex'));
    expect(inputSelection).toHaveBeenCalledWith(4, 4);
    await waitFor(() => expect(textarea.selectionStart).toBe(4));
    expect(textarea.selectionEnd).toBe(4);
    expect(fetchSearch).not.toHaveBeenCalled();
    await new Promise((resolve) => setTimeout(resolve, 20));
  });
});
