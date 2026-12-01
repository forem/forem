import { h } from 'preact';
import { render } from '@testing-library/preact';
import { CommentListItem } from '../CommentListItem';
import { singleComment } from './utilities/commentUtilities';

describe('<CommentListItem />', () => {
  beforeEach(() => {
    global.timeAgo = jest.fn(() => '4 days ago');
  });

  it('interpolates the username into the avatar alt text', () => {
    const { getByAltText } = render(
      <CommentListItem comment={singleComment} />,
    );

    expect(getByAltText(`${singleComment.username} avatar`)).toBeTruthy();
  });

  it('renders long unbroken comment text and preserves code blocks inside the comment container', () => {
    const unbrokenText = 'im99%sureyouaretraumareacting,'.repeat(10);
    const longCode = 'const_long_identifier_'.repeat(10);

    const { container: textContainer, getByTestId: getTextByTestId } = render(
      <CommentListItem
        comment={{
          ...singleComment,
          safe_processed_html: `<p>${unbrokenText}</p>`,
        }}
      />,
    );

    const commentBody = textContainer.querySelector('.crayons-comment__body');
    const commentInner = getTextByTestId('comment-content');

    expect(commentBody.contains(commentInner)).toBe(true);
    expect(commentInner.classList.contains('crayons-comment__inner')).toBe(
      true,
    );
    expect(commentInner.textContent).toContain('...');

    const codeHtml =
      '<div class="highlight js-code-highlight">' +
      `<pre class="highlight plaintext"><code>${longCode}</code></pre></div>`;

    const { container: codeContainer } = render(
      <CommentListItem
        comment={{
          ...singleComment,
          safe_processed_html: codeHtml,
        }}
      />,
    );

    expect(
      codeContainer.querySelector('.crayons-comment__inner pre code'),
    ).toBeTruthy();
  });
});
