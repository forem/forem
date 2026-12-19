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
    children: altTexts.map((altText) => ({
      type: 'image',
      content: altText,
      lineNumber: 1,
      line,
    })),
  },
];

const lint = (rule, line, altTexts) => {
  const onError = jest.fn();
  rule.function({ tokens: tokensForLine(line, altTexts) }, onError);
  return onError.mock.calls.map(([error]) => error.context);
};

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
});
