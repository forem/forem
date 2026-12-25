import {
  noDefaultAltTextRule,
  noEmptyAltTextRule,
} from '@utilities/markdown/markdownLintCustomRules';

// Builds the token structure markdownlint passes to custom rules for a single
// line of markdown, with one child token per image (content is the alt text).
const tokensForLine = (line, altTexts) => [
  {
    type: 'inline',
    lineNumber: 1,
    line,
    content: line,
    children: altTexts.map((altText) => ({
      type: 'image',
      content: altText,
      lineNumber: 1,
      line,
    })),
  },
];

const runRule = (rule, tokens) => {
  const onError = jest.fn();
  rule.function({ tokens }, onError);
  return onError.mock.calls.map(([error]) => error.context);
};

const lint = (rule, line, altTexts) =>
  runRule(rule, tokensForLine(line, altTexts));

// markdownlint 0.23.1 does not advance the child line counter for a newline
// inside an image's alt text or title, so every later image in the paragraph
// is given the line where that image started. These tokens mirror what it
// produces for this markdown.
const multiLineAltTokens = (secondAltText) => [
  {
    type: 'inline',
    lineNumber: 1,
    line: '![two',
    content: `![two\nlines](a.png) ![${secondAltText}](b.png)`,
    children: [
      { type: 'image', content: 'two\nlines', lineNumber: 1, line: '![two' },
      { type: 'image', content: secondAltText, lineNumber: 1, line: '![two' },
    ],
  },
];

describe('noEmptyAltTextRule', () => {
  it('points at the image with empty alt text', () => {
    expect(lint(noEmptyAltTextRule, '![](a.png)', [''])).toEqual([
      'Consider adding an image description in the square brackets at ![](a.png)',
    ]);
  });

  it('points at the image missing alt text when an earlier image on the line has one', () => {
    expect(
      lint(noEmptyAltTextRule, '![logo](a.png) ![](b.png)', ['logo', '']),
    ).toEqual([
      'Consider adding an image description in the square brackets at ![](b.png)',
    ]);
  });

  it('finds the image when markdownlint gives it a line without its markdown', () => {
    expect(runRule(noEmptyAltTextRule, multiLineAltTokens(''))).toEqual([
      'Consider adding an image description in the square brackets at ![](b.png)',
    ]);
  });

  it('leaves out the location rather than showing undefined when the markdown cannot be found', () => {
    expect(lint(noEmptyAltTextRule, 'See ![][logo]', [''])).toEqual([
      'Consider adding an image description in the square brackets',
    ]);
  });

  it('does not flag an image that has alt text', () => {
    expect(
      lint(noEmptyAltTextRule, 'Use `![]()` to add ![a cat](a.png)', ['a cat']),
    ).toEqual([]);
  });
});

describe('noDefaultAltTextRule', () => {
  it('points at the image with the default alt text', () => {
    expect(
      lint(noDefaultAltTextRule, '![logo](a.png) ![Image description](b.png)', [
        'logo',
        'Image description',
      ]),
    ).toEqual([
      "Consider replacing the 'Image description' in square brackets at ![Image description](b.png) with a description of the image",
    ]);
  });

  it('finds the image when markdownlint gives it a line without its markdown', () => {
    expect(
      runRule(noDefaultAltTextRule, multiLineAltTokens('Image description')),
    ).toEqual([
      "Consider replacing the 'Image description' in square brackets at ![Image description](b.png) with a description of the image",
    ]);
  });
});
