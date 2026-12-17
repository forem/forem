import '@testing-library/jest-dom';
import { h } from 'preact';
import { render, fireEvent, waitFor } from '@testing-library/preact';
import fetch from 'jest-fetch-mock';
import { axe } from 'jest-axe';
import { SingleRepo } from '../singleRepo';

global.fetch = fetch;
jest.mock('../../utilities/http/csrfToken', () => ({
  getCSRFToken: jest.fn(() => Promise.resolve('token')),
}));
const labels = {
  loading: 'Loading GitHub repositories',
  empty: 'No public repositories found.',
  error: 'An error occurred:',
  retry: 'Try again',
  select: 'Select',
  remove: 'Remove',
  fork: 'fork',
  save_error: 'Could not save.',
};

describe('<SingleRepo />', () => {
  it('should have no a11y violations', async () => {
    const { container } = render(
      <SingleRepo
        labels={labels}
        githubIdCode={123}
        name="dev.to"
        fork={false}
        featured={false}
      />,
    );
    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  it('should render as not featured', () => {
    const { getByText, queryByText } = render(
      <SingleRepo
        labels={labels}
        githubIdCode={123}
        name="dev.to"
        fork={false}
        featured={false}
      />,
    );

    getByText('dev.to');
    getByText('Select');

    const removeButton = queryByText('Remove');

    expect(removeButton).toBeNull();
  });

  it('should render as featured', () => {
    const { getByText, queryByText } = render(
      <SingleRepo
        labels={labels}
        githubIdCode={123}
        name="dev.to"
        fork={false}
        featured
      />,
    );

    getByText('dev.to');
    getByText('Remove');

    const selectButton = queryByText('Select');

    expect(selectButton).toBeNull();
  });

  it('should render as a forked repository', () => {
    const { getByText, queryByText } = render(
      <SingleRepo
        labels={labels}
        githubIdCode={123}
        name="dev.to"
        fork
        featured={false}
      />,
    );

    getByText('dev.to');
    getByText('Select');
    getByText('fork');

    const removeButton = queryByText('Remove');

    expect(removeButton).toBeNull();
  });

  it('restores the original selection after failure and allows retry', async () => {
    fetch.mockClear();
    fetch.mockResponseOnce('{"error":"unavailable"}', { status: 503 });
    fetch.mockResponseOnce('{"featured":true}');
    const { getByRole, findByRole, queryByRole } = render(
      <SingleRepo
        labels={labels}
        githubIdCode={123}
        name="dev.to"
        fork={false}
        featured={false}
      />,
    );
    const select = getByRole('button', { name: 'Select dev.to' });
    fireEvent.click(select);
    expect(select).toBeDisabled();
    expect(await findByRole('alert')).toHaveTextContent(labels.save_error);
    expect(select).toBeEnabled();
    fireEvent.click(select);
    await waitFor(() =>
      expect(getByRole('button', { name: 'Remove dev.to' })).toBeEnabled(),
    );
    expect(queryByRole('alert')).toBeNull();
    const payload = JSON.parse(fetch.mock.calls[1][1].body);
    expect(JSON.parse(payload.github_repo)).toEqual({
      github_id_code: 123,
      featured: true,
    });
  });
});
