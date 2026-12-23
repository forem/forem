import { h } from 'preact';
import { act, fireEvent, render } from '@testing-library/preact';
import { MarkdownToolbar } from '../../../crayons/MarkdownToolbar/MarkdownToolbar';
import { processImageUpload } from '../../actions';
import {
  handleImageUploading,
  handleImageUploadSuccess,
  handleImageUploadFailure,
} from '../imageUploadHelpers';

jest.mock('../../../packs/validateFileInputs', () => ({
  validateFileInputs: jest.fn(() => true),
}));
jest.mock('../../../Snackbar', () => ({ addSnackbarItem: jest.fn() }));

const deferred = () => {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
};
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
const file = (name) => new File(['image'], name, { type: 'image/png' });

describe('Markdown image upload ownership', () => {
  const originalFetch = global.fetch;
  let textarea;
  beforeEach(() => {
    global.fetch = jest.fn();
    textarea = document.createElement('textarea');
    textarea.id = 'markdown-image-upload';
    global.Runtime = {
      getOSKeyboardModifierKeyString: jest.fn(() => 'cmd'),
      isNativeIOS: jest.fn(() => false),
    };
    window.matchMedia = jest.fn((query) => ({
      matches: false,
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
    textarea.value = 'First section\nSecond section';
    document.body.appendChild(textarea);
  });
  afterEach(() => {
    textarea.remove();
    global.fetch = originalFetch;
  });

  function upload(name, position) {
    textarea.setSelectionRange(position, position);
    const ref = { current: textarea };
    processImageUpload(
      [file(name)],
      handleImageUploading(ref),
      handleImageUploadSuccess(ref),
      handleImageUploadFailure(ref),
    );
  }

  it('places each image at its own insertion point when uploads resolve out of order', async () => {
    const first = deferred();
    const second = deferred();
    global.fetch
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);
    upload('first.png', 'First section'.length);
    upload('second.png', textarea.value.length);
    second.resolve({ json: async () => ({ links: ['second.png'] }) });
    await flush();
    first.resolve({ json: async () => ({ links: ['first.png'] }) });
    await flush();
    expect(textarea.value.indexOf('first.png')).toBeLessThan(
      textarea.value.indexOf('Second section'),
    );
    expect(textarea.value.indexOf('second.png')).toBeGreaterThan(
      textarea.value.indexOf('Second section'),
    );
  });

  it('removes only the failed upload while another image is still pending', async () => {
    const first = deferred();
    const second = deferred();
    global.fetch
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);
    upload('first.png', 'First section'.length);
    upload('second.png', textarea.value.length);
    second.resolve({ json: async () => ({ error: 'Upload failed' }) });
    await flush();
    first.resolve({ json: async () => ({ links: ['first.png'] }) });
    await flush();
    expect(textarea.value.indexOf('first.png')).toBeLessThan(
      textarea.value.indexOf('Second section'),
    );
    expect(textarea.value).not.toContain('Uploading image');
    expect(textarea.value).not.toContain('forem-image-upload');
  });

  it('leaves the draft unchanged if the user removed the pending placeholder', async () => {
    const pending = deferred();
    global.fetch.mockReturnValueOnce(pending.promise);
    upload('deleted.png', 'First section'.length);
    textarea.value = 'Edited draft';
    textarea.setSelectionRange(5, 5);
    pending.resolve({ json: async () => ({ links: ['deleted.png'] }) });
    await flush();
    expect(textarea.value).toBe('Edited draft');
    expect(textarea.selectionStart).toBe(5);
  });

  it('preserves the caret in unrelated text when replacing an earlier marker', async () => {
    const pending = deferred();
    global.fetch.mockReturnValueOnce(pending.promise);
    upload('first.png', 'First section'.length);
    textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    pending.resolve({ json: async () => ({ links: ['first.png'] }) });
    await flush();
    expect(textarea.selectionStart).toBe(textarea.value.length);
    expect(textarea.selectionEnd).toBe(textarea.value.length);
  });

  it('does not update a detached textarea when its request finishes', async () => {
    const pending = deferred();
    global.fetch.mockReturnValueOnce(pending.promise);
    upload('first.png', 'First section'.length);
    const value = textarea.value;
    textarea.remove();
    pending.resolve({ json: async () => ({ links: ['first.png'] }) });
    await flush();
    expect(textarea.value).toBe(value);
  });

  it('keeps toolbar and pasted image uploads independent', async () => {
    const first = deferred();
    const second = deferred();
    global.fetch
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);
    const { container } = render(<MarkdownToolbar textAreaId={textarea.id} />);

    upload('pasted.png', 'First section'.length);
    textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    fireEvent.change(container.querySelector('#image-upload-field'), {
      target: { files: [file('toolbar.png')] },
    });
    await act(async () => {
      second.resolve({ json: async () => ({ links: ['toolbar.png'] }) });
      await flush();
    });
    await act(async () => {
      first.resolve({ json: async () => ({ links: ['pasted.png'] }) });
      await flush();
    });
    expect(textarea.value.indexOf('pasted.png')).toBeLessThan(
      textarea.value.indexOf('Second section'),
    );
    expect(textarea.value.indexOf('toolbar.png')).toBeGreaterThan(
      textarea.value.indexOf('Second section'),
    );
    expect(textarea.value).not.toContain('Uploading image');
    expect(textarea.value).not.toContain('forem-image-upload');
  });
  it('avoids reusing a marker that already exists in a restored draft', () => {
    let freshStart;
    let freshFinish;
    jest.isolateModules(() => {
      const operations = require('../../../utilities/markdownImageUpload');
      freshStart = operations.startMarkdownImageUpload;
      freshFinish = operations.finishMarkdownImageUpload;
    });
    textarea.value =
      'Old ![Uploading image](...)<!--forem-image-upload:1-->\nNew section';
    textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    const upload = freshStart(textarea);
    freshFinish(upload, '![Image description](new.png)');
    expect(textarea.value).toContain(
      'Old ![Uploading image](...)<!--forem-image-upload:1-->',
    );
    expect(textarea.value.indexOf('new.png')).toBeGreaterThan(
      textarea.value.indexOf('New section'),
    );
  });
});
