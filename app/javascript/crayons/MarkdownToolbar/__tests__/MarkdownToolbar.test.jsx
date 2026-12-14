import { h } from 'preact';
import { render, waitFor } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';
import { axe } from 'jest-axe';
import renderMarkdown from 'markdown-loader';
import '@testing-library/jest-dom';
import { snackbarItems } from '../../../Snackbar/addSnackbarItem';
import { MarkdownToolbar } from '../MarkdownToolbar';
import { BREAKPOINTS } from '@components/useMediaQuery';

describe('<MarkdownToolbar />', () => {
  const mockMatchMedia = (matchingQuery) => {
    window.matchMedia = jest.fn((query) => ({
      matches: query === matchingQuery,
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
  };

  beforeEach(() => {
    global.Runtime = {
      getOSKeyboardModifierKeyString: jest.fn(() => 'cmd'),
      isNativeIOS: jest.fn(() => {
        return false;
      }),
    };

    mockMatchMedia();
  });

  it('should have no a11y violations when rendered', async () => {
    const { container } = render(<MarkdownToolbar />);
    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  describe('table formatting', () => {
    const insertTable = async (selection, options = {}) => {
      const { before = '', after = '', label = /Insert table/ } = options;
      const user = userEvent.setup();
      const { getByRole } = render(
        <div>
          <MarkdownToolbar textAreaId="editor" />
          <textarea id="editor" defaultValue={before + selection + after} />
        </div>,
      );
      const editor = getByRole('textbox');
      editor.setSelectionRange(before.length, before.length + selection.length);
      await user.click(getByRole('button', { name: 'More options' }));
      await user.click(getByRole('menuitem', { name: label }));
      return editor;
    };

    it('uses English labels and selects the first heading without a translation payload', async () => {
      const editor = await insertTable('', { before: 'Intro', after: 'A | B' });

      expect(editor).toHaveValue(
        'Intro\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\nA | B',
      );
      expect(editor).toHaveFocus();
      const { value, selectionStart, selectionEnd } = editor;
      expect(value.slice(selectionStart, selectionEnd)).toBe('Column 1');
    });

    it('uses translated labels and headings when available', async () => {
      const core = {
        editor_insert_table: 'Insérer un tableau',
        editor_table_column: 'Colonne %{number}',
      };
      render(
        <div
          id="i18n-translations"
          data-locale="fr"
          data-translations={JSON.stringify({ fr: { core } })}
        />,
      );
      const editor = await insertTable('', { label: core.editor_insert_table });
      expect(editor).toHaveValue(
        '| Colonne 1 | Colonne 2 |\n| --- | --- |\n|  |  |\n\n',
      );
    });

    it('pads spreadsheet headings and short rows, preserving empty cells and pipes', async () => {
      const editor = await insertTable('Name\tColor\nA|B\t\tS\nC\tBlue\t\nD', {
        before: 'Intro\n\n',
        after: '\n\nNext',
      });
      expect(editor).toHaveValue(
        'Intro\n\n| Name | Color |  |\n| --- | --- | --- |\n| A&#124;B |  | S |\n| C | Blue |  |\n| D |  |  |\n\nNext',
      );
      expect(editor.selectionStart).toBe(editor.selectionEnd);
      expect(editor.value.slice(editor.selectionEnd)).toBe('\n\nNext');
    });

    it('renders raw, escaped and inline code pipes without splitting cells', async () => {
      const selection =
        'A\tB\tC\na|b x\\|y c\\\\|d\t`x|y\\|z`\t``<b>&|`**{{x}}**``';
      const editor = await insertTable(selection);
      const html = renderMarkdown.call({ cacheable: jest.fn() }, editor.value);
      const table = new DOMParser().parseFromString(html, 'text/html');
      const cells = table.querySelectorAll('td');

      expect(cells).toHaveLength(3);
      expect(cells[0].textContent).toBe('a|b x|y c\\|d');
      expect(cells[1].querySelector('code').textContent).toBe('x|y\\|z');
      expect(cells[2].textContent).toBe('<b>&|`**{{x}}**');
    });

    it('removes only boundary newlines, keeping empty edge cells and interior rows', async () => {
      const blankRows = 10000;
      const editor = await insertTable(
        `\n\n\tB\n${'\n'.repeat(blankRows)}C\tD\t\n\n`,
      );

      expect(editor).toHaveValue(
        `|  | B |  |\n| --- | --- | --- |\n${'|  |  |  |\n'.repeat(blankRows)}| C | D |  |\n\n`,
      );
    });

    it('keeps the selection when padding would make the table too large', async () => {
      const text = `A${'\t'.repeat(2000)}B${'\n'.repeat(2000)}C`;
      const { value, selectionStart, selectionEnd } = await insertTable(text);
      expect(value).toBe(text);
      expect(value.slice(selectionStart, selectionEnd)).toBe(text);
      expect(snackbarItems.pop().message).toMatch(/fewer rows or columns/);
    });

    it('puts plain lines in the first column without treating commas as separators', async () => {
      const editor = await insertTable('One, two\nThree');
      expect(editor).toHaveValue(
        '| Column 1 | Column 2 |\n| --- | --- |\n| One, two |  |\n| Three |  |\n\n',
      );
    });

    it('starts typing in the first cell when only headings are selected', async () => {
      const editor = await insertTable('Key\tValue');
      await userEvent.keyboard('Color');
      expect(editor).toHaveValue(
        '| Key | Value |\n| --- | --- |\n| Color |  |\n\n',
      );
    });
  });

  describe('small screen layout', () => {
    const smallScreenMediaQuery = `(max-width: ${BREAKPOINTS.Medium - 1}px)`;
    beforeEach(() => mockMatchMedia(smallScreenMediaQuery));

    it('should render only 5 formatters in main toolbar', () => {
      const { getByLabelText, queryByLabelText } = render(<MarkdownToolbar />);

      expect(getByLabelText('Bold')).toBeInTheDocument();
      expect(getByLabelText('Italic')).toBeInTheDocument();
      expect(getByLabelText('Ordered list')).toBeInTheDocument();
      expect(getByLabelText('Unordered list')).toBeInTheDocument();
      expect(getByLabelText('Link')).toBeInTheDocument();

      expect(queryByLabelText('Heading')).not.toBeInTheDocument();
      expect(queryByLabelText('Quote')).not.toBeInTheDocument();
      expect(queryByLabelText('Code')).not.toBeInTheDocument();
      expect(queryByLabelText('Code block')).not.toBeInTheDocument();
      expect(queryByLabelText('Embed')).not.toBeInTheDocument();
      expect(queryByLabelText('Underline')).not.toBeInTheDocument();
      expect(queryByLabelText('Strikethrough')).not.toBeInTheDocument();
      expect(queryByLabelText('Line divider')).not.toBeInTheDocument();
    });

    it('should render remaining formatters in overflow menu', async () => {
      const { getByLabelText } = render(<MarkdownToolbar />);

      getByLabelText('More options').click();

      await waitFor(() =>
        expect(getByLabelText('Heading')).toBeInTheDocument(),
      );

      expect(getByLabelText('Quote')).toBeInTheDocument();
      expect(getByLabelText('Code')).toBeInTheDocument();
      expect(getByLabelText('Code block')).toBeInTheDocument();
      expect(getByLabelText('Embed')).toBeInTheDocument();
      expect(getByLabelText('Underline')).toBeInTheDocument();
      expect(getByLabelText('Strikethrough')).toBeInTheDocument();
      expect(getByLabelText(/Insert table/)).toBeInTheDocument();
      expect(getByLabelText('Line divider')).toBeInTheDocument();
    });
  });

  describe('large screen layout', () => {
    const largeScreenMediaQuery = `(min-width: ${
      BREAKPOINTS.Medium
    }px) and (max-width: ${BREAKPOINTS.ExtraLarge - 1}px)`;
    beforeEach(() => mockMatchMedia(largeScreenMediaQuery));

    it('should render only 7 formatters in the main toolbar', () => {
      const { getByLabelText, queryByLabelText } = render(<MarkdownToolbar />);

      expect(getByLabelText('Bold')).toBeInTheDocument();
      expect(getByLabelText('Italic')).toBeInTheDocument();
      expect(getByLabelText('Ordered list')).toBeInTheDocument();
      expect(getByLabelText('Unordered list')).toBeInTheDocument();
      expect(getByLabelText('Link')).toBeInTheDocument();
      expect(getByLabelText('Heading')).toBeInTheDocument();
      expect(getByLabelText('Quote')).toBeInTheDocument();

      expect(queryByLabelText('Code')).not.toBeInTheDocument();
      expect(queryByLabelText('Code block')).not.toBeInTheDocument();
      expect(queryByLabelText('Embed')).not.toBeInTheDocument();
      expect(queryByLabelText('Underline')).not.toBeInTheDocument();
      expect(queryByLabelText('Strikethrough')).not.toBeInTheDocument();
      expect(queryByLabelText('Line divider')).not.toBeInTheDocument();
    });

    it('lets the overflow menu fit all formatters and both comment controls', async () => {
      const { getByLabelText, getByRole } = render(
        <MarkdownToolbar
          additionalSecondaryToolbarElements={[
            <button key="templates">Show templates</button>,
            <a key="help" href="/p/editor_guide">
              Help
            </a>,
          ]}
        />,
      );

      getByLabelText('More options').click();

      await waitFor(() => expect(getByLabelText('Code')).toBeInTheDocument());

      expect(getByRole('menu')).toHaveClass('max-w-unset');
      expect(getByLabelText('Code block')).toBeInTheDocument();
      expect(getByLabelText('Embed')).toBeInTheDocument();
      expect(getByLabelText('Underline')).toBeInTheDocument();
      expect(getByLabelText('Strikethrough')).toBeInTheDocument();
      expect(getByLabelText(/Insert table/)).toBeInTheDocument();
      expect(getByLabelText('Line divider')).toBeInTheDocument();
      expect(getByRole('menuitem', { name: 'Help' })).toBeInTheDocument();
    });
  });

  describe('extra large screen layout', () => {
    it('should render 10 formatters in the main toolbar', () => {
      const { getByLabelText, queryByLabelText } = render(<MarkdownToolbar />);

      expect(getByLabelText('Bold')).toBeInTheDocument();
      expect(getByLabelText('Italic')).toBeInTheDocument();
      expect(getByLabelText('Ordered list')).toBeInTheDocument();
      expect(getByLabelText('Unordered list')).toBeInTheDocument();
      expect(getByLabelText('Link')).toBeInTheDocument();
      expect(getByLabelText('Heading')).toBeInTheDocument();
      expect(getByLabelText('Quote')).toBeInTheDocument();
      expect(getByLabelText('Code')).toBeInTheDocument();
      expect(getByLabelText('Code block')).toBeInTheDocument();
      expect(getByLabelText('Embed')).toBeInTheDocument();

      expect(queryByLabelText('Underline')).not.toBeInTheDocument();
      expect(queryByLabelText('Strikethrough')).not.toBeInTheDocument();
      expect(queryByLabelText('Line divider')).not.toBeInTheDocument();
    });

    it('should render remaining formatters in overflow menu', async () => {
      const { getByLabelText } = render(<MarkdownToolbar />);

      getByLabelText('More options').click();

      await waitFor(() =>
        expect(getByLabelText('Underline')).toBeInTheDocument(),
      );

      expect(getByLabelText('Strikethrough')).toBeInTheDocument();
      expect(getByLabelText(/Insert table/)).toBeInTheDocument();
      expect(getByLabelText('Line divider')).toBeInTheDocument();
    });
  });

  it('should render any custom secondary toolbar elements', async () => {
    const exampleLink = <a href="/something">Some link</a>;
    const exampleButton = <button>Some button</button>;

    const { getByLabelText, getByRole } = render(
      <MarkdownToolbar
        additionalSecondaryToolbarElements={[exampleButton, exampleLink]}
      />,
    );

    getByLabelText('More options').click();

    await waitFor(() =>
      expect(getByLabelText('Underline')).toBeInTheDocument(),
    );

    expect(getByRole('menuitem', { name: 'Some link' })).toBeInTheDocument();
    expect(getByRole('menuitem', { name: 'Some button' })).toBeInTheDocument();
  });
});
