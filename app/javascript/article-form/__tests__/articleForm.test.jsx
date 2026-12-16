import { h } from 'preact';
import { act, fireEvent, render } from '@testing-library/preact';
import { ArticleForm } from '../articleForm';
import { EditorLabels } from '../EditorLabels';
import { previewArticle, submitArticle } from '../actions';

jest.mock('linkstate', () => (component, key) => (event) => {
  component.setState({
    [key]: event?.target !== undefined ? event.target.value : event,
  });
});

jest.mock('../../utilities/gist');

jest.mock('../actions', () => ({
  submitArticle: jest.fn(),
  previewArticle: jest.fn(),
  acceptedCoAuthorInvitees: jest.fn(() => []),
}));

jest.mock('../components', () => ({
  EditorActions: ({ onPublish, onSaveDraft, onClearChanges }) => (
    <div>
      <button type="button" onClick={onPublish}>
        Publish
      </button>
      <button type="button" onClick={onSaveDraft}>
        Save draft
      </button>
      <button type="button" onClick={onClearChanges}>
        Revert
      </button>
    </div>
  ),
  Form: ({ bodyDefaultValue, bodyOnChange }) => (
    <textarea
      aria-label="Post body"
      defaultValue={bodyDefaultValue}
      onInput={bodyOnChange}
    />
  ),
  Header: jest.requireActual('../components/Header').Header,
  Help: () => <div />,
  Preview: () => <div />,
}));

jest.mock('../../shared/components/useKeyboardShortcuts', () => ({
  KeyboardShortcuts: () => null,
}));

jest.mock('@crayons', () => ({
  Button: ({ children, ...props }) => <button {...props}>{children}</button>,
  ButtonNew: () => null,
  Modal: ({ children }) => <div>{children}</div>,
}));

describe('<ArticleForm />', () => {
  const storageKey = () => `editor-v2-${window.location.href}`;
  const defaultProps = {
    version: 'v2',
    article: JSON.stringify({
      id: 1,
      title: 'Initial Title',
      body_markdown: 'Initial body',
      cached_tag_list: '',
      updated_at: '2025-01-01T00:00:00Z',
    }),
    organizations: '[]',
    siteLogo: '/logo.png',
    schedulingEnabled: true,
    coverImageHeight: '420',
    coverImageCrop: '1000x420',
    aiAvailable: false,
  };

  let setItemSpy;
  let removeItemSpy;

  beforeEach(() => {
    jest.useFakeTimers();
    localStorage.clear();
    sessionStorage.clear();
    submitArticle.mockReset();
    previewArticle.mockReset();
    setItemSpy = jest.spyOn(Storage.prototype, 'setItem');
    removeItemSpy = jest.spyOn(Storage.prototype, 'removeItem');
  });

  afterEach(() => {
    setItemSpy.mockRestore();
    removeItemSpy.mockRestore();
    jest.useRealTimers();
  });

  it.each(['Create Post', 'Edit Post'])(
    'keeps the %s heading throughout a preview request',
    (heading) => {
      const { getByRole } = render(
        <EditorLabels.Provider value={{ heading }}>
          <ArticleForm {...defaultProps} />
        </EditorLabels.Provider>,
      );
      const title = getByRole('heading', { name: heading });
      fireEvent.click(getByRole('button', { name: 'Preview' }));
      expect(getByRole('heading', { name: heading })).toBe(title);

      const [, showPreview] = previewArticle.mock.calls[0];
      act(() => showPreview({ processed_html: '<p>Initial body</p>' }));
      expect(getByRole('heading', { name: heading })).toBe(title);
      fireEvent.click(getByRole('button', { name: 'Edit' }));
      expect(getByRole('heading', { name: heading })).toBe(title);
    },
  );

  it('debounces rapid keystrokes into a single localStorage write', () => {
    const { getByLabelText } = render(<ArticleForm {...defaultProps} />);
    const textarea = getByLabelText('Post body');

    for (let i = 1; i <= 25; i += 1) {
      textarea.value = `Draft edit ${i}`;
      fireEvent.input(textarea);
    }

    expect(setItemSpy).not.toHaveBeenCalled();

    jest.advanceTimersByTime(349);
    expect(setItemSpy).not.toHaveBeenCalled();

    jest.advanceTimersByTime(1);
    expect(setItemSpy).toHaveBeenCalledTimes(1);
    const saved = JSON.parse(localStorage.getItem(storageKey()));
    expect(saved.bodyMarkdown).toBe('Draft edit 25');
  });

  it('flushes a pending debounced draft on pagehide and visibilitychange to hidden', () => {
    const { getByLabelText } = render(<ArticleForm {...defaultProps} />);
    const textarea = getByLabelText('Post body');

    // No pending edit -> pagehide/visibilitychange should not serialize unnecessarily
    window.dispatchEvent(new Event('pagehide'));
    expect(setItemSpy).not.toHaveBeenCalled();

    textarea.value = 'Unsaved before pagehide';
    fireEvent.input(textarea);
    window.dispatchEvent(new Event('pagehide'));

    expect(setItemSpy).toHaveBeenCalledTimes(1);
    expect(JSON.parse(localStorage.getItem(storageKey())).bodyMarkdown).toBe(
      'Unsaved before pagehide',
    );

    // Timer was cancelled by the flush, so advancing does not write again
    jest.advanceTimersByTime(500);
    expect(setItemSpy).toHaveBeenCalledTimes(1);

    // Now verify visibilitychange -> hidden flushes pending edit
    textarea.value = 'Unsaved before tab hide';
    fireEvent.input(textarea);
    Object.defineProperty(document, 'visibilityState', {
      configurable: true,
      value: 'hidden',
    });
    document.dispatchEvent(new Event('visibilitychange'));

    expect(setItemSpy).toHaveBeenCalledTimes(2);
    expect(JSON.parse(localStorage.getItem(storageKey())).bodyMarkdown).toBe(
      'Unsaved before tab hide',
    );
  });

  it('cancels pending debounced saves on successful publish and prevents unload re-writes', () => {
    submitArticle.mockImplementation(({ onSuccess }) => onSuccess());
    const { getByLabelText, getByText } = render(
      <ArticleForm {...defaultProps} />,
    );
    const textarea = getByLabelText('Post body');

    textarea.value = 'Ready to publish';
    fireEvent.input(textarea);
    fireEvent.click(getByText('Publish'));

    expect(removeItemSpy).toHaveBeenCalledWith(storageKey());
    expect(setItemSpy).not.toHaveBeenCalled();

    jest.advanceTimersByTime(1000);
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('beforeunload'));
    expect(setItemSpy).not.toHaveBeenCalled();
    expect(localStorage.getItem(storageKey())).toBeNull();
  });

  it('cancels pending debounced saves on unmount', () => {
    const { getByLabelText, unmount } = render(
      <ArticleForm {...defaultProps} />,
    );
    const textarea = getByLabelText('Post body');

    textarea.value = 'Before unmount';
    fireEvent.input(textarea);
    unmount();

    jest.advanceTimersByTime(1000);
    expect(setItemSpy).not.toHaveBeenCalled();
  });
});
