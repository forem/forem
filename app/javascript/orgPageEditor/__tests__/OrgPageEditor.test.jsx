import { h } from 'preact';
import { fireEvent, render } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { OrgPageEditor } from '../OrgPageEditor';

describe('OrgPageEditor form submission', () => {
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
    global.fetch = jest.fn().mockResolvedValue({
      json: () =>
        Promise.resolve({ processed_html: '<p>Previewed content</p>' }),
    });
  });

  afterEach(() => {
    jest.restoreAllMocks();
    global.fetch = originalFetch;
    global.Runtime = originalRuntime;
    window.matchMedia = originalMatchMedia;
  });

  it.each(['Updated markdown\nwith a second line', ''])(
    'submits the current draft when previewing %j',
    async (draft) => {
      const name = 'page[body_markdown]';
      const { container, getByLabelText, getByRole, findByText } = render(
        <form>
          <OrgPageEditor
            defaultValue="Original markdown"
            textAreaName={name}
            previewUrl="/pages/preview"
          />
          <button type="submit">Save page</button>
        </form>,
      );
      const form = container.querySelector('form');
      fireEvent.change(getByLabelText('Page content'), {
        target: { value: draft },
      });
      expect(new FormData(form).getAll(name)).toEqual([draft]);

      fireEvent.click(getByRole('button', { name: 'Preview' }));
      await findByText('Previewed content');
      expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toEqual({
        body_markdown: draft,
      });
      expect(new FormData(form).getAll(name)).toEqual([draft]);

      fireEvent.click(getByRole('button', { name: 'Edit' }));
      expect(getByLabelText('Page content')).toHaveValue(draft);
      expect(new FormData(form).getAll(name)).toEqual([draft]);
    },
  );
});
