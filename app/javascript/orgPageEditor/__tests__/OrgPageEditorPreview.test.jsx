import { h } from 'preact';
import { act, fireEvent, render } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { OrgPageEditor } from '../OrgPageEditor';
import {
  handleImageUploading,
  handleImageUploadFailure,
} from '../../article-form/components/imageUploadHelpers';

const deferred = () => {
  let resolve;
  let reject;
  const promise = new Promise((done, fail) => {
    resolve = done;
    reject = fail;
  });
  return { promise, resolve, reject };
};

const previewResponse = (text) => ({
  json: () => Promise.resolve({ processed_html: `<p>${text}</p>` }),
});

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('OrgPageEditor preview requests', () => {
  const originalFetch = global.fetch;
  const originalRuntime = global.Runtime;
  const originalMatchMedia = window.matchMedia;

  beforeEach(() => {
    jest.spyOn(window, 'scrollTo').mockImplementation(() => {});
    window.matchMedia = jest.fn((query) => ({
      matches: false,
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
    global.Runtime = {
      isNativeIOS: jest.fn(() => false),
      getOSKeyboardModifierKeyString: jest.fn(() => 'cmd'),
    };
    global.fetch = jest.fn();
  });

  afterEach(() => {
    jest.restoreAllMocks();
    global.fetch = originalFetch;
    global.Runtime = originalRuntime;
    window.matchMedia = originalMatchMedia;
  });

  it.each(['success', 'failure'])(
    'ignores a delayed %s from an earlier preview',
    async (outcome) => {
      const older = deferred();
      const newer = deferred();
      global.fetch
        .mockReturnValueOnce(older.promise)
        .mockReturnValueOnce(newer.promise);
      const { getByRole, getByLabelText, findByText, queryByText } = render(
        <OrgPageEditor
          defaultValue="Original markdown"
          textAreaName="page[body_markdown]"
          previewUrl="/pages/preview"
        />,
      );

      fireEvent.click(getByRole('button', { name: 'Preview' }));
      fireEvent.click(getByRole('button', { name: 'Edit' }));
      fireEvent.change(getByLabelText('Page content'), {
        target: { value: 'Updated markdown' },
      });
      fireEvent.click(getByRole('button', { name: 'Preview' }));
      expect(JSON.parse(global.fetch.mock.calls[1][1].body)).toEqual({
        body_markdown: 'Updated markdown',
      });

      await act(async () => {
        newer.resolve(previewResponse('New preview'));
        await flush();
      });
      await findByText('New preview');

      await act(async () => {
        if (outcome === 'success') {
          older.resolve(previewResponse('Old preview'));
        } else {
          older.reject(new Error('Network error'));
        }
        await flush();
      });

      expect(queryByText('New preview')).toBeInTheDocument();
      expect(queryByText('Old preview')).not.toBeInTheDocument();
      expect(queryByText('Failed to load preview')).not.toBeInTheDocument();
      expect(global.fetch.mock.calls[0][1].signal.aborted).toBe(true);
    },
  );

  it('previews the live draft after a failed image upload removes a placeholder', async () => {
    global.fetch.mockResolvedValue(previewResponse('Previewed content'));
    const { getByLabelText, getByRole, findByText } = render(
      <OrgPageEditor
        defaultValue="Original markdown"
        textAreaName="page[body_markdown]"
        previewUrl="/pages/preview"
      />,
    );
    const textarea = getByLabelText('Page content');
    fireEvent.change(textarea, {
      target: { value: 'Edited draft\n![Uploading image](...)\n' },
    });
    handleImageUploadFailure({ current: textarea })({
      message: 'Upload failed',
    });
    expect(textarea).toHaveValue('Edited draft');

    fireEvent.click(getByRole('button', { name: 'Preview' }));
    await findByText('Previewed content');

    expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toEqual({
      body_markdown: 'Edited draft',
    });
  });

  it('does not copy a pending image upload placeholder into the saved draft', async () => {
    global.fetch.mockResolvedValue(previewResponse('Previewed content'));
    const { getByLabelText, getByRole, findByText } = render(
      <OrgPageEditor
        defaultValue="Original markdown"
        textAreaName="page[body_markdown]"
        previewUrl="/pages/preview"
      />,
    );
    const textarea = getByLabelText('Page content');
    textarea.selectionStart = textarea.value.length;
    textarea.selectionEnd = textarea.value.length;
    handleImageUploading({ current: textarea })();
    expect(textarea.value).toContain('![Uploading image](...)');

    fireEvent.click(getByRole('button', { name: 'Preview' }));
    await findByText('Previewed content');
    expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toEqual({
      body_markdown: 'Original markdown',
    });

    fireEvent.click(getByRole('button', { name: 'Edit' }));
    expect(getByLabelText('Page content')).toHaveValue('Original markdown');
  });

  it('cancels an outstanding preview when the editor unmounts', async () => {
    const pending = deferred();
    global.fetch.mockReturnValue(pending.promise);
    const { getByRole, unmount } = render(
      <OrgPageEditor
        defaultValue="Original markdown"
        textAreaName="page[body_markdown]"
        previewUrl="/pages/preview"
      />,
    );

    fireEvent.click(getByRole('button', { name: 'Preview' }));
    const { signal } = global.fetch.mock.calls[0][1];
    unmount();
    expect(signal.aborted).toBe(true);

    pending.reject(new Error('Aborted request'));
    await flush();
  });
});
