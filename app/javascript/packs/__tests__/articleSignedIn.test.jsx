import { waitFor } from '@testing-library/preact';
import '@testing-library/jest-dom';
import {
  getCommentSubscriptionStatus,
  CommentSubscription,
} from '../../CommentSubscription';

jest.mock('../../Snackbar', () => ({
  Snackbar: () => null,
  addSnackbarItem: jest.fn(),
}));
jest.mock('../../liquidTags/userSubscriptionLiquidTag', () => ({
  initializeUserSubscriptionLiquidTagContent: jest.fn(),
}));
jest.mock('../../CommentSubscription', () => ({
  getCommentSubscriptionStatus: jest.fn(),
  setCommentSubscriptionStatus: jest.fn(),
  CommentSubscription: jest.fn(() => null),
}));

describe('article comment subscription initialization', () => {
  beforeEach(() => {
    document.body.innerHTML =
      '<div id="article-body" data-article-id="1"></div><div id="comment-subscription"></div>';
    document.body.dataset.user = '{}';
    document.body.dataset.userStatus = 'logged-in';
    global.getCsrfToken = jest.fn().mockResolvedValue('token');
  });
  afterEach(() => {
    delete global.getCsrfToken;
    delete document.body.dataset.user;
    delete document.body.dataset.userStatus;
    document.body.innerHTML = '';
  });

  it('shows the existing load error instead of rendering a subscription with unknown status', async () => {
    getCommentSubscriptionStatus.mockResolvedValue(new Error('Network error'));
    require('../articleSignedIn.jsx');
    await waitFor(() =>
      expect(document.getElementById('comment-subscription')).toHaveTextContent(
        'Unable to load Comment Subscription component.',
      ),
    );
    expect(CommentSubscription).not.toHaveBeenCalled();
  });
});
