import { h } from 'preact';
import { render, waitFor } from '@testing-library/preact';
import fetch from 'jest-fetch-mock';
import '@testing-library/jest-dom';
import { userEvent } from '@testing-library/user-event';
import { axe } from 'jest-axe';
import { Form } from '../Form';

import '@testing-library/jest-dom';

fetch.enableMocks();

// Keep original scrollTo to restore after the suite
const originalScrollTo = window.scrollTo;

// Mock Algolia
jest.mock('algoliasearch/lite', () => {
  const searchClient = {
    initIndex: jest.fn(() => ({
      search: jest.fn().mockResolvedValue({ hits: [] })
    }))
  };
  return jest.fn(() => searchClient);
});

let bodyMarkdown;
let mainImage;

// Axe flags an error for the multi-line combobox we use for Autosuggest, since a combobox should be a single line input.
// This is a known issue documented on https://github.com/forem/forem/pull/13044, and these custom rules only apply to the two tests referencing them below.
const customAxeRules = {
  'aria-allowed-role': { enabled: false },
  'aria-required-children': { enabled: false },
};

describe('<Form />', () => {
  beforeEach(() => {
    global.Runtime = {
      isNativeIOS: jest.fn(() => {
        return false;
      }),
      getOSKeyboardModifierKeyString: jest.fn(() => 'cmd'),
    };

    global.window.matchMedia = jest.fn((query) => {
      return {
        matches: false,
        media: query,
        addListener: jest.fn(),
        removeListener: jest.fn(),
      };
    });

    // In jsdom, window.scrollTo is not implemented; mock to avoid throws.
    window.scrollTo = jest.fn();
  });

  afterAll(() => {
    // Restore original scrollTo after all tests in this file
    window.scrollTo = originalScrollTo;
  });

  describe('v1', () => {
    beforeEach(() => {
      bodyMarkdown =
        '---↵title: Test Title v1↵published: false↵description: some description↵tags: javascript, career↵cover_image: https://dev-to-uploads.s3.amazonaws.com/uploads/user/profile_image/3/13d3b32a-d381-4549-b95e-ec665768ce8f.png↵---↵↵Lets do this v1 changes↵↵![Alt Text](/i/12qpyywb0jlj6hksp9fn.png)';
      mainImage =
        'https://dev-to-uploads.s3.amazonaws.com/uploads/user/profile_image/3/13d3b32a-d381-4549-b95e-ec665768ce8f.png';
    });

    it('should have no a11y violations', async () => {
      const { container } = render(
        <Form
          titleDefaultValue="Test Title v1"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue={bodyMarkdown}
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v1"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      const results = await axe(container, {
        rules: customAxeRules,
      });

      expect(results).toHaveNoViolations();
    });

    it('renders the v1 form', () => {
      const { queryByTestId, queryByLabelText, queryByAltText, getByTestId } =
        render(
          <Form
            titleDefaultValue="Test Title v1"
            titleOnChange={null}
            tagsDefaultValue="javascript, career"
            tagsOnInput={null}
            bodyDefaultValue={bodyMarkdown}
            bodyOnChange={null}
            bodyHasFocus={false}
            version="v1"
            mainImage={mainImage}
            onMainImageUrlChange={null}
            errors={null}
            switchHelpContext={null}
          />,
        );

      expect(getByTestId('article-form__body')).toBeInTheDocument();
      expect(queryByAltText(/post cover/i)).not.toBeInTheDocument();
      expect(queryByTestId('article-form__title')).not.toBeInTheDocument();
      expect(queryByLabelText('Post Tags')).not.toBeInTheDocument();
    });

    it('renders the markdown toolbar and overflow menu in the v1 form', async () => {
      const { getByRole, queryByRole } = render(
        <Form
          titleDefaultValue="Test Title v1"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue=""
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v1"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      const textArea = getByRole('textbox', { name: /Post Content/ });
      getByRole('button', { name: 'Bold' }).click();
      expect(textArea.value).toEqual('****');

      const overflowMenuButton = getByRole('button', { name: 'More options' });
      overflowMenuButton.click();
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'true'),
      );
      expect(getByRole('menuitem', { name: 'Underline' })).toBeInTheDocument();
      expect(queryByRole('menuitem', { name: 'Help' })).not.toBeInTheDocument();
      expect(queryByRole('button', { name: 'Help' })).not.toBeInTheDocument();
    });

    it('renders the Help button in the primary toolbar on small screens and dispatches toggle-editor-guide', () => {
      global.window.matchMedia = jest.fn((query) => ({
        matches: query === '(max-width: 767px)',
        media: query,
        addListener: jest.fn(),
        removeListener: jest.fn(),
      }));

      const dispatchSpy = jest.spyOn(document, 'dispatchEvent');
      const { getByRole } = render(
        <Form
          titleDefaultValue="Test Title v1"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue=""
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v1"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      const helpButton = getByRole('button', { name: 'Help' });
      expect(helpButton).toBeInTheDocument();
      helpButton.click();
      expect(dispatchSpy).toHaveBeenCalledWith(
        expect.objectContaining({ type: 'toggle-editor-guide' }),
      );
      dispatchSpy.mockRestore();
    });

    it('moves Upload Agent Session and Help into the overflow menu on extra-small screens (< 480px)', async () => {
      global.window.matchMedia = jest.fn((query) => ({
        matches:
          query === '(max-width: 479px)' || query === '(max-width: 767px)',
        media: query,
        addListener: jest.fn(),
        removeListener: jest.fn(),
      }));

      const { getByRole, queryByRole } = render(
        <Form
          titleDefaultValue="Test Title v1"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue=""
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v1"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      expect(queryByRole('link', { name: 'Upload Agent Session' })).not.toBeInTheDocument();
      expect(queryByRole('button', { name: 'Help' })).not.toBeInTheDocument();

      const overflowMenuButton = getByRole('button', { name: 'More options' });
      overflowMenuButton.click();
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'true'),
      );

      expect(getByRole('menuitem', { name: 'Upload Agent Session' })).toBeInTheDocument();
      expect(getByRole('menuitem', { name: 'Help' })).toBeInTheDocument();
    });
  });

  describe('v2', () => {
    beforeEach(() => {
      fetch.resetMocks();

      bodyMarkdown =
        '---↵title: Test Title v2↵published: false↵description: some description↵tags: javascript, career↵cover_image: https://dev-to-uploads.s3.amazonaws.com/uploads/badge/badge_image/12/8_week_streak-Shadow.png↵---↵↵Lets do this v2 changes↵↵![Alt Text](/i/12qpyywb0jlj6hksp9fn.png)';
      mainImage =
        'https://dev-to-uploads.s3.amazonaws.com/uploads/badge/badge_image/12/8_week_streak-Shadow.png';

      window.fetch = fetch;
      window.getCsrfToken = async () => 'this-is-a-csrf-token';

      fetch.mockResponse((req) =>
        Promise.resolve(
          req.url.includes('/tags/suggest')
            ? '[]'
            : JSON.stringify({ result: [] }),
        ),
      );
    });

    it('should have no a11y violations', async () => {
      const { container } = render(
        <Form
          titleDefaultValue="Test Title v2"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue={bodyMarkdown}
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v2"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );
      const results = await axe(container, {
        rules: customAxeRules,
      });

      expect(results).toHaveNoViolations();
    });

    it('keeps tag entry available when loading top tags fails', async () => {
      fetch.mockRejectOnce(new TypeError('Load failed'));
      const tagsOnInput = jest.fn();
      const { container } = render(
        <Form
          titleDefaultValue="My draft"
          titleOnChange={jest.fn()}
          tagsDefaultValue=""
          tagsOnInput={tagsOnInput}
          bodyDefaultValue=""
          bodyOnChange={jest.fn()}
          bodyHasFocus={false}
          version="v2"
          mainImage=""
          onMainImageUrlChange={jest.fn()}
          switchHelpContext={jest.fn()}
        />,
      );

      expect(fetch).toHaveBeenCalledWith('/tags/suggest');
      await userEvent.type(container.querySelector('#tag-input'), 'css,');
      await waitFor(() => expect(tagsOnInput).toHaveBeenCalledWith('css'));
    });

    it('renders the v2 form', () => {
      const { getByTestId, getByRole, getByLabelText } = render(
        <Form
          titleDefaultValue="Test Title v2"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue={bodyMarkdown}
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v2"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      expect(getByRole('img', { name: /post cover/i })).toBeInTheDocument();
      expect(getByRole('textbox', { name: /post title/i })).toBeInTheDocument();
      expect(
        getByRole('combobox', { hidden: true }), // Autosuggest creates a combobox element for tags
      ).toBeInTheDocument();
      expect(getByTestId('article-form__body')).toBeInTheDocument();

      const coverImageInput = getByLabelText('Change', { exact: false });

      // Allow any image format
      expect(coverImageInput.getAttribute('accept')).toEqual('image/*');

      // Ensure max file size
      expect(Number(coverImageInput.dataset.maxFileSizeMb)).toEqual(25);
    });

    it('renders a toolbar of markdown formatters', () => {
      const { getByRole } = render(
        <Form
          titleDefaultValue="Test Title v2"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue=""
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v2"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      const textArea = getByRole('textbox', { name: /Post Content/ });

      getByRole('button', { name: 'Bold' }).click();
      expect(textArea.value).toEqual('****');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Italic' }).click();
      expect(textArea.value).toEqual('__');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Link' }).click();
      expect(textArea.value).toEqual('[](url)');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Ordered list' }).click();
      expect(textArea.value).toEqual('1. \n');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Unordered list' }).click();
      expect(textArea.value).toEqual('- \n');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Heading' }).click();
      expect(textArea.value).toEqual('## \n');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Quote' }).click();
      expect(textArea.value).toEqual('> \n');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Code' }).click();
      expect(textArea.value).toEqual('``');
      userEvent.clear(textArea);

      getByRole('button', { name: 'Code block' }).click();
      expect(textArea.value).toEqual('```\n\n```\n');
      userEvent.clear(textArea);
    });

    it('renders an overflow menu of markdown formatters', async () => {
      const { getByRole } = render(
        <Form
          titleDefaultValue="Test Title v2"
          titleOnChange={null}
          tagsDefaultValue="javascript, career"
          tagsOnInput={null}
          bodyDefaultValue=""
          bodyOnChange={null}
          bodyHasFocus={false}
          version="v2"
          mainImage={mainImage}
          onMainImageUrlChange={null}
          errors={null}
          switchHelpContext={null}
        />,
      );

      const textArea = getByRole('textbox', { name: 'Post Content' });
      const overflowMenuButton = getByRole('button', { name: 'More options' });

      overflowMenuButton.click();
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'true'),
      );

      getByRole('menuitem', { name: 'Underline' }).click();
      expect(textArea.value).toEqual('<u></u>');
      userEvent.clear(textArea);
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'false'),
      );

      getByRole('button', { name: 'More options' }).click();
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'true'),
      );

      getByRole('menuitem', { name: 'Strikethrough' }).click();
      expect(textArea.value).toEqual('~~~~');
      userEvent.clear(textArea);
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'false'),
      );

      getByRole('button', { name: 'More options' }).click();
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'true'),
      );

      getByRole('menuitem', { name: 'Line divider' }).click();
      expect(textArea.value).toEqual('---\n\n');
      userEvent.clear(textArea);
      await waitFor(() =>
        expect(overflowMenuButton).toHaveAttribute('aria-expanded', 'false'),
      );
    });
  });

  // Tests for auto-scrolling on errors
  describe('auto-scroll on errors', () => {
    const baseProps = {
      titleDefaultValue: 'Test',
      titleOnChange: null,
      tagsDefaultValue: 'javascript, career',
      tagsOnInput: null,
      bodyDefaultValue: '',
      bodyOnChange: null,
      bodyHasFocus: false,
      version: 'v1',
      mainImage: 'https://example.com/image.png',
      onMainImageUrlChange: null,
      switchHelpContext: null,
    };

    const renderForm = (override = {}) =>
      render(<Form {...baseProps} {...override} />);

    afterEach(() => {
      // Ensure clean slate for scrollTo between tests
      jest.clearAllMocks();
    });

    it('does NOT scroll when rendered without errors', async () => {
      renderForm({ errors: null });
      // Guard against async effect timing
      await waitFor(() => {
        expect(window.scrollTo).not.toHaveBeenCalled();
      });
    });

    it('scrolls when rendered with errors (initial render)', async () => {
      renderForm({ errors: { title: ["can't be blank"] } });
      await waitFor(() => {
        expect(window.scrollTo).toHaveBeenCalled();
      });
    });

    it('scrolls when errors change from falsy -> truthy (update)', async () => {
      const { rerender } = renderForm({ errors: undefined });
      expect(window.scrollTo).not.toHaveBeenCalled();

      rerender(<Form {...baseProps} errors={{ email: ['Invalid'] }} />);
      await waitFor(() => {
        expect(window.scrollTo).toHaveBeenCalled();
      });
    });

    it('does NOT scroll when errors change from truthy -> falsy', async () => {
      const { rerender } = renderForm({ errors: { x: ['oops'] } });

      // initial effect
      await waitFor(() => {
        expect(window.scrollTo).toHaveBeenCalledTimes(1);
      });

      jest.clearAllMocks();

      rerender(<Form {...baseProps} errors={null} />);
      // Should not scroll when errors become falsy
      await waitFor(() => {
        expect(window.scrollTo).not.toHaveBeenCalled();
      });
    });
  });

  it('shows errors if there are any', () => {
    const errors = {
      title: ["can't be blank"],
      main_image: ['is not a valid URL'],
    };
    const { getByTestId } = render(
      <Form
        titleDefaultValue="Test Title v2"
        titleOnChange={null}
        tagsDefaultValue="javascript, career"
        tagsOnInput={null}
        bodyDefaultValue={bodyMarkdown}
        bodyOnChange={null}
        bodyHasFocus={false}
        version="v2"
        mainImage={mainImage}
        onMainImageUrlChange={null}
        errors={errors}
        switchHelpContext={null}
      />,
    );

    const errorMsg = getByTestId('error-message');
    expect(errorMsg.textContent).toContain('title');
    expect(errorMsg.textContent).toContain('main_image');
  });
});
