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

  it('keeps drafts at the same URL separate across accounts', () => {
    const open = (viewerId) =>
      render(<ArticleForm {...defaultProps} viewerId={viewerId} />);
    const first = open('42');
    fireEvent.input(first.getByLabelText('Post body'), {
      target: { value: 'Private draft' },
    });
    window.dispatchEvent(new Event('pagehide'));
    first.unmount();
    const other = open('63');
    expect(other.getByLabelText('Post body').value).toBe('Initial body');
    fireEvent.input(other.getByLabelText('Post body'), {
      target: { value: 'Second account' },
    });
    window.dispatchEvent(new Event('pagehide'));
    other.unmount();
    const original = open('42');
    expect(original.getByLabelText('Post body').value).toBe('Private draft');
    submitArticle.mockImplementation(({ onSuccess }) => onSuccess());
    fireEvent.click(original.getByText('Save draft'));
    original.unmount();
    expect(open('63').getByLabelText('Post body').value).toBe('Second account');
  });

  it('recovers a pre-upgrade draft once without losing the original on a failed write', () => {
    const saved = JSON.stringify({
      bodyMarkdown: 'Existing draft',
      updatedAt: '2025-02-01T00:00:00Z',
    });
    localStorage.setItem(storageKey(), saved);
    setItemSpy.mockImplementationOnce(() => {
      throw new Error('Quota exceeded');
    });
    const first = render(<ArticleForm {...defaultProps} viewerId="42" />);
    expect(first.getByLabelText('Post body').value).toBe('Existing draft');
    expect(localStorage.getItem(storageKey())).toBe(saved);
    first.unmount();
    const retry = render(<ArticleForm {...defaultProps} viewerId="42" />);
    expect(retry.getByLabelText('Post body').value).toBe('Existing draft');
    expect(JSON.parse(localStorage.getItem(storageKey()))).toEqual({
      ...JSON.parse(saved),
      viewerId: '42',
    });
    retry.unmount();
    expect(
      render(<ArticleForm {...defaultProps} viewerId="63" />).getByLabelText(
        'Post body',
      ).value,
    ).toBe('Initial body');
  });

  it('keeps editing and server saves available with corrupt or blocked storage', () => {
    localStorage.setItem(storageKey(), '{broken');
    const { getByLabelText, getByText } = render(
      <ArticleForm {...defaultProps} viewerId="42" />,
    );
    expect(getByLabelText('Post body').value).toBe('Initial body');
    const blocked = () => {
      throw new Error('Storage blocked');
    };
    setItemSpy.mockImplementation(blocked);
    removeItemSpy.mockImplementation(blocked);
    fireEvent.input(getByLabelText('Post body'), {
      target: { value: 'Updated' },
    });
    jest.advanceTimersByTime(500);
    submitArticle.mockImplementation(({ onSuccess }) => onSuccess());
    fireEvent.click(getByText('Save draft'));
    expect(submitArticle.mock.calls[0][0].payload.bodyMarkdown).toBe('Updated');
  });

  it('does not replace another tab’s draft when an unchanged editor unloads', () => {
    const { getByLabelText } = render(<ArticleForm {...defaultProps} />);
    const otherDraft = JSON.stringify({ bodyMarkdown: 'A newer version' });
    localStorage.setItem(storageKey(), otherDraft);
    window.dispatchEvent(new Event('beforeunload'));
    expect(localStorage.getItem(storageKey())).toBe(otherDraft);

    fireEvent.input(getByLabelText('Post body'), {
      target: { value: 'Edited' },
    });
    jest.advanceTimersByTime(500);
    localStorage.removeItem(storageKey());
    window.dispatchEvent(new Event('beforeunload'));
    expect(localStorage.getItem(storageKey())).toBeNull();
  });

  it('only rechecks sessions for connected editors returning from browser history', async () => {
    const originalFetch = window.fetch;
    window.fetch = jest.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ user: JSON.stringify({ id: 42 }) }),
    });
    const restore = () =>
      window.dispatchEvent(
        Object.assign(new Event('pageshow'), { persisted: true }),
      );
    try {
      const { unmount } = render(
        <ArticleForm {...defaultProps} viewerId="42" />,
      );
      window.dispatchEvent(new Event('pageshow'));
      expect(window.fetch).not.toHaveBeenCalled();
      await act(async () => {
        restore();
      });
      expect(window.fetch).toHaveBeenCalledWith('/async_info/base_data', {
        cache: 'no-store',
      });
      unmount();
      restore();
      expect(window.fetch).toHaveBeenCalledTimes(1);
    } finally {
      window.fetch = originalFetch;
    }
  });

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
