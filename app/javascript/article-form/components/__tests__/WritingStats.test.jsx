import { h } from 'preact';
import { render } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { i18nSupport } from '../../../__support__/i18n';
import { WritingStats, countWords, estimateReadingTime } from '../WritingStats';
import { EditorActions } from '../EditorActions';

const wordsOf = (count) =>
  Array.from({ length: count }, (_, index) => `word${index}`).join(' ');

describe('countWords', () => {
  it('returns 0 for empty, whitespace-only or syntax-only content', () => {
    expect(countWords()).toBe(0);
    expect(countWords(null)).toBe(0);
    expect(countWords('   \n\t ')).toBe(0);
    expect(countWords('# \n- \n> \n---\n```')).toBe(0);
  });

  it('counts whitespace-separated words, keeping contractions and hyphens whole', () => {
    expect(countWords('## Hello world')).toBe(2);
    expect(countWords("Don't stop the well-known **bold** move.")).toBe(6);
  });

  it('counts words in any script', () => {
    expect(countWords('Café crème déjà vu')).toBe(4);
    expect(countWords('Привет мир')).toBe(2);
  });

  it('ignores front matter written in the basic markdown editor', () => {
    const markdown =
      '---\ntitle: A long title here\npublished: false\ntags: ruby\n---\nOne two three';
    expect(countWords(markdown)).toBe(3);
  });
});

describe('estimateReadingTime', () => {
  it('returns 0 minutes when there is nothing to read', () => {
    expect(estimateReadingTime('')).toBe(0);
    expect(estimateReadingTime('---\ntitle: Hi\n---\n')).toBe(0);
  });

  it('rounds up to whole minutes at 275 words per minute', () => {
    expect(estimateReadingTime(wordsOf(1))).toBe(1);
    expect(estimateReadingTime(wordsOf(275))).toBe(1);
    expect(estimateReadingTime(wordsOf(276))).toBe(2);
  });

  it("matches the server's Ruby `split(/\\W+/)` token count", () => {
    // A leading non-word character produces an extra empty token in Ruby.
    expect(estimateReadingTime(`# ${wordsOf(275)}`)).toBe(2);
    // "don't" splits into two tokens on the server.
    expect(estimateReadingTime(`${wordsOf(274)} don't`)).toBe(2);
  });
});

describe('<WritingStats />', () => {
  beforeAll(() => {
    i18nSupport();
    document.body.dataset.locale = 'en';
  });

  afterAll(() => {
    delete document.body.dataset.locale;
  });

  it('shows a zero word count without a reading time for an empty post', () => {
    const { getByTestId } = render(<WritingStats markdown="" />);

    expect(getByTestId('article-form__writing-stats')).toHaveTextContent(
      /^0 words$/,
    );
  });

  it('uses the singular form and the minimum reading time for short posts', () => {
    const { getByTestId } = render(<WritingStats markdown="Hello" />);

    expect(getByTestId('article-form__writing-stats')).toHaveTextContent(
      '1 word • 1 min read',
    );
  });

  it('formats large word counts for the current locale', () => {
    const { getByTestId } = render(<WritingStats markdown={wordsOf(1234)} />);

    expect(getByTestId('article-form__writing-stats')).toHaveTextContent(
      '1,234 words • 5 min read',
    );
  });

  it('is shown in the editor footer and follows the post body', () => {
    const props = {
      onSaveDraft: jest.fn(),
      onPublish: jest.fn(),
      onClearChanges: jest.fn(),
      published: false,
      publishedAtDate: '',
      publishedAtTime: '',
      edited: true,
      version: 'v2',
      onConfigChange: jest.fn(),
      submitting: false,
      previewLoading: false,
      switchHelpContext: jest.fn(),
    };

    const { getByTestId, rerender } = render(
      <EditorActions {...props} passedData={{ bodyMarkdown: 'Hello world' }} />,
    );
    expect(getByTestId('article-form__writing-stats')).toHaveTextContent(
      '2 words • 1 min read',
    );

    rerender(
      <EditorActions
        {...props}
        passedData={{ bodyMarkdown: `Hello world ${wordsOf(300)}` }}
      />,
    );
    expect(getByTestId('article-form__writing-stats')).toHaveTextContent(
      '302 words • 2 min read',
    );
  });
});
