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

  it('renders long unbroken comment text inside the wrappable comment body container', () => {
    const unbrokenText = 'im99%sureyouaretraumareacting,'.repeat(10);
    const longComment = {
      ...singleComment,
      safe_processed_html: `<p>${unbrokenText}</p>`,
    };

    const { container, getByTestId } = render(
      <CommentListItem comment={longComment} />,
    );

    const commentBody = container.querySelector('.crayons-comment__body');
    const commentInner = getByTestId('comment-content');

    expect(commentBody).toBeTruthy();
    expect(commentBody.contains(commentInner)).toBe(true);
    expect(commentInner.classList.contains('crayons-comment__inner')).toBe(
      true,
    );
    expect(commentInner.textContent).toContain('...');
  });
});
